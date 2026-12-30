#!/usr/bin/env python3
"""Writes the sync contract fixtures and the pgTAP test that holds the server to them
(docs/supabase-migration-plan.md §10 and P2):

    fixtures/sync/contract/<table>.json   rows a phone sends, in order, and the row the server keeps
    supabase/tests/060_contract.sql       inserts every case into the real schema and compares

Both apps' contract tests (P3a, P3b) encode their records to the "writes" exactly and decode the
"stored" rows, so the two apps and the server agree on every column. What the contract says:

- A phone sends whole rows: every column, ids in either case, timestamps in UTC with exactly three
  decimals and a Z ("2026-03-04T05:06:07.891Z"). Each app rounds to the millisecond first.
- The server returns uuid columns in lower case (text that holds an id, like a dose's slot,
  comes back exactly as sent) and timestamps as Postgres prints them: +00:00, and no
  trailing zeros in the fraction ("2026-03-02T00:00:00.5+00:00", "2026-03-01T00:00:00+00:00").
  It also returns server_seq on her entries, a number it assigns; the fixtures leave it out.
- "{owner}" stands for her account id.

Run it after changing a table or the contract, then run the pgTAP tests:

    python3 tools/sync/make_contract.py
"""
import datetime
import json
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "fixtures" / "sync" / "contract"
TEST = ROOT / "supabase" / "tests" / "060_contract.sql"

OWNER = "{owner}"
T0 = "2026-03-04T05:06:07.000Z"
T1 = "2026-03-04T05:06:07.891Z"
T2 = "2026-03-05T09:00:00.120Z"
T3 = "2026-03-06T23:59:59.999Z"

# Each table's data columns, in the migration's order: a full row and the same row with every
# value changed. Ids in data columns are upper case, as iOS sends them.
ENTRIES = {
    "profiles": (
        {"first_name": "Mia", "last_name": "Rowe", "birth_year": 1975, "mobile": "0400 000 001",
         "email": "mia@example.com", "periods_not_applicable_reason": None, "hysterectomy_raw": "no",
         "hysterectomy_year": None, "pathway_raw": "medical", "region": "AU",
         "tracking_start_date": "2026-01-02T03:04:05.678Z"},
        {"first_name": "Mia J", "last_name": "Rowe-Smith", "birth_year": 1976, "mobile": "0400 000 002",
         "email": "mj@example.com", "periods_not_applicable_reason": "menopause",
         "hysterectomy_raw": "yesOvariesKept", "hysterectomy_year": 2015, "pathway_raw": "both",
         "region": "NZ", "tracking_start_date": "2026-02-03T04:05:06.789Z"},
    ),
    "check_ins": (
        {"date": "2026-03-04T05:06:07.891Z", "mood_raw": "good", "energy": 70, "notes": "Slept well",
         "alcohol_count": 1},
        {"date": "2026-03-04T21:00:00.001Z", "mood_raw": "low", "energy": 20,
         "notes": "Hot flushes overnight", "alcohol_count": 0},
    ),
    "symptoms": (
        {"name": "Restless arms", "category_raw": "body", "is_custom": True, "is_archived": False,
         "is_default_chip": False},
        {"name": "Restless arms at night", "category_raw": "sleep", "is_custom": True, "is_archived": True,
         "is_default_chip": True},
    ),
    "symptom_choices": (
        {"category_raw": "sleep", "is_hidden": False},
        {"category_raw": None, "is_hidden": True},
    ),
    "check_in_symptoms": (
        {"check_in_id": "3F1C2B9E-0A4D-4C55-9B1E-2D6F7A8B9C01", "symptom_id": "9A8B7C6D-5E4F-4A3B-8C2D-1E0F9A8B7C02",
         "severity": 2, "source_raw": "manual"},
        {"check_in_id": "3F1C2B9E-0A4D-4C55-9B1E-2D6F7A8B9C03", "symptom_id": None, "severity": 3,
         "source_raw": "healthKit"},
    ),
    "cycle_entries": (
        {"date": "2026-03-03T13:00:00.000Z", "day": "2026-03-04", "type_raw": "flow", "flow_level_raw": "medium",
         "source_raw": "manual"},
        {"date": "2026-03-04T13:00:00.000Z", "day": "2026-03-05", "type_raw": "spotting", "flow_level_raw": None,
         "source_raw": "manual"},
    ),
    "medications": (
        {"name": "Estradiol gel", "dosage": "2 pumps", "dose_amount": 2, "dose_unit_raw": "pumps",
         "timing": "Morning", "method_raw": "gel", "is_active": True, "is_tracked": True, "auto_log_doses": False,
         "schedule_kind_raw": "daily", "weekdays_mask": 127, "cycle_length": 28, "cycle_pause_days": 7,
         "cycle_anchor": "2026-03-01T00:00:00.000Z", "dose_times_json": "[{\"hour\":8,\"minute\":0}]",
         "dose_time": "2026-03-01T21:00:00.000Z", "kind_raw": "treatment", "catalog_group_id": "estradiol",
         "frequency_raw": "daily", "time_of_day_raw": "morning", "date": "2026-03-01T00:00:00.000Z",
         "dose_changed_at": "2026-03-02T00:00:00.500Z", "stopped_at": None, "note": "With breakfast",
         "is_off_label": False, "is_compounded": False},
        {"name": "Magnesium", "dosage": "300 mg", "dose_amount": 300.5, "dose_unit_raw": "mg",
         "timing": "Evening", "method_raw": "tablet", "is_active": False, "is_tracked": False, "auto_log_doses": True,
         "schedule_kind_raw": "weekdays", "weekdays_mask": 62, "cycle_length": 21, "cycle_pause_days": 5,
         "cycle_anchor": "2026-03-08T00:00:00.000Z", "dose_times_json": "[{\"hour\":20,\"minute\":30}]",
         "dose_time": "2026-03-08T09:30:00.000Z", "kind_raw": "supplement", "catalog_group_id": None,
         "frequency_raw": "weekly", "time_of_day_raw": "evening", "date": "2026-03-08T00:00:00.000Z",
         "dose_changed_at": None, "stopped_at": "2026-03-09T00:00:00.000Z", "note": None,
         "is_off_label": True, "is_compounded": True},
    ),
    "medication_logs": (
        {"date": "2026-03-03T13:00:00.000Z", "day": "2026-03-04", "slot": "8D1F2A3B-4C5D-4E6F-8A7B-9C0D1E2F3A4B",
         "taken": True, "medication_id": "601DE000-0000-4000-8000-000000000050"},
        {"date": "2026-03-04T13:00:00.000Z", "day": "2026-03-05", "slot": None, "taken": False,
         "medication_id": "601DE000-0000-4000-8000-000000000052"},
    ),
    "activity_logs": (
        {"date": "2026-03-03T13:00:00.000Z", "day": "2026-03-04", "activity_id": "water", "amount": 3,
         "source_raw": "manual"},
        {"date": "2026-03-04T13:00:00.000Z", "day": "2026-03-05", "activity_id": "eat.protein", "amount": 0,
         "source_raw": "manual"},
    ),
}

