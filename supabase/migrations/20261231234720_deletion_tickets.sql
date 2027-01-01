-- Deletion tickets (docs/supabase-migration-plan.md §6, P3c review). A phone that asked to delete
-- an account and lost the reply can't ask with her session afterwards: the account's sessions go
-- with it, and a session that merely can't be renewed looks the same from the phone. So the phone
-- makes a random ticket and sends it with the request; delete-account keeps the ticket's hash with
-- the account it was for (never anything of hers), and deletion-status answers, for that ticket
-- alone, whether the account is gone. Tickets are kept 30 days. Tested by supabase/tests.

create table private.account_deletions (
  ticket_hash text primary key check (ticket_hash ~ '^[0-9a-f]{64}$'),
  account_id uuid not null,
  requested_at timestamptz not null default now()
);
revoke all on table private.account_deletions from public, anon, authenticated;

-- delete-account records the ticket before it deletes the account. The service role only.
create function public.record_deletion_request(p_ticket_hash text, p_account uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  delete from private.account_deletions where requested_at < now() - interval '30 days';
  insert into private.account_deletions (ticket_hash, account_id) values (p_ticket_hash, p_account)
  on conflict (ticket_hash) do nothing;
$$;

-- deletion-status: 'deleted' once the ticket's account is gone, 'not_deleted' while it exists,
-- 'unknown' when no request with this ticket arrived. The service role only.
create function public.deletion_status(p_ticket_hash text)
returns text
language sql
security definer
set search_path = ''
as $$
  delete from private.account_deletions where requested_at < now() - interval '30 days';
  select case
           when d.account_id is null then 'unknown'
           when exists (select 1 from auth.users u where u.id = d.account_id) then 'not_deleted'
           else 'deleted'
         end
  from (select 1) as one
  left join private.account_deletions d on d.ticket_hash = p_ticket_hash;
$$;

revoke all on function public.record_deletion_request(text, uuid) from public, anon, authenticated;
revoke all on function public.deletion_status(text) from public, anon, authenticated;
grant execute on function public.record_deletion_request(text, uuid) to service_role;
grant execute on function public.deletion_status(text) to service_role;
