-- sync_counts(): her per-table counts for the migration check (§5 step 6), live rows and
-- tombstones apart, and only ever the caller's.

create function keel_tests.test_counts_are_hers_alone() returns setof text language plpgsql as $$
declare
  her uuid := keel_tests.create_user('her');
  other uuid := keel_tests.create_user('other');
  now3 text := keel_tests.ts(now()) #>> '{}';
begin
  perform keel_tests.act_as(her);
  perform keel_tests.upsert('check_ins', jsonb_build_object('id', gen_random_uuid(), 'owner_id', her, 'created_at', now3, 'updated_at', now3, 'mood_raw', 'good', 'energy', 60));
  perform keel_tests.upsert('check_ins', jsonb_build_object('id', gen_random_uuid(), 'owner_id', her, 'created_at', now3, 'updated_at', now3, 'mood_raw', 'okay', 'energy', 40));
  perform keel_tests.upsert('check_ins', jsonb_build_object('id', gen_random_uuid(), 'owner_id', her, 'created_at', now3, 'updated_at', now3, 'deleted_at', now3));
  perform keel_tests.upsert('symptoms', jsonb_build_object('id', gen_random_uuid(), 'owner_id', her, 'created_at', now3, 'updated_at', now3, 'name', 'Restless arms', 'is_custom', true));
  perform keel_tests.upsert('health_samples', jsonb_build_object('id', gen_random_uuid(), 'owner_id', her, 'created_at', now3, 'updated_at', now3, 'type_id', 'hrv', 'day', '2026-03-04', 'value', 40, 'platform', 'appleHealth'));
  perform keel_tests.act_as(other);
  perform keel_tests.upsert('check_ins', jsonb_build_object('id', gen_random_uuid(), 'owner_id', other, 'created_at', now3, 'updated_at', now3, 'mood_raw', 'low', 'energy', 20));

  perform keel_tests.act_as(her);
  return next results_eq('select table_name, live, tombstones from public.sync_counts()', $v$values
    ('profiles', 0::bigint, 0::bigint), ('check_ins', 2, 1), ('symptoms', 1, 0), ('symptom_choices', 0, 0),
    ('check_in_symptoms', 0, 0), ('cycle_entries', 0, 0), ('medications', 0, 0), ('medication_logs', 0, 0),
    ('activity_logs', 0, 0), ('health_samples', 1, 0), ('health_activity_samples', 0, 0), ('health_flow_samples', 0, 0)$v$,
    'her counts: every table, in order, live and tombstones apart');

  perform keel_tests.act_as(other);
  return next results_eq($v$select live, tombstones from public.sync_counts() where table_name = 'check_ins'$v$,
                         $v$values (1::bigint, 0::bigint)$v$, 'another account counts only its own');

  perform keel_tests.act_as_anon();
  return next throws_ok('select * from public.sync_counts()', '42501', null, 'signed out can''t call it');
  perform keel_tests.act_as_postgres();
end $$;
