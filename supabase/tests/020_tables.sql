-- Every synced table against the gate in docs/supabase-migration-plan.md (P2): her own rows,
-- other accounts, signed out, owner_id, last-write-wins, the clock cap, tombstones and
-- timestamps. Each test gives the table's data columns twice, the second time all changed.

create function keel_tests.test_profiles() returns setof text language sql as $$
  select keel_tests.check_entries('profiles',
    '{"first_name":"Mia","last_name":"Rowe","birth_year":1975,"mobile":"0400 000 001","email":"mia@example.com",
      "periods_not_applicable_reason":null,"hysterectomy_raw":"no","hysterectomy_year":null,
      "pathway_raw":"medical","region":"AU","tracking_start_date":"2026-01-02T03:04:05.678+00:00"}',
    '{"first_name":"Mia J","last_name":"Rowe-Smith","birth_year":1976,"mobile":"0400 000 002","email":"mj@example.com",
      "periods_not_applicable_reason":"menopause","hysterectomy_raw":"yesOvariesKept","hysterectomy_year":2015,
      "pathway_raw":"both","region":"NZ","tracking_start_date":"2026-02-03T04:05:06.789+00:00"}')
$$;

create function keel_tests.test_check_ins() returns setof text language sql as $$
  select keel_tests.check_entries('check_ins',
    '{"date":"2026-03-04T05:06:07.891+00:00","mood_raw":"good","energy":70,"notes":"Slept well","alcohol_count":1}',
    '{"date":"2026-03-04T21:00:00.001+00:00","mood_raw":"low","energy":20,"notes":"Hot flushes overnight","alcohol_count":0}')
$$;

create function keel_tests.test_symptoms() returns setof text language sql as $$
  select keel_tests.check_entries('symptoms',
    '{"name":"Restless arms","category_raw":"body","is_custom":true,"is_archived":false,"is_default_chip":false}',
    '{"name":"Restless arms at night","category_raw":"sleep","is_custom":true,"is_archived":true,"is_default_chip":true}')
$$;

create function keel_tests.test_symptom_choices() returns setof text language sql as $$
  select keel_tests.check_entries('symptom_choices',
    '{"category_raw":"sleep","is_hidden":false}',
    '{"category_raw":null,"is_hidden":true}')
$$;

create function keel_tests.test_check_in_symptoms() returns setof text language sql as $$
  select keel_tests.check_entries('check_in_symptoms',
    '{"check_in_id":"3f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c01","symptom_id":"9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c02","severity":2,"source_raw":"manual"}',
    '{"check_in_id":"3f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c03","symptom_id":"9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c04","severity":3,"source_raw":"healthKit"}')
$$;

create function keel_tests.test_cycle_entries() returns setof text language sql as $$
  select keel_tests.check_entries('cycle_entries',
    '{"date":"2026-03-03T13:00:00+00:00","day":"2026-03-04","type_raw":"flow","flow_level_raw":"medium","source_raw":"manual"}',
    '{"date":"2026-03-04T13:00:00+00:00","day":"2026-03-05","type_raw":"spotting","flow_level_raw":"light","source_raw":"healthKit"}')
$$;

create function keel_tests.test_medications() returns setof text language sql as $$
  select keel_tests.check_entries('medications',
    '{"name":"Estradiol gel","dosage":"2 pumps","dose_amount":2,"dose_unit_raw":"pumps","timing":"Morning",
      "method_raw":"gel","is_active":true,"is_tracked":true,"auto_log_doses":false,"schedule_kind_raw":"daily",
      "weekdays_mask":127,"cycle_length":28,"cycle_pause_days":7,"cycle_anchor":"2026-03-01T00:00:00+00:00",
      "dose_times_json":"[{\"hour\":8,\"minute\":0}]","dose_time":"2026-03-01T21:00:00+00:00","kind_raw":"treatment",
      "catalog_group_id":"estradiol","frequency_raw":"daily","time_of_day_raw":"morning",
      "date":"2026-03-01T00:00:00+00:00","dose_changed_at":"2026-03-02T00:00:00.5+00:00","stopped_at":null,
      "note":"With breakfast","is_off_label":false,"is_compounded":false}',
    '{"name":"Magnesium","dosage":"300 mg","dose_amount":300.5,"dose_unit_raw":"mg","timing":"Evening",
      "method_raw":"tablet","is_active":false,"is_tracked":false,"auto_log_doses":true,"schedule_kind_raw":"weekdays",
      "weekdays_mask":62,"cycle_length":21,"cycle_pause_days":5,"cycle_anchor":"2026-03-08T00:00:00+00:00",
      "dose_times_json":"[{\"hour\":20,\"minute\":30}]","dose_time":"2026-03-08T09:30:00+00:00","kind_raw":"supplement",
      "catalog_group_id":null,"frequency_raw":"weekly","time_of_day_raw":"evening",
      "date":"2026-03-08T00:00:00+00:00","dose_changed_at":null,"stopped_at":"2026-03-09T00:00:00+00:00",
      "note":null,"is_off_label":true,"is_compounded":true}')
