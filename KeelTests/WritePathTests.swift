import XCTest
import SwiftData
@testable import Keel

/// Every write to her entries reaches the next sync (docs/supabase-migration-plan.md, P1g, finding
/// R10). For each record that syncs (§3), every repository write leaves the row pending upload with
/// a newer `updatedAt`, and every delete leaves a tombstone (the row stays, with `deletedAt`), so
/// her other phones hear about it. Each test starts from rows as they'd be after an upload: synced,
/// last changed long ago.
@MainActor
final class WritePathTests: XCTestCase {

    private var context: ModelContext!
    private let owner: OwnerIDProvider = { "test-owner" }
    /// When the rows were last uploaded, in each test's story.
    private let uploaded = Date(timeIntervalSince1970: 1_767_225_600) // 1 Jan 2026

    override func setUp() {
        super.setUp()
        context = TestStore.makeContext()
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "keel.symptomCatalogVersion")   // syncBuiltIns sets it
        super.tearDown()
    }

    /// The rows as if uploaded: synced, unchanged since `uploaded`.
    private func settle(_ rows: [any Syncable]) throws {
        for row in rows {
            row.updatedAt = uploaded
            row.syncStatus = .synced
        }
        try context.save()
    }

    private func settleEverything() throws {
        var rows: [any Syncable] = []
        rows += try context.fetch(FetchDescriptor<UserProfile>()) as [any Syncable]
        rows += try context.fetch(FetchDescriptor<CheckIn>()) as [any Syncable]
        rows += try context.fetch(FetchDescriptor<CheckInSymptom>()) as [any Syncable]
        rows += try context.fetch(FetchDescriptor<Symptom>()) as [any Syncable]
        rows += try context.fetch(FetchDescriptor<SymptomChoice>()) as [any Syncable]
        rows += try context.fetch(FetchDescriptor<CycleEntry>()) as [any Syncable]
        rows += try context.fetch(FetchDescriptor<Medication>()) as [any Syncable]
        rows += try context.fetch(FetchDescriptor<MedicationLog>()) as [any Syncable]
        rows += try context.fetch(FetchDescriptor<ActivityLog>()) as [any Syncable]
        try settle(rows)
    }

    /// Pending upload with a newer `updatedAt`.
    private func assertMarked(_ row: (any Syncable)?, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let row else { return XCTFail("\(message): no row", file: file, line: line) }
        XCTAssertEqual(row.syncStatus, .pendingUpload, message, file: file, line: line)
        XCTAssertGreaterThan(row.updatedAt, uploaded, message, file: file, line: line)
    }

    /// Still there, removed, pending upload with a newer `updatedAt`.
    private func assertTombstone(_ row: (any Syncable)?, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        assertMarked(row, message, file: file, line: line)
        XCTAssertNotNil(row?.deletedAt, "\(message): not a tombstone", file: file, line: line)
    }

    private var today: Date { Date().startOfDay }

    // MARK: R10, the two writes that missed the sync (they failed before P1g)

    /// Regression: changing an amount on Activities set it without `touch()`, so the edit kept its
    /// old `updatedAt` and its synced status and would never have uploaded.
    func testEditingAnAmountOnActivitiesMarksItForUpload() throws {
        ActivityLogs.setAmount(3, for: "water", on: today, ownerID: "test-owner", in: context)
        try settleEverything()

        ActivityLogs.setAmount(4, for: "water", on: today, ownerID: "test-owner", in: context)
        let water = ActivityLogs.row("water", on: today, in: context)
        XCTAssertEqual(water?.amount, 4)
        assertMarked(water, "the edited amount")
    }

    /// Regression: clearing an eating answer deleted the row, so her other phones would never have
    /// heard it was cleared. Now it's a tombstone, and the day still reads as not answered.
    func testClearingAnEatingAnswerLeavesATombstone() throws {
        EatingLog.set(true, for: "eat.protein", on: today, ownerID: "test-owner", in: context)
        try settleEverything()

        EatingLog.set(nil, for: "eat.protein", on: today, ownerID: "test-owner", in: context)
        let rows = try context.fetch(FetchDescriptor<ActivityLog>())
        XCTAssertEqual(rows.count, 1)
        assertTombstone(rows.first, "the cleared answer")
        XCTAssertNil(EatingLog.state(for: "eat.protein", on: today, in: rows))

        // Answering again brings the same record back.
        EatingLog.set(false, for: "eat.protein", on: today, ownerID: "test-owner", in: context)
        let again = try context.fetch(FetchDescriptor<ActivityLog>())
        XCTAssertEqual(again.map(\.id), rows.map(\.id))
        XCTAssertEqual(EatingLog.state(for: "eat.protein", on: today, in: again), false)
    }

    // MARK: L2, every repository write, record by record

    func testHerProfile() throws {
        let users = UserRepository(context: context, ownerID: owner)
        users.upsertProfile(firstName: "Mischa", email: nil, appleUserID: nil)
        let writes: [(String, () -> Void)] = [
            ("upsertProfile", { users.upsertProfile(firstName: "Mischa", email: "m@example.com", appleUserID: nil) }),
            ("updateBasicInfo", { _ = users.updateBasicInfo(firstName: "Mischa", lastName: "R", birthYear: 1977, mobile: nil, email: nil) }),
            ("setPathway", { users.setPathway(.medical) }),
            ("setPeriodsNotApplicableReason", { users.setPeriodsNotApplicableReason("menopause") }),
            ("setHysterectomy", { users.setHysterectomy(.yesOvariesKept, year: 2015) }),
        ]
        for (name, write) in writes {
            try settleEverything()
            write()
            assertMarked(users.currentProfile(), name)
        }
    }

    func testCheckInsAndTheirSymptoms() throws {
        let symptoms = SymptomRepository(context: context, ownerID: owner)
        let checkIns = CheckInRepository(context: context, ownerID: owner)
        let flushes = symptoms.findOrCreateCustom(name: "Flushes at work", category: .body)
        let aches = symptoms.findOrCreateCustom(name: "Knee ache", category: .aches)
        let entry = checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [(flushes, 2), (aches, 1)], date: .now)
        assertMarked(entry, "create")
        func link(_ s: Symptom) -> CheckInSymptom? { entry.symptomLinks?.first { $0.symptom?.id == s.id } }

        try settleEverything()
        checkIns.update(entry, mood: .good, energy: 70, notes: "better", symptoms: [(flushes, 3)])
        assertMarked(entry, "update")
        assertMarked(link(flushes), "update: a severity changed")
        assertTombstone(link(aches), "update: a symptom taken off")

        try settleEverything()
        checkIns.setAlcohol(entry, count: 2)
        assertMarked(entry, "setAlcohol")

        try settleEverything()
        checkIns.delete(entry)
        assertTombstone(entry, "delete")
        assertTombstone(link(flushes), "delete: its links")
    }

    func testHerSymptomsAndChipChoices() throws {
        let symptoms = SymptomRepository(context: context, ownerID: owner)
        symptoms.syncBuiltIns()
        let mine = symptoms.findOrCreateCustom(name: "Restless arms", category: .body)
        assertMarked(mine, "findOrCreateCustom")
        let writes: [(String, () -> Void)] = [
            ("move", { symptoms.move(mine, toCategoryRaw: SymptomCategory.sleep.rawValue) }),
            ("rename", { symptoms.rename(mine, to: "Restless arms at night") }),
            ("remove", { symptoms.remove(mine) }),
        ]
        for (name, write) in writes {
            try settleEverything()
            write()
            assertMarked(mine, name)
        }
        // A built-in is reference data: her choice about it is its own record (P1b).
        let builtIn = try XCTUnwrap(symptoms.allActive().first { !$0.isCustom })
        symptoms.move(builtIn, toCategoryRaw: SymptomCategory.aches.rawValue)
        try settleEverything()
        symptoms.remove(builtIn)
        assertMarked(try context.fetch(FetchDescriptor<SymptomChoice>()).first { $0.id == builtIn.id }, "remove a built-in: her choice")
        // A built-in's name is its catalog key: renaming one changes nothing.
        let name = builtIn.name
        symptoms.rename(builtIn, to: "Something else")
        XCTAssertEqual(builtIn.name, name)
    }

    func testPeriodDays() throws {
        let cycle = CycleRepository(context: context, ownerID: owner)
        cycle.setFlow(.light, on: today)
        let entry = try XCTUnwrap(try context.fetch(FetchDescriptor<CycleEntry>()).first)
        try settleEverything()
        cycle.setFlow(.heavy, on: today)
        assertMarked(entry, "setFlow, another level")
        try settleEverything()
        cycle.setFlow(nil, on: today)
        assertTombstone(entry, "setFlow(nil)")
        try settleEverything()
        cycle.togglePeriodDay(today)
        assertMarked(entry, "togglePeriodDay back on (the same record)")
        XCTAssertNil(entry.deletedAt)
        try settleEverything()
        cycle.togglePeriodDay(today)
        assertTombstone(entry, "togglePeriodDay off")
    }

    func testMedicinesAndDoses() throws {
        let meds = MedicationRepository(context: context, ownerID: owner)
        let med = meds.add(name: "Estradiol gel", dosage: "2 pumps", timing: "", method: nil)
        assertMarked(med, "add")
        let writes: [(String, () -> Void)] = [
            ("update", { var draft = TreatmentDraft(med); draft.note = "with breakfast"; meds.update(med, with: draft) }),
            ("setTracked", { meds.setTracked(med, false) }),
            ("setAutoLog", { meds.setAutoLog(med, true) }),
        ]
        for (name, write) in writes {
            try settleEverything()
            write()
            assertMarked(med, name)
        }

        meds.setTaken(med, on: today, taken: true)
        let dose = try XCTUnwrap(try context.fetch(FetchDescriptor<MedicationLog>()).first)
        try settleEverything()
        meds.setTaken(med, on: today, taken: false)
        assertTombstone(dose, "setTaken(false)")
        try settleEverything()
        meds.setTaken(med, on: today, taken: true)
        assertMarked(dose, "setTaken(true) again (the same record)")
        XCTAssertNil(dose.deletedAt)
        try settleEverything()
        meds.clearTaken(med, on: today)
        assertTombstone(dose, "clearTaken")

        try settleEverything()
        meds.archive(med)
        assertTombstone(med, "archive")
    }

    func testActivities() throws {
        ActivityLogs.saveManualSleep(7, on: today, ownerID: "test-owner", in: context)
        let sleep = try XCTUnwrap(ActivityLogs.row("sleep", on: today, in: context))
        try settleEverything()
        ActivityLogs.saveManualSleep(6.5, on: today, ownerID: "test-owner", in: context)
        assertMarked(sleep, "saveManualSleep, another amount")
        try settleEverything()
        ActivityLogs.saveManualSleep(nil, on: today, ownerID: "test-owner", in: context)
        assertTombstone(sleep, "saveManualSleep(nil)")
        try settleEverything()
        ActivityLogs.setAmount(5, for: "sleep", on: today, ownerID: "test-owner", in: context)
        assertMarked(sleep, "setAmount brings it back (the same record)")
        XCTAssertNil(sleep.deletedAt)

        EatingLog.set(true, for: "eat.veg", on: today, ownerID: "test-owner", in: context)
        let veg = try XCTUnwrap(try context.fetch(FetchDescriptor<ActivityLog>()).first { $0.activityID == "eat.veg" })
        try settleEverything()
        EatingLog.set(false, for: "eat.veg", on: today, ownerID: "test-owner", in: context)
        assertMarked(veg, "EatingLog.set, another answer")
    }
}
