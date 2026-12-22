#!/usr/bin/env python3
"""Writes fixtures/sync/builtin-symptom-ids.json (docs/supabase-migration-plan.md, P1b).

A built-in symptom's id is a name-based UUID (version 5, RFC 4122): SHA-1 of a fixed namespace and
the symptom's name as written in the catalog, UTF-8. Every phone derives the same id, so a check-in's
symptoms point at the same built-in on any phone. Python's own uuid5 makes the fixture, so neither
app's code checks itself: both suites derive every id and must match this file exactly.

Reads the names from the iOS catalog (Keel/Persistence/SymptomCatalog.swift). Both suites also check
that their catalog has exactly these names, in this order. Run it after the catalog changes:

    python3 tools/symptom-ids/make_ids.py
"""
import json
import pathlib
import re
import uuid

NAMESPACE = uuid.UUID("EF53EA12-9EB3-4782-AC95-2C59DC948402")

repo = pathlib.Path(__file__).resolve().parents[2]
catalog = (repo / "Keel/Persistence/SymptomCatalog.swift").read_text()

built_in = re.search(r"static let builtIn: \[Entry\] = \[(.*?)\n    \]", catalog, re.S).group(1)
names = re.findall(r'\.init\(\.\w+, "([^"]+)"', built_in)
renamed = re.search(r"static let renamed: \[String: String\] = \[(.*?)\n    \]", catalog, re.S).group(1)
earlier = [old for old, _ in re.findall(r'"([^"]+)": "([^"]+)"', renamed)]
assert names and earlier, "couldn't read the catalog"


def entry(name):
    return {"name": name, "id": str(uuid.uuid5(NAMESPACE, name)).upper()}


fixture = {
    "about": "Built-in symptom ids: uuid5(namespace, name as written, UTF-8), upper case. "
             "Written by tools/symptom-ids/make_ids.py; never edit by hand.",
    "namespace": str(NAMESPACE).upper(),
    "builtIns": [entry(n) for n in names],
    "earlierNames": [entry(n) for n in earlier],
}
out = repo / "fixtures/sync/builtin-symptom-ids.json"
out.write_text(json.dumps(fixture, indent=2, ensure_ascii=False) + "\n")
print(f"{out.relative_to(repo)}: {len(names)} built-ins, {len(earlier)} earlier names")
