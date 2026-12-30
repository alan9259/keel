#!/usr/bin/env python3
"""Writes fixtures/sync/natural-keys.json (docs/supabase-migration-plan.md, P1c, P1d and P3a).

A per-day record's id is a name-based UUID (version 5, RFC 4122) of its natural key, so two phones
logging the same dose, activity or period day give it the same id and sync makes it one record:

    medication-log|<medicine id, upper case>|<day>|<dose slot, or empty for the whole day>
    activity-log|<activity id>|<day>
    cycle-entry|<entry type>|<day>

<day> is the calendar date as the phone reads it, yyyy-MM-dd. Her account isn't in the key, so
signing in never changes an id; the server keys rows by owner and id.

Her profile is one per account, so its key has no fields (P1d, R12):

    user-profile

An Apple Health or Health Connect import is one per measure, day and platform (plan §10, P3a), so
two iPhones share one and an iPhone and an Android phone keep one each:

    health-sample|<measure>|<day>|<platform>
    health-activity|<activity id>|<day>|<platform>
    health-flow|<day>|<platform>

<platform> is appleHealth or healthConnect.

Python's own uuid5 makes the fixture, so neither app's code checks itself: both suites derive every
id from these fields and must match it exactly. Run it after changing the keys:

    python3 tools/natural-keys/make_keys.py
"""
import json
import pathlib
import uuid

NAMESPACE = uuid.UUID("D61EF20F-ABEB-4418-B95E-5ED08F056462")

GEL = "601DE000-0000-4000-8000-000000000050"
GEL_MORNING = "8D1F2A3B-4C5D-4E6F-8A7B-9C0D1E2F3A4B"

doses = [
    {"medicationID": GEL, "day": "2026-10-03", "slot": GEL_MORNING},
    {"medicationID": GEL, "day": "2026-10-04", "slot": GEL_MORNING},
    {"medicationID": GEL, "day": "2026-10-03", "slot": None},
    {"medicationID": "601DE000-0000-4000-8000-000000000052", "day": "2026-01-09", "slot": None},
]
activities = [
    {"activityID": "water", "day": "2026-10-03"},
    {"activityID": "sleep", "day": "2026-10-03"},
    {"activityID": "eat.protein", "day": "2026-10-05"},
]
cycle = [
    {"type": "periodStart", "day": "2026-10-03"},
    {"type": "flow", "day": "2026-10-03"},
]

health_samples = [
    {"typeID": "restingHeartRate", "day": "2026-10-03", "platform": "appleHealth"},
    {"typeID": "restingHeartRate", "day": "2026-10-03", "platform": "healthConnect"},
    {"typeID": "hrv", "day": "2026-10-04", "platform": "appleHealth"},
]
health_activity = [
    {"activityID": "steps", "day": "2026-10-03", "platform": "appleHealth"},
    {"activityID": "sleep", "day": "2026-10-03", "platform": "healthConnect"},
]
health_flow = [
    {"day": "2026-10-03", "platform": "appleHealth"},
    {"day": "2026-10-03", "platform": "healthConnect"},
]


def entry(fields, key):
    return {**fields, "key": key, "id": str(uuid.uuid5(NAMESPACE, key)).upper()}


fixture = {
    "about": "Per-day record ids: uuid5(namespace, key, UTF-8), upper case. Written by "
             "tools/natural-keys/make_keys.py; never edit by hand.",
    "namespace": str(NAMESPACE).upper(),
    "medicationLogs": [entry(d, f"medication-log|{d['medicationID'].upper()}|{d['day']}|{d['slot'] or ''}") for d in doses],
    "activityLogs": [entry(a, f"activity-log|{a['activityID']}|{a['day']}") for a in activities],
    "cycleEntries": [entry(c, f"cycle-entry|{c['type']}|{c['day']}") for c in cycle],
    "profile": entry({}, "user-profile"),
    "healthSamples": [entry(h, f"health-sample|{h['typeID']}|{h['day']}|{h['platform']}") for h in health_samples],
    "healthActivitySamples": [entry(h, f"health-activity|{h['activityID']}|{h['day']}|{h['platform']}")
                              for h in health_activity],
    "healthFlowSamples": [entry(h, f"health-flow|{h['day']}|{h['platform']}") for h in health_flow],
}
repo = pathlib.Path(__file__).resolve().parents[2]
out = repo / "fixtures/sync/natural-keys.json"
out.write_text(json.dumps(fixture, indent=2) + "\n")
keys = sum(len(v) for v in fixture.values() if isinstance(v, list)) + 1
print(f"{out.relative_to(repo)}: {keys} keys")
