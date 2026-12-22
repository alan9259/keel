#!/usr/bin/env python3
"""Writes fixtures/sync/days.json (docs/supabase-migration-plan.md, P1e, finding R6).

Which day an entry is on, across time zones. Each case is a moment she logs something, in the
time zone her phone is in then, and the day it's logged for: the date there, written yyyy-MM-dd in
the Gregorian calendar whatever calendar the phone shows.

A dose, an activity or a period day keeps that day for good: on every phone, in every zone, after
a flight, a restore or a sync, it shows on that day. `startOfDay` is where that day starts in each
zone, which is where the entry's time sits on a phone in that zone. A check-in is a moment, so it
shows on the day the moment falls on where the phone is: `checkInDay`.

The cases cover Sydney, Auckland, Perth, London and Los Angeles, Adelaide's half-hour offset, a
daylight saving change in each zone that has one, a day that starts at 1 am (Havana, where the
clocks go forward at midnight), and moments just before and after midnight.

Records from earlier builds have no day: each build stored the start of the day in the zone the
phone was in then, so today's build works the day out from that (`dayOfEarlierRecord` in both
apps). Every case's record, written that way (`startOfDay` in its own zone) and first opened by
today's build in any of the zones, is on the case's day. `earlierBuilds` adds the edges: a date
that's no zone's midnight, and a midnight outside the offsets the rule covers (-10:00 to +13:45).

Python's zoneinfo works out every day, so neither app's code checks itself. Run it after changing
the cases:

    python3 tools/days/make_days.py
"""
import json
import pathlib
from datetime import date, datetime, timedelta, timezone
from zoneinfo import ZoneInfo

ZONES = [
    "Australia/Sydney", "Australia/Adelaide", "Australia/Perth", "Pacific/Auckland",
    "Europe/London", "America/Los_Angeles", "America/Havana",
]

# (what it is, the moment as UTC, the zone her phone is in)
CASES = [
    ("10 am on a Monday in Sydney", "2026-10-04T23:00:00Z", "Australia/Sydney"),
    ("A second before midnight in Sydney", "2026-10-04T12:59:59Z", "Australia/Sydney"),
    ("Midnight in Sydney", "2026-10-04T13:00:00Z", "Australia/Sydney"),
    ("Sydney, a second before the clocks go forward", "2026-10-03T15:59:59Z", "Australia/Sydney"),
    ("Sydney, as the clocks go forward (2 am is 3 am)", "2026-10-03T16:00:00Z", "Australia/Sydney"),
    ("Sydney, 2:30 am the first time, before the clocks go back", "2026-04-04T15:30:00Z", "Australia/Sydney"),
    ("Sydney, 2:30 am again, after the clocks go back", "2026-04-04T16:30:00Z", "Australia/Sydney"),
    ("Just after midnight in Adelaide (+10:30)", "2026-10-04T13:45:00Z", "Australia/Adelaide"),
    ("10 am on a Monday in Perth", "2026-10-05T02:00:00Z", "Australia/Perth"),
    ("A second before midnight in Perth", "2026-10-04T15:59:59Z", "Australia/Perth"),
    ("Midnight in Auckland", "2026-10-05T11:00:00Z", "Pacific/Auckland"),
    ("A second before midnight in Auckland", "2026-10-05T10:59:59Z", "Pacific/Auckland"),
    ("Auckland, as the clocks go forward", "2026-09-26T14:00:00Z", "Pacific/Auckland"),
    ("London, 12:30 am, still the day before in UTC", "2026-10-24T23:30:00Z", "Europe/London"),
    ("London, 1:30 am the second time, after the clocks go back", "2026-10-25T01:30:00Z", "Europe/London"),
    ("A second before midnight in London in winter", "2026-01-01T23:59:59Z", "Europe/London"),
    ("11 pm on a Sunday in Los Angeles, Monday in Sydney", "2026-10-05T06:00:00Z", "America/Los_Angeles"),
    ("Los Angeles, a second before the clocks go forward", "2026-03-08T09:59:59Z", "America/Los_Angeles"),
    ("Los Angeles, as the clocks go forward", "2026-03-08T10:00:00Z", "America/Los_Angeles"),
    ("Havana, the first moment of a day that starts at 1 am", "2026-03-08T05:00:00Z", "America/Havana"),
    ("A second before midnight in Havana, the night the clocks go forward", "2026-03-08T04:59:59Z", "America/Havana"),
]


