// Runs a pgTAP script from bundle.sh against the dev project over a direct connection, and prints
// every TAP line (docs/supabase-migration-plan.md, P2; supabase/README.md). Exits 1 if any test
// failed or the script errored.
//
//   supabase/tests/bundle.sh [--with-migrations] | node supabase/tests/node/pgtap.mjs
//
// A script must start with `begin;` and end with `rollback;`, so a test run never leaves anything
// on dev; anything else is refused before it's sent.
import { connect } from './db.mjs'

const chunks = []
for await (const chunk of process.stdin) chunks.push(chunk)
const sql = Buffer.concat(chunks).toString('utf8')

const statements = sql.trim()
if (!/^begin;/i.test(statements) || !/rollback;$/i.test(statements)) {
  console.error('Refused: a test script must start with "begin;" and end with "rollback;" (use bundle.sh).')
  process.exit(2)
}

const client = await connect('pgtap')
let failed = false
try {
  const results = await client.query(sql)
  const tap = [results].flat().filter((r) => r.fields?.some((f) => f.name === 'runtests')).flatMap((r) => r.rows.map((row) => row.runtests))
  if (tap.length === 0) {
    console.error('No TAP output: did the script call runtests()?')
    failed = true
  }
  for (const line of tap) {
    console.log(line)
    if (/^not ok /.test(line) || /^# Looks like you failed/.test(line)) failed = true
  }
} catch (e) {
  // The transaction is aborted and the connection closes, so nothing it did stays.
  console.error(`Script error: ${e.message}${e.position ? ` (at character ${e.position})` : ''}`)
  failed = true
} finally {
  await client.end()
}
process.exit(failed ? 1 : 0)
