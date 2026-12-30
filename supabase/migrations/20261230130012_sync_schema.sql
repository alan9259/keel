-- Keel's sync schema: one table per synced record, the write rule, access and the counts
-- function (docs/supabase-migration-plan.md §3, §7, §10; P2). Tested by supabase/tests.
--
-- Columns are the apps' field names in snake_case (checkInID is check_in_id, moodRaw is
-- mood_raw), so each app maps them with one rule. Every column but the envelope is nullable:
-- a tombstone is emptied of everything else, and a newer app's optional column never refuses
-- an older app's row. There are no checks on enum-like values and no foreign keys between her
-- tables: uploads arrive in any order, and a check-in's symptom may be a built-in, which has no
-- row (§3).

-- The write rule lives where the Data API can't reach it.
create schema private;
revoke all on schema private from public, anon, authenticated;

-- The change cursor (R3): only the write trigger takes numbers from it.
create sequence private.server_seq as bigint;
revoke all on sequence private.server_seq from public, anon, authenticated;

-- Every write to every synced table, decided on the server so the two apps can't disagree.
-- tg_argv[0] is 'entries' (her entries: tombstones and server_seq) or 'health' (neither).
-- security definer so it can use private.server_seq without the Data API's roles having any
-- access to private; it's a trigger function, so nothing can call it directly.
create function private.before_write()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  emptied jsonb;
begin
  if tg_op = 'UPDATE' and (new.owner_id is distinct from old.owner_id or new.id is distinct from old.id) then
    raise exception 'a row keeps its owner and id' using errcode = '42501';
  end if;

  -- A phone whose clock is far ahead can't win every conflict for ever: more than 5 minutes
  -- ahead of the server becomes the server's time, and the stored value goes back to the phone.
  if new.updated_at > now() + interval '5 minutes' then
    new.updated_at := date_trunc('milliseconds', now());
  end if;

  -- Last write wins. The same time is a retried upload, and goes through (S2).
  if tg_op = 'UPDATE' and new.updated_at < old.updated_at then
    return null;
  end if;

  if tg_argv[0] = 'entries' then
    -- A delete is a tombstone: keep the envelope, empty everything else, so what she deleted
    -- leaves the server at once (§6, §7). Undoing a delete sends the whole row again.
    if new.deleted_at is not null then
      select coalesce(jsonb_object_agg(key, null), '{}')
        into emptied
        from jsonb_object_keys(to_jsonb(new)) key
       where key <> all (array['id', 'owner_id', 'created_at', 'updated_at', 'deleted_at', 'server_seq']);
      new := jsonb_populate_record(new, emptied);
    end if;

    -- One account's writes take turns, so her rows commit in server_seq order and a pull after
    -- a cursor never skips a row that commits late (R3). The first key is "keel" in ASCII.
    perform pg_advisory_xact_lock(1801807212, hashtext(new.owner_id::text));
    new.server_seq := nextval('private.server_seq');
  end if;

  return new;
end $$;

revoke all on function private.before_write() from public, anon, authenticated;

-- Her entries (§3). Envelope first, then the app's fields in its order.

create table public.profiles (
  id uuid not null,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz(3) not null default now(),
  updated_at timestamptz(3) not null default now(),
  deleted_at timestamptz(3),
  server_seq bigint not null,
  first_name text,
  last_name text,
  birth_year integer,
  mobile text,
  email text,
  periods_not_applicable_reason text,
  hysterectomy_raw text,
  hysterectomy_year integer,
  pathway_raw text,
  region text,
  tracking_start_date timestamptz(3),
  primary key (owner_id, id),
  unique (owner_id)   -- one per account: every phone gives it the same id (R12, P1d)
);

create table public.check_ins (
  id uuid not null,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz(3) not null default now(),
  updated_at timestamptz(3) not null default now(),
  deleted_at timestamptz(3),
  server_seq bigint not null,
  date timestamptz(3),
  mood_raw text,
  energy integer,
  notes text,
  alcohol_count integer,
  primary key (owner_id, id)
);

-- Her own symptoms only; built-ins come from each phone's catalog (§3).
create table public.symptoms (
  id uuid not null,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz(3) not null default now(),
  updated_at timestamptz(3) not null default now(),
  deleted_at timestamptz(3),
  server_seq bigint not null,
  name text,
  category_raw text,
  is_custom boolean,
  is_archived boolean,
  is_default_chip boolean,
  primary key (owner_id, id)
);

