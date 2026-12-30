// The P2 gate's two-connection test (docs/supabase-migration-plan.md §10, R3): a pull "after my
// cursor" never skips a row that commits late. One account's writes take turns (the write
// trigger's advisory lock), so her rows commit in server_seq order. pgTAP can't hold two
// transactions open at once, so this runs over two direct connections, plus a reader.
//
//   (cd supabase/tests/node && npm ci && node cursor.mjs)
//
// It makes two test accounts on dev and deletes them at the end (their rows go with them),
// whatever happens. Prints TAP; exits 1 on a failure.
import { randomUUID } from 'node:crypto'
import { connect } from './db.mjs'

let n = 0
let failed = 0
function check(ok, description, detail) {
  n += 1
  if (!ok) failed += 1
  console.log(`${ok ? 'ok' : 'not ok'} ${n} - ${description}${ok || detail === undefined ? '' : `\n  # got: ${detail}`}`)
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

/** Starts a transaction acting as this account, as the Data API does with her session. */
async function beginAs(client, uid) {
  await client.query('begin')
  await client.query("select set_config('request.jwt.claims', $1, true), set_config('role', 'authenticated', true)",
    [JSON.stringify({ sub: uid, role: 'authenticated' })])
}

/** The statement the Data API sends for an upsert; returns the stored server_seq. */
async function write(client, uid, id) {
  const now = new Date().toISOString()
  const r = await client.query(
    `insert into public.check_ins (id, owner_id, created_at, updated_at, mood_raw, energy)
     values ($1, $2, $3, $3, 'okay', 50)
     on conflict (owner_id, id) do update set updated_at = excluded.updated_at, mood_raw = excluded.mood_raw, energy = excluded.energy
     returning server_seq`, [id, uid, now])
  return BigInt(r.rows[0].server_seq)
}

/** A pull: her rows after the cursor, in server_seq order, in its own short transaction. */
async function pull(client, uid, cursor) {
  await beginAs(client, uid)
  const r = await client.query('select id, server_seq from public.check_ins where server_seq > $1 order by server_seq limit 1000', [cursor.toString()])
  await client.query('commit')
  return r.rows.map((row) => ({ id: row.id, seq: BigInt(row.server_seq) }))
}

async function createUser(admin, label) {
  const r = await admin.query(
    `insert into auth.users (instance_id, id, aud, role, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
                             created_at, updated_at, is_sso_user, is_anonymous)
     values ('00000000-0000-0000-0000-000000000000', gen_random_uuid(), 'authenticated', 'authenticated',
             'keel-test-cursor-' || $1 || '-' || gen_random_uuid() || '@example.com', now(),
             '{"provider":"email","providers":["email"]}', '{}', now(), now(), false, false)
     returning id`, [label])
  return r.rows[0].id
}

const admin = await connect('cursor-admin')
const a = await connect('cursor-a')
const b = await connect('cursor-b')
const reader = await connect('cursor-reader')
const users = []
try {
  const her = await createUser(admin, 'her')
  const other = await createUser(admin, 'other')
  users.push(her, other)
  const x = randomUUID()
  const y = randomUUID()

  // A writes X and holds its transaction open: X has a server_seq, but hasn't committed.
  await beginAs(a, her)
  const seqX = await write(a, her, x)

  // B writes Y for the same account while A is open: it has to wait its turn.
  await beginAs(b, her)
  let yDone = false
  const yWrite = write(b, her, y).then((seq) => { yDone = true; return seq })
  await sleep(1500)
  check(!yDone, 'a second write for the same account waits while the first is open')
  const waiting = await admin.query("select count(*)::int as n from pg_locks where locktype = 'advisory' and not granted")
  check(waiting.rows[0].n >= 1, '...on the account\'s advisory lock', `${waiting.rows[0].n} waiting`)

  // A phone pulls meanwhile: nothing has committed, so its cursor stays where it was.
  const cursor = 0n
  const early = await pull(reader, her, cursor)
  check(early.length === 0, 'a pull while both are open sees neither row', JSON.stringify(early.map((row) => row.id)))

  // A commits late; only then does B go ahead, with a later server_seq.
  await a.query('commit')
  const seqY = await yWrite
  await b.query('commit')
  check(seqY > seqX, 'the waiting write gets a later server_seq than the one it waited for', `${seqX} then ${seqY}`)

  // The pull from the same cursor gets both, in commit order: nothing was skipped.
  const late = await pull(reader, her, cursor)
  check(late.length === 2 && late[0].id === x && late[1].id === y,
    'a pull after both commit gets both rows, in server_seq order', JSON.stringify(late.map((row) => `${row.id}@${row.seq}`)))
  const next = await pull(reader, her, late.at(-1).seq)
  check(next.length === 0, 'and a pull from the new cursor has nothing left over', JSON.stringify(next))

  // Different accounts don't take turns: another account's write goes straight through.
  await beginAs(a, her)
  await write(a, her, randomUUID())
  await beginAs(b, other)
  const started = Date.now()
  await write(b, other, randomUUID())
  const waited = Date.now() - started
  check(waited < 1000, 'another account\'s write doesn\'t wait for hers', `${waited} ms`)
  await b.query('commit')
  await a.query('commit')
} catch (e) {
  check(false, 'the test ran to the end', e.message)
} finally {
  for (const client of [a, b, reader]) await client.end().catch(() => {})
  // Deleting the test accounts deletes their rows (owner_id cascades).
  if (users.length) await admin.query('delete from auth.users where id = any($1::uuid[])', [users]).catch((e) => check(false, 'the test accounts were deleted', e.message))
  await admin.end()
}
console.log(`1..${n}`)
if (failed) console.log(`# Looks like you failed ${failed} test${failed === 1 ? '' : 's'} of ${n}`)
process.exit(failed ? 1 : 0)
