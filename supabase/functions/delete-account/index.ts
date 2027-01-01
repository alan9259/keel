// delete-account: deletes her account (docs/supabase-migration-plan.md §6, §10; P2).
//
// The app calls it with her session (P3c). Deleting her auth user deletes every row she has,
// because each table's owner_id references auth.users on delete cascade
// (supabase/tests/050_account_deletion.sql). Revoking her Sign in with Apple token comes in P3c.
//
// The app sends a ticket, a random secret it keeps until the deletion is settled. Its hash is
// recorded before the account is deleted, so if the reply never reaches her phone, the phone can
// ask deletion-status whether the account is gone without a session (P3c review).
//
// withSupabase checks her session before the handler runs. It needs a project that signs
// sessions with an asymmetric key (ES256), as dev does and new projects do.
import { withSupabase } from 'npm:@supabase/server@1.10.0'

/** 32 random bytes, base64url without padding, as both apps make them. */
const TICKET = /^[A-Za-z0-9_-]{43}$/

async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text))
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('')
}

export default {
  fetch: withSupabase({ auth: 'user' }, async (req, ctx) => {
    if (req.method !== 'POST') {
      return Response.json({ error: 'method_not_allowed' }, { status: 405 })
    }
    const userId = ctx.userClaims?.id
    if (!userId) {
      return Response.json({ error: 'no_session' }, { status: 401 })
    }
    const body = await req.json().catch(() => ({}))
    const ticket = typeof body?.ticket === 'string' ? body.ticket : null
    if (ticket !== null && !TICKET.test(ticket)) {
      return Response.json({ error: 'bad_ticket' }, { status: 400 })
    }

    if (ticket !== null) {
      const { error } = await ctx.supabaseAdmin.rpc('record_deletion_request', {
        p_ticket_hash: await sha256Hex(ticket),
        p_account: userId,
      })
      if (error) {
        // Nothing deleted yet; the phone tries again later.
        console.error('delete-account: record_deletion_request failed', error.code)
        return Response.json({ error: 'not_recorded' }, { status: 503 })
      }
    }

    // Only ever the caller's own account: the id comes from her verified session.
    const { error } = await ctx.supabaseAdmin.auth.admin.deleteUser(userId)
    // Already gone: a retry after a reply that never reached her phone (the session is checked by
    // its signature, so a deleted account's unexpired token still gets here). Deleted is what she
    // asked for, so it's an answer, not an error (P3c review). Auth names it; a bare 404 could be a
    // gateway's.
    if (error && error.code === 'user_not_found') {
      return Response.json({ deleted: true, already: true })
    }
    if (error) {
      console.error('delete-account: deleteUser failed', error.name, error.status, error.code)
      // Auth answered with its own error (a refusal, or a database error it rolled back): nothing was
      // deleted, the ticket says so, and so does the phone (P3c, fifth review).
      if (error.name === 'AuthApiError' && typeof error.code === 'string' && error.code !== '') {
        if (ticket !== null) {
          const recorded = await ctx.supabaseAdmin.rpc('record_deletion_outcome', { p_ticket_hash: await sha256Hex(ticket), p_outcome: 'not_deleted' })
          if (recorded.error) console.error('delete-account: record_deletion_outcome failed', recorded.error.code)
        }
        return Response.json({ error: 'not_deleted' }, { status: 409 })
      }
      // No answer from Auth (the request or its reply lost, a gateway in the way): the deletion may
      // have gone through, or may still be running (a large account outlasting a timeout). Gone, and
      // it's done; otherwise the phone keeps its ticket, and deletion-status says "pending" until
      // it's settled (P3c, third and fourth reviews).
      const looked = await ctx.supabaseAdmin.auth.admin.getUserById(userId)
      if (looked.error && looked.error.code === 'user_not_found') {
        return Response.json({ deleted: true })
      }
      return Response.json({ error: 'unknown' }, { status: 503 })
    }
    return Response.json({ deleted: true })
  }),
}
