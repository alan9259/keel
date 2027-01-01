// deletion-status: whether the account a deletion ticket was sent for is gone
// (docs/supabase-migration-plan.md §6, P3c review).
//
// A phone that asked delete-account to delete her account, and never heard back, can't ask with
// her session: if the account was deleted, its sessions went with it. So it asks with the ticket
// it sent, a 256-bit random secret only that phone holds. The answer is about that ticket alone:
// "deleted" once its account is gone, "not_deleted" while it exists, "unknown" if no request with
// it arrived. Nothing about an account can be learned without its ticket.
//
// Any of the project's publishable keys is enough: there is no session to check.
import { withSupabase } from 'npm:@supabase/server@1.10.0'

const TICKET = /^[A-Za-z0-9_-]{43}$/

async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text))
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('')
}

export default {
  fetch: withSupabase({ auth: 'publishable:*' }, async (req, ctx) => {
    if (req.method !== 'POST') {
      return Response.json({ error: 'method_not_allowed' }, { status: 405 })
    }
    const body = await req.json().catch(() => ({}))
    const ticket = typeof body?.ticket === 'string' ? body.ticket : null
    if (ticket === null || !TICKET.test(ticket)) {
      return Response.json({ error: 'bad_ticket' }, { status: 400 })
    }
    const { data, error } = await ctx.supabaseAdmin.rpc('deletion_status', { p_ticket_hash: await sha256Hex(ticket) })
    if (error) {
      console.error('deletion-status: deletion_status failed', error.code)
      return Response.json({ error: 'unavailable' }, { status: 503 })
    }
    return Response.json({ status: data })
  }),
}
