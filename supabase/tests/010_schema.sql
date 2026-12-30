-- The schema's shape (docs/supabase-migration-plan.md §10, P2): what's exposed, who may do what,
-- and the pieces the write path relies on.

create function keel_tests.test_schema_tables() returns setof text language sql as $$
  select tables_are('public', keel_tests.data_tables() || array['app_config'],
                    'public holds the synced tables and app_config, nothing else')
$$;

create function keel_tests.test_schema_rls_everywhere() returns setof text language sql as $$
  select ok(c.relrowsecurity, format('%s: row level security is on', c.relname))
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind = 'r'
  order by c.relname
$$;

create function keel_tests.test_schema_keys() returns setof text language sql as $$
  select col_is_pk('public', t, array['owner_id', 'id'], t || ': the primary key is (owner_id, id)')
  from unnest(keel_tests.data_tables()) t
  union all
  select ok(exists (
    select 1 from pg_constraint k
    where k.conrelid = format('public.%I', t)::regclass and k.contype = 'f'
      and k.confrelid = 'auth.users'::regclass and k.confdeltype = 'c'
      and k.conkey = array[(select attnum from pg_attribute where attrelid = k.conrelid and attname = 'owner_id')]
  ), t || ': owner_id references auth.users, on delete cascade')
  from unnest(keel_tests.data_tables()) t
$$;

create function keel_tests.test_schema_envelope() returns setof text language sql as $$
  select has_column('public', t, c, format('%s has %s', t, c))
  from unnest(keel_tests.entry_tables()) t, unnest(array['deleted_at', 'server_seq']) c
  union all
  select hasnt_column('public', t, c, format('%s has no %s (no tombstones, never pulled)', t, c))
  from unnest(keel_tests.health_tables()) t, unnest(array['deleted_at', 'server_seq']) c
$$;

-- Every timestamp is UTC to the millisecond (timestamptz(3)), envelope and data alike.
create function keel_tests.test_schema_timestamps() returns setof text language sql as $$
  select is_empty($q$
    select table_name || '.' || column_name from information_schema.columns
    where table_schema = 'public' and data_type like 'timestamp%'
      and (data_type <> 'timestamp with time zone' or datetime_precision <> 3)
  $q$, 'every timestamp column is timestamptz(3)')
  union all
  select ok((select count(distinct table_name) from information_schema.columns
             where table_schema = 'public' and column_name = 'updated_at'
               and data_type = 'timestamp with time zone' and datetime_precision = 3) = 13,
            'all 13 tables have an updated_at to the millisecond (so the check above checked something)')
$$;

create function keel_tests.test_schema_pull_index() returns setof text language sql as $$
  select ok(exists (
    select 1 from pg_index i
    where i.indrelid = format('public.%I', t)::regclass
      and (select array_agg(a.attname::text order by k.ord)
           from unnest(i.indkey) with ordinality k(attnum, ord)
           join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.attnum) = array['owner_id', 'server_seq']
  ), t || ': an index on (owner_id, server_seq) for pulls')
  from unnest(keel_tests.entry_tables()) t
$$;

create function keel_tests.test_schema_one_profile_per_account() returns setof text language sql as $$
  select col_is_unique('public', 'profiles', array['owner_id'], 'profiles: one per account')
$$;

create function keel_tests.test_schema_write_trigger() returns setof text language sql as $$
  select trigger_is('public', t, 'before_write', 'private', 'before_write', t || ': every write goes through private.before_write')
  from unnest(keel_tests.data_tables()) t
$$;

-- Grants: signed out has nothing but app_config; signed in may select, insert and update, and
-- delete only health rows. Never truncate, references or trigger.
create function keel_tests.test_schema_grants() returns setof text language sql as $$
  select table_privs_are('public', t, 'anon', array[]::text[], t || ': signed out has no access')
  from unnest(keel_tests.data_tables()) t
  union all
  select table_privs_are('public', t, 'authenticated', array['SELECT', 'INSERT', 'UPDATE'],
                         t || ': signed in may select, insert and update')
  from unnest(keel_tests.entry_tables()) t
  union all
  select table_privs_are('public', t, 'authenticated', array['SELECT', 'INSERT', 'UPDATE', 'DELETE'],
                         t || ': signed in may also delete')
  from unnest(keel_tests.health_tables()) t
  union all
  select table_privs_are('public', 'app_config', 'anon', array['SELECT'], 'app_config: signed out may read')
  union all
  select table_privs_are('public', 'app_config', 'authenticated', array['SELECT'], 'app_config: signed in may read')
$$;

create function keel_tests.test_schema_policies() returns setof text language sql as $$
  select policies_are('public', t, array['she reads her rows', 'she adds her rows', 'she changes her rows'],
                      t || ': read, add and change her own rows; no delete')
  from unnest(keel_tests.entry_tables()) t
  union all
  select policies_are('public', t, array['she reads her rows', 'she adds her rows', 'she changes her rows', 'she deletes her rows'],
                      t || ': read, add, change and delete her own rows')
  from unnest(keel_tests.health_tables()) t
  union all
  select policies_are('public', 'app_config', array['anyone reads the app settings'], 'app_config: read by anyone')
$$;

-- The private schema isn't reachable from the Data API's roles, and neither are its functions.
create function keel_tests.test_schema_private() returns setof text language sql as $$
  select schema_privs_are('private', r, array[]::text[], 'private: no access for ' || r)
  from unnest(array['anon', 'authenticated']) r
  union all
  select function_privs_are('private', 'before_write', array[]::text[], r, array[]::text[],
                            'private.before_write: not executable by ' || r)
  from unnest(array['anon', 'authenticated']) r
$$;

create function keel_tests.test_schema_functions() returns setof text language sql as $$
  select function_privs_are('public', 'sync_counts', array[]::text[], 'anon', array[]::text[], 'sync_counts: not for signed out')
  union all
  select function_privs_are('public', 'sync_counts', array[]::text[], 'authenticated', array['EXECUTE'], 'sync_counts: for signed in')
  union all
  select isnt_definer('public', 'sync_counts', array[]::text[], 'sync_counts runs as the caller, so RLS applies')
$$;

-- Supabase's event trigger that turns RLS on for new tables (made with the project) was
-- executable by anyone; the advisor flagged it (P0 spike). It may not exist on every project.
create function keel_tests.test_schema_rls_auto_enable_locked() returns setof text language plpgsql as $$
begin
  if to_regprocedure('public.rls_auto_enable()') is null then
    return next pass('public.rls_auto_enable() isn''t on this project');
    return;
  end if;
  return query select function_privs_are('public', 'rls_auto_enable', array[]::text[], r, array[]::text[],
                                         'rls_auto_enable: not executable by ' || r)
               from unnest(array['anon', 'authenticated']) r;
end $$;
