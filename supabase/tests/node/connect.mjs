// The P0 tooling spike's last check: two connections to the dev database at once, with the
// password from ~/.keel/supabase-dev.env, over a verified TLS connection.
//
//   (cd supabase/tests/node && npm ci && node connect.mjs)
import { connect } from './db.mjs'

const a = await connect('a')
const b = await connect('b')
try {
  const [ra, rb] = await Promise.all([
    a.query('select pg_backend_pid() as pid, current_user, inet_server_addr()::text as server, version()'),
    b.query('select pg_backend_pid() as pid, current_user'),
  ])
  // This Mac's link to the pooler; the pooler's own link to the database is inside Supabase.
  const tls = a.connection.stream
  console.log(`connection a: backend ${ra.rows[0].pid}, as ${ra.rows[0].current_user}, server ${ra.rows[0].server}`)
  console.log(`connection b: backend ${rb.rows[0].pid}, as ${rb.rows[0].current_user}`)
  console.log(`two backends at once: ${ra.rows[0].pid !== rb.rows[0].pid}`)
  console.log(`TLS to the pooler: ${tls.getProtocol?.()}, certificate verified: ${tls.authorized}, issued by ${tls.getPeerCertificate?.()?.issuer?.CN}`)
  console.log(ra.rows[0].version.split(' on ')[0])
} finally {
  await a.end()
  await b.end()
}