-- One row per built-in she moved or removed, on the built-in's id (P1b, D6).
create table public.symptom_choices (
  id uuid not null,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz(3) not null default now(),
  updated_at timestamptz(3) not null default now(),
  deleted_at timestamptz(3),
  server_seq bigint not null,
  category_raw text,
  is_hidden boolean,
  primary key (owner_id, id)
);

create table public.check_in_symptoms (
  id uuid not null,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz(3) not null default now(),
  updated_at timestamptz(3) not null default now(),
  deleted_at timestamptz(3),
  server_seq bigint not null,
  check_in_id uuid,
  symptom_id uuid,
  severity integer,
  source_raw text,
  primary key (owner_id, id)
);

create table public.cycle_entries (
  id uuid not null,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz(3) not null default now(),
  updated_at timestamptz(3) not null default now(),
  deleted_at timestamptz(3),
  server_seq bigint not null,
  date timestamptz(3),
  day date,   -- the day she logged it for (P1e); a phone sets its own date from it
  type_raw text,
  flow_level_raw text,
  source_raw text,
  primary key (owner_id, id)
);

create table public.medications (
  id uuid not null,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz(3) not null default now(),
  updated_at timestamptz(3) not null default now(),
  deleted_at timestamptz(3),
  server_seq bigint not null,
  name text,
  dosage text,
  dose_amount double precision,
  dose_unit_raw text,
  timing text,
  method_raw text,
  is_active boolean,
  is_tracked boolean,
  auto_log_doses boolean,
  schedule_kind_raw text,
  weekdays_mask integer,
  cycle_length integer,
  cycle_pause_days integer,
  cycle_anchor timestamptz(3),
  dose_times_json text,   -- the app's JSON, kept as sent
  dose_time timestamptz(3),
  kind_raw text,
  catalog_group_id text,
  frequency_raw text,
  time_of_day_raw text,
  date timestamptz(3),
  dose_changed_at timestamptz(3),
  stopped_at timestamptz(3),
  note text,
  is_off_label boolean,
  is_compounded boolean,
  primary key (owner_id, id)
);

create table public.medication_logs (
  id uuid not null,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz(3) not null default now(),
  updated_at timestamptz(3) not null default now(),
  deleted_at timestamptz(3),
  server_seq bigint not null,
  date timestamptz(3),
  day date,
  slot text,
  taken boolean,
  medication_id uuid,
  primary key (owner_id, id)
);

-- Manual activities, eating answers and manual sleep (§3).
create table public.activity_logs (
  id uuid not null,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz(3) not null default now(),
  updated_at timestamptz(3) not null default now(),
  deleted_at timestamptz(3),
  server_seq bigint not null,
  date timestamptz(3),
  day date,
  activity_id text,
  amount double precision,
  source_raw text,
  primary key (owner_id, id)
);

-- Her health imports (D2), behind their own consent (§6). Upload only, never pulled, so no
-- tombstones and no server_seq; she deletes them when she turns the consent off. Each row is
-- one measure on one day from one platform ('appleHealth' or 'healthConnect'), on a
-- name-based id from that key (§10).

create table public.health_samples (
  id uuid not null,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz(3) not null default now(),
  updated_at timestamptz(3) not null default now(),
  type_id text,
  day date,
  value double precision,
  unit text,
  platform text,
  primary key (owner_id, id)
);

create table public.health_activity_samples (
  id uuid not null,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz(3) not null default now(),
  updated_at timestamptz(3) not null default now(),
  activity_id text,
  day date,
  amount double precision,
  platform text,
  primary key (owner_id, id)
);

create table public.health_flow_samples (
  id uuid not null,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz(3) not null default now(),
  updated_at timestamptz(3) not null default now(),
  day date,
  flow_raw text,
  platform text,
  primary key (owner_id, id)
);

-- The same wiring on every synced table: RLS on her own rows, grants to signed-in only (the
-- project's defaults give anon and authenticated truncate and more on new tables; none of it
-- stays), the write trigger, and the pull index.
do $$
declare
  t text;
  entries constant text[] := array['profiles', 'check_ins', 'symptoms', 'symptom_choices', 'check_in_symptoms',
                                   'cycle_entries', 'medications', 'medication_logs', 'activity_logs'];
  health constant text[] := array['health_samples', 'health_activity_samples', 'health_flow_samples'];
