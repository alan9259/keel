// A connection to the dev project's database, for the tests that need two connections at once
// (the Supabase connection runs one script at a time). The password stays outside the repo, in
// ~/.keel/supabase-dev.env as SUPABASE_DEV_DB_PASSWORD=..., and is never printed. The server's
// certificate is checked against Supabase's root CA (prod-ca-2021.crt, the same for every project
// and for the pooler).
//
// Through Supabase's shared pooler in session mode (port 5432): the direct address,
// db.<ref>.supabase.co, is IPv6 only on the Free plan, and this Mac has no IPv6 address. Session
// mode gives each connection its own database session for as long as it's open, which the
// two-connection test needs. KEEL_DEV_DB_HOST overrides the host.
import { readFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import pg from 'pg'

const ENV_FILE = join(homedir(), '.keel', 'supabase-dev.env')
const REF = 'fvhivsajpszuoxhatquy' // dev only
const HOST = process.env.KEEL_DEV_DB_HOST ?? 'aws-1-ap-southeast-2.pooler.supabase.com'

function password() {
  let text
  try {
    text = readFileSync(ENV_FILE, 'utf8')
  } catch {
    throw new Error(`No ${ENV_FILE}. Save the dev database password there (supabase/README.md).`)
  }
  const line = text.split(/\r?\n/).find((l) => l.startsWith('SUPABASE_DEV_DB_PASSWORD='))
  const value = line?.slice('SUPABASE_DEV_DB_PASSWORD='.length).trim()
  if (!value) throw new Error(`${ENV_FILE} has no SUPABASE_DEV_DB_PASSWORD=... line.`)
  return value
}

export async function connect(label) {
  const client = new pg.Client({
    host: HOST,
    port: 5432,
    database: 'postgres',
    user: `postgres.${REF}`,   // the pooler finds the project from the user name
    password: password(),
    ssl: { ca: readFileSync(new URL('./prod-ca-2021.crt', import.meta.url), 'utf8'), servername: HOST },
    application_name: `keel-tests-${label}`,
    connectionTimeoutMillis: 15_000,
  })
  await client.connect()
  return client
}
