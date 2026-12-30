// The P2 gate's checks that need HTTP (docs/supabase-migration-plan.md, P2): every table through
// the Data API, signed in and signed out, and the delete-account function. pgTAP can't make
// these calls. Run against the dev project with a confirmed test account (test_account.sh):
//
//   KEEL_TEST_EMAIL=... KEEL_TEST_PASSWORD=... node supabase/tests/api.mjs
//
// The account is deleted at the end (that's the last check). Prints TAP; exits 1 on a failure.

const BASE = 'https://fvhivsajpszuoxhatquy.supabase.co'
const KEY = 'sb_publishable_F-zvynoPCzCAAf2yHzu4lQ_dCq-3DsU' // publishable: made to ship in apps

const ENTRIES = ['profiles', 'check_ins', 'symptoms', 'symptom_choices', 'check_in_symptoms',
  'cycle_entries', 'medications', 'medication_logs', 'activity_logs']
const HEALTH = ['health_samples', 'health_activity_samples', 'health_flow_samples']
const TABLES = [...ENTRIES, ...HEALTH]

// One data column per table, enough to see the row come back.
const DATA = {
  profiles: { first_name: 'Api test' },
  check_ins: { mood_raw: 'okay', energy: 50 },
  symptoms: { name: 'Api test symptom', is_custom: true },
  symptom_choices: { is_hidden: true },
  check_in_symptoms: { severity: 2 },
  cycle_entries: { day: '2026-03-04', type_raw: 'flow' },
  medications: { name: 'Api test medicine' },
  medication_logs: { day: '2026-03-04', taken: true },
  activity_logs: { day: '2026-03-04', activity_id: 'water', amount: 2 },
  health_samples: { type_id: 'hrv', day: '2026-03-04', value: 40, platform: 'appleHealth' },
  health_activity_samples: { activity_id: 'steps', day: '2026-03-04', amount: 5000, platform: 'appleHealth' },
  health_flow_samples: { day: '2026-03-04', flow_raw: 'light', platform: 'appleHealth' },
}

let n = 0
let failed = 0
function check(ok, description, detail) {
  n += 1
  if (!ok) failed += 1
  console.log(`${ok ? 'ok' : 'not ok'} ${n} - ${description}${ok || detail === undefined ? '' : `\n  # got: ${detail}`}`)
}

async function call(path, { method = 'GET', token, body, prefer, apikey = true } = {}) {
  const headers = {}
  if (apikey) headers.apikey = KEY
  if (token) headers.Authorization = `Bearer ${token}`
  if (body !== undefined) headers['Content-Type'] = 'application/json'
  if (prefer) headers.Prefer = prefer
  const response = await fetch(`${BASE}${path}`, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) })
  const text = await response.text()
  let json
  try { json = text ? JSON.parse(text) : null } catch { json = text }
  return { status: response.status, json }
}

const upsert = (table, row, token) => call(`/rest/v1/${table}?on_conflict=owner_id,id`, {
  method: 'POST', token, body: [row], prefer: 'resolution=merge-duplicates,return=representation',
})

async function signIn(email, password) {
  return call('/auth/v1/token?grant_type=password', { method: 'POST', body: { email, password } })
}

const email = process.env.KEEL_TEST_EMAIL
const password = process.env.KEEL_TEST_PASSWORD
if (!email || !password) {
  console.error('Set KEEL_TEST_EMAIL and KEEL_TEST_PASSWORD to a confirmed dev test account (test_account.sh).')
  process.exit(2)
}

// Signed out: nothing but app_config.
for (const table of TABLES) {
  const r = await call(`/rest/v1/${table}?select=id&limit=1`)
  check(r.status === 401, `${table}: signed out can't read`, `${r.status} ${JSON.stringify(r.json)}`)
  const w = await upsert(table, { id: crypto.randomUUID(), ...DATA[table] })
  check(w.status === 401, `${table}: signed out can't write`, `${w.status} ${JSON.stringify(w.json)}`)
}
const config = await call('/rest/v1/app_config?select=sync_enabled,min_app_version')
check(config.status === 200 && Array.isArray(config.json) && config.json.length === 1,
  'app_config: signed out reads the one row', `${config.status} ${JSON.stringify(config.json)}`)
// The write trigger's schema isn't reachable through the Data API (the dashboard's exposed schemas).
const hidden = await fetch(`${BASE}/rest/v1/rpc/before_write`, { method: 'POST', headers: { apikey: KEY, 'Content-Profile': 'private', 'Content-Type': 'application/json' }, body: '{}' })
check(hidden.status === 406, 'the private schema isn\'t exposed', `${hidden.status} ${await hidden.text()}`)
const anonCounts = await call('/rest/v1/rpc/sync_counts', { method: 'POST', body: {} })
check(anonCounts.status === 401, 'sync_counts: signed out can\'t call it', `${anonCounts.status} ${JSON.stringify(anonCounts.json)}`)

// Signed in: her own rows, the way the apps will write them.
const session = await signIn(email, password)
check(session.status === 200 && session.json?.access_token, 'the test account signs in', `${session.status} ${JSON.stringify(session.json)}`)
if (session.status !== 200) process.exit(1)
const token = session.json.access_token
const userId = session.json.user.id
const ids = {}

