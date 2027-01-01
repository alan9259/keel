#!/usr/bin/env python3
"""Compares a phone's backup with the golden after a trip through the server (plan P4, L6).

    compare.py <golden> <export> [--pulled]

The rules are the suites' BackupComparison (KeelTests/SharedFixtureTests.swift, Android
core/data BackupComparison.kt): the same top-level fields and, in each table, the same records by
id with the same fields (numbers by value; duplicates, missing and extra rows are differences),
leaving out the archive's own exportedAt and appVersion and the profile's phone fields. Crossing
the server changes some things by design, which are left out too:
  - every row's ownerID and syncStatusRaw (her rows move to her account and are marked sent, R9);
  - built-in symptoms: they never travel (every phone has the catalog), only her choices about them
    do, so a built-in the golden has must match on what she can change, and a phone may hold
    built-ins the golden doesn't list;
  - the Looking back cards: every launch makes them afresh from her entries (R13);
  - a dose logged by the phone itself after the golden was made: an automatically logged medicine
    gets today's dose at launch (D22), on every phone, under one id (S20);
  - with --pulled (the phone that signed in and pulled): imported health samples (this phone's own
    imports, never pulled), the profile's appleUserID (not on the server, P2), and a removed record's
    content: the server empties a tombstone, so it must match on its id and times only.
Both phones run on Sydney time, the golden's (run.sh sets it), so dates compare exactly.
Prints one line per difference and exits 1 if there are any.
"""
import json
import sys

PHONE_FIELDS = {"healthKitAuthorized", "localeID", "timeZoneID", "appVersion", "deviceModel", "osVersion"}
PER_ROW = {"ownerID", "syncStatusRaw"}
NOT_SYNCED = {"healthSamples", "dailySummaries", "chatMessages"}
BUILT_IN_CHANGEABLE = {"id", "name", "categoryRaw", "isArchived", "isCustom"}
TOMBSTONE_KEPT = {"id", "createdAt", "updatedAt", "deletedAt"}


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def is_built_in(table, row):
    return table == "symptoms" and not row.get("isCustom") and not row.get("ownerID")


def rows(archive, table, problems, label, pulled=False):
    by_id = {}
    for row in archive.get(table) or []:
        rid = row.get("id")
        if rid is None:
            problems.append(f"{label} {table}: a row with no id")
            continue
        rid = rid.upper()
        if rid in by_id:
            problems.append(f"{label} {table} {rid}: two rows with this id")
        keep = {k: v for k, v in row.items() if k not in PER_ROW}
        if table == "profiles":
            keep = {k: v for k, v in keep.items() if k not in PHONE_FIELDS}
            if pulled:
                keep.pop("appleUserID", None)
        if pulled and row.get("deletedAt"):
            keep = {k: v for k, v in keep.items() if k in TOMBSTONE_KEPT}
        if is_built_in(table, row):
            keep = {k: v for k, v in keep.items() if k in BUILT_IN_CHANGEABLE}
            keep["_builtIn"] = True
        if "id" in keep:
            keep["id"] = rid
        by_id[rid] = keep
    return by_id


def same(a, b):
    if isinstance(a, bool) or isinstance(b, bool):
        return a == b
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        return float(a) == float(b)
    return a == b


def differences(golden, export, pulled):
    lines = []
    for key in sorted(set(golden) | set(export)):
        if key in ("exportedAt", "appVersion"):
            continue
        a, b = golden.get(key), export.get(key)
        if isinstance(a, list) or isinstance(b, list):
            if key == "insights" or (pulled and key in NOT_SYNCED):
                continue
            want = rows(golden, key, lines, "golden", pulled)
            got = rows(export, key, lines, "export", pulled)
            made = (golden.get("exportedAt") or "")[:10]
            for rid in sorted(set(want) - set(got)):
                lines.append(f"{key} {rid}: missing")
            for rid in sorted(set(got) - set(want)):
                if got[rid].get("_builtIn"):
                    continue  # a built-in she hasn't touched: every phone has the catalog
                if key == "medicationLogs" and (got[rid].get("day") or "") > made:
                    continue  # a dose this phone logged itself since (an automatically logged medicine)
                lines.append(f"{key} {rid}: extra")
            for rid in sorted(set(want) & set(got)):
                x, y = want[rid], got[rid]
                for field in sorted(set(x) | set(y)):
                    if not same(x.get(field), y.get(field)):
                        lines.append(f"{key} {rid}.{field}: {x.get(field)!r} became {y.get(field)!r}")
        elif not same(a, b):
            lines.append(f"{key}: {a!r} became {b!r}")
    return lines


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if len(args) != 2:
        sys.exit(__doc__)
    found = differences(load(args[0]), load(args[1]), "--pulled" in sys.argv)
    for line in found:
        print(f"  {line}")
    print(f"{len(found)} differences")
    sys.exit(1 if found else 0)


if __name__ == "__main__":
    main()
