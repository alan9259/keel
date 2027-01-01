#!/usr/bin/env python3
"""The comparison's rules (python3 tools/sync-e2e/test_compare.py): what crossing the server may
change, and what it may not."""
import copy
import json
import os
import unittest

from compare import differences

GOLDEN = os.path.join(os.path.dirname(__file__), "..", "..", "fixtures", "sync", "golden.keelbackup")


class CompareTests(unittest.TestCase):
    def setUp(self):
        with open(GOLDEN, encoding="utf-8") as f:
            self.golden = json.load(f)
        self.export = copy.deepcopy(self.golden)

    def row(self, table, pred):
        return next(r for r in self.export[table] if pred(r))

    def test_the_golden_matches_itself(self):
        self.assertEqual([], differences(self.golden, self.export, pulled=False))

    def test_her_account_and_sent_rows_are_by_design(self):
        for table, rows in self.export.items():
            if isinstance(rows, list):
                for r in rows:
                    if r.get("ownerID"):   # her rows move to her account; built-ins have no owner anywhere
                        r["ownerID"] = "4fdbb896-1cf4-4a5e-a73a-974f8ea7e0fd"
                    r["syncStatusRaw"] = "synced"
        self.assertEqual([], differences(self.golden, self.export, pulled=False))

    def test_a_changed_entry_is_a_difference(self):
        self.export["checkIns"][0]["notes"] = "changed by hand"
        self.assertEqual(1, len(differences(self.golden, self.export, pulled=True)))

    def test_a_missing_or_extra_entry_is_a_difference(self):
        extra = copy.deepcopy(self.export["checkIns"][0])
        extra["id"] = "601DE000-0000-4000-8000-0000000000FF"
        self.export["checkIns"] = self.export["checkIns"][1:] + [extra]
        found = differences(self.golden, self.export, pulled=True)
        self.assertTrue(any(line.endswith(": missing") for line in found), found)
        self.assertTrue(any(line.endswith(": extra") for line in found), found)

    def test_an_emptied_tombstone_matches_only_on_the_phone_that_pulled(self):
        gone = self.row("checkIns", lambda r: r.get("deletedAt"))
        gone["notes"], gone["energy"] = None, 0
        self.assertEqual([], differences(self.golden, self.export, pulled=True))
        self.assertNotEqual([], differences(self.golden, self.export, pulled=False))
        gone["deletedAt"] = "2027-01-01T00:00:00Z"
        self.assertNotEqual([], differences(self.golden, self.export, pulled=True), "its removal time still counts")

    def test_a_live_entry_emptied_is_a_difference_even_when_pulled(self):
        live = self.row("checkIns", lambda r: not r.get("deletedAt"))
        live["notes"] = None
        self.assertNotEqual([], differences(self.golden, self.export, pulled=True))

    def test_a_dose_the_phone_logged_itself_since_is_allowed_but_not_an_old_one(self):
        dose = copy.deepcopy(self.export["medicationLogs"][0])
        dose.update(id="28DB98B0-B25B-5515-B753-8BB9547E16F2", day="2027-01-01", deletedAt=None)
        self.export["medicationLogs"].append(dose)
        self.assertEqual([], differences(self.golden, self.export, pulled=True))
        dose["day"] = "2026-10-01"
        self.assertNotEqual([], differences(self.golden, self.export, pulled=True))

    def test_untouched_built_ins_may_be_extra_but_her_choices_about_them_count(self):
        built_in = copy.deepcopy(self.row("symptoms", lambda r: not r["isCustom"]))
        built_in.update(id="11111111-1111-5111-8111-111111111111", name="Brain fog")
        self.export["symptoms"].append(built_in)
        self.assertEqual([], differences(self.golden, self.export, pulled=True))
        self.row("symptoms", lambda r: r.get("isArchived") and not r["isCustom"])["isArchived"] = False
        self.assertNotEqual([], differences(self.golden, self.export, pulled=True))

    def test_what_never_syncs_is_left_out_only_for_the_phone_that_pulled(self):
        self.export["healthSamples"] = []
        self.export["profiles"][0]["appleUserID"] = None
        self.assertEqual([], differences(self.golden, self.export, pulled=True))
        self.assertNotEqual([], differences(self.golden, self.export, pulled=False))


if __name__ == "__main__":
    unittest.main()
