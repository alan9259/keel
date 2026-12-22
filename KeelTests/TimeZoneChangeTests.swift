import XCTest
import SwiftData
@testable import Keel

/// When her phone's time zone changes while she uses Keel (plan P1e, R6). A dose, a period day and
/// an activity keep the day she logged them for. Their dates are where those days start on the
/// phone, so once the app has moved them (`EntryDays.keepOnTheirDays`: at launch, when she comes
/// back to the app, and when the zone changes while it's open), each reads on its day again.
///
/// Found in P1h (21 Dec 2026), changed in P1e with the owner's agreement: until then, after flying
/// west (Sydney to Perth) each read as the day before, auto-log logged that day's dose again, and
/// her sleep entry, looked up at the exact start of the day, showed on no day. A check-in is stored
/// at its exact time and shows on the day it falls on where the phone is (`DayFixtureTests`).
@MainActor
final class TimeZoneChangeTests: XCTestCase {

    private var zoneBefore: TimeZone!
    private var context: ModelContext!

    override func setUp() {
        super.setUp()
        zoneBefore = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Australia/Sydney")!
        context = TestStore.makeContext()
    }

    override func tearDown() {
        NSTimeZone.default = zoneBefore
        super.tearDown()
    }

    private func moveTo(_ zone: String) { NSTimeZone.default = TimeZone(identifier: zone)! }
    private func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// Fly to Perth; the app then moves her entries, as it does on the time zone change.
    private func flyToPerth() throws {
        moveTo("Australia/Perth")
        try EntryDays.keepOnTheirDays(in: context)
        try context.save()
    }

    /// 10 am on Monday 5 Oct 2026 in Sydney (daylight saving, +11).
    private var mondayInSydney: Date { at("2026-10-04T23:00:00Z") }
    /// 10 am on Monday in Perth (+8), after the flight.
    private var mondayInPerth: Date { at("2026-10-05T02:00:00Z") }
    /// 10 am on Sunday in Perth.
    private var sundayInPerth: Date { at("2026-10-04T02:00:00Z") }

    private func medicine(autoLog: Bool = false, in context: ModelContext? = nil) throws -> Medication {
        let context = context ?? self.context!
        let med = Medication(name: "Estradiol gel", dosage: "2 pumps", timing: "", autoLogDoses: autoLog,
                             schedule: DoseSchedule(kind: .weekly, slots: [DoseSlot(weekdays: Set(1...7), hour: nil)]),
                             ownerID: "test-owner")
        context.insert(med)
        try context.save()
        return med
    }

    func testADoseStaysOnItsDayAfterFlyingWest() throws {
        let repo = MedicationRepository(context: context, ownerID: { "test-owner" })
        let med = try medicine()
        repo.setTaken(med, on: mondayInSydney, taken: true)

        // Until the app moves it, its Sydney midnight is Sunday evening in Perth.
        moveTo("Australia/Perth")
        XCTAssertTrue(repo.isTaken(med, on: sundayInPerth))

        try flyToPerth()
        XCTAssertTrue(repo.isTaken(med, on: mondayInPerth))
        XCTAssertFalse(repo.isTaken(med, on: sundayInPerth))
    }

