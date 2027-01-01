import XCTest
import SwiftData
@testable import Keel

/// The sync scenarios (docs/supabase-migration-plan.md §12.2, L4; P3a), against `FakeSyncServer`,
/// which `SyncContractTests` holds to the server's own contract cases. Each phone is an in-memory
/// store with its own engine and repositories, signed in to one account on one server. Android
/// runs the same scenarios by name (P3b, `android/docs/test-parity.md`).
@MainActor
final class SyncScenarioTests: XCTestCase {

    private let account = "6f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c00"
    private var server: FakeSyncServer!
    private var zoneBefore: TimeZone!

    override func setUp() {
        super.setUp()
        server = FakeSyncServer()
        zoneBefore = NSTimeZone.default
    }

    override func tearDown() {
        NSTimeZone.default = zoneBefore
        super.tearDown()
    }

    /// One phone: a store, its engine on the shared server, and the repositories the app uses.
    @MainActor
    final class Phone {
        let context = TestStore.makeContext()
        let provider: FakeSyncProvider
        let engine: SyncEngine
        private(set) var outcomes: [RemoteApplier.Outcome] = []

        init(server: FakeSyncServer, account: String) {
            let provider = FakeSyncProvider(server: server, account: account)
            self.provider = provider
            engine = SyncEngine(context: context, makeProvider: { _ in provider }, appVersion: "1.1.0")
            engine.afterPull = { [unowned self] in self.outcomes.append($0) }
            symptoms.syncBuiltIns()
        }

        /// What the app stamps on new rows: her account while she syncs, else this phone's id.
        var owner: OwnerIDProvider { { [unowned self] in self.engine.accountID ?? "local-phone" } }
        var checkIns: CheckInRepository { CheckInRepository(context: context, ownerID: owner) }
        var medications: MedicationRepository { MedicationRepository(context: context, ownerID: owner) }
        var symptoms: SymptomRepository { SymptomRepository(context: context, ownerID: owner) }
        var users: UserRepository { UserRepository(context: context, ownerID: owner) }
        var cycle: CycleRepository { CycleRepository(context: context, ownerID: owner) }

        func signIn(_ account: String) {
            engine.chooseToSync()
            engine.signedIn(account: account)
        }

        @discardableResult
        func sync() async -> SyncReport? { await engine.syncNow() }

        /// A pass that ran, with its report.
        func synced() async throws -> SyncReport {
            let report = await engine.syncNow()
            return try XCTUnwrap(report)
        }

        func all<T: PersistentModel>(_ type: T.Type) -> [T] { (try? context.fetch(FetchDescriptor<T>())) ?? [] }

        func one<T: PersistentModel & Syncable>(_ type: T.Type, _ id: UUID) -> T? { all(type).first { $0.id == id } }

        /// Her rows of every table, live and tombstones, as the counts check sees them.
        func counts(_ account: String) -> [String: SyncCount] {
            Dictionary(uniqueKeysWithValues: SyncModels.entries.map { ($0.table, $0.count(context, account)) })
        }
    }

    private func phone() -> Phone { Phone(server: server, account: account) }

    private func serverCounts() -> [String: SyncCount] {
        Dictionary(uniqueKeysWithValues: server.counts(as: account).map { ($0.table, SyncCount(live: $0.live, tombstones: $0.tombstones)) })
    }

    private struct Seeded {
        let checkIn: CheckIn
        let deleted: CheckIn
        let medicine: Medication
        let custom: Symptom
        let builtIn: Symptom
    }

    /// A store like a real one: a profile, her own symptom and a moved built-in, a medicine and a
    /// dose, check-ins linked to both kinds of symptom, a deleted check-in, a period day and an
    /// activity.
    @discardableResult
    private func seed(_ p: Phone, day: Date = Date(timeIntervalSince1970: 1_798_588_800)) -> Seeded {
        p.users.upsertProfile(firstName: "Mischa", email: nil, appleUserID: nil)
        let custom = p.symptoms.findOrCreateCustom(name: "Restless arms", category: .body)
        let builtIn = try! XCTUnwrap(p.all(Symptom.self).first { !$0.isCustom && $0.name == "Hot flushes" })
        p.symptoms.move(builtIn, toCategoryRaw: SymptomCategory.sleep.rawValue)
        let medicine = p.medications.add(name: "Estradiol gel", dosage: "2 pumps", timing: "Morning", method: nil)
        p.medications.setTaken(medicine, on: day, slot: nil, taken: true)
        let checkIn = p.checkIns.create(mood: .good, energy: 70, notes: "Slept well",
                                        symptoms: [(custom, 2), (builtIn, 3)], date: day)
        let deleted = p.checkIns.create(mood: .low, energy: 20, notes: nil, symptoms: [], date: day)
        p.checkIns.delete(deleted)
        p.cycle.setFlow(.medium, on: day)
        ActivityLogs.setAmount(4, for: "water", on: day, ownerID: p.owner(), in: p.context)
        return Seeded(checkIn: checkIn, deleted: deleted, medicine: medicine, custom: custom, builtIn: builtIn)
    }

    /// Every row of hers marked synced, as every iPhone up to 1.1.0 marked them (R14).
    private func markEverythingSynced(_ p: Phone) {
        func mark<T: PersistentModel & Syncable>(_ type: T.Type) { for row in p.all(type) { row.syncStatus = .synced } }
        mark(UserProfile.self); mark(CheckIn.self); mark(Symptom.self); mark(SymptomChoice.self)
        mark(CheckInSymptom.self); mark(CycleEntry.self); mark(Medication.self); mark(MedicationLog.self)
        mark(ActivityLog.self)
        try? p.context.save()
    }

    // MARK: S1, S2, S3

    /// S1: the first upload of a full store, every row marked synced as on every iPhone today
    /// (R14). Everything arrives, built-ins stay on the phone, and the counts match.
    func testS1_FirstUploadOfAFullStoreThatSaysItIsSynced() async throws {
        let a = phone()
        seed(a)
        markEverythingSynced(a)

        a.signIn(account)
        let report = try await a.synced()

        XCTAssertNil(report.failure)
        XCTAssertEqual(report.verified, true)
        XCTAssertEqual(a.engine.mode, .syncing)
        XCTAssertEqual(serverCounts().filter { $0.value != SyncCount(live: 0, tombstones: 0) }, a.counts(account)
            .filter { $0.value != SyncCount(live: 0, tombstones: 0) })
        XCTAssertEqual(serverCounts()[RecordType.checkIn], SyncCount(live: 1, tombstones: 1))
        XCTAssertEqual(serverCounts()[RecordType.symptom], SyncCount(live: 1, tombstones: 0), "built-ins stay on the phone")
        XCTAssertEqual(serverCounts()[RecordType.symptomChoice], SyncCount(live: 1, tombstones: 0))
        XCTAssertEqual(serverCounts()[RecordType.profile], SyncCount(live: 1, tombstones: 0))
        XCTAssertTrue(a.all(CheckIn.self).allSatisfy { $0.syncStatus == .synced && $0.ownerID == account })
    }

    /// S2: the app killed (or the signal lost) part way through the upload resumes where it
    /// stopped, with nothing doubled.
    func testS2_AnUploadCutOffPartWayResumesWithNoDuplicates() async throws {
        let a = phone()
        for n in 0..<7 { a.checkIns.create(mood: .okay, energy: n * 10, notes: nil, symptoms: [], date: .now) }
        a.engine.batchSize = 2
        a.signIn(account)
        a.provider.requestsLeft = 4   // config, then three pushes: the profile-less store's first batches

        let cut = try await a.synced()
        XCTAssertNotNil(cut.failure)
        let sentBefore = a.all(CheckIn.self).filter { $0.syncStatus == .synced }.count
        XCTAssertGreaterThan(sentBefore, 0, "the batches before the cut were saved as sent")
        XCTAssertLessThan(sentBefore, 7)

        a.provider.requestsLeft = nil
        let resumed = try await a.synced()
        XCTAssertNil(resumed.failure)
        XCTAssertEqual(resumed.pushed, 7 - sentBefore, "only what hadn't gone")
        XCTAssertEqual(serverCounts()[RecordType.checkIn], SyncCount(live: 7, tombstones: 0))
        XCTAssertEqual(resumed.verified, true)
    }

    /// S3: what she logs offline uploads once she's back.
    func testS3_OfflineEditsUploadLater() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.offline = true
        a.checkIns.create(mood: .good, energy: 60, notes: "On the plane", symptoms: [], date: .now)

        let offline = try await a.synced()
        XCTAssertEqual(offline.failure, String(describing: SyncError.offline))
        XCTAssertEqual(a.engine.unsentCount, 1)

