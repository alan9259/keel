-- Helpers for Keel's pgTAP tests (docs/supabase-migration-plan.md, P2).
--
-- The tests run on the hosted dev project through the Supabase connection, which returns only a
-- script's last result, and pgTAP 1.3.3 keeps only counts. So every test is a function named
-- keel_tests.test_*, and runtests() returns every line in one result. bundle.sh wraps the files
-- in one transaction that rolls back, so the keel_tests schema, the test accounts and their rows
-- never stay on dev.

create schema keel_tests;
grant usage on schema keel_tests to public;   -- the tests act as anon and authenticated too

-- The tables that hold her entries (tombstones, server_seq) and the health tables (neither).
create function keel_tests.entry_tables() returns text[] language sql immutable as $$
  select array['profiles', 'check_ins', 'symptoms', 'symptom_choices', 'check_in_symptoms',
               'cycle_entries', 'medications', 'medication_logs', 'activity_logs']
$$;

create function keel_tests.health_tables() returns text[] language sql immutable as $$
  select array['health_samples', 'health_activity_samples', 'health_flow_samples']
$$;

create function keel_tests.data_tables() returns text[] language sql immutable as $$
  select keel_tests.entry_tables() || keel_tests.health_tables()
$$;

-- A test account, made already confirmed (no email). Call as postgres.
create function keel_tests.create_user(label text) returns uuid language plpgsql as $$
declare
  uid uuid := gen_random_uuid();
begin
  insert into auth.users (instance_id, id, aud, role, email, email_confirmed_at,
                          raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
                          is_sso_user, is_anonymous)
  values ('00000000-0000-0000-0000-000000000000', uid, 'authenticated', 'authenticated',
          format('keel-test-%s-%s@example.com', label, uid), now(),
          '{"provider":"email","providers":["email"]}', '{}', now(), now(), false, false);
  return uid;
end $$;

