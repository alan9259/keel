import XCTest
import SwiftData
@testable import Keel

/// Per-day records (docs/supabase-migration-plan.md, P1c, finding R4): a dose, an activity and a
/// period day have one record per day, so their id comes from that key. Builds up to 1.0.1 gave each
/// a random id, so two phones logging the same dose made two records; and a store can already hold
/// two for one key. `fixtures/sync/natural-keys.json` (written by Python's `uuid5`) is checked by
/// the Android suite too.
@MainActor
final class NaturalKeyTests: XCTestCase {

    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()   // repo root

    // MARK: The shared fixture

    private struct Fixture: Decodable {
        struct Dose: Decodable { let medicationID: UUID; let day: String; let slot: String?; let id: UUID }
        struct Activity: Decodable { let activityID: String; let day: String; let id: UUID }
        struct Cycle: Decodable { let type: String; let day: String; let id: UUID }
        struct Profile: Decodable { let key: String; let id: UUID }
        struct HealthSampleKey: Decodable { let typeID: String; let day: String; let platform: String; let id: UUID }
        struct HealthActivityKey: Decodable { let activityID: String; let day: String; let platform: String; let id: UUID }
        struct HealthFlowKey: Decodable { let day: String; let platform: String; let id: UUID }
        let namespace: UUID
        let medicationLogs: [Dose]
        let activityLogs: [Activity]
        let cycleEntries: [Cycle]
        let profile: Profile
        let healthSamples: [HealthSampleKey]
        let healthActivitySamples: [HealthActivityKey]
        let healthFlowSamples: [HealthFlowKey]
    }

    func testEveryIDMatchesTheSharedFixture() throws {
        let data = try Data(contentsOf: root.appendingPathComponent("fixtures/sync/natural-keys.json"))
        let f = try JSONDecoder().decode(Fixture.self, from: data)
        XCTAssertEqual(NaturalKeys.namespace, f.namespace)
        for d in f.medicationLogs {
            XCTAssertEqual(NaturalKeys.medicationLogID(medicationID: d.medicationID, day: d.day, slot: d.slot), d.id)
        }
        for a in f.activityLogs { XCTAssertEqual(NaturalKeys.activityLogID(activityID: a.activityID, day: a.day), a.id) }
        for c in f.cycleEntries { XCTAssertEqual(NaturalKeys.cycleEntryID(typeRaw: c.type, day: c.day), c.id) }
        XCTAssertEqual(f.profile.key, "user-profile")   // her profile (P1d, R12)
        XCTAssertEqual(NaturalKeys.profileID, f.profile.id)
        // Apple Health and Health Connect imports: one per measure, day and platform (P3a).
        for h in f.healthSamples {
            XCTAssertEqual(NaturalKeys.healthSampleID(typeID: h.typeID, day: h.day, platform: h.platform), h.id)
        }
        for h in f.healthActivitySamples {
            XCTAssertEqual(NaturalKeys.healthActivitySampleID(activityID: h.activityID, day: h.day, platform: h.platform), h.id)
        }
        for h in f.healthFlowSamples {
            XCTAssertEqual(NaturalKeys.healthFlowSampleID(day: h.day, platform: h.platform), h.id)
        }
        XCTAssertEqual(f.healthSamples.count, 3)
    }

    /// The day as the phone reads it: a Sydney midnight is that day in Sydney, the day before in Perth.
    func testTheDayIsTheCalendarDateInThePhonesZone() {
        let mondayInSydney = Date(timeIntervalSince1970: 1_791_118_800)   // 2026-10-04T13:00:00Z
        var sydney = Calendar(identifier: .gregorian); sydney.timeZone = TimeZone(identifier: "Australia/Sydney")!
        var perth = sydney; perth.timeZone = TimeZone(identifier: "Australia/Perth")!
        XCTAssertEqual(NaturalKeys.dayKey(mondayInSydney, calendar: sydney), "2026-10-05")
        XCTAssertEqual(NaturalKeys.dayKey(mondayInSydney, calendar: perth), "2026-10-04")
        XCTAssertEqual(NaturalKeys.dayKey(Date(timeIntervalSince1970: 1_767_916_800), calendar: sydney), "2026-01-09")
    }

