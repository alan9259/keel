-- Deletion tickets, kept while they matter (P3c, third review). A ticket whose account is gone is
-- kept: it's the only way a phone that lost the reply learns the account went, however long it was
-- away (her session may last months). It holds a hash and an account id that no longer exists,
-- nothing of hers. A ticket whose account is still there (the deletion failed) goes after 30 days.

create or replace function public.record_deletion_request(p_ticket_hash text, p_account uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  delete from private.account_deletions d
  where d.requested_at < now() - interval '30 days'
    and exists (select 1 from auth.users u where u.id = d.account_id);
  insert into private.account_deletions (ticket_hash, account_id) values (p_ticket_hash, p_account)
  on conflict (ticket_hash) do nothing;
$$;

create or replace function public.deletion_status(p_ticket_hash text)
returns text
language sql
security definer
set search_path = ''
as $$
  delete from private.account_deletions d
  where d.requested_at < now() - interval '30 days'
    and exists (select 1 from auth.users u where u.id = d.account_id);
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
