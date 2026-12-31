// delete-account: deletes her account (docs/supabase-migration-plan.md §6, §10; P2).
//
// The app calls it with her session (P3c). Deleting her auth user deletes every row she has,
// because each table's owner_id references auth.users on delete cascade
// (supabase/tests/050_account_deletion.sql). Revoking her Sign in with Apple token comes in P3c.
//
// withSupabase checks her session before the handler runs. It needs a project that signs
// sessions with an asymmetric key (ES256), as dev does and new projects do.
import { withSupabase } from 'npm:@supabase/server@1.10.0'

export default {
  fetch: withSupabase({ auth: 'user' }, async (req, ctx) => {
    if (req.method !== 'POST') {
      return Response.json({ error: 'method_not_allowed' }, { status: 405 })
    }
    const userId = ctx.userClaims?.id
    if (!userId) {
      return Response.json({ error: 'no_session' }, { status: 401 })
    }

    // Only ever the caller's own account: the id comes from her verified session.
    const { error } = await ctx.supabaseAdmin.auth.admin.deleteUser(userId)
    // Already gone: a retry after a reply that never reached her phone (the session is checked by
    // its signature, so a deleted account's unexpired token still gets here). Deleted is what she
    // asked for, so it's an answer, not an error (P3c review).
    if (error && (error.status === 404 || error.code === 'user_not_found')) {
      return Response.json({ deleted: true, already: true })
    }
    if (error) {
      console.error('delete-account: deleteUser failed', error.status, error.code)
      return Response.json({ error: 'not_deleted' }, { status: 500 })
    }
    return Response.json({ deleted: true })
  }),
}