for (const table of TABLES) {
  const id = crypto.randomUUID()
  ids[table] = id
  const row = { id, owner_id: userId, created_at: '2026-03-04T05:06:07.891Z', updated_at: '2026-03-04T05:06:07.891Z', ...DATA[table] }
  const w = await upsert(table, row, token)
  const stored = Array.isArray(w.json) ? w.json[0] : undefined
  check(w.status === 201 && stored?.id === id && stored?.updated_at === '2026-03-04T05:06:07.891+00:00',
    `${table}: she writes a row, and it comes back to the millisecond`, `${w.status} ${JSON.stringify(w.json)}`)
  if (ENTRIES.includes(table)) {
    check(typeof stored?.server_seq === 'number', `${table}: the row has a server_seq`, JSON.stringify(stored))
  }
  const r = await call(`/rest/v1/${table}?id=eq.${id}&select=*`, { token })
  check(r.status === 200 && r.json?.length === 1, `${table}: she reads it back`, `${r.status} ${JSON.stringify(r.json)}`)
  // When the server keeps its newer row, the Data API answers 200 with nothing (not 201): the
  // app then knows its change was older (P3).
  const older = await upsert(table, { ...row, updated_at: '2026-03-01T00:00:00.000Z' }, token)
  check(older.status === 200 && Array.isArray(older.json) && older.json.length === 0,
    `${table}: an older change is dropped`, `${older.status} ${JSON.stringify(older.json)}`)
}

for (const table of ENTRIES) {
  const d = await call(`/rest/v1/${table}?id=eq.${ids[table]}`, { method: 'DELETE', token })
  check(d.status === 403, `${table}: she can't delete a row (she writes a tombstone)`, `${d.status} ${JSON.stringify(d.json)}`)
}
for (const table of HEALTH) {
  const d = await call(`/rest/v1/${table}?id=eq.${ids[table]}`, { method: 'DELETE', token, prefer: 'return=representation' })
  check(d.status === 200 && d.json?.length === 1, `${table}: she deletes her own row`, `${d.status} ${JSON.stringify(d.json)}`)
}

const counts = await call('/rest/v1/rpc/sync_counts', { method: 'POST', token, body: {} })
const checkIns = Array.isArray(counts.json) ? counts.json.find((c) => c.table_name === 'check_ins') : undefined
check(counts.status === 200 && counts.json?.length === TABLES.length && checkIns?.live === 1 && checkIns?.tombstones === 0,
  'sync_counts: her counts, every table', `${counts.status} ${JSON.stringify(counts.json)}`)

// A pull page is at most 1,000 rows (the Data API's max rows), which both apps page by.
const many = Array.from({ length: 1001 }, () => ({
  id: crypto.randomUUID(), owner_id: userId, created_at: '2026-03-04T05:06:07.891Z', updated_at: '2026-03-04T05:06:07.891Z', mood_raw: 'okay',
}))
const bulk = await call('/rest/v1/check_ins?on_conflict=owner_id,id', { method: 'POST', token, body: many, prefer: 'resolution=merge-duplicates' })
check(bulk.status === 201, 'she uploads 1,001 check-ins in one request', `${bulk.status} ${JSON.stringify(bulk.json)?.slice(0, 200)}`)
const page = await call('/rest/v1/check_ins?select=id,server_seq&order=server_seq', { token })
check(page.status === 200 && page.json?.length === 1000, 'a pull returns at most 1,000 rows', `${page.status} ${page.json?.length} rows`)

// delete-account: refused without her session, then deletes her and everything she has.
const noAuth = await call('/functions/v1/delete-account', { method: 'POST', apikey: false })
check(noAuth.status === 401, 'delete-account: refused with no credentials', `${noAuth.status} ${JSON.stringify(noAuth.json)}`)
const keyOnly = await call('/functions/v1/delete-account', { method: 'POST' })
check(keyOnly.status === 401, 'delete-account: refused with the publishable key alone', `${keyOnly.status} ${JSON.stringify(keyOnly.json)}`)
const deleted = await call('/functions/v1/delete-account', { method: 'POST', token })
check(deleted.status === 200 && deleted.json?.deleted === true, 'delete-account: deletes her account', `${deleted.status} ${JSON.stringify(deleted.json)}`)

// Her session stays valid until it expires, so it can still ask: every table reads empty.
for (const table of TABLES) {
  const r = await call(`/rest/v1/${table}?select=id`, { token })
  check(r.status === 200 && Array.isArray(r.json) && r.json.length === 0, `${table}: none of her rows are left`, `${r.status} ${JSON.stringify(r.json)}`)
}
const after = await call('/rest/v1/profiles?on_conflict=owner_id,id', {
  method: 'POST', token, body: [{ id: crypto.randomUUID(), owner_id: userId, first_name: 'Ghost' }],
  prefer: 'resolution=merge-duplicates',
})
check(after.status >= 400, 'her old session can\'t write rows for a deleted account', `${after.status} ${JSON.stringify(after.json)}`)
const again = await signIn(email, password)
check(again.status === 400, 'the deleted account can\'t sign in', `${again.status} ${JSON.stringify(again.json)}`)

console.log(`1..${n}`)
if (failed) console.log(`# Looks like you failed ${failed} test${failed === 1 ? '' : 's'} of ${n}`)
process.exit(failed ? 1 : 0)