def utc(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def iso(moment):
    return moment.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def start_of_day(day, zone):
    """The first moment of `day` in `zone` (1 am where the clocks go forward at midnight)."""
    tz = ZoneInfo(zone)
    start = datetime(day.year, day.month, day.day, tzinfo=tz).astimezone(timezone.utc)
    assert start.astimezone(tz).date() == day, (day, zone)
    assert (start - timedelta(seconds=1)).astimezone(tz).date() < day, (day, zone)
    return start


cases = []
for name, moment, zone in CASES:
    at = utc(moment)
    assert iso(at) == moment, moment
    day = at.astimezone(ZoneInfo(zone)).date()
    cases.append({
        "name": name,
        "instant": moment,
        "zone": zone,
        "day": day.isoformat(),
        "startOfDay": {z: iso(start_of_day(day, z)) for z in ZONES},
        "checkInDay": {z: at.astimezone(ZoneInfo(z)).date().isoformat() for z in ZONES},
    })

def day_of_earlier_record(moment, zone):
    """The rule both apps use for a record with no day: the day it starts here, or the day it
    starts at the one UTC offset from -10:00 to +13:45 where it's midnight, or the day it falls on here."""
    tz = ZoneInfo(zone)
    here = moment.astimezone(tz).date()
    if start_of_day(here, zone) == moment:
        return here
    seconds = int(moment.timestamp())
    offset = (86400 - seconds % 86400) % 86400
    if offset > 49500:
        offset -= 86400
    if offset < -36000 or offset % 900:
        return here
    return datetime.fromtimestamp(seconds + offset, timezone.utc).date()


# Every case's record as an earlier build wrote it is on the case's day wherever it's first opened.
for c in cases:
    written = utc(c["startOfDay"][c["zone"]])
    for z in ZONES:
        assert day_of_earlier_record(written, z).isoformat() == c["day"], (c["name"], z)

EARLIER = [
    ("10 past 11 at night in Los Angeles: no zone's midnight, so the day it falls on there",
     "2026-10-05T06:10:00Z", "America/Los_Angeles"),
    ("The same in Sydney, where it's 5:10 pm", "2026-10-05T06:10:00Z", "Australia/Sydney"),
    ("Midnight in Kiritimati (+14), outside the offsets: read as Hawaii's midnight, a day early",
     "2026-10-04T10:00:00Z", "Australia/Sydney"),
    ("Midnight in Hawaii (-10), opened in Auckland", "2026-10-04T10:00:00Z", "Pacific/Auckland"),
    ("Midnight in Auckland (+13), opened in Los Angeles", "2026-10-04T11:00:00Z", "America/Los_Angeles"),
]
earlier = [{"name": n, "date": d, "zone": z, "day": day_of_earlier_record(utc(d), z).isoformat()} for n, d, z in EARLIER]
assert [e["day"] for e in earlier] == ["2026-10-04", "2026-10-05", "2026-10-04", "2026-10-04", "2026-10-05"]

# A case that doesn't exercise anything is a waste: check the edges are really there.
assert any(c["startOfDay"]["America/Havana"].endswith("T05:00:00Z") and c["day"] == "2026-03-08" for c in cases)
assert any(c["instant"][:10] != c["day"] for c in cases)

fixture = {
    "about": "Which day an entry is on (P1e, R6). Written by tools/days/make_days.py; never edit by hand. "
             "A dose, activity or period day logged at `instant` with the phone in `zone` is on `day` "
             "(yyyy-MM-dd, Gregorian) everywhere, for good; on a phone in zone Z its time is "
             "`startOfDay[Z]`. A check-in at `instant` shows on `checkInDay[Z]` on a phone in zone Z. "
             "A record an earlier build wrote has no day, only its date, the start of its day where it "
             "was logged: one stored at `startOfDay[zone]` is on `day` when today's build first opens "
             "it in any zone; `earlierBuilds` lists the edges of that rule.",
    "zones": ZONES,
    "cases": cases,
    "earlierBuilds": earlier,
}
repo = pathlib.Path(__file__).resolve().parents[2]
out = repo / "fixtures/sync/days.json"
out.write_text(json.dumps(fixture, indent=2) + "\n")
print(f"{out.relative_to(repo)}: {len(cases)} cases, {len(ZONES)} zones, {len(earlier)} earlier-build edges")
