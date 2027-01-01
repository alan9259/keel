#!/usr/bin/env python3
"""Compares a phone's backup with the golden after a trip through the server (plan P4, L6).

    compare.py <golden> <export> --today YYYY-MM-DD [--pulled]
    compare.py <one phone's export> <the other's> --agree

The rules are the suites' BackupComparison (KeelTests/SharedFixtureTests.swift, Android
core/data BackupComparison.kt): the same top-level fields and, in each table, the same records by
id (exactly, case included) with the same fields (numbers by value, a bool never equal to a number;
duplicates, missing and extra rows are differences), leaving out the archive's own exportedAt and
appVersion and the profile's phone fields. One difference from the suites: a field that's null and
a field that's absent count as the same (the two platforms write an empty optional differently).

Crossing the server changes some things by design, and only those are allowed:
  - every row's ownerID and syncStatusRaw (her rows move to her account and are marked sent, R9);
  - built-in symptoms: they never travel (every phone has the catalog), only her choices about them
    do. A built-in the golden has must match on what she can change; an extra one is allowed only
    if it's a catalog entry (its id is the catalog's id for its name,
    fixtures/sync/builtin-symptom-ids.json) the golden doesn't list, and she hasn't touched it (not
    archived, still in its catalog group, read from Keel/Persistence/SymptomCatalog.swift);
  - the Looking back cards: every launch makes them afresh from her entries (R13);
  - an imported health sample's id: a restored one takes its natural-key id at the next launch, so
    it can upload (P3b), so health samples are matched by that key (measure, day, source), which must
    be unique, and compared on everything else; the id must be the golden's or a name-based one
    (a version 5 UUID, as natural keys are);
  - an automatically logged medicine's dose for today (or tomorrow, if the run crosses midnight),
    logged by the phone itself at launch (D22): only for a live medicine set to log itself, at one of
    its dose times, taken, not removed, and only one per medicine, day and time of day (S20);
  - with --pulled (the phone that signed in and pulled): a removed record's content (the server
    empties a tombstone, so it must match on its id and times only). Imported health samples and the
    profile's appleUserID must be absent there: health data is only ever sent, never pulled, and
    appleUserID isn't on the server (P2).
With --agree, two phones' exports are compared with each other by the --pulled rules, with no
allowance for doses: after both have synced, they must hold the same records (a built-in one lists
and the other doesn't is allowed only if it's untouched). Use it alongside the golden comparisons:
it doesn't see what never travels.
Both phones run on Sydney time, the golden's (run.sh sets it), so dates compare exactly.
Prints one line per difference and exits 1 if there are any.
"""
import datetime
import json
import os
import re
import sys

PHONE_FIELDS = {"healthKitAuthorized", "localeID", "timeZoneID", "appVersion", "deviceModel", "osVersion"}
PER_ROW = {"ownerID", "syncStatusRaw"}
NEVER_PULLED = {"healthSamples"}
NOT_COMPARED = {"insights"}
BUILT_IN_CHANGEABLE = {"id", "name", "categoryRaw", "isArchived", "isCustom"}
TOMBSTONE_KEPT = {"id", "createdAt", "updatedAt", "deletedAt"}

_catalog = None
REPO = os.path.join(os.path.dirname(__file__), "..", "..")


def catalog():
    """The built-in symptoms by name: their id (the same on every phone, plan P1b) and catalog group."""
    global _catalog
    if _catalog is None:
        with open(os.path.join(REPO, "fixtures", "sync", "builtin-symptom-ids.json"), encoding="utf-8") as f:
            ids = {b["name"]: b["id"] for b in json.load(f)["builtIns"]}
        with open(os.path.join(REPO, "Keel", "Persistence", "SymptomCatalog.swift"), encoding="utf-8") as f:
            source = f.read()
        built_in = re.search(r"static let builtIn: \[Entry\] = \[(.*?)\n    \]", source, re.S).group(1)
        groups = {name: group for group, name in re.findall(r'\.init\(\.(\w+), "([^"]+)"', built_in)}
        _catalog = {name: (id_, groups.get(name)) for name, id_ in ids.items()}
    return _catalog


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def is_built_in(table, row):
    return table == "symptoms" and row.get("isCustom") is False and not row.get("ownerID")


def is_untouched_catalog_entry(row):
    """A catalog built-in as every phone has it: its catalog id, not archived, in its catalog group."""
    entry = catalog().get(row.get("name"))
    return (entry is not None and entry[0] == row.get("id") and row.get("isArchived") is not True
            and row.get("categoryRaw") == entry[1])


def row_key(table, row):
    """How a row is matched: by id, except an imported health sample, by its natural key."""
    if table == "healthSamples":
        return f"{row.get('typeID')}|{row.get('day')}|{row.get('sourceRaw')}"
    return row.get("id")