    /// Regression: the Monday dose auto-logged in Sydney read as Sunday's in Perth, so opening
    /// Keel there on Monday logged Monday's dose again.
    func testAutoLogDoesntLogTheDayAgainAfterFlyingWest() throws {
        let repo = MedicationRepository(context: context, ownerID: { "test-owner" })
        _ = try medicine(autoLog: true)
        XCTAssertEqual(repo.autoLogTodaysDueDoses(now: mondayInSydney).count, 1)

        try flyToPerth()
        XCTAssertEqual(repo.autoLogTodaysDueDoses(now: mondayInPerth).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<MedicationLog>()).filter { $0.deletedAt == nil }.map(\.day), ["2026-10-05"])
    }

    func testAPeriodDayStaysOnItsDayAfterFlyingWest() throws {
        let cycle = CycleRepository(context: context, ownerID: TestStore.ownerID)
        cycle.togglePeriodDay(mondayInSydney.startOfDay)

        try flyToPerth()
        XCTAssertTrue(cycle.isPeriodDay(mondayInPerth))
        XCTAssertFalse(cycle.isPeriodDay(sundayInPerth))
    }

    func testAnEatingAnswerStaysOnItsDayAfterFlyingWest() throws {
        EatingLog.set(true, for: "eat.protein", on: mondayInSydney, ownerID: "test-owner", in: context)
        try context.save()

        try flyToPerth()
        let logs = try context.fetch(FetchDescriptor<ActivityLog>())
        XCTAssertEqual(EatingLog.state(for: "eat.protein", on: mondayInPerth, in: logs), true)
        XCTAssertNil(EatingLog.state(for: "eat.protein", on: sundayInPerth, in: logs))
    }

    /// Regression: the check-in reads her sleep entry at the exact start of the day, so after a
    /// flight either way it showed on no day.
    func testHerSleepEntryStaysOnItsNightAfterFlyingWestAndSavingAgainUpdatesIt() throws {
        ActivityLogs.saveManualSleep(7.5, on: mondayInSydney, ownerID: "test-owner", in: context)

        try flyToPerth()
        let monday = mondayInPerth.startOfDay
        let sleep = FetchDescriptor<ActivityLog>(predicate: #Predicate { $0.activityID == "sleep" && $0.date == monday && $0.deletedAt == nil })
        XCTAssertEqual(try context.fetch(sleep).map(\.amount), [7.5])   // as CheckInModal reads it
        ActivityLogs.saveManualSleep(6, on: mondayInPerth, ownerID: "test-owner", in: context)
        XCTAssertEqual(try context.fetch(FetchDescriptor<ActivityLog>()).map(\.amount), [6])
    }

    /// Flying east, the start of her Perth day falls inside the same Sydney day, and the app moves
    /// it to the start of Monday in Sydney.
    func testEverythingStaysOnItsDayAfterFlyingEast() throws {
        moveTo("Australia/Perth")
        let repo = MedicationRepository(context: context, ownerID: { "test-owner" })
        let cycle = CycleRepository(context: context, ownerID: TestStore.ownerID)
        let med = try medicine()
        repo.setTaken(med, on: mondayInPerth, taken: true)
        cycle.togglePeriodDay(mondayInPerth.startOfDay)
        EatingLog.set(true, for: "eat.protein", on: mondayInPerth, ownerID: "test-owner", in: context)
        try context.save()

        moveTo("Australia/Sydney")
        try EntryDays.keepOnTheirDays(in: context)
        let mondayEveningInSydney = at("2026-10-05T07:00:00Z")
        XCTAssertTrue(repo.isTaken(med, on: mondayEveningInSydney))
        XCTAssertTrue(cycle.isPeriodDay(mondayEveningInSydney))
        XCTAssertEqual(EatingLog.state(for: "eat.protein", on: mondayEveningInSydney,
                                       in: try context.fetch(FetchDescriptor<ActivityLog>())), true)
        XCTAssertEqual(Set(try context.fetch(FetchDescriptor<MedicationLog>()).map(\.date)), [at("2026-10-04T13:00:00Z")])
    }

    /// Moving them changes no record's `updatedAt` or sync status (her entry is unchanged), and
    /// running it again changes nothing.
    func testMovingEntriesIsntAnEditAndRunningAgainChangesNothing() throws {
        let repo = MedicationRepository(context: context, ownerID: { "test-owner" })
        let med = try medicine()
        repo.setTaken(med, on: mondayInSydney, taken: true)
        let dose = try XCTUnwrap(try context.fetch(FetchDescriptor<MedicationLog>()).first)
        dose.syncStatus = .synced
        try context.save()
        let updatedAt = dose.updatedAt

        try flyToPerth()
        XCTAssertEqual(dose.updatedAt, updatedAt)
        XCTAssertEqual(dose.syncStatus, .synced)
        XCTAssertFalse(try EntryDays.keepOnTheirDays(in: context))
        XCTAssertFalse(context.hasChanges)
    }

    // MARK: The app's triggers

    /// The phone's time zone changes while Keel is open: the app moves her entries straight away.
    func testTheAppMovesEntriesWhenTheTimeZoneChangesWhileItsOpen() throws {
        let env = AppEnvironment(container: KeelSchema.makeInMemoryContainer(), provider: NoopSyncProvider())
        env.keepEntriesOnTheirDays()   // as at launch
        let med = try medicine(in: env.context)
        env.medications.setTaken(med, on: mondayInSydney, taken: true)

        moveTo("Australia/Perth")
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(env.medications.isTaken(med, on: mondayInPerth))
        XCTAssertFalse(env.medications.isTaken(med, on: sundayInPerth))
    }

    /// She comes back to the app in another zone (it changed while Keel was in the background).
    func testComingBackToTheAppInAnotherZoneMovesEntries() throws {
        let env = AppEnvironment(container: KeelSchema.makeInMemoryContainer(), provider: NoopSyncProvider())
        env.keepEntriesOnTheirDays()
        let cycle = env.cycle
        cycle.togglePeriodDay(mondayInSydney.startOfDay)

        moveTo("Australia/Perth")
        env.keepEntriesOnTheirDays()   // scenePhase .active
        XCTAssertTrue(cycle.isPeriodDay(mondayInPerth))
        XCTAssertFalse(cycle.isPeriodDay(sundayInPerth))
    }

    /// Launching in another zone: bootstrap moves them before auto-log looks for today's doses.
    func testLaunchingInAnotherZoneMovesEntriesBeforeAutoLog() throws {
        let container = KeelSchema.makeInMemoryContainer()
        let med = try medicine(autoLog: true, in: container.mainContext)
        XCTAssertEqual(MedicationRepository(context: container.mainContext, ownerID: { "test-owner" })
            .autoLogTodaysDueDoses(now: mondayInSydney).count, 1)

        moveTo("Australia/Perth")
        let env = AppEnvironment(container: container, provider: NoopSyncProvider())
        env.bootstrap()
        let slot = med.schedule.slots.first?.id.uuidString
        XCTAssertTrue(env.medications.isTaken(med, on: mondayInPerth, slot: slot))
        // (Bootstrap auto-logs the real today too, which isn't Monday.)
        XCTAssertEqual(try env.context.fetch(FetchDescriptor<MedicationLog>()).filter { $0.day == "2026-10-05" }.count, 1)
    }
}