-- Act as a signed-in account, as the Data API does with her session.
create function keel_tests.act_as(uid uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;

-- Act as a signed-out request (the publishable key alone).
create function keel_tests.act_as_anon() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  perform set_config('role', 'anon', true);
end $$;

-- Back to postgres, which sees every row.
create function keel_tests.act_as_postgres() returns void language plpgsql as $$
begin
  perform set_config('role', 'postgres', true);
  perform set_config('request.jwt.claims', '', true);
end $$;

-- Writes a row with the statement the Data API sends for an upsert:
-- insert ... on conflict (owner_id, id) do update, setting every column in the row.
-- Returns the stored row, or null when the server kept the row it had.
create function keel_tests.upsert(tbl text, r jsonb) returns jsonb language plpgsql as $$
declare
  cols text;
  sets text;
  stored jsonb;
begin
  select string_agg(quote_ident(k), ', '), string_agg(format('%1$I = excluded.%1$I', k), ', ')
    into cols, sets
    from jsonb_object_keys(r) k;
  execute format('insert into public.%1$I (%2$s) select %2$s from jsonb_populate_record(null::public.%1$I, $1) '
                 'on conflict (owner_id, id) do update set %3$s returning to_jsonb(%1$I.*)', tbl, cols, sets)
    into stored using r;
  return stored;
end $$;

-- The row as stored, whoever is asking. Call as postgres.
create function keel_tests.stored(tbl text, owner uuid, row_id uuid) returns jsonb language plpgsql as $$
declare
  found jsonb;
begin
  execute format('select to_jsonb(t.*) from public.%I t where owner_id = $1 and id = $2', tbl)
    into found using owner, row_id;
  return found;
end $$;

-- How many rows the current role can see with this id.
create function keel_tests.visible(tbl text, row_id uuid) returns bigint language plpgsql as $$
declare
  n bigint;
begin
  execute format('select count(*) from public.%I where id = $1', tbl) into n using row_id;
  return n;
end $$;

-- The keys of `keys` taken from `j`.
create function keel_tests.pick(j jsonb, keys jsonb) returns jsonb language sql immutable as $$
  select coalesce(jsonb_object_agg(k, j -> k), '{}') from jsonb_object_keys(keys) k
$$;

-- The same keys, every value null.
create function keel_tests.nulls(keys jsonb) returns jsonb language sql immutable as $$
  select coalesce(jsonb_object_agg(k, null), '{}') from jsonb_object_keys(keys) k
$$;

-- A timestamp as the Data API returns it (UTC, to the millisecond).
create function keel_tests.ts(t timestamptz) returns jsonb language sql stable as $$
  select to_jsonb(t::timestamptz(3))
$$;

-- Everything the plan's gate asks of a table that holds her entries (P2), given a full set of
-- its data columns and a second set with every value changed.
create function keel_tests.check_entries(tbl text, data jsonb, changed jsonb) returns setof text language plpgsql as $$
declare
  her uuid := keel_tests.create_user('her');
  other uuid := keel_tests.create_user('other');
  x uuid := gen_random_uuid();
  t0 constant text := '2026-03-04T05:06:07.000Z';
  t1 constant text := '2026-03-04T05:06:07.891Z';
  t2 constant text := '2026-03-05T09:00:00.120Z';
  t3 constant text := '2026-03-06T10:00:00.000Z';
  t4 constant text := '2026-03-07T11:00:00.000Z';
  base jsonb := jsonb_build_object('id', x, 'owner_id', her, 'created_at', t1, 'updated_at', t1, 'deleted_at', null);
  first jsonb;
  newer jsonb;
  later jsonb;
  soon jsonb;
  n bigint;
begin
  -- She writes her own rows.
  perform keel_tests.act_as(her);
  first := keel_tests.upsert(tbl, base || data);
  return next ok(first is not null, tbl || ': she adds a row');
  return next is(keel_tests.pick(first, data), data, tbl || ': every column comes back as sent');
  return next is(first -> 'updated_at', '"2026-03-04T05:06:07.891+00:00"'::jsonb, tbl || ': timestamps come back to the millisecond');
  return next ok((first ->> 'server_seq') is not null, tbl || ': the server gives the row a server_seq');

  newer := keel_tests.upsert(tbl, base || changed || jsonb_build_object('updated_at', t2));
  return next is(keel_tests.pick(newer, changed), changed, tbl || ': a newer change is stored');
  return next ok((newer ->> 'server_seq')::bigint > (first ->> 'server_seq')::bigint, tbl || ': a change gets a later server_seq');

  return next ok(keel_tests.upsert(tbl, base || data || jsonb_build_object('updated_at', t0)) is null,
                 tbl || ': an older change is dropped');
  perform keel_tests.act_as_postgres();
  return next is(keel_tests.pick(keel_tests.stored(tbl, her, x), changed), changed, tbl || ': ...and the newer row stays');

  perform keel_tests.act_as(her);
  return next is(keel_tests.pick(keel_tests.upsert(tbl, base || data || jsonb_build_object('updated_at', t2)), data), data,
                 tbl || ': a change at the same time is accepted (a retried upload)');

  -- A delete is a tombstone, emptied of everything but the envelope.
  later := keel_tests.upsert(tbl, base || data || jsonb_build_object('updated_at', t3, 'deleted_at', t3));
  return next is(keel_tests.pick(later, data), keel_tests.nulls(data), tbl || ': a tombstone is emptied');
  return next is(keel_tests.pick(later, '{"id":0,"owner_id":0,"created_at":0,"updated_at":0,"deleted_at":0}'),
                 jsonb_build_object('id', x, 'owner_id', her, 'created_at', keel_tests.ts(t1::timestamptz),
                                    'updated_at', keel_tests.ts(t3::timestamptz), 'deleted_at', keel_tests.ts(t3::timestamptz)),
                 tbl || ': ...keeping its envelope');
  return next is(keel_tests.visible(tbl, x), 1::bigint, tbl || ': ...and it stays on the server');

  later := keel_tests.upsert(tbl, base || data || jsonb_build_object('updated_at', t4));
  return next is(keel_tests.pick(later, data || '{"deleted_at":0}'), data || '{"deleted_at":null}',
                 tbl || ': undoing a delete fills the row again');

  return next throws_ok(format('delete from public.%I where id = %L', tbl, x), '42501', null,
                        tbl || ': she can''t delete a row');
  return next throws_ok(format('update public.%I set owner_id = %L where id = %L', tbl, other, x), null, null,
                        tbl || ': owner_id can''t be changed');

  -- A clock far ahead can't win for ever: more than 5 minutes ahead becomes the server's time
  -- (still newer than what's stored), and up to 5 minutes ahead is kept.
  later := keel_tests.upsert(tbl, base || data || jsonb_build_object('updated_at', now() + interval '1 day'));
  return next ok((later ->> 'updated_at')::timestamptz between now() - interval '1 second' and now() + interval '1 second',
                 tbl || ': an updated_at far ahead is set to the server''s time');
  soon := keel_tests.ts(now() + interval '4 minutes');
  return next is(keel_tests.upsert(tbl, base || data || jsonb_build_object('updated_at', soon)) -> 'updated_at', soon,
                 tbl || ': an updated_at up to 5 minutes ahead is kept');

  -- Another account sees and changes none of it.
  perform keel_tests.act_as(other);
  return next is(keel_tests.visible(tbl, x), 0::bigint, tbl || ': another account can''t read her rows');
  return next throws_ok(format('select keel_tests.upsert(%L, %L)', tbl,
                               base || data || jsonb_build_object('id', gen_random_uuid())),
                        '42501', null, tbl || ': another account can''t insert as her');
  execute format('update public.%I set updated_at = now() where id = %L', tbl, x);
  get diagnostics n = row_count;
  return next is(n, 0::bigint, tbl || ': another account can''t update her rows');
  return next throws_ok(format('delete from public.%I where id = %L', tbl, x), '42501', null,
                        tbl || ': another account can''t delete her rows');
  return next ok(keel_tests.upsert(tbl, base || data || jsonb_build_object('owner_id', other)) is not null,
                 tbl || ': another account can hold the same id');
  perform keel_tests.act_as_postgres();
  return next is((keel_tests.stored(tbl, her, x) ->> 'owner_id')::uuid, her, tbl || ': ...and her row is still hers');

  -- Signed out gets nothing.
  perform keel_tests.act_as_anon();
  return next throws_ok(format('select count(*) from public.%I', tbl), '42501', null, tbl || ': signed out can''t read');
  return next throws_ok(format('select keel_tests.upsert(%L, %L)', tbl,
                               base || data || jsonb_build_object('id', gen_random_uuid())),
                        '42501', null, tbl || ': signed out can''t write');
  perform keel_tests.act_as_postgres();
end $$;

-- The same for a health table: no tombstones, and she can delete her own rows (turning the
-- health consent off deletes the server copy, §6).
create function keel_tests.check_health(tbl text, data jsonb, changed jsonb) returns setof text language plpgsql as $$
declare
  her uuid := keel_tests.create_user('her');
  other uuid := keel_tests.create_user('other');
  x uuid := gen_random_uuid();
  t0 constant text := '2026-03-04T05:06:07.000Z';
  t1 constant text := '2026-03-04T05:06:07.891Z';
  t2 constant text := '2026-03-05T09:00:00.120Z';
  base jsonb := jsonb_build_object('id', x, 'owner_id', her, 'created_at', t1, 'updated_at', t1);
  first jsonb;
  later jsonb;
  soon jsonb;
  n bigint;
begin
  perform keel_tests.act_as(her);
  first := keel_tests.upsert(tbl, base || data);
  return next ok(first is not null, tbl || ': she adds a row');
  return next is(keel_tests.pick(first, data), data, tbl || ': every column comes back as sent');
  return next is(first -> 'updated_at', '"2026-03-04T05:06:07.891+00:00"'::jsonb, tbl || ': timestamps come back to the millisecond');

  return next is(keel_tests.pick(keel_tests.upsert(tbl, base || changed || jsonb_build_object('updated_at', t2)), changed), changed,
                 tbl || ': a newer change is stored');
  return next ok(keel_tests.upsert(tbl, base || data || jsonb_build_object('updated_at', t0)) is null,
                 tbl || ': an older change is dropped');
  return next is(keel_tests.pick(keel_tests.upsert(tbl, base || data || jsonb_build_object('updated_at', t2)), data), data,
                 tbl || ': a change at the same time is accepted (a retried upload)');
  return next throws_ok(format('update public.%I set owner_id = %L where id = %L', tbl, other, x), null, null,
                        tbl || ': owner_id can''t be changed');

  later := keel_tests.upsert(tbl, base || data || jsonb_build_object('updated_at', now() + interval '1 day'));
  return next ok((later ->> 'updated_at')::timestamptz between now() - interval '1 second' and now() + interval '1 second',
                 tbl || ': an updated_at far ahead is set to the server''s time');
  soon := keel_tests.ts(now() + interval '4 minutes');
  return next is(keel_tests.upsert(tbl, base || data || jsonb_build_object('updated_at', soon)) -> 'updated_at', soon,
                 tbl || ': an updated_at up to 5 minutes ahead is kept');

  perform keel_tests.act_as(other);
  return next is(keel_tests.visible(tbl, x), 0::bigint, tbl || ': another account can''t read her rows');
  return next throws_ok(format('select keel_tests.upsert(%L, %L)', tbl,
                               base || data || jsonb_build_object('id', gen_random_uuid())),
                        '42501', null, tbl || ': another account can''t insert as her');
  execute format('update public.%I set updated_at = now() where id = %L', tbl, x);
  get diagnostics n = row_count;
  return next is(n, 0::bigint, tbl || ': another account can''t update her rows');
  execute format('delete from public.%I where id = %L', tbl, x);
  get diagnostics n = row_count;
  return next is(n, 0::bigint, tbl || ': another account can''t delete her rows');

  perform keel_tests.act_as_anon();
  return next throws_ok(format('select count(*) from public.%I', tbl), '42501', null, tbl || ': signed out can''t read');
  return next throws_ok(format('delete from public.%I', tbl), '42501', null, tbl || ': signed out can''t delete');

  perform keel_tests.act_as(her);
  execute format('delete from public.%I where id = %L', tbl, x);
  get diagnostics n = row_count;
  return next is(n, 1::bigint, tbl || ': she can delete her own row');
  perform keel_tests.act_as_postgres();
  return next is(keel_tests.stored(tbl, her, x), null, tbl || ': ...and it''s gone from the server');
end $$;