begin
  foreach t in array entries || health loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from public, anon, authenticated', t);
    execute format('grant select, insert, update on table public.%I to authenticated', t);
    execute format('create policy "she reads her rows" on public.%I for select to authenticated '
                   'using (owner_id = (select auth.uid()))', t);
    execute format('create policy "she adds her rows" on public.%I for insert to authenticated '
                   'with check (owner_id = (select auth.uid()))', t);
    execute format('create policy "she changes her rows" on public.%I for update to authenticated '
                   'using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()))', t);
    execute format('create trigger before_write before insert or update on public.%I '
                   'for each row execute function private.before_write(%L)', t,
                   case when t = any (entries) then 'entries' else 'health' end);
  end loop;

  -- Her entries: no delete for anyone (clients write tombstones; the delete-account function
  -- removes everything), and an index for pulls by cursor.
  foreach t in array entries loop
    execute format('create index %I on public.%I (owner_id, server_seq)', t || '_pull', t);
  end loop;

  -- Health rows: she deletes her own.
  foreach t in array health loop
    execute format('grant delete on table public.%I to authenticated', t);
    execute format('create policy "she deletes her rows" on public.%I for delete to authenticated '
                   'using (owner_id = (select auth.uid()))', t);
  end loop;
end $$;

-- The kill switch and the lowest app version allowed to sync (§10). Signed out may read it, so
-- the Back up and sync screen can check it before she has an account; it holds nothing personal.
-- Sync starts off: the owner turns it on for each project.
create table public.app_config (
  id smallint primary key default 1 check (id = 1),
  sync_enabled boolean not null default false,
  min_app_version text not null default '1.1.0',
  updated_at timestamptz(3) not null default now()
);
insert into public.app_config default values;

alter table public.app_config enable row level security;
revoke all on table public.app_config from public, anon, authenticated;
grant select on table public.app_config to anon, authenticated;
create policy "anyone reads the app settings" on public.app_config for select to anon, authenticated using (true);

-- Her per-table counts for the migration check (§5 step 6): live rows and tombstones apart,
-- only ever hers (security invoker, so RLS applies too). Health rows have no tombstones.
create function public.sync_counts()
returns table (table_name text, live bigint, tombstones bigint)
language sql
stable
security invoker
set search_path = ''
as $$
  select 'profiles', count(*) filter (where deleted_at is null), count(*) filter (where deleted_at is not null)
    from public.profiles where owner_id = (select auth.uid())
  union all
  select 'check_ins', count(*) filter (where deleted_at is null), count(*) filter (where deleted_at is not null)
    from public.check_ins where owner_id = (select auth.uid())
  union all
  select 'symptoms', count(*) filter (where deleted_at is null), count(*) filter (where deleted_at is not null)
    from public.symptoms where owner_id = (select auth.uid())
  union all
  select 'symptom_choices', count(*) filter (where deleted_at is null), count(*) filter (where deleted_at is not null)
    from public.symptom_choices where owner_id = (select auth.uid())
  union all
  select 'check_in_symptoms', count(*) filter (where deleted_at is null), count(*) filter (where deleted_at is not null)
    from public.check_in_symptoms where owner_id = (select auth.uid())
  union all
  select 'cycle_entries', count(*) filter (where deleted_at is null), count(*) filter (where deleted_at is not null)
    from public.cycle_entries where owner_id = (select auth.uid())
  union all
  select 'medications', count(*) filter (where deleted_at is null), count(*) filter (where deleted_at is not null)
    from public.medications where owner_id = (select auth.uid())
  union all
  select 'medication_logs', count(*) filter (where deleted_at is null), count(*) filter (where deleted_at is not null)
    from public.medication_logs where owner_id = (select auth.uid())
  union all
  select 'activity_logs', count(*) filter (where deleted_at is null), count(*) filter (where deleted_at is not null)
    from public.activity_logs where owner_id = (select auth.uid())
  union all
  select 'health_samples', count(*), 0 from public.health_samples where owner_id = (select auth.uid())
  union all
  select 'health_activity_samples', count(*), 0 from public.health_activity_samples where owner_id = (select auth.uid())
  union all
  select 'health_flow_samples', count(*), 0 from public.health_flow_samples where owner_id = (select auth.uid())
$$;

revoke all on function public.sync_counts() from public, anon, authenticated;
grant execute on function public.sync_counts() to authenticated;

-- Supabase's event trigger that turns RLS on for new tables in public comes with some projects,
-- executable by anyone (flagged by the security advisor in the P0 spike). Calling it does
-- nothing, but nobody needs to.
do $$
begin
  if to_regprocedure('public.rls_auto_enable()') is not null then
    revoke all on function public.rls_auto_enable() from public, anon, authenticated;
  end if;
end $$;