    func testOnlyIDsMadeFromAKeyAreNameBased() {
        XCTAssertTrue(NameBasedUUID.isNameBased(NaturalKeys.activityLogID(activityID: "water", day: "2026-10-03")))
        XCTAssertTrue(NameBasedUUID.isNameBased(SymptomCatalog.builtInID(for: "Hot flushes")))
        XCTAssertFalse(NameBasedUUID.isNameBased(UUID()))
        XCTAssertFalse(NameBasedUUID.isNameBased(UUID(uuidString: "601DE000-0000-4000-8000-000000000060")!))
    }

    // MARK: Two phones

    /// Two phones with the same medicine (as sync gives them).
    private func twoPhones() -> [(context: ModelContext, med: Medication)] {
        let medID = UUID()
        return (0..<2).map { _ in
            let context = TestStore.makeContext()
            let slot = DoseSlot(weekdays: Set(1...7), hour: 8)
            let med = Medication(id: medID, name: "Estradiol gel", dosage: "2 pumps", timing: "8:00 am",
                                 schedule: DoseSchedule(kind: .weekly, slots: [slot]), ownerID: "test-owner")
            context.insert(med)
            try? context.save()
            return (context, med)
        }
    }

    private func ids<T: PersistentModel & Syncable>(_ type: T.Type, in context: ModelContext) -> [UUID] {
        ((try? context.fetch(FetchDescriptor<T>())) ?? []).map(\.id)
    }

    /// Fails on builds up to 1.0.1: each phone drew its own random id, so sync would keep two doses.
    func testTwoPhonesLoggingTheSameDoseGiveItTheSameID() throws {
        let phones = twoPhones()
        let slot = phones[0].med.schedule.slots[0].id.uuidString
        for phone in phones {
            MedicationRepository(context: phone.context, ownerID: { "test-owner" })
                .setTaken(phone.med, on: .now, slot: slot, taken: true)
        }
        let expected = NaturalKeys.medicationLogID(medicationID: phones[0].med.id,
                                                   day: NaturalKeys.dayKey(.now), slot: slot)
        XCTAssertEqual(ids(MedicationLog.self, in: phones[0].context), [expected])
        XCTAssertEqual(ids(MedicationLog.self, in: phones[1].context), [expected])
    }

    /// Fails on builds up to 1.0.1, as above.
    func testTwoPhonesLoggingTheSameActivityGiveItTheSameID() throws {
        let phones = twoPhones()
        for phone in phones {
            ActivityLogs.setAmount(3, for: "water", on: .now, ownerID: "test-owner", in: phone.context)
            ActivityLogs.saveManualSleep(7.5, on: .now, ownerID: "test-owner", in: phone.context)
            EatingLog.set(true, for: "eat.protein", on: .now, ownerID: "test-owner", in: phone.context)
        }
        let day = NaturalKeys.dayKey(.now)
        let expected = Set(["water", "sleep", "eat.protein"].map { NaturalKeys.activityLogID(activityID: $0, day: day) })
        XCTAssertEqual(Set(ids(ActivityLog.self, in: phones[0].context)), expected)
        XCTAssertEqual(Set(ids(ActivityLog.self, in: phones[1].context)), expected)
    }

    /// Fails on builds up to 1.0.1, as above.
    func testTwoPhonesLoggingTheSamePeriodDayGiveItTheSameID() throws {
        let phones = twoPhones()
        for phone in phones {
            let cycle = CycleRepository(context: phone.context, ownerID: { "test-owner" })
            cycle.togglePeriodDay(.now)
            cycle.setFlow(.heavy, on: Date.now.adding(days: -1))
        }
        let expected = Set([0, -1].map {
            NaturalKeys.cycleEntryID(typeRaw: CycleEntryType.periodStart.rawValue, day: NaturalKeys.dayKey(Date.now.adding(days: $0)))
        })
        XCTAssertEqual(Set(ids(CycleEntry.self, in: phones[0].context)), expected)
        XCTAssertEqual(Set(ids(CycleEntry.self, in: phones[1].context)), expected)
    }

