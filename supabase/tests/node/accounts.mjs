// Test accounts for the apps' integration tests against the dev project (docs/supabase-migration-plan.md
// P3c): already confirmed (no email is sent; the built-in sender has tight limits), one per scenario,
// so every run starts on empty accounts, and all deleted afterwards (her rows go with them, through
// owner_id's on delete cascade). Over the direct connection (db.mjs), so the password stays in
// ~/.keel and nothing here prints it or the accounts' passwords.
//
//   node accounts.mjs make 40 "$TMPDIR/keel-dev-accounts.json"   # writes [{email, password, id}], mode 600
//   node accounts.mjs drop "$TMPDIR/keel-dev-accounts.json"      # deletes them, then the file
//   node accounts.mjs sync show|on|off                           # app_config.sync_enabled on dev
//
// Test accounts are keel-test-...@example.com, so they can never be a real person's.
import { randomBytes } from 'node:crypto'
import { readFileSync, rmSync, writeFileSync } from 'node:fs'
import { connect } from './db.mjs'

const [command, arg, file] = process.argv.slice(2)

async function make(count, path) {
  const n = Number(count)
  if (!Number.isInteger(n) || n < 1 || n > 200 || !path) throw new Error('usage: make <1-200> <file>')
  const run = randomBytes(4).toString('hex')
  const db = await connect('accounts')
  const made = []
  const save = () => writeFileSync(path, JSON.stringify(made, null, 1), { mode: 0o600 })
  try {
    await db.query('begin')
    for (let i = 0; i < n; i++) {
      const email = `keel-test-${run}-${i}@example.com`
      const password = randomBytes(18).toString('base64url')
      const { rows } = await db.query(
        `with u as (
           insert into auth.users (
             instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
             raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
             confirmation_token, recovery_token, email_change_token_new, email_change,
             email_change_token_current, phone_change, phone_change_token, reauthentication_token,
             is_sso_user, is_anonymous
           ) values (
             '00000000-0000-0000-0000-000000000000', gen_random_uuid(), 'authenticated', 'authenticated',
             $1, extensions.crypt($2, extensions.gen_salt('bf')), now(),
             '{"provider":"email","providers":["email"]}', '{}', now(), now(),
             '', '', '', '', '', '', '', '', false, false
           ) returning id, email
         )
         insert into auth.identities (id, provider_id, user_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
         select gen_random_uuid(), u.id::text, u.id,
                jsonb_build_object('sub', u.id::text, 'email', u.email, 'email_verified', true, 'phone_verified', false),
                'email', now(), now(), now()
         from u
         returning user_id`,
        [email, password],
      )
      made.push({ email, password, id: rows[0].user_id })
    }
    // On disk before the commit, so an interrupted run leaves a file that `drop` can clean up.
    save()
    await db.query('commit')
  } catch (e) {
    await db.query('rollback').catch(() => {})
    rmSync(path, { force: true })
    throw e
  } finally {
    await db.end()
  }
  console.log(`made ${made.length} test accounts (keel-test-${run}-*); credentials in ${path}`)
}

async function drop(path) {
  const accounts = JSON.parse(readFileSync(path, 'utf8'))
  const ids = accounts.map((a) => a.id)
  if (!accounts.every((a) => /^keel-test-[0-9a-f]+-\d+@example\.com$/.test(a.email))) throw new Error('not a test-accounts file')
  const db = await connect('accounts')
  try {
    const { rowCount } = await db.query("delete from auth.users where id = any($1::uuid[]) and email like 'keel-test-%@example.com'", [ids])
    console.log(`deleted ${rowCount} test accounts and their rows`)
  } finally {
    await db.end()
  }
  rmSync(path)
}

async function sync(state) {
  const db = await connect('accounts')
  try {
    if (state === 'on' || state === 'off') {
      await db.query('update public.app_config set sync_enabled = $1', [state === 'on'])
    } else if (state !== 'show') {
      throw new Error('usage: sync show|on|off')
    }
    const { rows } = await db.query('select sync_enabled, min_app_version from public.app_config')
    console.log(`app_config: sync_enabled=${rows[0].sync_enabled} min_app_version=${rows[0].min_app_version}`)
  } finally {
    await db.end()
  }
}

try {
  if (command === 'make') await make(arg, file)
  else if (command === 'drop') await drop(arg)
  else if (command === 'sync') await sync(arg)
  else throw new Error('usage: make <n> <file> | drop <file> | sync show|on|off')
} catch (e) {
  console.error(`accounts.mjs: ${e.message}`)
  process.exit(1)
}