$$;

create function keel_tests.test_medication_logs() returns setof text language sql as $$
  select keel_tests.check_entries('medication_logs',
    '{"date":"2026-03-03T13:00:00+00:00","day":"2026-03-04","slot":"08:00","taken":true,"medication_id":"5b6c7d8e-9f0a-4b1c-8d2e-3f4a5b6c7d01"}',
    '{"date":"2026-03-04T13:00:00+00:00","day":"2026-03-05","slot":null,"taken":false,"medication_id":"5b6c7d8e-9f0a-4b1c-8d2e-3f4a5b6c7d02"}')
$$;

create function keel_tests.test_activity_logs() returns setof text language sql as $$
  select keel_tests.check_entries('activity_logs',
    '{"date":"2026-03-03T13:00:00+00:00","day":"2026-03-04","activity_id":"water","amount":3,"source_raw":"manual"}',
    '{"date":"2026-03-04T13:00:00+00:00","day":"2026-03-05","activity_id":"sleep","amount":6.5,"source_raw":"healthKit"}')
$$;

create function keel_tests.test_health_samples() returns setof text language sql as $$
  select keel_tests.check_health('health_samples',
    '{"type_id":"restingHeartRate","day":"2026-03-04","value":61.5,"unit":"bpm","platform":"appleHealth"}',
    '{"type_id":"hrv","day":"2026-03-05","value":42,"unit":"ms","platform":"healthConnect"}')
$$;

create function keel_tests.test_health_activity_samples() returns setof text language sql as $$
  select keel_tests.check_health('health_activity_samples',
    '{"activity_id":"steps","day":"2026-03-04","amount":8123,"platform":"healthConnect"}',
    '{"activity_id":"sleep","day":"2026-03-05","amount":7.25,"platform":"appleHealth"}')
$$;

create function keel_tests.test_health_flow_samples() returns setof text language sql as $$
  select keel_tests.check_health('health_flow_samples',
    '{"day":"2026-03-04","flow_raw":"light","platform":"appleHealth"}',
    '{"day":"2026-03-05","flow_raw":"heavy","platform":"healthConnect"}')
$$;

-- One profile per account (R12): every phone gives it the same id, and a second one is refused.
create function keel_tests.test_one_profile_per_account() returns setof text language plpgsql as $$
declare
  her uuid := keel_tests.create_user('her');
begin
  perform keel_tests.act_as(her);
  perform keel_tests.upsert('profiles', jsonb_build_object('id', gen_random_uuid(), 'owner_id', her,
          'created_at', now(), 'updated_at', now(), 'first_name', 'Mia'));
  return next throws_ok(format('select keel_tests.upsert(''profiles'', %L)',
                               jsonb_build_object('id', gen_random_uuid(), 'owner_id', her,
                                                  'created_at', now(), 'updated_at', now(), 'first_name', 'Mia')),
                        '23505', null, 'profiles: a second profile for the same account is refused');
  perform keel_tests.act_as_postgres();
end $$;

-- The apps round to the millisecond before sending; the server rounds anything finer the same way.
create function keel_tests.test_timestamps_round_to_the_millisecond() returns setof text language plpgsql as $$
declare
  her uuid := keel_tests.create_user('her');
  stored jsonb;
begin
  perform keel_tests.act_as(her);
  stored := keel_tests.upsert('check_ins', jsonb_build_object('id', gen_random_uuid(), 'owner_id', her,
            'created_at', '2026-03-04T05:06:07.8915Z', 'updated_at', '2026-03-04T05:06:07.8914Z',
            'date', '2026-03-04T05:06:07.0005Z', 'mood_raw', 'okay', 'energy', 50));
  return next is(stored -> 'created_at', '"2026-03-04T05:06:07.892+00:00"'::jsonb, 'half a millisecond rounds up');
  return next is(stored -> 'updated_at', '"2026-03-04T05:06:07.891+00:00"'::jsonb, 'less than half rounds down');
  return next is(stored -> 'date', '"2026-03-04T05:06:07.001+00:00"'::jsonb, 'data columns round the same way');
  perform keel_tests.act_as_postgres();
end $$;
