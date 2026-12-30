-- app_config: the kill switch and the lowest app version allowed to sync (§10). Signed out may
-- read it, so the Back up and sync screen can check it before she has an account; nobody writes
-- it through the Data API.

create function keel_tests.test_app_config_shape() returns setof text language sql as $$
  select col_type_is('public', 'app_config', 'sync_enabled', 'boolean', 'app_config.sync_enabled is a boolean')
  union all
  select col_type_is('public', 'app_config', 'min_app_version', 'text', 'app_config.min_app_version is text')
  union all
  select col_not_null('public', 'app_config', c, 'app_config.' || c || ' is never null')
  from unnest(array['sync_enabled', 'min_app_version']) c
$$;

create function keel_tests.test_app_config_read_by_anyone() returns setof text language plpgsql as $$
declare
  her uuid := keel_tests.create_user('her');
begin
  perform keel_tests.act_as_anon();
  return next results_eq('select count(*) from public.app_config', array[1::bigint], 'signed out reads the one row');
  return next ok((select min_app_version ~ '^[0-9]+\.[0-9]+\.[0-9]+$' from public.app_config),
                 'min_app_version is a version number');
  perform keel_tests.act_as(her);
  return next results_eq('select count(*) from public.app_config', array[1::bigint], 'signed in reads it too');
  perform keel_tests.act_as_postgres();
end $$;

create function keel_tests.test_app_config_not_written_by_apps() returns setof text language plpgsql as $$
declare
  her uuid := keel_tests.create_user('her');
begin
  perform keel_tests.act_as_anon();
  return next throws_ok('update public.app_config set sync_enabled = not sync_enabled', '42501', null, 'signed out can''t change it');
  return next throws_ok('insert into public.app_config (id) values (2)', '42501', null, 'signed out can''t add to it');
  return next throws_ok('delete from public.app_config', '42501', null, 'signed out can''t delete it');
  perform keel_tests.act_as(her);
  return next throws_ok('update public.app_config set sync_enabled = not sync_enabled', '42501', null, 'signed in can''t change it');
  return next throws_ok('delete from public.app_config', '42501', null, 'signed in can''t delete it');
  perform keel_tests.act_as_postgres();
  return next throws_ok('insert into public.app_config (id) values (2)', '23514', null, 'there''s only ever one row');
end $$;

-- What a fresh project starts with: sync off until the owner turns it on, and 1.1.0, the first
-- version that can sync (§13.2, Versions). Only checked straight after the migrations.
create function keel_tests.test_app_config_starts_off() returns setof text language plpgsql as $$
begin
  if current_setting('keel_tests.fresh_schema', true) is distinct from 'on' then
    return next pass('app_config''s starting values are checked only on a fresh schema');
    return;
  end if;
  return next results_eq('select sync_enabled, min_app_version from public.app_config',
                         $v$values (false, '1.1.0')$v$, 'sync starts off, and needs 1.1.0 or later');
end $$;