def rows(archive, table, problems, label, pulled):
    by_id = {}
    for row in archive.get(table) or []:
        rid = row_key(table, row)
        if rid is None:
            problems.append(f"{label} {table}: a row with no id")
            continue
        if rid in by_id:
            problems.append(f"{label} {table} {rid}: two rows with this id")
        keep = {k: v for k, v in row.items() if k not in PER_ROW and v is not None}
        if table == "healthSamples":
            keep.pop("id", None)
        if table == "profiles":
            keep = {k: v for k, v in keep.items() if k not in PHONE_FIELDS}
            if pulled:
                keep.pop("appleUserID", None)
        if pulled and row.get("deletedAt"):
            keep = {k: v for k, v in keep.items() if k in TOMBSTONE_KEPT}
        if is_built_in(table, row):
            keep = {k: v for k, v in keep.items() if k in BUILT_IN_CHANGEABLE}
            # A catalog entry she hasn't touched: one any phone may hold without it travelling.
            keep["_catalog"] = is_untouched_catalog_entry(row)
        by_id[rid] = keep
    return by_id


def same(a, b):
    if isinstance(a, bool) or isinstance(b, bool):
        return type(a) is type(b) and a == b
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        return float(a) == float(b)
    return a == b


def dose_times(medicine):
    """A medicine's dose-time ids (its `doseTimesJSON`), the slots an automatic dose can be for."""
    try:
        return {t.get("id") for t in json.loads(medicine.get("doseTimesJSON") or "[]")}
    except (ValueError, AttributeError):
        return set()


def allowed_doses(golden, export, today):
    """The extra doses a phone may have logged itself: one per auto-logged medicine, day and slot."""
    days = {today, (datetime.date.fromisoformat(today) + datetime.timedelta(days=1)).isoformat()}
    auto = {m["id"]: dose_times(m) for m in golden.get("medications") or []
            if m.get("autoLogDoses") is True and m.get("isActive") is True and not m.get("deletedAt")}
    known = {r["id"] for r in golden.get("medicationLogs") or []}
    taken_slots = {(r.get("medicationID"), r.get("day"), r.get("slot")) for r in golden.get("medicationLogs") or []}
    allowed, seen = set(), set()
    for r in export.get("medicationLogs") or []:
        if r.get("id") in known:
            continue
        key = (r.get("medicationID"), r.get("day"), r.get("slot"))
        if (r.get("medicationID") in auto and r.get("slot") in auto[r.get("medicationID")]
                and r.get("taken") is True and not r.get("deletedAt")
                and r.get("day") in days and key not in seen and key not in taken_slots):
            allowed.add(r["id"])
        seen.add(key)
    return allowed


def differences(expected, actual, pulled=False, today=None, agree=False):
    lines = []
    if agree:
        pulled = True
    doses = set() if agree or today is None else allowed_doses(expected, actual, today)
    for key in sorted(set(expected) | set(actual)):
        if key in ("exportedAt", "appVersion"):
            continue
        a, b = expected.get(key), actual.get(key)
        if isinstance(a, list) or isinstance(b, list):
            if key in NOT_COMPARED:
                continue
            if pulled and key in NEVER_PULLED:
                if agree:
                    continue
                for row in b or []:
                    lines.append(f"{key} {row.get('id')}: present on the phone that pulled (never pulled)")
                continue
            want = rows(expected, key, lines, "expected", pulled)
            got = rows(actual, key, lines, "actual", pulled)
            for rid in sorted(set(want) - set(got)):
                if agree and want[rid].get("_catalog"):
                    continue  # an untouched built-in one phone lists and the other doesn't
                lines.append(f"{key} {rid}: missing")
            names = {r.get("name") for r in want.values()} if key == "symptoms" else set()
            for rid in sorted(set(got) - set(want)):
                if got[rid].get("_catalog") and (agree or got[rid].get("name") not in names):
                    continue  # a catalog built-in she hasn't touched: every phone has the catalog
                if key == "medicationLogs" and rid in doses:
                    continue  # a dose this phone logged itself today (an automatically logged medicine)
                lines.append(f"{key} {rid}: extra")
            for rid in sorted(set(want) & set(got)):
                x, y = want[rid], got[rid]
                for field in sorted((set(x) | set(y)) - {"_catalog"}):
                    if not same(x.get(field), y.get(field)):
                        lines.append(f"{key} {rid}.{field}: {x.get(field)!r} became {y.get(field)!r}")
        elif not same(a, b):
            lines.append(f"{key}: {a!r} became {b!r}")
    golden_sample_ids = {r.get("id") for r in expected.get("healthSamples") or []}
    for row in actual.get("healthSamples") or []:
        rid = row.get("id") or ""
        if rid not in golden_sample_ids and not (len(rid) == 36 and rid[14] == "5"):
            lines.append(f"healthSamples {rid}: an id that's neither the golden's nor a natural key")
    if pulled and not agree:
        for profile in actual.get("profiles") or []:
            if profile.get("appleUserID") is not None:
                lines.append(f"profiles {profile.get('id')}.appleUserID: present on the phone that pulled (not on the server)")
    return lines


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    today = None
    if "--today" in sys.argv:
        today = sys.argv[sys.argv.index("--today") + 1]
        args = [a for a in args if a != today]
    agree = "--agree" in sys.argv
    if len(args) != 2 or (not agree and today is None):
        sys.exit(__doc__)
    found = differences(load(args[0]), load(args[1]), pulled="--pulled" in sys.argv, today=today, agree=agree)
    for line in found:
        print(f"  {line}")
    print(f"{len(found)} differences")
    sys.exit(1 if found else 0)


if __name__ == "__main__":
    main()