HEALTH = {
    "health_samples": (
        {"type_id": "restingHeartRate", "day": "2026-03-04", "value": 61.5, "unit": "bpm", "platform": "appleHealth"},
        {"type_id": "restingHeartRate", "day": "2026-03-04", "value": 58, "unit": "bpm", "platform": "appleHealth"},
    ),
    "health_activity_samples": (
        {"activity_id": "steps", "day": "2026-03-04", "amount": 8123, "platform": "healthConnect"},
        {"activity_id": "steps", "day": "2026-03-04", "amount": 9400, "platform": "healthConnect"},
    ),
    "health_flow_samples": (
        {"day": "2026-03-04", "flow_raw": "light", "platform": "appleHealth"},
        {"day": "2026-03-04", "flow_raw": "heavy", "platform": "appleHealth"},
    ),
}

# The server's uuid columns, which it returns in lower case. A text column that holds an id (a
# dose's slot) comes back exactly as sent: per-day ids are made from it, so its case matters.
UUID_COLUMNS = {"id", "owner_id", "check_in_id", "symptom_id", "medication_id"}
SENT_TIME = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$")


def stored_value(column, value):
    """A value as the server returns it."""
    if isinstance(value, str) and SENT_TIME.match(value):
        moment = datetime.datetime.strptime(value, "%Y-%m-%dT%H:%M:%S.%fZ")
        text = moment.strftime("%Y-%m-%dT%H:%M:%S")
        fraction = f"{moment.microsecond // 1000:03d}".rstrip("0")
        return f"{text}.{fraction}+00:00" if fraction else f"{text}+00:00"
    if column in UUID_COLUMNS and isinstance(value, str) and value != OWNER:
        return value.lower()
    return value


def stored_row(row):
    return {k: stored_value(k, v) for k, v in row.items()}


def envelope(row_id, updated, deleted=None, tombstones=True):
    row = {"id": row_id, "owner_id": OWNER, "created_at": T1, "updated_at": updated}
    if tombstones:
        row["deleted_at"] = deleted
    return row


def emptied(data):
    return {k: None for k in data}


def case_id(table, n):
    """A fixed id per case, upper case as iOS sends it."""
    digest = sum(ord(c) for c in table) * 100 + n
    return f"C0FFEE00-0000-4000-8000-{digest:012d}"