    // MARK: One record per key on one phone

    /// Fails on builds up to 1.0.1: ticking again after unticking added a second record beside the
    /// removed one.
    func testTickingADoseAgainBringsBackTheSameRecord() throws {
        let (context, med) = twoPhones()[0]
        let repo = MedicationRepository(context: context, ownerID: { "test-owner" })
        repo.setTaken(med, on: .now, slot: nil, taken: true)
        repo.setTaken(med, on: .now, slot: nil, taken: false)
        repo.setTaken(med, on: .now, slot: nil, taken: true)
        let logs = try context.fetch(FetchDescriptor<MedicationLog>())
        XCTAssertEqual(logs.count, 1)
        XCTAssertNil(logs.first?.deletedAt)
        XCTAssertTrue(repo.isTaken(med, on: .now))
        XCTAssertEqual(logs.first?.syncStatus, .pendingUpload)
    }

    /// The same for her sleep (cleared, then entered again) and a period day (unmarked, then marked).
    func testClearingThenEnteringAgainKeepsOneRecord() throws {
        let (context, _) = twoPhones()[0]
        ActivityLogs.saveManualSleep(7, on: .now, ownerID: "test-owner", in: context)
        ActivityLogs.saveManualSleep(nil, on: .now, ownerID: "test-owner", in: context)
        ActivityLogs.saveManualSleep(6, on: .now, ownerID: "test-owner", in: context)
        let cycle = CycleRepository(context: context, ownerID: { "test-owner" })
        cycle.togglePeriodDay(.now); cycle.togglePeriodDay(.now); cycle.togglePeriodDay(.now)

        let sleep = try context.fetch(FetchDescriptor<ActivityLog>())
        XCTAssertEqual(sleep.count, 1)
        XCTAssertEqual(sleep.first?.amount, 6)
        XCTAssertNil(sleep.first?.deletedAt)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CycleEntry>()), 1)
        XCTAssertTrue(cycle.isPeriodDay(.now))
    }

    // MARK: A store from an earlier build

    private let earlier = Date(timeIntervalSince1970: 1_790_000_000)
    private let later = Date(timeIntervalSince1970: 1_790_003_600)

    /// Duplicates as builds up to 1.0.1 could leave them (random ids, today's day).
    private struct OlderStore {
        let context: ModelContext
        let med: Medication
        let slot: String
    }

    private func olderStore() throws -> OlderStore {
        let (context, med) = twoPhones()[0]
        let slot = med.schedule.slots[0].id.uuidString
        let today = Date.now.startOfDay
        func dose(_ day: Date, slot: String?, updated: Date, deleted: Date? = nil, medication: Medication? = nil) {
            context.insert(MedicationLog(date: day, slot: slot, taken: true, medication: medication ?? med,
                                         ownerID: "test-owner", createdAt: updated, updatedAt: updated, deletedAt: deleted))
        }
        // Today's dose twice, as two phones (or auto-log on both) would write it.
        dose(today, slot: slot, updated: earlier)
        dose(today, slot: slot, updated: later)
        // Yesterday's: ticked, then unticked on one phone, while the other still has it.
        dose(today.adding(days: -1), slot: slot, updated: later, deleted: later)
        dose(today.adding(days: -1), slot: slot, updated: earlier)
        // Two days ago: unticked on both.
        dose(today.adding(days: -2), slot: slot, updated: earlier, deleted: earlier)
        dose(today.adding(days: -2), slot: slot, updated: later, deleted: later)
        // A dose whose medicine isn't there (from a backup): no key, left as it is.
        context.insert(MedicationLog(date: today, slot: nil, taken: true, medication: nil, ownerID: "test-owner"))

        for (amount, updated) in [(6.0, earlier), (2.0, later)] {
            context.insert(ActivityLog(date: today, activityID: "water", amount: amount, ownerID: "test-owner",
                                       createdAt: updated, updatedAt: updated))
        }
        for updated in [earlier, later] {
            context.insert(CycleEntry(date: today, type: .periodStart, flowLevel: updated == later ? .heavy : .light,
                                      ownerID: "test-owner", createdAt: updated, updatedAt: updated))
        }
        try context.save()
        return OlderStore(context: context, med: med, slot: slot)
    }

    /// The rule: a live record beats a removed one (the screens show the live one); otherwise the
    /// one changed last is kept. The kept record takes the key's id; the others go.
    func testAnOlderStoresDuplicatesBecomeOneRecordEach() throws {
        let store = try olderStore()
        let context = store.context
        try NaturalKeys.giveRecordsTheirIDs(in: context)
        try context.save()

        let today = Date.now.startOfDay
        let logs = try context.fetch(FetchDescriptor<MedicationLog>())
        func doses(_ day: Date) -> [MedicationLog] { logs.filter { $0.medication != nil && $0.date == day } }
        for offset in [0, -1, -2] {
            let day = today.adding(days: offset)
            XCTAssertEqual(doses(day).count, 1, "day \(offset)")
            XCTAssertEqual(doses(day).first?.id, NaturalKeys.medicationLogID(
                medicationID: store.med.id, day: NaturalKeys.dayKey(day), slot: store.slot), "day \(offset)")
        }
        XCTAssertEqual(doses(today).first?.updatedAt, later, "the one changed last wasn't kept")
        XCTAssertNil(doses(today.adding(days: -1)).first?.deletedAt, "the live dose lost to a removed one")
        XCTAssertEqual(doses(today.adding(days: -2)).first?.updatedAt, later)
        XCTAssertNotNil(doses(today.adding(days: -2)).first?.deletedAt)
        XCTAssertEqual(logs.filter { $0.medication == nil }.count, 1, "the dose with no medicine was lost")
        XCTAssertFalse(NameBasedUUID.isNameBased(try XCTUnwrap(logs.first { $0.medication == nil }).id))

        let water = try context.fetch(FetchDescriptor<ActivityLog>())
        XCTAssertEqual(water.map(\.amount), [2])
        XCTAssertEqual(water.first?.id, NaturalKeys.activityLogID(activityID: "water", day: NaturalKeys.dayKey(today)))
        let cycle = try context.fetch(FetchDescriptor<CycleEntry>())
        XCTAssertEqual(cycle.map(\.flowLevel), [.heavy])
        XCTAssertEqual(cycle.first?.id, NaturalKeys.cycleEntryID(typeRaw: "periodStart", day: NaturalKeys.dayKey(today)))
    }

    /// What she sees is unchanged: the doses read taken as before, so today's reminder is skipped
    /// and auto-log logs nothing more.
    func testAMergedDoseStillReadsTakenForRemindersAndAutoLog() throws {
        let store = try olderStore()
        store.med.autoLogDoses = true
        store.med.schedule = DoseSchedule(kind: .weekly, slots: [DoseSlot(id: UUID(uuidString: store.slot)!, weekdays: Set(1...7), hour: 0)])
        try store.context.save()
        let repo = MedicationRepository(context: store.context, ownerID: { "test-owner" })
        let before = (0...2).map { repo.isTaken(store.med, on: Date.now.adding(days: -$0), slot: store.slot) }

        try NaturalKeys.giveRecordsTheirIDs(in: store.context)
        try store.context.save()

        XCTAssertEqual((0...2).map { repo.isTaken(store.med, on: Date.now.adding(days: -$0), slot: store.slot) }, before)
        XCTAssertEqual(before, [true, true, false])
        XCTAssertTrue(repo.autoLogTodaysDueDoses().isEmpty)
        let occurrences = NotificationService.plannedOccurrences(
            schedule: DoseSchedule(kind: .weekly, slots: [DoseSlot(id: UUID(uuidString: store.slot)!, weekdays: Set(1...7), hour: 23)]),
            cycleHorizon: 7, loggedTodaySlots: repo.isTaken(store.med, on: .now, slot: store.slot) ? [store.slot] : [],
            now: Date.now.startOfDay.addingTimeInterval(3600), calendar: .current)
        XCTAssertFalse(occurrences.contains { $0.dayKey == NotificationService.dayKey(.now, calendar: .current) })
    }

    func testRunningAgainChangesNothing() throws {
        let store = try olderStore()
        try NaturalKeys.giveRecordsTheirIDs(in: store.context)
        try store.context.save()
        let once = try store.context.fetch(FetchDescriptor<MedicationLog>()).map { "\($0.id) \($0.updatedAt)" }.sorted()
        XCTAssertFalse(try NaturalKeys.giveRecordsTheirIDs(in: store.context))
        XCTAssertFalse(store.context.hasChanges)
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<MedicationLog>()).map { "\($0.id) \($0.updatedAt)" }.sorted(), once)
    }

    /// A record already on its key's id keeps it, even read in another time zone (where its key
    /// would now give another day): ids never change once made.
    func testARecordOnItsIDKeepsItInAnotherTimeZone() throws {
        let (context, med) = twoPhones()[0]
        var sydney = Calendar(identifier: .gregorian); sydney.timeZone = TimeZone(identifier: "Australia/Sydney")!
        var perth = sydney; perth.timeZone = TimeZone(identifier: "Australia/Perth")!
        let mondayInSydney = Date(timeIntervalSince1970: 1_791_118_800)
        let id = NaturalKeys.medicationLogID(medicationID: med.id, day: NaturalKeys.dayKey(mondayInSydney, calendar: sydney), slot: nil)
        context.insert(MedicationLog(id: id, date: mondayInSydney, taken: true, medication: med, ownerID: "test-owner"))
        try context.save()

        XCTAssertFalse(try NaturalKeys.giveRecordsTheirIDs(in: context, calendar: perth))
        XCTAssertEqual(try context.fetch(FetchDescriptor<MedicationLog>()).map(\.id), [id])
    }

    // MARK: Restore

    /// An export from build 61 holds the golden's duplicates (one dose twice, water twice on a day).
    func testRestoringAnEarlierExportKeepsOneRecordPerKey() throws {
        let data = try Data(contentsOf: root.appendingPathComponent("fixtures/upgrade/ios/61/export.keelbackup"))
        let context = TestStore.makeContext()
        try BackupService.restore(data: data, into: context)

        let logs = try context.fetch(FetchDescriptor<MedicationLog>())
        let doseKeys = logs.compactMap { log in log.medication.map { "\($0.id) \(NaturalKeys.dayKey(log.date)) \(log.slot ?? "")" } }
        XCTAssertEqual(Set(doseKeys).count, doseKeys.count, "two doses share a key")
        XCTAssertTrue(logs.filter { $0.medication != nil }.allSatisfy { NameBasedUUID.isNameBased($0.id) })
        let activities = try context.fetch(FetchDescriptor<ActivityLog>())
        let activityKeys = activities.map { "\($0.activityID) \(NaturalKeys.dayKey($0.date))" }
        XCTAssertEqual(Set(activityKeys).count, activityKeys.count, "two activities share a key")
        XCTAssertTrue(activities.allSatisfy { NameBasedUUID.isNameBased($0.id) })
        XCTAssertTrue(try context.fetch(FetchDescriptor<CycleEntry>()).allSatisfy { NameBasedUUID.isNameBased($0.id) })
        let backup = try BackupService.decode(data)
        XCTAssertEqual(logs.count, backup.medicationLogs.count - 1)
        XCTAssertEqual(activities.count, backup.activityLogs.count - 1)
    }
}
