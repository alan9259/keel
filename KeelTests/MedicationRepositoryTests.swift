import XCTest
import SwiftData
@testable import Keel

/// Medication logging against a real (in-memory) SwiftData store: whole-day vs
/// per-slot ticks, un-ticking, and auto-log idempotency. These are the writes
/// behind the home Medicines log and the reminder skip logic.
@MainActor
final class MedicationRepositoryTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!
    private var repo: MedicationRepository!

    override func setUpWithError() throws {
        container = KeelSchema.makeInMemoryContainer()
        context = container.mainContext
        repo = MedicationRepository(context: context, ownerID: { "test-owner" })
    }

    override func tearDownWithError() throws {
        container = nil; context = nil; repo = nil
    }

    private func makeMed(hour: Int? = 8, autoLog: Bool = false) -> Medication {
        let slot = DoseSlot(weekdays: Set(1...7), hour: hour)
        let sched = DoseSchedule(kind: .weekly, slots: [slot])
        let med = Medication(name: "Test", dosage: "1", timing: "t", autoLogDoses: autoLog,
                             schedule: sched, ownerID: "test-owner", syncStatus: .synced)
        context.insert(med)
        try? context.save()
        return med
    }

    // MARK: stop / reactivate

    func testStopRecordsDateAndKeepsRecord_reactivateClearsIt() {
        let med = makeMed()
        XCTAssertTrue(med.isActive)

        // Mark stopped with a date she entered.
        var draft = TreatmentDraft(med)
        draft.isActive = false
        draft.stoppedAt = Date(timeIntervalSince1970: 1_700_000_000)
        repo.update(med, with: draft)

        XCTAssertFalse(med.isActive)
        XCTAssertEqual(med.stoppedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertNil(med.deletedAt, "stopping keeps the record, it is not a delete")
        XCTAssertFalse(repo.active().contains { $0.id == med.id })
        XCTAssertTrue(repo.stoppedTreatments().contains { $0.id == med.id })

        // Reactivating clears the stop date and returns it to the active list.
        var back = TreatmentDraft(med)
        back.isActive = true
        repo.update(med, with: back)
        XCTAssertTrue(med.isActive)
        XCTAssertNil(med.stoppedAt)
        XCTAssertTrue(repo.active().contains { $0.id == med.id })
        XCTAssertFalse(repo.stoppedTreatments().contains { $0.id == med.id })
    }

    func testStoppingWithoutADateLeavesItBlank() {
        // Product-alignment item 1: never substitute a system timestamp for a date she
        // didn't enter. Stopping with no date must leave stoppedAt nil.
        let med = makeMed()
        var draft = TreatmentDraft(med)
        draft.isActive = false
        draft.stoppedAt = nil
        repo.update(med, with: draft)
        XCTAssertFalse(med.isActive)
        XCTAssertNil(med.stoppedAt, "no date entered means the stop date stays blank")
    }

    // MARK: whole-day (nil slot) tick

    func testWholeDayTickAndRead() {
        let med = makeMed()
        XCTAssertFalse(repo.isTaken(med, on: .now, slot: nil))
        repo.setTaken(med, on: .now, slot: nil, taken: true)
        XCTAssertTrue(repo.isTaken(med, on: .now, slot: nil))
    }

    func testUntickRemovesLog() {
        let med = makeMed()
        repo.setTaken(med, on: .now, slot: nil, taken: true)
        repo.setTaken(med, on: .now, slot: nil, taken: false)
        XCTAssertFalse(repo.isTaken(med, on: .now, slot: nil))
    }

    func testTickIsPerDay() {
        let med = makeMed()
        let today = Date.now
        let yesterday = today.addingTimeInterval(-86_400)
        repo.setTaken(med, on: today, slot: nil, taken: true)
        XCTAssertTrue(repo.isTaken(med, on: today, slot: nil))
        XCTAssertFalse(repo.isTaken(med, on: yesterday, slot: nil))
    }

    func testClearTakenWipesEverySlotForTheDay() {
        let med = makeMed()
        repo.setTaken(med, on: .now, slot: "slot-a", taken: true)
        repo.setTaken(med, on: .now, slot: "slot-b", taken: true)
        repo.clearTaken(med, on: .now)
        XCTAssertFalse(repo.isTaken(med, on: .now, slot: "slot-a"))
        XCTAssertFalse(repo.isTaken(med, on: .now, slot: "slot-b"))
    }

    // MARK: auto-log

    func testAutoLogLogsADuePastDoseOnce() {
        // Dose at 01:00; "now" at 10:00 → its time has passed today.
        _ = makeMed(hour: 1, autoLog: true)
        let cal = Calendar.current
        let now = cal.date(bySettingHour: 10, minute: 0, second: 0, of: .now)!

        let first = repo.autoLogTodaysDueDoses(now: now)
        XCTAssertEqual(first.count, 1, "one due dose should auto-log")

        // Idempotent: a second run (e.g. app reopened) logs nothing new.
        let second = repo.autoLogTodaysDueDoses(now: now)
        XCTAssertEqual(second.count, 0, "already-logged dose must not double-log")
    }

    /// A dose she unticked today stays unticked: coming back to Keel used to tick it again (found
    /// by the sixth P3c review, 1 Jan 2027).
    func testAutoLogLeavesADoseSheUntickedUnticked() {
        let med = makeMed(hour: 1, autoLog: true)
        let now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: .now)!
        let logged = repo.autoLogTodaysDueDoses(now: now)
        XCTAssertEqual(logged.count, 1)
        repo.setTaken(med, on: now, slot: logged[0].slot, taken: false)   // she unticks it
        XCTAssertEqual(repo.autoLogTodaysDueDoses(now: now).count, 0, "back in Keel: it stays unticked")
        XCTAssertFalse(repo.isTaken(med, on: now, slot: logged[0].slot))
        repo.setTaken(med, on: now, slot: logged[0].slot, taken: true)    // she can still tick it herself
        XCTAssertTrue(repo.isTaken(med, on: now, slot: logged[0].slot))
    }

    /// An auto-logged dose is stamped with when it came due, not when the phone noticed, so her
    /// later untick wins on every phone (seventh review).
    func testAnAutoLoggedDoseIsStampedWithItsDueTime() {
        let med = makeMed(hour: 1, autoLog: true)
        let cal = Calendar.current
        let now = cal.date(bySettingHour: 10, minute: 0, second: 0, of: .now)!
        let logged = repo.autoLogTodaysDueDoses(now: now)
        let key = NaturalKeys.medicationLogID(medicationID: med.id, day: NaturalKeys.dayKey(now), slot: logged[0].slot)
        let row = try! XCTUnwrap(NaturalKeys.medicationLog(key, in: context))
        XCTAssertEqual(row.updatedAt, cal.date(bySettingHour: 1, minute: 0, second: 0, of: now))
    }

    /// An untick today holds whatever follows: an edit to the medicine, a removal time before the
    /// dose's due time (a phone's clock behind, a time zone). Rules that revived it kept undoing her
    /// untick (seventh to ninth reviews).
    func testAnUntickTodayHoldsWhateverFollows() throws {
        let med = makeMed(hour: 1, autoLog: true)
        let cal = Calendar.current
        let now = cal.date(bySettingHour: 10, minute: 0, second: 0, of: .now)!
        let logged = repo.autoLogTodaysDueDoses(now: now)
        repo.setTaken(med, on: now, slot: logged[0].slot, taken: false)
        let key = NaturalKeys.medicationLogID(medicationID: med.id, day: NaturalKeys.dayKey(now), slot: logged[0].slot)
        NaturalKeys.medicationLog(key, in: context)?.deletedAt = cal.date(bySettingHour: 0, minute: 30, second: 0, of: now)
        med.updatedAt = cal.date(bySettingHour: 0, minute: 45, second: 0, of: now)!   // edited after her untick
        XCTAssertEqual(repo.autoLogTodaysDueDoses(now: now).count, 0)
        XCTAssertTrue(repo.untickedToday(med, on: now, slot: try XCTUnwrap(logged[0].slot)), "and its reminder today says nothing of recording it")
    }

    /// The due time when the clocks skip or repeat an hour (Sydney): a dose at 02:30 is due when
    /// they jump forward (03:00), and at the first 02:30 when they fall back. Android reckons the same.
    func testADoseInASkippedOrRepeatedHour() throws {
        let zoneBefore = NSTimeZone.default
        defer { NSTimeZone.default = zoneBefore }
        NSTimeZone.default = TimeZone(identifier: "Australia/Sydney")!
        for (now, due) in [(Date(timeIntervalSince1970: 1_791_043_500), Date(timeIntervalSince1970: 1_791_043_200)),   // 4 Oct 2026 03:05 AEDT, due 03:00 AEDT
                           (Date(timeIntervalSince1970: 1_775_320_800), Date(timeIntervalSince1970: 1_775_316_600))] { // 5 Apr 2026 02:40 AEST, due 02:30 AEDT
            let med = makeMed(hour: 2, autoLog: true)
            med.schedule = DoseSchedule(kind: .weekly, slots: [DoseSlot(weekdays: Set(1...7), hour: 2, minute: 30)])
            let logged = repo.autoLogTodaysDueDoses(now: now).filter { $0.medID == med.id }
            XCTAssertEqual(logged.count, 1)
            let key = NaturalKeys.medicationLogID(medicationID: med.id, day: NaturalKeys.dayKey(now), slot: logged[0].slot)
            XCTAssertEqual(try XCTUnwrap(NaturalKeys.medicationLog(key, in: context)).updatedAt, due)
        }
    }

    /// The eighth review's finding: flying west the same day made an untick she made after the dose
    /// came due look like one before it, and the dose came back ticked (on every phone).
    func testFlyingWestTheSameDayKeepsHerUntick() throws {
        let zoneBefore = NSTimeZone.default
        defer { NSTimeZone.default = zoneBefore }
        NSTimeZone.default = TimeZone(identifier: "Australia/Sydney")!
        let med = makeMed(hour: 9, autoLog: true)
        med.updatedAt = Date(timeIntervalSince1970: 1_798_747_200)        // 31 Dec 2026 20:00Z
        let inSydney = Date(timeIntervalSince1970: 1_798_755_000)         // 1 Jan 2027 09:10 AEDT
        let logged = repo.autoLogTodaysDueDoses(now: inSydney)
        XCTAssertEqual(logged.count, 1)
        repo.setTaken(med, on: inSydney, slot: logged[0].slot, taken: false)
        let key = NaturalKeys.medicationLogID(medicationID: med.id, day: NaturalKeys.dayKey(inSydney), slot: logged[0].slot)
        let removed = try XCTUnwrap(NaturalKeys.medicationLog(key, in: context))
        removed.deletedAt = Date(timeIntervalSince1970: 1_798_756_200)   // 09:30 AEDT, after it came due
        removed.updatedAt = removed.deletedAt!
        med.updatedAt = Date(timeIntervalSince1970: 1_798_758_000)        // 10:00 AEDT: an edit since (the ninth review)
        NSTimeZone.default = TimeZone(identifier: "Australia/Perth")!
        let inPerth = Date(timeIntervalSince1970: 1_798_779_600)          // 1 Jan 2027 13:00 AWST
        XCTAssertEqual(NaturalKeys.dayKey(inPerth), NaturalKeys.dayKey(inSydney), "the same day")
        XCTAssertEqual(repo.autoLogTodaysDueDoses(now: inPerth).count, 0, "her untick stays")
    }

    /// The reminder plan carries today's unticked doses to the scheduler, so today's reminder for
    /// one is the plain one (the tenth review found the wiring untested).
    func testTheReminderPlanCarriesTodaysUntickedDoses() throws {
        let med = makeMed(hour: 1, autoLog: true)
        let now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: .now)!
        let slot = try XCTUnwrap(repo.autoLogTodaysDueDoses(now: now).first?.slot)
        XCTAssertEqual(AppEnvironment.reminderPlans(for: [med], medications: repo, today: now).first?.untickedSlots, [])
        repo.setTaken(med, on: now, slot: slot, taken: false)   // she unticks it
        let plan = try XCTUnwrap(AppEnvironment.reminderPlans(for: [med], medications: repo, today: now).first)
        XCTAssertEqual(plan.untickedSlots, [slot])
        XCTAssertTrue(plan.loggedSlots.isEmpty)
    }

    func testAutoLogSkipsAFutureDoseToday() {
        // Dose at 23:00; "now" at 10:00 → not due yet today, so nothing is logged.
        // (Regression: a `[String?]` compactMap kept the ternary's nil as an
        // element, wrongly whole-day-logging a still-future dose.)
        _ = makeMed(hour: 23, autoLog: true)
        let cal = Calendar.current
        let now = cal.date(bySettingHour: 10, minute: 0, second: 0, of: .now)!
        XCTAssertEqual(repo.autoLogTodaysDueDoses(now: now).count, 0)
    }

    func testAutoLogUntimedDoseLogsBySlotAsSoonAsDue() {
        // A dose with no set time is due as soon as the day is; auto-log logs it by
        // its slot id (not a whole-day nil).
        let slot = DoseSlot(weekdays: Set(1...7), hour: nil)
        let med = Medication(name: "Untimed", dosage: "1", timing: "t", autoLogDoses: true,
                             schedule: DoseSchedule(kind: .weekly, slots: [slot]),
                             ownerID: "test-owner", syncStatus: .synced)
        context.insert(med); try? context.save()
        let logged = repo.autoLogTodaysDueDoses(now: .now)
        XCTAssertEqual(logged.count, 1)
        XCTAssertEqual(logged.first?.slot, slot.id.uuidString)
    }

    func testAutoLogSkipsDayTheMedIsNotDue() {
        // Weekly med due only on the weekday OPPOSITE today → not due → log nothing.
        let cal = Calendar.current
        let today = cal.component(.weekday, from: .now)          // 1...7
        let notToday = today == 1 ? 2 : 1                        // a different weekday
        let slot = DoseSlot(weekdays: [notToday], hour: 1)       // 1am, but wrong day
        let med = Medication(name: "OtherDay", dosage: "1", timing: "t", autoLogDoses: true,
                             schedule: DoseSchedule(kind: .weekly, slots: [slot]),
                             ownerID: "test-owner", syncStatus: .synced)
        context.insert(med); try? context.save()
        let now = cal.date(bySettingHour: 10, minute: 0, second: 0, of: .now)!
        XCTAssertEqual(repo.autoLogTodaysDueDoses(now: now).count, 0)
    }

    func testAutoLogIgnoresMedsWithoutAutoLog() {
        _ = makeMed(hour: 1, autoLog: false)
        let cal = Calendar.current
        let now = cal.date(bySettingHour: 10, minute: 0, second: 0, of: .now)!
        XCTAssertEqual(repo.autoLogTodaysDueDoses(now: now).count, 0)
    }
}
