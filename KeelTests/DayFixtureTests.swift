import XCTest
import SwiftData
@testable import Keel

/// Which day each entry is on, across time zones (docs/supabase-migration-plan.md, P1e, finding
/// R6). `fixtures/sync/days.json` (written by Python's zoneinfo) lists moments in seven zones and
/// the day each is on; the Android suite checks the same file.
///
/// A dose, an activity and a period day keep the day she logged them for, on every phone and in
/// every zone, their dates at the start of that day where the phone is. A check-in is a moment: it
/// shows on the day it falls on where the phone is.
@MainActor
final class DayFixtureTests: XCTestCase {

    private struct Fixture: Decodable {
        struct Case: Decodable {
            let name: String
            let instant: Date
            let zone: String
            let day: String
            let startOfDay: [String: Date]
            let checkInDay: [String: String]
        }
        struct Earlier: Decodable {
            let name: String
            let date: Date
            let zone: String
            let day: String
        }
        let zones: [String]
        let cases: [Case]
        let earlierBuilds: [Earlier]
    }

    private var zoneBefore: TimeZone!

    override func setUp() {
        super.setUp()
        zoneBefore = NSTimeZone.default
    }

    override func tearDown() {
        NSTimeZone.default = zoneBefore
        super.tearDown()
    }

    private func fixture() throws -> Fixture {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let f = try decoder.decode(Fixture.self, from: Data(contentsOf: root.appendingPathComponent("fixtures/sync/days.json")))
        XCTAssertEqual(f.cases.count, 21)
        return f
    }

    private func calendar(_ identifier: Calendar.Identifier = .gregorian, in zone: String) -> Calendar {
        var c = Calendar(identifier: identifier)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }

    private func moveTo(_ zone: String) { NSTimeZone.default = TimeZone(identifier: zone)! }

    /// The day function and where each day starts, in every zone.
    func testEveryMomentIsOnItsDayAndEveryDayStartsWhereTheFixtureSays() throws {
        let f = try fixture()
        for c in f.cases {
            XCTAssertEqual(NaturalKeys.dayKey(c.instant, calendar: calendar(in: c.zone)), c.day, c.name)
            for zone in f.zones {
                XCTAssertEqual(EntryDays.start(of: c.day, calendar: calendar(in: zone)), c.startOfDay[zone], "\(c.name), in \(zone)")
                XCTAssertEqual(NaturalKeys.dayKey(c.instant, calendar: calendar(in: zone)), c.checkInDay[zone], "\(c.name), in \(zone)")
            }
        }
    }

    /// Regression: the day in an id was written in the phone's own calendar, so an iPhone set to
    /// the Buddhist calendar gave Monday 5 Oct 2026 the key day 2569-10-05, and one set to the
    /// Japanese calendar 0008-10-05: another id than Android (and another iPhone) gives that dose.
    func testADayIsWrittenInTheGregorianCalendarWhateverThePhoneShows() throws {
        for c in try fixture().cases {
            for identifier: Calendar.Identifier in [.buddhist, .japanese, .hebrew, .islamicUmmAlQura, .persian] {
                XCTAssertEqual(NaturalKeys.dayKey(c.instant, calendar: calendar(identifier, in: c.zone)), c.day, "\(c.name), \(identifier)")
                XCTAssertEqual(EntryDays.start(of: c.day, calendar: calendar(identifier, in: c.zone)), c.startOfDay[c.zone], "\(c.name), \(identifier)")
            }
        }
    }

