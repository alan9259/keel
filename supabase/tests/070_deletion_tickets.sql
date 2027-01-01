-- Deletion tickets (P3c review): a phone that lost the reply to a deletion asks, by its ticket,
-- whether the account is gone. Only the two functions, as the service role, touch them.

create function keel_tests.test_deletion_tickets_are_out_of_the_apps_reach() returns setof text language plpgsql as $$
declare
  her uuid := keel_tests.create_user('her');
  ticket text := encode(sha256('ticket-a'::bytea), 'hex');
begin
  perform keel_tests.act_as(her);
  return next throws_ok(format('select public.record_deletion_request(%L, %L)', ticket, her), '42501', null,
                        'signed in can''t record a ticket');
  return next throws_ok(format('select public.deletion_status(%L)', ticket), '42501', null,
                        'signed in can''t ask about one');
  return next throws_ok(format('select public.record_deletion_outcome(%L, %L)', ticket, 'not_deleted'), '42501', null,
                        'signed in can''t record an outcome');
  return next throws_ok('select count(*) from private.account_deletions', '42501', null,
                        'signed in can''t read the tickets');
  perform keel_tests.act_as_anon();
  return next throws_ok(format('select public.deletion_status(%L)', ticket), '42501', null,
                        'signed out can''t ask either');
  perform keel_tests.act_as_postgres();
end $$;

create function keel_tests.test_deletion_status_follows_the_account() returns setof text language plpgsql as $$
declare
  her uuid := keel_tests.create_user('her');
  other uuid := keel_tests.create_user('other');
  mine text := encode(sha256('ticket-mine'::bytea), 'hex');
  theirs text := encode(sha256('ticket-theirs'::bytea), 'hex');
  stale text := encode(sha256('ticket-stale'::bytea), 'hex');
  gone_long_ago text := encode(sha256('ticket-gone-long-ago'::bytea), 'hex');
  gone_too_long text := encode(sha256('ticket-gone-too-long'::bytea), 'hex');
begin
  set local role service_role;
  return next is(public.deletion_status(mine), 'unknown', 'a ticket no request brought is unknown');
  perform public.record_deletion_request(mine, her);
  perform public.record_deletion_request(theirs, other);
  return next is(public.deletion_status(mine), 'pending', 'recorded just now, the account still there: it may still be deleting');
  perform public.record_deletion_outcome(theirs, 'not_deleted');
  return next is(public.deletion_status(theirs), 'not_deleted', 'the function said nothing was deleted');
  reset role;
  update private.account_deletions set requested_at = now() - interval '11 minutes' where ticket_hash = mine;
  set local role service_role;
  return next is(public.deletion_status(mine), 'not_deleted', 'no outcome, but long past any deletion in progress');
  perform public.record_deletion_request(mine, other);
  reset role;
  delete from auth.users where id = her;
  set local role service_role;
  return next is(public.deletion_status(mine), 'deleted', 'the account gone: deleted (a second request with the ticket changes nothing)');
  return next is(public.deletion_status(theirs), 'not_deleted', 'another account''s ticket is its own');
  reset role;
  insert into private.account_deletions (ticket_hash, account_id, requested_at) values (stale, other, now() - interval '31 days');
  insert into private.account_deletions (ticket_hash, account_id, requested_at) values (gone_long_ago, her, now() - interval '400 days');
  insert into private.account_deletions (ticket_hash, account_id, requested_at) values (gone_too_long, her, now() - interval '731 days');
  set local role service_role;
  return next is(public.deletion_status(stale), 'unknown', 'a failed request''s ticket goes after 30 days');
  return next is(public.deletion_status(gone_long_ago), 'deleted', 'a deleted account''s ticket is kept for months');
  return next is(public.deletion_status(gone_too_long), 'unknown', 'and goes after two years');
  reset role;
  return next is((select count(*) from private.account_deletions where account_id = her), 2::bigint,
                 'only a hash and the account id are kept');
end $$;

create function keel_tests.test_deletion_ticket_retries() returns setof text language plpgsql as $$
declare
  her uuid := keel_tests.create_user('her');
  other uuid := keel_tests.create_user('other');
  ticket text := encode(sha256('ticket-retried'::bytea), 'hex');
begin
  set local role service_role;
  perform public.record_deletion_request(ticket, her);
  perform public.record_deletion_outcome(ticket, 'not_deleted');
  return next is(public.deletion_status(ticket), 'not_deleted', 'the first try failed');
  perform public.record_deletion_request(ticket, her);
  return next is(public.deletion_status(ticket), 'pending', 'her retry with the same ticket starts again');
  perform public.record_deletion_outcome(ticket, 'not_deleted');
  perform public.record_deletion_request(ticket, other);
  return next is(public.deletion_status(ticket), 'not_deleted', 'another account sending her ticket changes nothing');
  reset role;
  return next is((select account_id from private.account_deletions where ticket_hash = ticket), her, 'the ticket stays hers');
end $$;

create function keel_tests.test_deletion_tickets_are_hashes() returns setof text language plpgsql as $$
declare
  her uuid := keel_tests.create_user('her');
begin
  set local role service_role;
  return next throws_ok(format('select public.record_deletion_request(%L, %L)', 'the-raw-ticket', her), '23514', null,
                        'a raw ticket is refused: only its sha256 is kept');
  reset role;
end $$;
