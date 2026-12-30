-- Deleting her account deletes every row she has (§6). The delete-account function deletes her
-- auth user; owner_id's on delete cascade does the rest. This deletes the auth user directly, as
-- the function's admin call does.

create function keel_tests.test_deleting_her_account_leaves_nothing() returns setof text language plpgsql as $$
declare
  her uuid := keel_tests.create_user('her');
  other uuid := keel_tests.create_user('other');
  now3 text := keel_tests.ts(now()) #>> '{}';
  t text;
  left_over bigint := 0;
  n bigint;
begin
  foreach t in array keel_tests.data_tables() loop
    perform keel_tests.act_as(her);
    perform keel_tests.upsert(t, jsonb_build_object('id', gen_random_uuid(), 'owner_id', her, 'created_at', now3, 'updated_at', now3));
    perform keel_tests.act_as(other);
    perform keel_tests.upsert(t, jsonb_build_object('id', gen_random_uuid(), 'owner_id', other, 'created_at', now3, 'updated_at', now3));
  end loop;
  perform keel_tests.act_as(her);
  perform keel_tests.upsert('check_ins', jsonb_build_object('id', gen_random_uuid(), 'owner_id', her, 'created_at', now3, 'updated_at', now3, 'deleted_at', now3));

  perform keel_tests.act_as_postgres();
  delete from auth.users where id = her;

  foreach t in array keel_tests.data_tables() loop
    execute format('select count(*) from public.%I where owner_id = $1', t) into n using her;
    left_over := left_over + n;
  end loop;
  return next is(left_over, 0::bigint, 'none of her rows are left, tombstones included');

  left_over := 0;
  foreach t in array keel_tests.data_tables() loop
    execute format('select count(*) from public.%I where owner_id = $1', t) into n using other;
    left_over := left_over + n;
  end loop;
  return next is(left_over, cardinality(keel_tests.data_tables())::bigint, 'another account''s rows are untouched');
end $$;