def entry_cases(table, full, changed):
    ids = [case_id(table, n) for n in range(1, 7)]
    return [
        {"name": "a new row comes back as sent",
         "writes": [envelope(ids[0], T1) | full],
         "stored": stored_row(envelope(ids[0], T1) | full)},
        {"name": "a newer change wins and an older one is dropped",
         "writes": [envelope(ids[1], T1) | full, envelope(ids[1], T2) | changed, envelope(ids[1], T0) | full],
         "stored": stored_row(envelope(ids[1], T2) | changed)},
        {"name": "a change at the same time is accepted (a retried upload)",
         "writes": [envelope(ids[2], T1) | full, envelope(ids[2], T1) | changed],
         "stored": stored_row(envelope(ids[2], T1) | changed)},
        {"name": "a delete keeps the envelope and empties the rest",
         "writes": [envelope(ids[3], T1) | full, envelope(ids[3], T2, deleted=T2) | full],
         "stored": stored_row(envelope(ids[3], T2, deleted=T2) | emptied(full))},
        {"name": "undoing a delete fills the row again",
         "writes": [envelope(ids[4], T1) | full, envelope(ids[4], T2, deleted=T2) | full,
                    envelope(ids[4], T3) | changed],
         "stored": stored_row(envelope(ids[4], T3) | changed)},
        {"name": "a row deleted before it was ever uploaded arrives empty",
         "writes": [envelope(ids[5], T1, deleted=T1) | full],
         "stored": stored_row(envelope(ids[5], T1, deleted=T1) | emptied(full))},
    ]


def health_cases(table, full, changed):
    ids = [case_id(table, n) for n in range(1, 4)]
    return [
        {"name": "a new row comes back as sent",
         "writes": [envelope(ids[0], T1, tombstones=False) | full],
         "stored": stored_row(envelope(ids[0], T1, tombstones=False) | full)},
        {"name": "a newer import wins and an older one is dropped",
         "writes": [envelope(ids[1], T1, tombstones=False) | full, envelope(ids[1], T2, tombstones=False) | changed,
                    envelope(ids[1], T0, tombstones=False) | full],
         "stored": stored_row(envelope(ids[1], T2, tombstones=False) | changed)},
        {"name": "an import at the same time is accepted (a retried upload)",
         "writes": [envelope(ids[2], T1, tombstones=False) | full, envelope(ids[2], T1, tombstones=False) | changed],
         "stored": stored_row(envelope(ids[2], T1, tombstones=False) | changed)},
    ]


def fixture(table, kind, cases):
    about = ("Rows a phone sends to " + table + ", in order, and the row the server keeps. "
             "Written by tools/sync/make_contract.py; never edit by hand. {owner} is her account id. "
             "The server also returns " + ("server_seq, a number it assigns, which isn't compared."
                                           if kind == "entries" else "nothing else: no tombstones, no server_seq."))
    return {"about": about, "table": table, "kind": kind, "cases": cases}


def sql_literal_json(value):
    text = json.dumps(value, ensure_ascii=False, separators=(",", ":"))
    assert "$fixture$" not in text
    return f"$fixture${text}$fixture$"


def main():
    FIXTURES.mkdir(parents=True, exist_ok=True)
    tables = [(t, "entries", entry_cases(t, *ENTRIES[t])) for t in ENTRIES]
    tables += [(t, "health", health_cases(t, *HEALTH[t])) for t in HEALTH]

    for table, kind, cases in tables:
        path = FIXTURES / f"{table}.json"
        path.write_text(json.dumps(fixture(table, kind, cases), indent=2, ensure_ascii=False) + "\n")

    lines = [
        "-- Generated by tools/sync/make_contract.py from fixtures/sync/contract; never edit by hand.",
        "-- Every contract case against the real schema: her writes in order, then the row the server",
        "-- keeps, compared column for column (server_seq aside).",
        "",
        "create function keel_tests.check_contract(fixture jsonb) returns setof text language plpgsql as $$",
        "declare",
        "  tbl text := fixture ->> 'table';",
        "  each_case jsonb;",
        "  write jsonb;",
        "  her uuid;",
        "  kept jsonb;",
        "begin",
        "  for each_case in select * from jsonb_array_elements(fixture -> 'cases') loop",
        "    her := keel_tests.create_user('contract');",
        "    perform keel_tests.act_as(her);",
        "    for write in select * from jsonb_array_elements(each_case -> 'writes') loop",
        "      perform keel_tests.upsert(tbl, replace(write::text, '{owner}', her::text)::jsonb);",
        "    end loop;",
        "    perform keel_tests.act_as_postgres();",
        "    kept := keel_tests.stored(tbl, her, (each_case -> 'writes' -> 0 ->> 'id')::uuid) - 'server_seq';",
        "    return next is(kept, replace((each_case -> 'stored')::text, '{owner}', her::text)::jsonb,",
        "                   tbl || ': ' || (each_case ->> 'name'));",
        "  end loop;",
        "end $$;",
        "",
    ]
    for table, kind, cases in tables:
        lines += [
            f"create function keel_tests.test_contract_{table}() returns setof text language sql as $test$",
            f"  select keel_tests.check_contract({sql_literal_json(fixture(table, kind, cases))})",
            "$test$;",
            "",
        ]
    TEST.write_text("\n".join(lines))
    print(f"wrote {len(tables)} fixtures to {FIXTURES.relative_to(ROOT)} and {TEST.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
