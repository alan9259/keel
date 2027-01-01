#!/usr/bin/env python3
"""The comparison's rules (python3 tools/sync-e2e/test_compare.py): what crossing the server may
change, and what it may not."""
import copy
import json
import os
import unittest

from compare import differences

GOLDEN = os.path.join(os.path.dirname(__file__), "..", "..", "fixtures", "sync", "golden.keelbackup")
TODAY = "2027-01-01"


class CompareTests(unittest.TestCase):
    def setUp(self):
        with open(GOLDEN, encoding="utf-8") as f:
            self.golden = json.load(f)
        self.export = copy.deepcopy(self.golden)

    def row(self, table, pred):
        return next(r for r in self.export[table] if pred(r))

    def diff(self, pulled=True):
        if pulled:
            # The phone that pulled has none of the never-pulled data.
            self.export["healthSamples"] = []
            for p in self.export["profiles"]:
                p.pop("appleUserID", None)
        return differences(self.golden, self.export, pulled=pulled, today=TODAY)

    def auto_dose(self, **changes):
        auto = next(m for m in self.golden["medications"] if m.get("autoLogDoses") and m.get("isActive") and not m.get("deletedAt"))
        dose = copy.deepcopy(next(r for r in self.golden["medicationLogs"] if r["medicationID"] == auto["id"]))
        dose.update(id="28DB98B0-B25B-5515-B753-8BB9547E16F2", day=TODAY, taken=True)
        dose.pop("deletedAt", None)
        dose.update(changes)
        return dose

    def test_the_golden_matches_itself(self):
        self.assertEqual([], differences(self.golden, self.export, today=TODAY))

    def test_her_account_and_sent_rows_are_by_design(self):
        for table, rows in self.export.items():
            if isinstance(rows, list):
                for r in rows:
                    if r.get("ownerID"):   # her rows move to her account; built-ins have no owner anywhere
                        r["ownerID"] = "4fdbb896-1cf4-4a5e-a73a-974f8ea7e0fd"
                    r["syncStatusRaw"] = "synced"
        self.assertEqual([], self.diff(pulled=False))

    def test_a_changed_entry_is_a_difference(self):
        self.row("checkIns", lambda r: not r.get("deletedAt"))["notes"] = "changed by hand"
        self.assertEqual(1, len(self.diff()))

    def test_a_missing_extra_or_doubled_entry_is_a_difference(self):
        extra = copy.deepcopy(self.export["checkIns"][0])
        extra["id"] = "601DE000-0000-4000-8000-0000000000FF"
        self.export["checkIns"] = self.export["checkIns"][1:] + [extra, copy.deepcopy(extra)]
        found = self.diff()
        self.assertTrue(any(line.endswith(": missing") for line in found), found)
        self.assertTrue(any(line.endswith(": extra") for line in found), found)
        self.assertTrue(any(line.endswith("two rows with this id") for line in found), found)

    def test_an_extra_removed_row_is_a_difference(self):
        gone = copy.deepcopy(self.row("checkIns", lambda r: r.get("deletedAt")))
        gone["id"] = "601DE000-0000-4000-8000-0000000000FE"
        self.export["checkIns"].append(gone)
        self.assertNotEqual([], self.diff())

    def test_a_bool_is_never_a_number(self):
        self.row("medicationLogs", lambda r: r.get("taken") is True)["taken"] = 1
        self.assertNotEqual([], self.diff(pulled=False), "iOS can't read a number where a bool belongs")

    def test_ids_compare_exactly(self):
        row = self.row("checkIns", lambda r: not r.get("deletedAt"))
        row["id"] = row["id"].lower()
        self.assertNotEqual([], self.diff(pulled=False))

    def test_a_format_change_is_a_difference(self):
        self.export["version"] = 2
        self.assertEqual(["version: 1 became 2"], self.diff(pulled=False))

    def test_an_emptied_tombstone_matches_only_on_the_phone_that_pulled(self):
        gone = self.row("checkIns", lambda r: r.get("deletedAt"))
        gone["notes"], gone["energy"] = None, 0
        self.assertEqual([], self.diff())
        self.assertNotEqual([], self.diff(pulled=False))
        gone["deletedAt"] = "2027-01-01T00:00:00Z"
        self.assertNotEqual([], self.diff(), "its removal time still counts")

    def test_a_live_entry_emptied_is_a_difference_even_when_pulled(self):
        self.row("checkIns", lambda r: not r.get("deletedAt"))["notes"] = None
        self.assertNotEqual([], self.diff())

    def test_todays_automatic_dose_is_allowed(self):
        self.export["medicationLogs"].append(self.auto_dose())
        self.assertEqual([], self.diff())

    def test_a_second_automatic_dose_for_the_same_slot_is_a_difference(self):
        self.export["medicationLogs"] += [self.auto_dose(), self.auto_dose(id="28DB98B0-0000-5000-8000-000000000002")]
        self.assertEqual(1, len([l for l in self.diff() if l.endswith(": extra")]))

    def test_other_extra_doses_are_differences(self):
        other = next(m for m in self.golden["medications"] if not m.get("autoLogDoses"))
        for changes in (dict(day="2026-10-01"), dict(day="2099-01-01"), dict(day="2026-12-31"), dict(medicationID=other["id"]),
                        dict(taken=False), dict(deletedAt="2027-01-01T01:00:00Z"), dict(slot="00000000-0000-4000-8000-000000000000"),
                        dict(slot=None)):
            self.export = copy.deepcopy(self.golden)
            self.export["medicationLogs"].append(self.auto_dose(**changes))
            self.assertNotEqual([], self.diff(), changes)

    def test_only_catalog_built_ins_may_be_extra(self):
        built_in = copy.deepcopy(self.row("symptoms", lambda r: not r["isCustom"]))
        built_in.update(id="2031E307-6B2D-57CE-A285-CF82F7161F47", name="Trouble sleeping", categoryRaw="sleep", isArchived=False)
        self.export["symptoms"].append(built_in)
        self.assertEqual([], self.diff())
        twin = copy.deepcopy(built_in)
        twin.update(id="11111111-1111-5111-8111-111111111111")   # not the catalog's id for its name
        self.export["symptoms"].append(twin)
        self.assertNotEqual([], self.diff())

    def test_a_second_hot_flushes_is_a_difference(self):
        twin = copy.deepcopy(self.row("symptoms", lambda r: r["name"] == "Hot flushes"))
        twin["id"] = "22222222-2222-5222-8222-222222222222"
        self.export["symptoms"].append(twin)
        self.assertNotEqual([], self.diff())

    def test_an_archived_extra_built_in_is_a_difference(self):
        built_in = copy.deepcopy(self.row("symptoms", lambda r: not r["isCustom"]))
        built_in.update(id="2031E307-6B2D-57CE-A285-CF82F7161F47", name="Trouble sleeping", isArchived=True)
        self.export["symptoms"].append(built_in)
        self.assertNotEqual([], self.diff(), "her choice about it would have had to travel")

    def test_an_extra_built_in_moved_to_another_group_is_a_difference(self):
        built_in = copy.deepcopy(self.row("symptoms", lambda r: not r["isCustom"]))
        built_in.update(id="2031E307-6B2D-57CE-A285-CF82F7161F47", name="Trouble sleeping", isArchived=False, categoryRaw="mood")
        self.export["symptoms"].append(built_in)
        self.assertNotEqual([], self.diff(), "her move would have had to travel")
        built_in["categoryRaw"] = "sleep"
        self.assertEqual([], self.diff(), "in its catalog group it's untouched")

    def test_agreeing_phones_may_not_lose_a_built_in_she_moved(self):
        a = copy.deepcopy(self.golden)
        b = copy.deepcopy(self.golden)
        b["symptoms"] = [r for r in b["symptoms"] if r["name"] != "Palpitations"]   # moved to mood in the golden
        self.assertNotEqual([], differences(a, b, agree=True))

    def test_a_health_sample_id_must_be_the_goldens_or_a_natural_key(self):
        self.export["healthSamples"][0]["id"] = "11111111-2222-4333-8444-555555555555"   # random, not name-based
        self.assertNotEqual([], self.diff(pulled=False))

    def test_agreeing_phones_may_not_lose_a_built_in_she_changed(self):
        a = copy.deepcopy(self.golden)
        b = copy.deepcopy(self.golden)
        b["symptoms"] = [r for r in b["symptoms"] if not (r.get("isArchived") and not r["isCustom"])]
        self.assertNotEqual([], differences(a, b, agree=True))

    def test_her_choices_about_built_ins_count(self):
        self.row("symptoms", lambda r: r.get("isArchived") and not r["isCustom"])["isArchived"] = False
        self.assertNotEqual([], self.diff())

    def test_a_re_keyed_health_sample_is_the_same_sample(self):
        for i, sample in enumerate(self.export["healthSamples"]):
            sample["id"] = f"D23B7DA8-5E39-5BFD-BFBD-4701{i:08X}"   # its natural-key id after the launch rekey
        self.assertEqual([], self.diff(pulled=False))
        self.export["healthSamples"][0]["value"] = 999
        self.assertNotEqual([], self.diff(pulled=False), "its reading still counts")
        self.export["healthSamples"].append(copy.deepcopy(self.export["healthSamples"][1]))
        self.assertTrue(any("two rows" in l for l in self.diff(pulled=False)), "one sample per measure and day")

    def test_never_pulled_data_must_be_absent_on_the_phone_that_pulled(self):
        self.assertEqual([], self.diff())
        found = differences(self.golden, copy.deepcopy(self.golden), pulled=True, today=TODAY)
        self.assertTrue(any("healthSamples" in l for l in found), found)
        self.assertTrue(any("appleUserID" in l for l in found), found)

    def test_two_phones_must_agree_exactly_on_doses(self):
        a = copy.deepcopy(self.golden)
        b = copy.deepcopy(self.golden)
        b["healthSamples"] = []
        b["profiles"][0].pop("appleUserID", None)
        a["medicationLogs"].append(self.auto_dose())
        b["medicationLogs"].append(self.auto_dose())
        self.assertEqual([], differences(a, b, agree=True))
        b["medicationLogs"][-1]["id"] = "28DB98B0-0000-5000-8000-000000000003"
        self.assertNotEqual([], differences(a, b, agree=True), "the same dose under two ids")


if __name__ == "__main__":
    unittest.main()
