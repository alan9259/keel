-- Deletion tickets say "pending" while a deletion may still be running (P3c, fourth review). A
-- phone whose request timed out could ask straight away and hear "not deleted" while the server was
-- still deleting. Now delete-account records the outcome when it knows nothing was deleted; with no
-- outcome, the account still there and the request younger than ten minutes (well past the
-- function's time limit), the answer is "pending", which the apps treat as no answer yet. Tickets of
-- deleted accounts are kept two years (a phone back after months still hears "deleted"), failed
-- requests' tickets 30 days.

alter table private.account_deletions add column outcome text check (outcome in ('not_deleted'));
create index account_deletions_requested_at on private.account_deletions (requested_at);

create or replace function private.purge_account_deletions()
returns void
language sql
security definer
set search_path = ''
as $$
  delete from private.account_deletions d
  where d.requested_at < now() - interval '730 days'
     or (d.requested_at < now() - interval '30 days' and exists (select 1 from auth.users u where u.id = d.account_id));
$$;
revoke all on function private.purge_account_deletions() from public, anon, authenticated;

create or replace function public.record_deletion_request(p_ticket_hash text, p_account uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  select private.purge_account_deletions();
  insert into private.account_deletions (ticket_hash, account_id) values (p_ticket_hash, p_account)
  on conflict (ticket_hash) do update set outcome = null, requested_at = now()
    where private.account_deletions.account_id = excluded.account_id;
$$;

-- delete-account, when it knows nothing was deleted (Auth refused).
create function public.record_deletion_outcome(p_ticket_hash text, p_outcome text)
returns void
language sql
security definer
set search_path = ''
as $$
  update private.account_deletions set outcome = p_outcome where ticket_hash = p_ticket_hash;
$$;

create or replace function public.deletion_status(p_ticket_hash text)
returns text
language sql
security definer
set search_path = ''
as $$
  select private.purge_account_deletions();
  select case
           when d.account_id is null then 'unknown'
           when not exists (select 1 from auth.users u where u.id = d.account_id) then 'deleted'
           when d.outcome is null and d.requested_at > now() - interval '10 minutes' then 'pending'
           else 'not_deleted'
         end
  from (select 1) as one
  left join private.account_deletions d on d.ticket_hash = p_ticket_hash;
$$;

revoke all on function public.record_deletion_request(text, uuid) from public, anon, authenticated;
revoke all on function public.record_deletion_outcome(text, text) from public, anon, authenticated;
revoke all on function public.deletion_status(text) from public, anon, authenticated;
grant execute on function public.record_deletion_request(text, uuid) to service_role;
grant execute on function public.record_deletion_outcome(text, text) to service_role;
grant execute on function public.deletion_status(text) to service_role;