        a.provider.offline = false
        await a.sync()
        XCTAssertEqual(a.engine.unsentCount, 0)
        XCTAssertEqual(serverCounts()[RecordType.checkIn], SyncCount(live: 1, tombstones: 0))
    }

    // MARK: S4, S5

    /// S4 (R8): an edit she makes while its row is on its way isn't lost. Up to 1.1.0 the engine
    /// marked every row it had sent as synced, the edit included, so it never uploaded.
    func testS4_AnEditMadeDuringAPushIsNotLost() async throws {
        let a = phone()
        a.signIn(account)
        let entry = a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        var edited = false
        a.provider.duringPush = { [unowned a] in
            guard !edited else { return }
            edited = true
            a.checkIns.update(entry, mood: .great, energy: 90, notes: "Changed while sending", symptoms: [])
        }

        await a.sync()
        XCTAssertEqual(entry.syncStatus, .pendingUpload, "her edit is still to go")
        await a.sync()
        let stored = try XCTUnwrap(server.stored(RecordType.checkIn, owner: account, id: entry.id))
        XCTAssertEqual(stored["energy"], .int(90))
        XCTAssertEqual(stored["notes"], .string("Changed while sending"))
        XCTAssertEqual(entry.syncStatus, .synced)
    }

    /// S5: the same entry edited on two phones: the later edit wins on both, whichever syncs first.
    func testS5_TheLaterEditWinsOnBothPhones() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let entry = a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        await a.sync()
        b.signIn(account)
        await b.sync()
        let onB = try XCTUnwrap(b.one(CheckIn.self, entry.id))

        // A's edit is earlier; B's later. B syncs first, then A, whose older edit is dropped.
        let now = Date()
        entry.energy = 30
        entry.touch(now.addingTimeInterval(10))
        onB.energy = 80
        onB.touch(now.addingTimeInterval(20))
        try a.context.save(); try b.context.save()
        await b.sync()
        let report = try await a.synced()
        XCTAssertEqual(report.dropped, 1, "the server kept B's later edit")

        XCTAssertEqual(entry.energy, 80, "and A takes it")
        XCTAssertEqual(onB.energy, 80)
        XCTAssertEqual(server.stored(RecordType.checkIn, owner: account, id: entry.id)?["energy"], .int(80))
    }

    /// S5 after signing in (R9): the same backup restored on two phones, and an entry edited on
    /// one of them since. The other phone signs in later; its older copy must not win. Up to
    /// 1.1.0 signing in set every row's time to that moment, so the older copy won everywhere.
    func testS5_AfterSigningInAnOlderCopyDoesNotWin() async throws {
        let id = UUID()
        let backupTime = Date().addingTimeInterval(-86_400 * 30)
        let b = phone()
        b.context.insert(CheckIn(id: id, date: backupTime, mood: .okay, energy: 20, ownerID: "local-b",
                                 createdAt: backupTime, updatedAt: Date().addingTimeInterval(-86_400)))
        try b.context.save()
        b.one(CheckIn.self, id)?.energy = 70
        b.signIn(account)
        await b.sync()

        let a = phone()
        a.context.insert(CheckIn(id: id, date: backupTime, mood: .okay, energy: 20, ownerID: "local-a",
                                 createdAt: backupTime, updatedAt: backupTime))
        try a.context.save()
        a.signIn(account)
        await a.sync()

        XCTAssertEqual(a.one(CheckIn.self, id)?.energy, 70)
        XCTAssertEqual(server.stored(RecordType.checkIn, owner: account, id: id)?["energy"], .int(70))
    }

    // MARK: S6, S7, S8, S9, S10

    /// S6: a deletion reaches the other phone, and a medicine stopped there loses its reminders here.
    func testS6_ADeleteReachesTheOtherPhoneAndEndsItsReminders() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let entry = a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        let medicine = a.medications.add(name: "Magnesium", dosage: "300 mg", timing: "Evening", method: nil)
        await a.sync()
        b.signIn(account)
        await b.sync()
        XCTAssertEqual(b.checkIns.all().map(\.id), [entry.id])
        XCTAssertEqual(b.medications.active().map(\.id), [medicine.id])

        a.checkIns.delete(entry)
        a.medications.archive(medicine)
        await a.sync()
        await b.sync()

        XCTAssertTrue(b.checkIns.all().isEmpty)
        XCTAssertNotNil(b.one(CheckIn.self, entry.id)?.deletedAt, "a tombstone, as on the server")
        XCTAssertTrue(b.medications.active().isEmpty)
        XCTAssertTrue(b.outcomes.last?.endedMedicines.contains(medicine.id) == true)
    }

    /// S7 (R4): the same dose logged on two phones is one row.
    func testS7_TheSameDoseFromTwoPhonesIsOneRow() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let medicine = a.medications.add(name: "Estradiol gel", dosage: "2 pumps", timing: "Morning", method: nil)
        await a.sync()
        b.signIn(account)
        await b.sync()
        let onB = try XCTUnwrap(b.one(Medication.self, medicine.id))
        let day = Date()

        a.medications.setTaken(medicine, on: day, slot: nil, taken: true)
        b.medications.setTaken(onB, on: day, slot: nil, taken: true)
        await a.sync()
        await b.sync()
        await a.sync()

        XCTAssertEqual(serverCounts()[RecordType.medicationLog], SyncCount(live: 1, tombstones: 0))
        XCTAssertEqual(a.all(MedicationLog.self).count, 1)
        XCTAssertEqual(b.all(MedicationLog.self).count, 1)
    }

    /// S8: a new phone signing in to an account with data gets her records, keeps this phone's own
    /// questions (onboarding, Apple Health) unanswered, and has one profile. (That onboarding then
    /// skips her profile is P3c's screens.)
    func testS8_ANewPhoneGetsHerRecordsAndStillAsksItsOwnQuestions() async throws {
        let a = phone()
        seed(a)
        a.users.setHealthKitAuthorized(true)
        a.users.markOnboardingCompleted(at: .now)
        a.signIn(account)
        await a.sync()

        let b = phone()
        b.signIn(account)
        let report = try await b.synced()

        XCTAssertEqual(report.verified, true)
        XCTAssertEqual(b.users.currentProfile()?.firstName, "Mischa")
        XCTAssertEqual(b.all(UserProfile.self).count, 1)
        XCTAssertEqual(b.checkIns.all().count, 1)
        XCTAssertNil(b.users.onboardingCompletedAt)
        XCTAssertFalse(b.users.healthKitAuthorized)
        XCTAssertEqual(b.counts(account), a.counts(account))
    }

    /// S9 (R3): a phone whose clock is a day behind still gets everything. Up to 1.1.0 the cursor
    /// was the latest edit time seen, so its rows fell behind the other phone's cursor for ever.
    func testS9_APhoneWhoseClockIsADayBehindStillGetsEverything() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        await a.sync()
        b.signIn(account)
        await b.sync()

        let late = b.checkIns.create(mood: .low, energy: 10, notes: "Clock behind", symptoms: [], date: .now)
        late.touch(Date().addingTimeInterval(-86_400))
        try b.context.save()
        await b.sync()
        await a.sync()

        XCTAssertNotNil(a.one(CheckIn.self, late.id))
        XCTAssertEqual(a.checkIns.all().count, 2)
    }

    /// S10 (R6): phones in different time zones agree on the day of a dose, a period day and an
    /// activity: the day she logged it for.
    func testS10_PhonesInDifferentZonesAgreeOnDays() async throws {
        NSTimeZone.default = TimeZone(identifier: "Australia/Sydney")!
        let a = phone()
        a.signIn(account)
        let monday = EntryDays.start(of: "2026-03-02")!
        let medicine = a.medications.add(name: "Magnesium", dosage: "300 mg", timing: "Evening", method: nil)
        a.medications.setTaken(medicine, on: monday, slot: nil, taken: true)
        a.cycle.setFlow(.light, on: monday)
        ActivityLogs.setAmount(2, for: "water", on: monday, ownerID: a.owner(), in: a.context)
        await a.sync()

        NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles")!
        let b = phone()
        b.signIn(account)
        await b.sync()

        let losAngelesMonday = EntryDays.start(of: "2026-03-02")!
        XCTAssertEqual(b.all(MedicationLog.self).map(\.day), ["2026-03-02"])
        XCTAssertEqual(b.all(MedicationLog.self).map(\.date), [losAngelesMonday])
        XCTAssertEqual(b.all(CycleEntry.self).map(\.day), ["2026-03-02"])
        XCTAssertEqual(b.all(ActivityLog.self).map(\.day), ["2026-03-02"])
        XCTAssertTrue(b.medications.isTaken(try XCTUnwrap(b.one(Medication.self, medicine.id)), on: losAngelesMonday, slot: nil))
    }

    // MARK: S11, S12, S13

    /// S11: with the kill switch on, nothing is sent and nothing deleted, and the queue waits.
    func testS11_TheKillSwitchSendsNothingAndKeepsTheQueue() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        server.syncEnabled = false
        a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        let requestsBefore = a.provider.requests.count

        let paused = try await a.synced()
        XCTAssertEqual(paused.mode, .paused)
        XCTAssertEqual(Array(a.provider.requests.dropFirst(requestsBefore)), ["config"])
        XCTAssertEqual(a.engine.unsentCount, 1)
        XCTAssertEqual(a.checkIns.all().count, 1)

        server.syncEnabled = true
        let resumed = try await a.synced()
        XCTAssertEqual(resumed.mode, .syncing)
        XCTAssertEqual(a.engine.unsentCount, 0)
    }

    /// S11 too: an app below the server's minimum version pauses the same way.
    func testS11_AnAppBelowTheMinimumVersionPauses() async throws {
        let a = phone()
        a.signIn(account)
        server.minAppVersion = "1.2.0"
        let below = try await a.synced()
        XCTAssertEqual(below.mode, .paused)
        server.minAppVersion = "1.1.0"
        let atIt = try await a.synced()
        XCTAssertEqual(atIt.mode, .syncing)
    }

    /// S12 (D5): signing out with rows not yet sent waits for her to confirm losing them.
    func testS12_SigningOutWithUnsentRowsNeedsHerConfirmation() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.offline = true
        a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        var erased = 0

        let warned = a.engine.signOut(confirmingLoss: false) { erased += 1 }
        XCTAssertEqual(warned, .unsentRows(1))
        XCTAssertEqual(erased, 0)
        XCTAssertEqual(a.engine.mode, .syncing)

        let confirmed = a.engine.signOut(confirmingLoss: true) { erased += 1 }
        XCTAssertEqual(confirmed, .signedOut)
        XCTAssertEqual(erased, 1)
        XCTAssertEqual(a.engine.mode, .localOnly)
    }

    func testS12_SigningOutWithEverythingSentNeedsNoConfirmation() async throws {
        let a = phone()
        a.signIn(account)
        a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        await a.sync()
        var erased = false
        let result = a.engine.signOut(confirmingLoss: false) { erased = true }
        XCTAssertEqual(result, .signedOut)
        XCTAssertTrue(erased)
        XCTAssertEqual(server.counts(as: account).first { $0.table == RecordType.checkIn }?.live, 1, "safe on the server")
    }

    /// S13 (D14): deleting the account leaves nothing on the server and nothing on the phone, and
    /// she's back at onboarding. Offline it deletes nothing.
    func testS13_DeletingTheAccountClearsServerAndPhone() async throws {
        let env = AppEnvironment(container: KeelSchema.makeInMemoryContainer(),
                                 syncProvider: { [server] in FakeSyncProvider(server: server!, account: $0) })
        env.markOnboarded()
        if env.sync.mode == .localOnly {
            env.sync.chooseToSync()
            env.sync.signedIn(account: account)
        }
        let acct = try XCTUnwrap(env.sync.accountID)   // the suite's own when it runs with the fake attached
        env.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        await env.sync.syncNow()
        XCTAssertEqual(server.counts(as: acct).first { $0.table == RecordType.checkIn }?.live, 1)

        // Offline: the server can't be reached, so nothing is deleted anywhere.
        let provider = try XCTUnwrap(env.sync.provider as? FakeSyncProvider)
        provider.offline = true
        do {
            try await env.sync.deleteAccount(erase: env.eraseAllData)
            XCTFail("needs a connection")
        } catch {}
        XCTAssertEqual(env.checkIns.all().count, 1)
        XCTAssertTrue(env.hasCompletedOnboarding)
        XCTAssertEqual(server.counts(as: acct).first { $0.table == RecordType.checkIn }?.live, 1)

        provider.offline = false
        try await env.sync.deleteAccount(erase: env.eraseAllData)
        XCTAssertTrue(server.counts(as: acct).allSatisfy { $0.live == 0 && $0.tombstones == 0 })
        XCTAssertEqual(env.checkIns.all().count, 0)
        XCTAssertFalse(env.hasCompletedOnboarding)
        XCTAssertEqual(env.sync.mode, .localOnly)
    }

    // MARK: S14, S15, S16, S17

    /// S14: her Apple Health imports go up only once she says so, and turning that off deletes
    /// the server's copies.
    func testS14_HealthBacksUpOnlyWithHerConsentAndLeavesWhenSheWithdrawsIt() async throws {
        let a = phone()
        a.signIn(account)
        let day = Date()
        a.context.insert(HealthSample(id: NaturalKeys.healthSampleID(typeID: "hrv", day: NaturalKeys.dayKey(day)),
                                      typeID: "hrv", day: day, value: 41, unit: "ms", ownerID: account, syncStatus: .pendingUpload))
        let steps = HealthActivitySample(id: NaturalKeys.healthActivitySampleID(activityID: "steps", day: NaturalKeys.dayKey(day)),
                                         date: day, activityID: "steps", amount: 8000, ownerID: account)
        steps.syncStatus = .pendingUpload
        a.context.insert(steps)
        try a.context.save()

        await a.sync()
        XCTAssertTrue(server.counts(as: account).filter { $0.table.hasPrefix("health") }.allSatisfy { $0.live == 0 },
                      "nothing without her consent")

        a.engine.setHealthUpload(true)
        await a.sync()
        XCTAssertEqual(server.counts(as: account).first { $0.table == RecordType.healthSample }?.live, 1)
        XCTAssertEqual(server.counts(as: account).first { $0.table == RecordType.healthActivitySample }?.live, 1)
        XCTAssertEqual(server.stored(RecordType.healthSample, owner: account, id: NaturalKeys.healthSampleID(typeID: "hrv", day: NaturalKeys.dayKey(day)))?["platform"],
                       .string("appleHealth"))

        // A row removed on the phone leaves the server too.
        HealthUploadQueue.noteRemoved([steps], in: a.context)
        a.context.delete(steps)
        try a.context.save()
        await a.sync()
        XCTAssertEqual(server.counts(as: account).first { $0.table == RecordType.healthActivitySample }?.live, 0)

        a.engine.setHealthUpload(false)
        let off = try await a.synced()
        XCTAssertTrue(off.healthDeletedAll)
        XCTAssertTrue(server.counts(as: account).filter { $0.table.hasPrefix("health") }.allSatisfy { $0.live == 0 })
        XCTAssertEqual(a.all(HealthSample.self).count, 1, "the phone keeps its imports")
        XCTAssertEqual(a.all(HealthSample.self).map(\.syncStatus), [.pendingUpload], "the server has none of them now")
    }

    /// S15 (D11, newest wins, owner 31 Dec 2026): a backup restored while she syncs adds what's
    /// missing and replaces only what's older; nothing is deleted, here or elsewhere.
    func testS15_ARestoreWhileSyncingMergesNewestWins() async throws {
        // The backup, made a while ago on another phone.
        let old = TestStore.makeContext()
        let kept = UUID(), added = UUID(), replaced = UUID()
        let then = Date().addingTimeInterval(-86_400 * 10)
        old.insert(CheckIn(id: kept, date: then, mood: .low, energy: 20, ownerID: "local-old", createdAt: then, updatedAt: then))
        old.insert(CheckIn(id: added, date: then, mood: .okay, energy: 40, ownerID: "local-old", createdAt: then, updatedAt: then))
        old.insert(CheckIn(id: replaced, date: then, mood: .great, energy: 95, ownerID: "local-old", createdAt: then,
                           updatedAt: Date().addingTimeInterval(-60)))
        try old.save()
        let backup = try BackupService.export(context: old)

        let a = phone()
        a.signIn(account)
        a.context.insert(CheckIn(id: kept, date: then, mood: .good, energy: 70, ownerID: account, createdAt: then,
                                 updatedAt: Date().addingTimeInterval(-3_600)))
        a.context.insert(CheckIn(id: replaced, date: then, mood: .okay, energy: 50, ownerID: account, createdAt: then,
                                 updatedAt: Date().addingTimeInterval(-3_600)))
        let onlyHere = a.checkIns.create(mood: .okay, energy: 55, notes: nil, symptoms: [], date: .now)
        try a.context.save()
        await a.sync()

        try BackupService.merge(from: backup, into: a.context, account: account)
        await a.sync()

        XCTAssertEqual(a.one(CheckIn.self, kept)?.energy, 70, "hers is newer than the file's")
        XCTAssertEqual(a.one(CheckIn.self, replaced)?.energy, 95, "the file's is newer")
        XCTAssertEqual(a.one(CheckIn.self, added)?.energy, 40, "missing here, so added")
        XCTAssertNotNil(a.one(CheckIn.self, onlyHere.id), "nothing deleted")
        XCTAssertEqual(server.stored(RecordType.checkIn, owner: account, id: added)?["energy"], .int(40))
        XCTAssertEqual(server.stored(RecordType.checkIn, owner: account, id: replaced)?["energy"], .int(95))
        XCTAssertEqual(server.stored(RecordType.checkIn, owner: account, id: kept)?["energy"], .int(70))
        XCTAssertEqual(a.engine.unsentCount, 0)
    }

    /// S16 (D10): stopping sync deletes the account and the server copy and keeps everything here.
    func testS16_StoppingSyncKeepsHerDataOnThePhone() async throws {
        let a = phone()
        seed(a)
        a.signIn(account)
        await a.sync()
        let before = a.counts(account)

        try await a.engine.stopSyncing()

        XCTAssertTrue(server.counts(as: account).allSatisfy { $0.live == 0 && $0.tombstones == 0 })
        XCTAssertEqual(a.counts(account), before)
        XCTAssertEqual(a.engine.mode, .localOnly)
        XCTAssertNil(a.engine.accountID)
        let requests = a.provider.requests.count
        let after = await a.sync()
        XCTAssertNil(after)
        XCTAssertEqual(a.provider.requests.count, requests, "local-only again: no requests")
    }

    /// S17: in local-only mode nothing that could reach a server is ever built.
    func testS17_LocalOnlyBuildsNoProviderAndMakesNoRequests() async throws {
        var built = 0
        let context = TestStore.makeContext()
        let engine = SyncEngine(context: context, makeProvider: { [server] in
            built += 1
            return FakeSyncProvider(server: server!, account: $0)
        })
        CheckInRepository(context: context, ownerID: { "local-phone" }).create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)

        let localOnly = await engine.syncNow()
        engine.chooseToSync()   // still connecting: nothing yet
        let connecting = await engine.syncNow()
        engine.cancelConnecting()
        let cancelled = await engine.syncNow()
        XCTAssertNil(localOnly)
        XCTAssertNil(connecting)
        XCTAssertNil(cancelled)
        XCTAssertEqual(built, 0)
        XCTAssertEqual(engine.providersBuilt, 0)
    }

    /// S17 for the app: an environment in local-only mode builds no provider, whatever it's asked.
    func testS17_TheAppInLocalOnlyModeBuildsNoProvider() async throws {
        var built = 0
        let env = AppEnvironment(container: KeelSchema.makeInMemoryContainer(),
                                 syncProvider: { [server] in built += 1; return FakeSyncProvider(server: server!, account: $0) })
        guard env.sync.mode == .localOnly else { throw XCTSkip("the suite runs with the fake attached (KEEL_SYNC_FAKE)") }
        env.bootstrap()
        env.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        env.requestSync()
        await env.sync.syncNow()
        XCTAssertEqual(built, 0)
        XCTAssertEqual(env.sync.providersBuilt, 0)
    }

    // MARK: S18, S19, S20, S21

    /// S18: a medicine changed on the other phone reschedules reminders here.
    func testS18_AMedicineChangedElsewhereReschedulesRemindersHere() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let medicine = a.medications.add(name: "Magnesium", dosage: "300 mg", timing: "Evening", method: nil)
        await a.sync()
        b.signIn(account)
        await b.sync()
        XCTAssertEqual(b.outcomes.last?.medicinesChanged, true)

        medicine.doseTimesJSON = #"[{"hour":21,"minute":0}]"#
        medicine.touch()
        try a.context.save()
        await a.sync()
        let pullsBefore = b.outcomes.count
        await b.sync()

        XCTAssertEqual(b.outcomes.count, pullsBefore + 1)
        XCTAssertEqual(b.outcomes.last?.medicinesChanged, true)
        XCTAssertEqual(b.one(Medication.self, medicine.id)?.doseTimesJSON, #"[{"hour":21,"minute":0}]"#)
    }

    /// S19 (R2): a check-in's link to a built-in symptom points at the same built-in on the other
    /// phone (Android derives the same ids: `fixtures/sync/builtin-symptom-ids.json`).
    func testS19_BuiltInSymptomLinksResolveOnTheOtherPhone() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let hotFlushes = try XCTUnwrap(a.all(Symptom.self).first { !$0.isCustom && $0.name == "Hot flushes" })
        XCTAssertEqual(hotFlushes.id, SymptomCatalog.builtInID(for: "Hot flushes"))
        let entry = a.checkIns.create(mood: .low, energy: 30, notes: nil, symptoms: [(hotFlushes, 3)], date: .now)
        await a.sync()
        b.signIn(account)
        let report = try await b.synced()

        XCTAssertEqual(report.unlinked, 0)
        let link = try XCTUnwrap(b.all(CheckInSymptom.self).first)
        XCTAssertEqual(link.checkIn?.id, entry.id)
        XCTAssertEqual(link.symptom?.name, "Hot flushes")
        XCTAssertFalse(link.symptom?.isCustom ?? true)
    }

    /// Her chip choices reach the other phone's built-ins (D6).
    func testAChipMovedOnOnePhoneMovesOnTheOther() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let builtIn = try XCTUnwrap(a.all(Symptom.self).first { !$0.isCustom && $0.name == "Hot flushes" })
        a.symptoms.move(builtIn, toCategoryRaw: SymptomCategory.sleep.rawValue)
        await a.sync()
        b.signIn(account)
        await b.sync()
        let onB = try XCTUnwrap(b.one(Symptom.self, builtIn.id))
        XCTAssertEqual(onB.categoryRaw, SymptomCategory.sleep.rawValue)
        XCTAssertEqual(onB.syncStatus, .synced, "a built-in never uploads")
    }

    /// S20: signing in on a phone with its own data, to an account with data, keeps both, and a
    /// day both logged is one record with the later value.
    func testS20_HerAccountAndThisPhoneMergeWithNothingLost() async throws {
        let b = phone()
        b.signIn(account)
        let onAccount = b.checkIns.create(mood: .okay, energy: 50, notes: "From the other phone", symptoms: [], date: .now)
        let day = EntryDays.start(of: "2026-03-02")!
        ActivityLogs.setAmount(2, for: "water", on: day, ownerID: b.owner(), in: b.context)
        await b.sync()

        let a = phone()
        let here = a.checkIns.create(mood: .good, energy: 80, notes: "This phone", symptoms: [], date: .now)
        ActivityLogs.setAmount(6, for: "water", on: day, ownerID: a.owner(), in: a.context)   // later
        a.signIn(account)
        let report = try await a.synced()
        await b.sync()

        XCTAssertEqual(report.verified, true)
        XCTAssertEqual(Set(a.checkIns.all().map(\.id)), [onAccount.id, here.id])
        XCTAssertEqual(Set(b.checkIns.all().map(\.id)), [onAccount.id, here.id])
        XCTAssertEqual(a.all(ActivityLog.self).map(\.amount), [6])
        XCTAssertEqual(b.all(ActivityLog.self).map(\.amount), [6])
        XCTAssertEqual(serverCounts()[RecordType.activityLog], SyncCount(live: 1, tombstones: 0))
    }

    /// S21 (D12): Settings offers Delete all my data only in local-only mode, and Delete account,
    /// Stop syncing and Sign out only while she syncs.
    func testS21_SettingsOffersTheRightDataOptionsInEachMode() {
        XCTAssertEqual(SyncMode.localOnly.dataOptions, [.deleteAllMyData])
        XCTAssertEqual(SyncMode.connecting.dataOptions, [.deleteAllMyData])
        for mode in [SyncMode.uploading, .syncing, .paused] {
            XCTAssertEqual(mode.dataOptions, [.deleteAccount, .stopSyncing, .signOut], "\(mode)")
        }
    }

    // MARK: The engine's own rules

    func testTheModeMovesOnlyAlongItsPaths() {
        XCTAssertEqual(SyncMode.localOnly.after(.chooseToSync), .connecting)
        XCTAssertEqual(SyncMode.connecting.after(.signedIn), .uploading)
        XCTAssertEqual(SyncMode.connecting.after(.cancel), .localOnly)
        XCTAssertEqual(SyncMode.uploading.after(.countsMatched), .syncing)
        XCTAssertEqual(SyncMode.syncing.after(.killSwitchOn), .paused)
        XCTAssertEqual(SyncMode.paused.after(.killSwitchOff), .uploading)
        for mode in [SyncMode.connecting, .uploading, .syncing, .paused] { XCTAssertEqual(mode.after(.leave), .localOnly) }
        XCTAssertNil(SyncMode.localOnly.after(.signedIn))
        XCTAssertNil(SyncMode.localOnly.after(.countsMatched))
        XCTAssertNil(SyncMode.syncing.after(.countsMatched))
        XCTAssertNil(SyncMode.localOnly.after(.leave))
    }

    /// A pull is paged at the server's max rows and gets every row.
    func testAPullIsPagedAndGetsEverything() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        for n in 0..<11 { a.checkIns.create(mood: .okay, energy: n, notes: nil, symptoms: [], date: .now) }
        await a.sync()
        server.maxRows = 3
        b.engine.pageSize = 3
        b.signIn(account)
        await b.sync()
        XCTAssertEqual(b.checkIns.all().count, 11)
        XCTAssertEqual(b.provider.requests.filter { $0 == "pull check_ins" }.count, 4)
    }

    /// Links are pulled before what they link: when another phone uploads a check-in and its
    /// symptom while this phone is between table pulls, the two arrive together, never the link
    /// alone. Pulling in upload order would bring the link now and its check-in only next time.
    func testAPullNeverBringsALinkWithoutItsCheckIn() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let custom = a.symptoms.findOrCreateCustom(name: "Restless arms", category: .body)
        await a.sync()
        b.signIn(account)
        await b.sync()
        var written = false
        b.provider.afterPullPage = { [unowned a, server, account] table in
            guard table == RecordType.checkIn, !written else { return }
            written = true
            // Another phone uploads a check-in, then its link, as its engine sends them.
            let entry = a.checkIns.create(mood: .low, energy: 20, notes: nil, symptoms: [(custom, 2)], date: .now)
            let link = a.all(CheckInSymptom.self).first { $0.checkIn?.id == entry.id }!
            _ = try? server!.upsert(RecordType.checkIn, [SyncWire.row(for: entry.toRemoteRecord())], as: account)
            _ = try? server!.upsert(RecordType.checkInSymptom, [SyncWire.row(for: link.toRemoteRecord())], as: account)
        }

        let during = try await b.synced()
        XCTAssertTrue(written)
        XCTAssertEqual(during.unlinked, 0, "no link without its check-in")
        let next = try await b.synced()
        XCTAssertEqual(next.unlinked, 0)
        XCTAssertEqual(b.all(CheckInSymptom.self).count, 1)
        XCTAssertTrue(b.all(CheckInSymptom.self).allSatisfy { $0.checkIn != nil && $0.symptom != nil })
    }

    /// A phone whose clock is far ahead doesn't win for ever: it takes the server's time.
    func testAClockFarAheadTakesTheServersTime() async throws {
        let a = phone()
        a.signIn(account)
        let entry = a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        entry.touch(Date().addingTimeInterval(86_400))
        try a.context.save()
        await a.sync()
        XCTAssertLessThan(entry.updatedAt, Date().addingTimeInterval(60))
        XCTAssertEqual(entry.syncStatus, .synced)
    }

    // MARK: Found by the P3a review (31 Dec 2026), each failing before its fix

    /// A per-day record first seen here as another phone's removal comes empty (the server empties
    /// a tombstone), so answering it again here must write its key's columns: an eating answer's
    /// item and a dose's slot. Before the fix the answer didn't show and the server got
    /// `activity_id ""` and `slot null`.
    func testARecordFirstPulledAsARemovalComesBackWithItsKey() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let day = Date(timeIntervalSince1970: 1_798_588_800)
        let slot = "8D1F2A3B-4C5D-4E6F-8A7B-9C0D1E2F3A4B"
        let medicine = a.medications.add(name: "Estradiol gel", dosage: "2 pumps", timing: "Morning", method: nil)
        EatingLog.set(true, for: "eat.protein", on: day, ownerID: a.owner(), in: a.context)
        EatingLog.set(nil, for: "eat.protein", on: day, ownerID: a.owner(), in: a.context)
        a.medications.setTaken(medicine, on: day, slot: slot, taken: true)
        a.medications.setTaken(medicine, on: day, slot: slot, taken: false)
        await a.sync()
        b.signIn(account)
        await b.sync()

        EatingLog.set(true, for: "eat.protein", on: day, ownerID: b.owner(), in: b.context)
        let onB = try XCTUnwrap(b.one(Medication.self, medicine.id))
        b.medications.setTaken(onB, on: day, slot: slot, taken: true)
        await b.sync()

        XCTAssertEqual(EatingLog.state(for: "eat.protein", on: day, in: b.all(ActivityLog.self)), true)
        XCTAssertTrue(b.medications.isTaken(onB, on: day, slot: slot))
        let answerID = NaturalKeys.activityLogID(activityID: "eat.protein", day: NaturalKeys.dayKey(day))
        XCTAssertEqual(server.stored(RecordType.activityLog, owner: account, id: answerID)?["activity_id"], .string("eat.protein"))
        let doseID = NaturalKeys.medicationLogID(medicationID: medicine.id, day: NaturalKeys.dayKey(day), slot: slot)
        XCTAssertEqual(server.stored(RecordType.medicationLog, owner: account, id: doseID)?["slot"], .string(slot))
    }

    /// Signing out while a pass is waiting on the server leaves nothing of hers on the phone: the
    /// pass stops without applying what it pulled.
    func testSigningOutDuringAPassLeavesNothingBehind() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        a.checkIns.create(mood: .okay, energy: 50, notes: "Private", symptoms: [], date: .now)
        await a.sync()
        b.signIn(account)
        var signedOut = false
        b.provider.afterPullPage = { [unowned b] table in
            guard table == RecordType.checkIn, !signedOut else { return }
            signedOut = true
            _ = b.engine.signOut(confirmingLoss: true) {
                for row in b.all(CheckIn.self) { b.context.delete(row) }
                try? b.context.save()
            }
        }
        await b.sync()

        XCTAssertTrue(signedOut)
        XCTAssertEqual(b.all(CheckIn.self).map(\.notes), [])
        XCTAssertEqual(b.engine.mode, .localOnly)
    }

    /// Turning the backup back on before a sync keeps the deletion she asked for, so rows removed
    /// meanwhile leave the server too.
    func testTurningHealthBackupOffAndOnKeepsTheDeletion() async throws {
        let a = phone()
        a.signIn(account)
        let steps = healthRow(a, "steps")
        a.engine.setHealthUpload(true)
        await a.sync()
        XCTAssertEqual(server.counts(as: account).first { $0.table == RecordType.healthActivitySample }?.live, 1)

        a.engine.setHealthUpload(false)
        a.context.delete(steps)   // removed while off, so noted nowhere
        try a.context.save()
        a.engine.setHealthUpload(true)
        await a.sync()

        XCTAssertEqual(server.counts(as: account).first { $0.table == RecordType.healthActivitySample }?.live, 0)
    }

    /// Signing out with a health deletion still to send warns, as unsent rows do: she withdrew her
    /// consent and the server still has them.
    func testSigningOutWithAHealthDeletionToSendNeedsHerConfirmation() async throws {
        let a = phone()
        a.signIn(account)
        healthRow(a, "steps")
        a.engine.setHealthUpload(true)
        await a.sync()
        a.engine.setHealthUpload(false)

        XCTAssertEqual(a.engine.signOut(confirmingLoss: false) {}, .unsentRows(1))
    }

    /// A removal noted while the pass's deletions are on their way isn't lost when the pass clears
    /// what it sent.
    func testAHealthRemovalDuringTheDeletionsIsKept() async throws {
        let a = phone()
        a.signIn(account)
        let steps = healthRow(a, "steps")
        let flights = healthRow(a, "flightsClimbed")
        a.engine.setHealthUpload(true)
        await a.sync()
        HealthUploadQueue.noteRemoved([steps], in: a.context)
        a.context.delete(steps)
        try a.context.save()
        var removed = false
        a.provider.duringHealthDelete = { [unowned a] in
            guard !removed else { return }
            removed = true
            HealthUploadQueue.noteRemoved([flights], in: a.context)
            a.context.delete(flights)
            try? a.context.save()
        }
        await a.sync()
        await a.sync()

        XCTAssertTrue(removed)
        XCTAssertEqual(server.counts(as: account).first { $0.table == RecordType.healthActivitySample }?.live, 0)
    }

    /// An account id given in upper case (supabase-swift's `UUID.uuidString`) works like the
    /// server's lower case. Before the fix the counts never matched and her edits never went up.
    func testAnUpperCaseAccountIdStillSyncs() async throws {
        let a = phone()
        a.signIn(account.uppercased())
        let entry = a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        let first = try await a.synced()
        XCTAssertEqual(first.verified, true)
        a.checkIns.update(entry, mood: .good, energy: 80, notes: nil, symptoms: [])
        XCTAssertEqual(a.engine.unsentCount, 1)
        await a.sync()
        XCTAssertEqual(server.stored(RecordType.checkIn, owner: account, id: entry.id)?["energy"], .int(80))
        XCTAssertEqual(a.engine.unsentCount, 0)
    }

    /// A check-in and its symptom saved while check-ins are being sent go up together on the next
    /// pass. Before the fix the link went up in the same pass without its check-in, and the other
    /// phone kept it unlinked for good.
    func testACheckInSavedDuringThePushGoesUpWithItsLinks() async throws {
        let a = phone(), b = phone()
        let custom = a.symptoms.findOrCreateCustom(name: "Restless arms", category: .body)
        a.signIn(account)
        await a.sync()
        b.signIn(account)
        await b.sync()
        a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        var saved: CheckIn?
        a.provider.duringPush = { [unowned a] in
            guard saved == nil, a.provider.requests.last == "push \(RecordType.checkIn)" else { return }
            saved = a.checkIns.create(mood: .low, energy: 20, notes: nil, symptoms: [(custom, 2)], date: .now)
        }
        await a.sync()
        let between = try await b.synced()
        await a.sync()
        let after = try await b.synced()

        XCTAssertEqual(between.unlinked, 0)
        XCTAssertEqual(after.unlinked, 0)
        let id = try XCTUnwrap(saved?.id)
        let links = b.all(CheckInSymptom.self).filter { $0.checkIn?.id == id }
        XCTAssertEqual(links.map { $0.symptom?.id }, [custom.id])
    }

    // MARK: Found by the re-review of the fixes (31 Dec 2026), each failing before its fix

    /// Turning the backup off and on again while an upload is on its way keeps her backup: the
    /// batch isn't marked sent, the deletion she asked for runs, and everything goes up again.
    /// Before the fix the batch was marked sent and the kept deletion then emptied the server.
    func testSwitchingHealthBackupOffAndOnDuringAnUploadKeepsHerBackup() async throws {
        let a = phone()
        a.signIn(account)
        healthRow(a, "steps")
        a.engine.setHealthUpload(true)
        var switched = false
        a.provider.duringHealthPush = { [unowned a] in
            guard !switched else { return }
            switched = true
            a.engine.setHealthUpload(false)
            a.engine.setHealthUpload(true)
        }
        let first = try await a.synced()
        XCTAssertEqual(first.healthPushed, 0, "the batch on its way isn't marked sent")
        await a.sync()
        await a.sync()

        XCTAssertTrue(switched)
        XCTAssertEqual(server.counts(as: account).first { $0.table == RecordType.healthActivitySample }?.live, 1)
        XCTAssertEqual(a.engine.unsentCount, 0)
    }

    /// Turning the backup off while an upload is on its way stops it: nothing more goes up, and the
    /// deletion runs before the pass ends.
    func testWithdrawingHealthConsentDuringAnUploadStopsIt() async throws {
        let a = phone()
        a.signIn(account)
        let day = Date(timeIntervalSince1970: 1_798_588_800)
        let hrv = HealthSample(id: NaturalKeys.healthSampleID(typeID: "hrv", day: NaturalKeys.dayKey(day)),
                               typeID: "hrv", day: day, value: 41, unit: "ms", ownerID: account, syncStatus: .pendingUpload)
        a.context.insert(hrv)
        healthRow(a, "steps")
        a.engine.setHealthUpload(true)
        var withdrawn = false
        a.provider.duringHealthPush = { [unowned a] in
            guard !withdrawn else { return }
            withdrawn = true
            a.engine.setHealthUpload(false)
        }
        await a.sync()

        XCTAssertTrue(withdrawn)
        XCTAssertFalse(a.provider.requests.contains("push \(RecordType.healthActivitySample)"), "nothing more goes up")
        XCTAssertTrue(server.counts(as: account).filter { $0.table.hasPrefix("health") }.allSatisfy { $0.live == 0 })
        XCTAssertEqual(a.engine.unsentCount, 0)
    }

    /// A health row removed and imported again while its deletion waited (the same key, so the
    /// same id) goes up again after the deletion. Before the fix the deletion took the new copy off
    /// the server while the phone said it was sent.
    func testAHealthRowImportedAgainDuringItsDeletionGoesUpAgain() async throws {
        let a = phone()
        a.signIn(account)
        let day = Date(timeIntervalSince1970: 1_798_588_800)
        a.context.insert(HealthSample(id: NaturalKeys.healthSampleID(typeID: "hrv", day: NaturalKeys.dayKey(day)),
                                      typeID: "hrv", day: day, value: 41, unit: "ms", ownerID: account, syncStatus: .pendingUpload))
        let steps = healthRow(a, "steps")
        a.engine.setHealthUpload(true)
        var reimported = false
        a.provider.duringHealthPush = { [unowned a, account] in
            guard !reimported else { return }
            reimported = true
            HealthUploadQueue.noteRemoved([steps], in: a.context)
            a.context.delete(steps)
            let again = HealthActivitySample(id: steps.id, date: day, activityID: "steps", amount: 120, ownerID: account)
            again.syncStatus = .pendingUpload
            a.context.insert(again)
            try? a.context.save()
        }
        await a.sync()
        await a.sync()
        await a.sync()

        XCTAssertTrue(reimported)
        XCTAssertEqual(server.counts(as: account).first { $0.table == RecordType.healthActivitySample }?.live, 1)
        XCTAssertEqual(a.engine.unsentCount, 0)
    }

    /// The owner the screens pass for what they write while she syncs (Activities' amounts and
    /// eating answers, the check-in's sleep) is her account, and those rows upload. The screens
    /// passed this phone's id before the fix; `WritePathGuardTests` is what keeps them off it.
    func testWhatTheScreensWriteWhileSheSyncsUploads() async throws {
        let env = AppEnvironment(container: KeelSchema.makeInMemoryContainer(),
                                 syncProvider: { [server] in FakeSyncProvider(server: server!, account: $0) })
        if env.sync.mode == .localOnly {
            env.sync.chooseToSync()
            env.sync.signedIn(account: account)
        }
        let acct = try XCTUnwrap(env.sync.accountID)
        ActivityLogs.setAmount(2, for: "water", on: .now, ownerID: env.ownerID(), in: env.context)
        EatingLog.set(true, for: "eat.protein", on: .now, ownerID: env.ownerID(), in: env.context)
        ActivityLogs.saveManualSleep(7, on: .now, ownerID: env.ownerID(), in: env.context)
        XCTAssertEqual(env.ownerID(), acct)
        XCTAssertEqual(env.sync.unsentCount, 3)
        await env.sync.syncNow()
        XCTAssertEqual(server.counts(as: acct).first { $0.table == RecordType.activityLog }?.live, 3)
        XCTAssertEqual(env.sync.unsentCount, 0)
    }

    // MARK: Found by the P3b review (31 Dec 2026), shared with iOS, each failing before its fix

    /// A row the server dropped for a newer copy, whose fetch was cut off, still comes back. Before
    /// the fix it was marked synced before the fetch, so the phone kept its older copy for good.
    func testADroppedRowWhoseFetchIsCutOffComesBack() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let entry = a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        await a.sync()
        b.signIn(account)
        await b.sync()
        let onB = try XCTUnwrap(b.one(CheckIn.self, entry.id))
        b.checkIns.update(onB, mood: .good, energy: 80, notes: nil, symptoms: [])
        await b.sync()
        await a.sync()   // A has B's 80, and its cursor is past it
        entry.energy = 30
        entry.touch(onB.updatedAt.addingTimeInterval(-60))   // A's clock is behind
        try a.context.save()

        a.provider.requestsLeft = 2   // config and the push; the fetch of the server's copy is cut off
        let cut = try await a.synced()
        XCTAssertNotNil(cut.failure)
        a.provider.requestsLeft = nil
        await a.sync()

        XCTAssertEqual(entry.energy, 80)
        XCTAssertEqual(entry.syncStatus, .synced)
    }

    /// A health row restored from an older backup keeps its random id until the launch step keys it,
    /// and goes up only then. Before the fix it went up under that id, and once keyed the server kept
    /// a copy under the old id that nothing deletes.
    func testARestoredHealthRowWaitsForItsKey() async throws {
        let a = phone()
        a.signIn(account)
        let day = Date(timeIntervalSince1970: 1_798_588_800)
        let restored = UUID()
        a.context.insert(HealthSample(id: restored, typeID: "hrv", day: day, value: 41, unit: "ms", ownerID: account, syncStatus: .pendingUpload))
        try a.context.save()
        a.engine.setHealthUpload(true)
        let waiting = try await a.synced()
        XCTAssertNil(waiting.failure)
        XCTAssertEqual(server.counts(as: account).first { $0.table == RecordType.healthSample }?.live, 0)
        XCTAssertNil(server.stored(RecordType.healthSample, owner: account, id: restored))

        try HealthKeys.giveRowsTheirKeys(in: a.context)
        try a.context.save()
        await a.sync()
        XCTAssertEqual(server.counts(as: account).first { $0.table == RecordType.healthSample }?.live, 1)
        XCTAssertNotNil(server.stored(RecordType.healthSample, owner: account,
                                      id: NaturalKeys.healthSampleID(typeID: "hrv", day: NaturalKeys.dayKey(day))))
    }

    // MARK: Found on the simulator (P3c), failing before its fix

    /// A screen reading the mode hears it change, even on a fresh install with no device record yet.
    /// Before the fix the Back up screen stayed on "Back up and sync" after she had signed in.
    func testAScreenHearsTheModeChangeOnAFreshInstall() {
        let context = TestStore.makeContext()
        let engine = SyncEngine(context: context, makeProvider: nil)
        var heard = 0
        func watch() {
            withObservationTracking { _ = engine.mode; _ = engine.healthUploadOn; _ = engine.lastSyncedAt } onChange: { heard += 1 }
        }
        watch()
        engine.chooseToSync()
        XCTAssertEqual(heard, 1, "choosing to sync")
        watch()
        engine.signedIn(account: account)
        XCTAssertEqual(heard, 2, "signing in")
        watch()
        engine.setHealthUpload(true)
        XCTAssertEqual(heard, 3, "the Health switch")
        XCTAssertEqual(engine.mode, .uploading)
        XCTAssertTrue(engine.healthUploadOn)
    }

    /// Back up and sync shows only in a build with a backend: a debug build backs up to the dev
    /// project; an environment given its own provider (tests, the probe) has no account to sign in to.
    /// Release builds make no account provider at all (`AppEnvironment`, checked by the Release build).
    func testOnlyABuildWithABackendOffersBackupAndSync() throws {
        let given = AppEnvironment(container: KeelSchema.makeInMemoryContainer(),
                                   syncProvider: { [server] in FakeSyncProvider(server: server!, account: $0) })
        XCTAssertFalse(given.offersBackupAndSync)
        XCTAssertNil(given.account())
        guard ProcessInfo.processInfo.environment["KEEL_SYNC_FAKE"] != "1" else { return }
        let debug = AppEnvironment(container: KeelSchema.makeInMemoryContainer())
        XCTAssertTrue(debug.offersBackupAndSync)
        XCTAssertEqual(debug.sync.providersBuilt, 0, "nothing is built until she signs in (S17)")
    }

    // MARK: Found by the P3c provider review and its re-review (1 Jan 2027), failing before the fix

    /// Stop syncing whose reply is lost after the server deleted the account is finished by the
    /// retry, though her session is gone: the server says from the ticket that the account is gone.
    /// Before the first fix every retry failed, and her only way out, Sign out, erased the phone
    /// believing her entries were safe on the server.
    func testALostReplyToStopSyncingIsFinishedOnRetry() async throws {
        let a = phone()
        a.signIn(account)
        a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        await a.sync()
        a.provider.afterDeleteAccount = { [unowned a] in
            a.provider.afterDeleteAccount = nil
            throw SyncError.offline   // the server deleted it; the reply never came
        }
        do {
            try await a.engine.stopSyncing()
            XCTFail("the reply was lost")
        } catch {}
        XCTAssertTrue(server.counts(as: account).allSatisfy { $0.live == 0 && $0.tombstones == 0 })
        XCTAssertEqual(a.engine.mode, .syncing)
        XCTAssertTrue(a.engine.deletionPending, "Back up and sync says so, and signing out warns her")
        let waiting = await a.engine.syncNow()
        XCTAssertNil(waiting, "nothing more goes up to an account she asked to delete")

        a.provider.signedOut = true   // the account's sessions went with it
        try await a.engine.stopSyncing()
        XCTAssertEqual(a.engine.mode, .localOnly)
        XCTAssertFalse(a.engine.deletionPending)
        XCTAssertEqual(a.checkIns.all().count, 1)
    }

    /// The re-review's finding: a session that's gone after an unanswered request is not proof the
    /// account was deleted (revoked sessions look the same). The server's answer about the ticket
    /// decides; here the request never arrived, so she stays signed in and signs in again. Before
    /// the fix the phone left sync, and Delete account erased it, with the account untouched.
    func testADeadSessionAfterAnUnansweredRequestIsNotTakenAsDeleted() async throws {
        let a = phone()
        a.signIn(account)
        a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        await a.sync()
        a.provider.offline = true   // the first request never leaves the phone
        do {
            try await a.engine.deleteAccount(erase: { XCTFail("nothing may be erased") })
            XCTFail("offline")
        } catch SyncError.offline {}
        XCTAssertTrue(a.engine.deletionPending)
        a.provider.offline = false
        a.provider.signedOut = true   // later her session is gone, the account untouched
        do {
            try await a.engine.deleteAccount(erase: { XCTFail("nothing may be erased") })
            XCTFail("the account is still there")
        } catch SyncError.signedOut {}
        XCTAssertEqual(a.engine.mode, .syncing)
        XCTAssertFalse(a.engine.deletionPending)
        XCTAssertTrue(a.engine.needsSignIn)
        XCTAssertEqual(server.counts(as: account).first { $0.table == "check_ins" }?.live, 1)
        XCTAssertEqual(a.checkIns.all().count, 1)
    }

    /// Asking about the ticket with no connection settles nothing: the ticket stays for next time.
    func testAskingAboutTheTicketOfflineKeepsIt() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.offline = true
        do { try await a.engine.stopSyncing() } catch {}
        a.provider.signedOut = true   // and still no connection for the question
        do {
            try await a.engine.stopSyncing()
            XCTFail("offline")
        } catch SyncError.offline {}
        XCTAssertTrue(a.engine.deletionPending)
        XCTAssertEqual(a.engine.mode, .syncing)
    }

    /// The server answering that it deleted nothing clears the ticket: she can sync, or ask again.
    func testARefusedDeletionForgetsTheTicket() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.requestsLeft = 0   // (offline) the first ask
        do { try await a.engine.stopSyncing() } catch {}
        XCTAssertTrue(a.engine.deletionPending)
        a.provider.requestsLeft = nil
        a.provider.refuseDeletion = true
        do {
            try await a.engine.stopSyncing()
            XCTFail("refused")
        } catch SyncError.refused {}
        XCTAssertFalse(a.engine.deletionPending)
        let again = await a.engine.syncNow()
        XCTAssertNotNil(again, "passes run again")
    }

    /// Delete account after a lost reply erases the phone only once the server says it's gone.
    func testDeleteAccountAfterALostReplyErasesOnceTheServerSaysSo() async throws {
        let a = phone()
        a.signIn(account)
        a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        await a.sync()
        a.provider.afterDeleteAccount = { [unowned a] in
            a.provider.afterDeleteAccount = nil
            throw SyncError.offline
        }
        var erased = 0
        do { try await a.engine.deleteAccount(erase: { erased += 1 }) } catch {}
        XCTAssertEqual(erased, 0)
        a.provider.signedOut = true
        try await a.engine.deleteAccount(erase: { erased += 1 })
        XCTAssertEqual(erased, 1)
        XCTAssertEqual(a.engine.mode, .localOnly)
    }

    // MARK: Found by the third review (1 Jan 2027)

    /// A lost reply, no session, and the server saying the request arrived but nothing was deleted:
    /// she's asked to sign in again, and the ticket goes.
    func testALostReplyThenNotDeletedAsksHerToSignIn() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.loseReplyAfterRecording = true
        do { try await a.engine.stopSyncing() } catch {}
        XCTAssertTrue(a.engine.deletionPending)
        a.provider.loseReplyAfterRecording = false
        a.provider.signedOut = true
        do {
            try await a.engine.stopSyncing()
            XCTFail("not deleted")
        } catch SyncError.signedOut {}
        XCTAssertFalse(a.engine.deletionPending)
        XCTAssertTrue(a.engine.needsSignIn)
        XCTAssertEqual(a.engine.mode, .syncing)
    }

    /// A status call that fails without an answer (the function missing, a garbled reply) settles
    /// nothing: offline, the ticket kept. Before, it read as "the server said no".
    func testAStatusThatIsntAnAnswerKeepsTheTicket() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.offline = true
        do { try await a.engine.stopSyncing() } catch {}
        a.provider.offline = false
        a.provider.signedOut = true
        a.provider.statusFails = true
        do {
            try await a.engine.stopSyncing()
            XCTFail("no answer")
        } catch SyncError.offline {}
        XCTAssertTrue(a.engine.deletionPending)
    }

    /// Keep my account: nothing was deleted, so the ticket goes and backups start again.
    func testKeepingTheAccountResumesBackups() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.offline = true
        do { try await a.engine.stopSyncing() } catch {}
        XCTAssertTrue(a.engine.deletionPending)
        do {
            try await a.engine.keepAccount()
            XCTFail("offline")
        } catch SyncError.offline {}
        XCTAssertTrue(a.engine.deletionPending, "no answer changes nothing")
        a.provider.offline = false
        let left = try await a.engine.keepAccount()
        XCTAssertFalse(left)
        XCTAssertFalse(a.engine.deletionPending)
        let pass = await a.engine.syncNow()
        XCTAssertNotNil(pass)
    }

    /// Keep my account, but the server had deleted it: this phone leaves sync keeping everything.
    func testKeepingAnAccountAlreadyDeletedLeavesKeepingEverything() async throws {
        let a = phone()
        a.signIn(account)
        a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        await a.sync()
        a.provider.afterDeleteAccount = { [unowned a] in
            a.provider.afterDeleteAccount = nil
            throw SyncError.offline
        }
        do { try await a.engine.deleteAccount(erase: { XCTFail("nothing erased") }) } catch {}
        let left = try await a.engine.keepAccount()
        XCTAssertTrue(left)
        XCTAssertEqual(a.engine.mode, .localOnly)
        XCTAssertEqual(a.checkIns.all().count, 1)
    }

    /// The review's finding: her account deleted from another phone, this one can't sign in and
    /// can't prove it. She can now stop syncing here and keep everything; before, Sign out (erasing
    /// the phone) was the only way out.
    func testAPhoneThatCantReachItsAccountCanStopSyncingKeepingEverything() async throws {
        let a = phone()
        a.signIn(account)
        a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        await a.sync()
        XCTAssertThrowsError(try a.engine.leaveWithoutAccount(), "only when her session is gone")
        server.deleteAccount(account)   // from her other phone
        a.provider.signedOut = true
        await a.sync()
        XCTAssertTrue(a.engine.needsSignIn)
        try a.engine.leaveWithoutAccount()
        XCTAssertEqual(a.engine.mode, .localOnly)
        XCTAssertEqual(a.checkIns.all().count, 1)
    }

    /// Erasing everything (the app's Delete all my data) while a pass waits on the server: nothing
    /// it fetched is applied afterwards. Through the app, so the app must tell the engine.
    func testErasingDuringAPassAppliesNothingFromIt() async throws {
        let b = phone()
        b.signIn(account)
        b.checkIns.create(mood: .good, energy: 70, notes: "from the other phone", symptoms: [], date: .now)
        await b.sync()
        var app: AppEnvironment?
        let env = AppEnvironment(container: KeelSchema.makeInMemoryContainer(),
                                 syncProvider: { [server] account in
                                     let provider = FakeSyncProvider(server: server!, account: account)
                                     provider.afterPullPage = { _ in app?.eraseAllData() }   // mid-pass
                                     return provider
                                 })
        app = env
        if env.sync.mode == .localOnly { env.sync.chooseToSync(); env.sync.signedIn(account: account) }
        await env.sync.syncNow()
        XCTAssertEqual(try env.context.fetch(FetchDescriptor<CheckIn>()).filter { $0.deletedAt == nil }.count, 0)
    }

    // MARK: Found by the fourth review (1 Jan 2027)

    /// "Pending" (the deletion may still be running) is no answer: the ticket stays, on a retry and
    /// on Keep my account.
    func testAPendingDeletionKeepsTheTicket() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.loseReplyAfterRecording = true
        do { try await a.engine.stopSyncing() } catch {}
        a.provider.loseReplyAfterRecording = false
        a.provider.signedOut = true
        a.provider.statusPending = true
        do {
            try await a.engine.stopSyncing()
            XCTFail("pending")
        } catch SyncError.notSettled {}
        XCTAssertTrue(a.engine.deletionPending)
        do {
            try await a.engine.keepAccount()
            XCTFail("pending")
        } catch SyncError.notSettled {}
        XCTAssertTrue(a.engine.deletionPending, "Keep my account doesn't forget a deletion that may still happen")
    }

    /// One leaving action at a time: Keep my account while Stop syncing waits on the server is
    /// refused (not queued), and the ticket the first one needs stays (fifth review).
    func testASecondLeavingActionIsRefusedWhileTheFirstRuns() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        var second: Error?
        var leavingMeanwhile = false
        a.provider.duringDeleteAccount = { [unowned a] in
            leavingMeanwhile = a.engine.isLeaving
            do { try await a.engine.keepAccount() } catch { second = error }
        }
        a.provider.loseReplyAfterRecording = true
        XCTAssertFalse(a.engine.isLeaving)
        do { try await a.engine.stopSyncing() } catch {}
        XCTAssertEqual(second as? SyncError, .alreadyLeaving)
        XCTAssertTrue(leavingMeanwhile, "a screen sees it's under way")
        XCTAssertFalse(a.engine.isLeaving, "and that it's over, though it threw")
        XCTAssertTrue(a.engine.deletionPending, "the ticket of the request that may have arrived stays")
    }

    /// The seventh review's finding: an untick on one phone stays, even when the other phone
    /// auto-logs the dose before it has pulled the untick. Before, its later stamp won and the dose
    /// came back ticked on both.
    func testAnUntickStaysWhenTheOtherPhoneAutoLogsBeforePulling() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        b.signIn(account)
        let medicine = a.medications.add(name: "Estradiol gel", dosage: "2 pumps", timing: "Morning", method: nil)
        medicine.autoLogDoses = true
        medicine.schedule = DoseSchedule(kind: .weekly, slots: [DoseSlot(weekdays: Set(1...7), hour: 0)])
        medicine.touch()
        try a.context.save()
        await a.sync()
        await b.sync()
        let today = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: .now)!
        XCTAssertEqual(a.medications.autoLogTodaysDueDoses(now: today).count, 1)
        a.medications.clearTaken(medicine, on: today)   // she unticks it on A
        await a.sync()
        let onB = try XCTUnwrap(b.medications.active().first)
        XCTAssertEqual(b.medications.autoLogTodaysDueDoses(now: today.addingTimeInterval(3600)).count, 1, "B hasn't pulled it yet")
        await b.sync()
        await a.sync()
        XCTAssertFalse(a.medications.isTaken(medicine, on: today, slot: medicine.schedule.slots[0].id.uuidString), "A: it stays unticked")
        XCTAssertFalse(b.medications.isTaken(onB, on: today, slot: onB.schedule.slots[0].id.uuidString), "B: so does it there")
    }

    /// "Keel is still working on that." only for an action started before she came back (ninth review).
    func testTheStillWorkingLineIsOnlyForAnActionFromBefore() {
        XCTAssertTrue(BackupSyncView.showsStillWorking(engineLeaving: true, ownLeaving: false))
        XCTAssertFalse(BackupSyncView.showsStillWorking(engineLeaving: true, ownLeaving: true), "her own, just started")
        XCTAssertFalse(BackupSyncView.showsStillWorking(engineLeaving: false, ownLeaving: false))
    }

    /// Keep my account with nothing pending (settled meanwhile) makes no claim (sixth review).
    func testKeepingWithNothingPendingMakesNoClaim() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        do {
            try await a.engine.keepAccount()
            XCTFail("nothing to keep")
        } catch SyncError.nothingPending {}
    }

    /// Leaving without the account waits while a deletion isn't settled.
    func testLeavingWithoutTheAccountWaitsForAPendingDeletion() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.signedOut = true
        await a.sync()
        XCTAssertTrue(a.engine.needsSignIn)
        a.provider.signedOut = false
        a.provider.offline = true
        do { try await a.engine.stopSyncing() } catch {}   // her session back, then no answer
        XCTAssertTrue(a.engine.deletionPending)
        XCTAssertThrowsError(try a.engine.leaveWithoutAccount(), "the deletion she asked for may have happened")
    }

    /// A Health deletion she asked for that hasn't gone is named when she leaves without her account.
    func testAQueuedHealthDeletionIsKnown() async throws {
        let a = phone()
        a.signIn(account)
        a.engine.setHealthUpload(true)
        await a.sync()
        XCTAssertFalse(a.engine.healthDeletionQueued)
        a.engine.setHealthUpload(false)
        XCTAssertTrue(a.engine.healthDeletionQueued)
    }

    /// With no session and nothing ever sent, stopping sync asks her to sign in again.
    func testStopSyncingThatNeverReachedTheServerIsNotTakenAsDone() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.signedOut = true
        for _ in 0..<2 {
            do {
                try await a.engine.stopSyncing()
                XCTFail("nothing was sent")
            } catch SyncError.signedOut {}
        }
        XCTAssertEqual(a.engine.mode, .syncing)
        XCTAssertTrue(a.engine.needsSignIn)
    }

    /// A pass that finds her session gone asks her to sign in again, to this account only.
    func testALostSessionAsksHerToSignInAgain() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.signedOut = true
        await a.sync()
        XCTAssertTrue(a.engine.needsSignIn)
        XCTAssertThrowsError(try a.engine.sessionRenewed(account: "0b0b0b0b-0000-4000-8000-000000000001"))
        XCTAssertTrue(a.engine.needsSignIn)
        try a.engine.sessionRenewed(account: account.uppercased())
        XCTAssertFalse(a.engine.needsSignIn)
        a.provider.signedOut = false
        await a.sync()
        XCTAssertFalse(a.engine.needsSignIn)
    }

    /// A deletion waiting to be settled isn't an unsent change: signing out says what it is instead.
    func testAPendingDeletionIsNotCountedAsUnsentChanges() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.offline = true
        do { try await a.engine.stopSyncing() } catch {}
        XCTAssertTrue(a.engine.deletionPending)
        XCTAssertEqual(a.engine.unsentCount, 0)
    }

    /// The re-review: Delete all my data while connecting left the screen's mode at connecting.
    func testErasingWhileConnectingLeavesTheScreenLocalOnly() throws {
        let env = AppEnvironment(container: KeelSchema.makeInMemoryContainer(),
                                 syncProvider: { [server] in FakeSyncProvider(server: server!, account: $0) })
        if env.sync.mode != .localOnly { throw XCTSkip("KEEL_SYNC_FAKE starts it signed in") }
        env.sync.chooseToSync()
        XCTAssertEqual(env.sync.mode, .connecting)
        env.eraseAllData()
        XCTAssertEqual(env.sync.mode, .localOnly, "Back up and sync would open on the sign-in form")
    }

    @discardableResult
    private func healthRow(_ p: Phone, _ activityID: String) -> HealthActivitySample {
        let day = Date(timeIntervalSince1970: 1_798_588_800)
        let row = HealthActivitySample(id: NaturalKeys.healthActivitySampleID(activityID: activityID, day: NaturalKeys.dayKey(day)),
                                       date: day, activityID: activityID, amount: 100, ownerID: account)
        row.syncStatus = .pendingUpload
        p.context.insert(row)
        try? p.context.save()
        return row
    }
}