    /// Each kind of entry, logged through the app's own code at the case's moment, is on the case's
    /// day with its key's id; then on a phone in each zone it's still there, and not on the days
    /// either side.
    func testEveryEntryStaysOnItsDayInEveryZone() throws {
        let f = try fixture()
        for c in f.cases {
            moveTo(c.zone)
            let context = TestStore.makeContext()
            let medications = MedicationRepository(context: context, ownerID: TestStore.ownerID)
            let cycle = CycleRepository(context: context, ownerID: TestStore.ownerID)
            let med = Medication(name: "Estradiol gel", dosage: "2 pumps", timing: "", ownerID: "test-owner")
            context.insert(med)
            medications.setTaken(med, on: c.instant, taken: true)
            medications.setTaken(med, on: c.instant, slot: "morning", taken: true)
            cycle.togglePeriodDay(c.instant)
            ActivityLogs.setAmount(5, for: "water", on: c.instant, ownerID: "test-owner", in: context)
            ActivityLogs.saveManualSleep(7.5, on: c.instant, ownerID: "test-owner", in: context)
            EatingLog.set(true, for: "eat.protein", on: c.instant, ownerID: "test-owner", in: context)
            try context.save()

            let doses = try context.fetch(FetchDescriptor<MedicationLog>())
            let activities = try context.fetch(FetchDescriptor<ActivityLog>())
            let periods = try context.fetch(FetchDescriptor<CycleEntry>())
            XCTAssertEqual(doses.count + activities.count + periods.count, 6, c.name)
            XCTAssertEqual(Set(doses.map(\.id)), [NaturalKeys.medicationLogID(medicationID: med.id, day: c.day, slot: nil),
                                                  NaturalKeys.medicationLogID(medicationID: med.id, day: c.day, slot: "morning")], c.name)
            XCTAssertEqual(Set(activities.map(\.id)), Set(["water", "sleep", "eat.protein"].map { NaturalKeys.activityLogID(activityID: $0, day: c.day) }), c.name)
            XCTAssertEqual(periods.map(\.id), [NaturalKeys.cycleEntryID(typeRaw: "periodStart", day: c.day)], c.name)

            for zone in [c.zone] + f.zones {
                let label = "\(c.name), then in \(zone)"
                moveTo(zone)
                try EntryDays.keepOnTheirDays(in: context)
                try context.save()
                let start = try XCTUnwrap(c.startOfDay[zone])
                let dayBefore = start.addingTimeInterval(-1)
                let dayAfter = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: start))
                XCTAssertEqual(doses.map(\.day) + activities.map(\.day) + periods.map(\.day), Array(repeating: c.day, count: 6), label)
                XCTAssertEqual(Set(doses.map(\.date) + activities.map(\.date) + periods.map(\.date)), [start], label)

                XCTAssertTrue(medications.isTaken(med, on: start), label)
                XCTAssertTrue(medications.isTaken(med, on: start, slot: "morning"), label)
                XCTAssertTrue(cycle.isPeriodDay(start), label)
                XCTAssertEqual(ActivityLogs.row("water", on: start, in: context)?.amount, 5, label)
                let all = try context.fetch(FetchDescriptor<ActivityLog>())
                XCTAssertEqual(MergedActivity.amount("sleep", on: start, manual: all, imported: []), 7.5, label)
                XCTAssertEqual(EatingLog.state(for: "eat.protein", on: start, in: all), true, label)
                for other in [dayBefore, dayAfter] {
                    XCTAssertFalse(medications.isTaken(med, on: other), label)
                    XCTAssertFalse(cycle.isPeriodDay(other), label)
                    XCTAssertNil(ActivityLogs.row("water", on: other, in: context), label)
                    XCTAssertNil(EatingLog.state(for: "eat.protein", on: other, in: all), label)
                }
            }
        }
    }

    /// R6 itself: entries synced from a phone in Sydney to one in Los Angeles show on the same days
    /// there, though Sydney's Monday is mostly Sunday in Los Angeles; and back again unchanged.
    func testSyncedEntriesShowOnTheirDaysOnAPhoneInAnotherZone() throws {
        moveTo("Australia/Sydney")
        let sydney = TestStore.makeContext()
        let med = Medication(name: "Estradiol gel", dosage: "2 pumps", timing: "", ownerID: "test-owner")
        sydney.insert(med)
        let mondayInSydney = ISO8601DateFormatter().date(from: "2026-10-04T23:00:00Z")!
        MedicationRepository(context: sydney, ownerID: TestStore.ownerID).setTaken(med, on: mondayInSydney, taken: true)
        CycleRepository(context: sydney, ownerID: TestStore.ownerID).togglePeriodDay(mondayInSydney)
        ActivityLogs.setAmount(5, for: "water", on: mondayInSydney, ownerID: "test-owner", in: sydney)
        let sent = [med.toRemoteRecord()]
            + (try sydney.fetch(FetchDescriptor<MedicationLog>())).map { $0.toRemoteRecord() }
            + (try sydney.fetch(FetchDescriptor<CycleEntry>())).map { $0.toRemoteRecord() }
            + (try sydney.fetch(FetchDescriptor<ActivityLog>())).map { $0.toRemoteRecord() }
        XCTAssertEqual(sent.dropFirst().map { $0.fields["day"]?.asString }, ["2026-10-05", "2026-10-05", "2026-10-05"])

        moveTo("America/Los_Angeles")
        let losAngeles = TestStore.makeContext()
        RemoteApplier(context: losAngeles).apply(sent)
        try losAngeles.save()
        let mondayInLA = ISO8601DateFormatter().date(from: "2026-10-05T07:00:00Z")!   // midnight starting Mon 5 Oct
        let pulled = try XCTUnwrap(try losAngeles.fetch(FetchDescriptor<Medication>()).first)
        XCTAssertTrue(MedicationRepository(context: losAngeles, ownerID: TestStore.ownerID).isTaken(pulled, on: mondayInLA))
        XCTAssertTrue(CycleRepository(context: losAngeles, ownerID: TestStore.ownerID).isPeriodDay(mondayInLA))
        XCTAssertEqual(ActivityLogs.row("water", on: mondayInLA, in: losAngeles)?.amount, 5)
        let dates = try losAngeles.fetch(FetchDescriptor<MedicationLog>()).map(\.date)
            + losAngeles.fetch(FetchDescriptor<CycleEntry>()).map(\.date) + losAngeles.fetch(FetchDescriptor<ActivityLog>()).map(\.date)
        XCTAssertEqual(Set(dates), [mondayInLA])

        // Back to Sydney: the same days, and the same ids.
        let returned = (try losAngeles.fetch(FetchDescriptor<MedicationLog>())).map { $0.toRemoteRecord() }
        XCTAssertEqual(returned.map(\.id), sent.filter { $0.recordType == RecordType.medicationLog }.map(\.id))
        XCTAssertEqual(returned.map { $0.fields["day"]?.asString }, ["2026-10-05"])
    }

    /// A record an earlier build wrote has no day, only its date: the start of its day where it was
    /// logged. Today's build works the day out from that, wherever it first opens it, so a Sydney
    /// dose from 1.0.x is still that day's when the update first opens in Perth.
    func testARecordFromAnEarlierBuildIsOnTheDayItWasLoggedWhereverItsFirstOpened() throws {
        let f = try fixture()
        for c in f.cases {
            let written = try XCTUnwrap(c.startOfDay[c.zone])
            for zone in f.zones {
                XCTAssertEqual(EntryDays.dayOfEarlierRecord(written, calendar: calendar(in: zone)), c.day, "\(c.name), opened in \(zone)")
            }
        }
        for e in f.earlierBuilds {
            XCTAssertEqual(EntryDays.dayOfEarlierRecord(e.date, calendar: calendar(in: e.zone)), e.day, e.name)
        }
        // And through the launch step, rows as an earlier build left them (no day).
        for zone in f.zones {
            moveTo(zone)
            let context = TestStore.makeContext()
            var rows: [(Fixture.Case, MedicationLog)] = []
            for c in f.cases {
                let row = MedicationLog(date: try XCTUnwrap(c.startOfDay[c.zone]), day: "", taken: true, medication: nil, ownerID: "test-owner")
                context.insert(row)
                rows.append((c, row))
            }
            XCTAssertTrue(try EntryDays.keepOnTheirDays(in: context))
            for (c, row) in rows {
                XCTAssertEqual(row.day, c.day, "\(c.name), opened in \(zone)")
                XCTAssertEqual(row.date, c.startOfDay[zone], "\(c.name), opened in \(zone)")
            }
        }
    }

    /// A check-in keeps its moment and shows on the day that moment falls on where the phone is.
    func testACheckInShowsOnTheDayItFallsOnWhereThePhoneIs() throws {
        let f = try fixture()
        for c in f.cases {
            moveTo(c.zone)
            let context = TestStore.makeContext()
            let checkIn = CheckInRepository(context: context, ownerID: TestStore.ownerID)
                .create(mood: .okay, energy: 60, notes: nil, symptoms: [], date: c.instant)
            for zone in f.zones {
                moveTo(zone)
                XCTAssertEqual(checkIn.date, c.instant, c.name)
                XCTAssertEqual(NaturalKeys.dayKey(checkIn.date.startOfDay), c.checkInDay[zone], "\(c.name), in \(zone)")
            }
        }
    }
}
