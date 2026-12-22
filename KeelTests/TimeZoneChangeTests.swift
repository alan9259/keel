import XCTest
import SwiftData
@testable import Keel

/// Today's behaviour when her phone's time zone changes while she uses Keel, written down for
/// P1e (R6, days across time zones) and not changed here. Found in P1h, 21 Dec 2026.
///
/// A dose, a period day and an activity are stored as the start of the local day she logged them
/// on, and read back by the day they fall on in the phone's zone at the time. After flying west
/// (Sydney to Perth), each reads as the day before, and auto-log logs that day's dose again (since
/// P1c onto the same record, whose id comes from the medicine, day and slot, so no second dose).
/// After flying east they stay on their day. A check-in is stored at its exact time.
@MainActor
final class TimeZoneChangeTests: XCTestCase {

    private var zoneBefore: TimeZone!
    private var context: ModelContext!

    override func setUp() {
        super.setUp()
        zoneBefore = NSTimeZone.default
        context = TestStore.makeContext()
    }

    override func tearDown() {
        NSTimeZone.default = zoneBefore
        super.tearDown()
    }

    private func moveTo(_ zone: String) { NSTimeZone.default = TimeZone(identifier: zone)! }
    private func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// 10 am on Monday 5 Oct 2026 in Sydney (daylight saving, +11).
    private var mondayInSydney: Date { at("2026-10-04T23:00:00Z") }
    /// 10 am on Monday in Perth (+8), after the flight.
    private var mondayInPerth: Date { at("2026-10-05T02:00:00Z") }
    /// 10 am on Sunday in Perth.
    private var sundayInPerth: Date { at("2026-10-04T02:00:00Z") }

    private func medicine(autoLog: Bool = false) throws -> Medication {
        let med = Medication(name: "Estradiol gel", dosage: "2 pumps", timing: "", autoLogDoses: autoLog,
                             schedule: DoseSchedule(kind: .weekly, slots: [DoseSlot(weekdays: Set(1...7), hour: nil)]),
                             ownerID: "test-owner")
        context.insert(med)
        try context.save()
        return med
    }

    func testADoseReadsAsTheDayBeforeAfterFlyingWest() throws {
        moveTo("Australia/Sydney")
        let repo = MedicationRepository(context: context, ownerID: { "test-owner" })
        let med = try medicine()
        repo.setTaken(med, on: mondayInSydney, taken: true)

        moveTo("Australia/Perth")
        XCTAssertFalse(repo.isTaken(med, on: mondayInPerth))
        XCTAssertTrue(repo.isTaken(med, on: sundayInPerth))
    }

    /// The Monday dose auto-logged in Sydney reads as Sunday's in Perth, so opening Keel there on
    /// Monday logs Monday's dose again. Until P1c that added a second dose; now it's the same
    /// record (Monday's key), moved onto Perth's Monday.
    func testAutoLogLogsTheDayAgainAfterFlyingWest() throws {
        moveTo("Australia/Sydney")
        let repo = MedicationRepository(context: context, ownerID: { "test-owner" })
        let med = try medicine(autoLog: true)
        XCTAssertEqual(repo.autoLogTodaysDueDoses(now: mondayInSydney).count, 1)

        moveTo("Australia/Perth")
        XCTAssertEqual(repo.autoLogTodaysDueDoses(now: mondayInPerth).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<MedicationLog>()).filter { $0.deletedAt == nil }.count, 1)
        let slot = med.schedule.slots.first?.id.uuidString
        XCTAssertTrue(repo.isTaken(med, on: mondayInPerth, slot: slot))
    }

    func testAPeriodDayReadsAsTheDayBeforeAfterFlyingWest() {
        moveTo("Australia/Sydney")
        let cycle = CycleRepository(context: context, ownerID: TestStore.ownerID)
        cycle.togglePeriodDay(mondayInSydney.startOfDay)

        moveTo("Australia/Perth")
        XCTAssertFalse(cycle.isPeriodDay(mondayInPerth))
        XCTAssertTrue(cycle.isPeriodDay(sundayInPerth))
    }

    func testAnEatingAnswerReadsAsTheDayBeforeAfterFlyingWest() throws {
        moveTo("Australia/Sydney")
        EatingLog.set(true, for: "eat.protein", on: mondayInSydney, ownerID: "test-owner", in: context)
        try context.save()

        moveTo("Australia/Perth")
        let logs = try context.fetch(FetchDescriptor<ActivityLog>())
        XCTAssertNil(EatingLog.state(for: "eat.protein", on: mondayInPerth, in: logs))
        XCTAssertEqual(EatingLog.state(for: "eat.protein", on: sundayInPerth, in: logs), true)
    }

    /// Flying east, the start of her Perth day falls inside the same Sydney day.
    func testNothingMovesAfterFlyingEast() throws {
        moveTo("Australia/Perth")
        let repo = MedicationRepository(context: context, ownerID: { "test-owner" })
        let cycle = CycleRepository(context: context, ownerID: TestStore.ownerID)
        let med = try medicine()
        repo.setTaken(med, on: mondayInPerth, taken: true)
        cycle.togglePeriodDay(mondayInPerth.startOfDay)
        EatingLog.set(true, for: "eat.protein", on: mondayInPerth, ownerID: "test-owner", in: context)
        try context.save()

        moveTo("Australia/Sydney")
        let mondayEveningInSydney = at("2026-10-05T07:00:00Z")
        XCTAssertTrue(repo.isTaken(med, on: mondayEveningInSydney))
        XCTAssertTrue(cycle.isPeriodDay(mondayEveningInSydney))
        XCTAssertEqual(EatingLog.state(for: "eat.protein", on: mondayEveningInSydney,
                                       in: try context.fetch(FetchDescriptor<ActivityLog>())), true)
    }
}
