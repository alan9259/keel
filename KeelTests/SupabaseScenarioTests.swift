import XCTest
import SwiftData
@testable import Keel

/// The sync scenarios through the real Supabase provider against the dev project (plan P3c, gate:
/// "S1 to S21 through the real Supabase provider against dev"). They run only when given test
/// accounts (`tools/sync/dev_integration.sh`, which makes them already confirmed, one per test, turns
/// sync on for the run, then deletes them and puts the kill switch back), so the normal suite stays
/// offline. Each test signs in to its own empty account; its phones share that session.
///
/// S11 (the kill switch) isn't here: the switch is the whole project's, so the script owns it. It's
/// covered by the fake (`SyncScenarioTests`), P2's pgTAP test of `app_config`, and the simulator gate.
@MainActor
final class SupabaseScenarioTests: XCTestCase {

    private struct Account: Decodable {
        let email: String
        let password: String
        let id: String
    }

    private static let accounts: [Account]? = {
        guard let path = ProcessInfo.processInfo.environment["KEEL_DEV_ACCOUNTS"],
              let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONDecoder().decode([Account].self, from: data)
    }()
    private static var taken = 0

    private var backend: SupabaseBackend!
    private var account: String!
    private var credentials: (email: String, password: String)!
    /// The server, read as her account.
    private var server: SupabaseSyncProvider!
    private var zoneBefore: TimeZone!

    override func setUp() async throws {
        try await super.setUp()
        guard let all = Self.accounts else { throw XCTSkip("needs the dev project: tools/sync/dev_integration.sh") }
        guard Self.taken < all.count else { throw XCTSkip("not enough test accounts for this run") }
        let mine = all[Self.taken]
        Self.taken += 1
        zoneBefore = NSTimeZone.default
        backend = SupabaseBackend(url: DevProject.url, key: DevProject.publishableKey,
                                  storage: MemoryAuthStorage(), storageKey: "test-\(UUID().uuidString)")
        credentials = (mine.email, mine.password)
        account = try await SupabaseAccountProvider(backend: backend).signIn(email: mine.email, password: mine.password)
        XCTAssertEqual(account, mine.id.lowercased())
        server = SupabaseSyncProvider(backend: backend)
    }

    override func tearDown() async throws {
        if let zoneBefore { NSTimeZone.default = zoneBefore }
        try await super.tearDown()
    }

    /// The real provider with the controls the fake has built in: no connection, a cut-off after a
    /// number of requests, an edit while a push is on its way, another phone between pull pages.
    @MainActor
    final class Controlled: SyncProvider {
        let inner: SyncProvider
        var offline = false
        var requestsLeft: Int?
        var duringPush: (() -> Void)?
        var afterPullPage: ((String) async -> Void)?
        private(set) var requests: [String] = []

        init(_ inner: SyncProvider) { self.inner = inner }

        private func request(_ name: String) throws {
            if offline { throw SyncError.offline }
            if let left = requestsLeft {
                guard left > 0 else { throw SyncError.offline }
                requestsLeft = left - 1
            }
            requests.append(name)
        }

        func config() async throws -> SyncConfig { try request("config"); return try await inner.config() }
        func push(_ table: String, _ records: [RemoteRecord]) async throws -> [RemoteRecord] {
            try request("push \(table)")
            let stored = try await inner.push(table, records)
            duringPush?()
            return stored
        }
        func pull(_ table: String, after cursor: Int64, limit: Int) async throws -> [RemoteRecord] {
            try request("pull \(table)")
            let page = try await inner.pull(table, after: cursor, limit: limit)
            await afterPullPage?(table)
            return page
        }
        func fetch(_ table: String, ids: [UUID]) async throws -> [RemoteRecord] { try request("fetch \(table)"); return try await inner.fetch(table, ids: ids) }
        func counts() async throws -> [String: SyncCount] { try request("counts"); return try await inner.counts() }
        func pushHealth(_ table: String, _ records: [RemoteRecord]) async throws { try request("push \(table)"); try await inner.pushHealth(table, records) }
        func deleteHealth(_ table: String, ids: [UUID]) async throws { try request("delete \(table)"); try await inner.deleteHealth(table, ids: ids) }
        func deleteAllHealth() async throws { try request("delete all health"); try await inner.deleteAllHealth() }
        func deleteAccount(ticket: String) async throws { try request("delete account"); try await inner.deleteAccount(ticket: ticket) }
        func deletionStatus(ticket: String) async throws -> DeletionStatus {
            try request("deletion status")
            return try await inner.deletionStatus(ticket: ticket)
        }
    }

    /// One phone: a store and its engine on the dev project, as this test's account.
    @MainActor
    final class Phone {
        let context = TestStore.makeContext()
        let provider: Controlled
        let engine: SyncEngine
        private(set) var outcomes: [RemoteApplier.Outcome] = []

        init(backend: SupabaseBackend) {
            let provider = Controlled(SupabaseSyncProvider(backend: backend))
            self.provider = provider
            engine = SyncEngine(context: context, makeProvider: { _ in provider }, appVersion: "1.1.0")
            engine.afterPull = { [unowned self] in self.outcomes.append($0) }
            symptoms.syncBuiltIns()
        }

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

        func synced() async throws -> SyncReport {
            let report = await engine.syncNow()
            return try XCTUnwrap(report)
        }

        func all<T: PersistentModel>(_ type: T.Type) -> [T] { (try? context.fetch(FetchDescriptor<T>())) ?? [] }
        func one<T: PersistentModel & Syncable>(_ type: T.Type, _ id: UUID) -> T? { all(type).first { $0.id == id } }

        func counts(_ account: String) -> [String: SyncCount] {
            Dictionary(uniqueKeysWithValues: SyncModels.entries.map { ($0.table, $0.count(context, account)) })
        }
    }

    private func phone() -> Phone { Phone(backend: backend) }

    private func serverCounts() async throws -> [String: SyncCount] { try await server.counts() }

    private func stored(_ table: String, _ id: UUID) async throws -> RemoteRecord? { try await server.fetch(table, ids: [id]).first }

    private let none = SyncCount(live: 0, tombstones: 0)

    private func markEverythingSynced(_ p: Phone) {
        func mark<T: PersistentModel & Syncable>(_ type: T.Type) { for row in p.all(type) { row.syncStatus = .synced } }
        mark(UserProfile.self); mark(CheckIn.self); mark(Symptom.self); mark(SymptomChoice.self)
        mark(CheckInSymptom.self); mark(CycleEntry.self); mark(Medication.self); mark(MedicationLog.self)
        mark(ActivityLog.self)
        try? p.context.save()
    }

    private func seed(_ p: Phone, day: Date = Date(timeIntervalSince1970: 1_798_588_800)) {
        p.users.upsertProfile(firstName: "Mischa", email: nil, appleUserID: nil)
        let custom = p.symptoms.findOrCreateCustom(name: "Restless arms", category: .body)
        let builtIn = p.all(Symptom.self).first { !$0.isCustom && $0.name == "Hot flushes" }!
        p.symptoms.move(builtIn, toCategoryRaw: SymptomCategory.sleep.rawValue)
        let medicine = p.medications.add(name: "Estradiol gel", dosage: "2 pumps", timing: "Morning", method: nil)
        p.medications.setTaken(medicine, on: day, slot: nil, taken: true)
        p.checkIns.create(mood: .good, energy: 70, notes: "Slept well", symptoms: [(custom, 2), (builtIn, 3)], date: day)
        let deleted = p.checkIns.create(mood: .low, energy: 20, notes: nil, symptoms: [], date: day)
        p.checkIns.delete(deleted)
        p.cycle.setFlow(.medium, on: day)
        ActivityLogs.setAmount(4, for: "water", on: day, ownerID: p.owner(), in: p.context)
    }

    // MARK: S1, S2, S3

    func testS1_FirstUploadOfAFullStoreThatSaysItIsSynced() async throws {
        let a = phone()
        seed(a)
        markEverythingSynced(a)
        a.signIn(account)
        let report = try await a.synced()

        XCTAssertNil(report.failure)
        XCTAssertEqual(report.verified, true)
        XCTAssertEqual(a.engine.mode, .syncing)
        let there = try await serverCounts()
        XCTAssertEqual(there.filter { $0.value != none }, a.counts(account).filter { $0.value != none })
        XCTAssertEqual(there[RecordType.checkIn], SyncCount(live: 1, tombstones: 1))
        XCTAssertEqual(there[RecordType.symptom], SyncCount(live: 1, tombstones: 0), "built-ins stay on the phone")
        XCTAssertEqual(there[RecordType.symptomChoice], SyncCount(live: 1, tombstones: 0))
    }

    func testS2_AnUploadCutOffPartWayResumesWithNoDuplicates() async throws {
        let a = phone()
        for n in 0..<7 { a.checkIns.create(mood: .okay, energy: n * 10, notes: nil, symptoms: [], date: .now) }
        a.engine.batchSize = 2
        a.signIn(account)
        a.provider.requestsLeft = 4
        let cut = try await a.synced()
        XCTAssertNotNil(cut.failure)
        let sentBefore = a.all(CheckIn.self).filter { $0.syncStatus == .synced }.count
        XCTAssertGreaterThan(sentBefore, 0)
        XCTAssertLessThan(sentBefore, 7)

        a.provider.requestsLeft = nil
        let resumed = try await a.synced()
        XCTAssertNil(resumed.failure)
        XCTAssertEqual(resumed.pushed, 7 - sentBefore)
        let there = try await serverCounts()
        XCTAssertEqual(there[RecordType.checkIn], SyncCount(live: 7, tombstones: 0))
        XCTAssertEqual(resumed.verified, true)
    }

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
        let there = try await serverCounts()
        XCTAssertEqual(there[RecordType.checkIn], SyncCount(live: 1, tombstones: 0))
    }

    // MARK: S4, S5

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
        XCTAssertEqual(entry.syncStatus, .pendingUpload)
        await a.sync()
        let kept = try await stored(RecordType.checkIn, entry.id)
        XCTAssertEqual(kept?.fields["energy"]?.asInt, 90)
        XCTAssertEqual(kept?.fields["notes"]?.asString, "Changed while sending")
        XCTAssertEqual(entry.syncStatus, .synced)
    }

    func testS5_TheLaterEditWinsOnBothPhones() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let entry = a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        await a.sync()
        b.signIn(account)
        await b.sync()
        let onB = try XCTUnwrap(b.one(CheckIn.self, entry.id))
        let now = Date()
        entry.energy = 30
        entry.touch(now.addingTimeInterval(10))
        onB.energy = 80
        onB.touch(now.addingTimeInterval(20))
        try a.context.save(); try b.context.save()
        await b.sync()
        let report = try await a.synced()
        XCTAssertEqual(report.dropped, 1, "the real server kept B's later edit and returned nothing for A's")
        XCTAssertEqual(entry.energy, 80)
        let kept = try await stored(RecordType.checkIn, entry.id)
        XCTAssertEqual(kept?.fields["energy"]?.asInt, 80)
    }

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
        let kept = try await stored(RecordType.checkIn, id)
        XCTAssertEqual(kept?.fields["energy"]?.asInt, 70)
    }

    // MARK: S6 to S10

    func testS6_ADeleteReachesTheOtherPhoneAndEndsItsReminders() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let entry = a.checkIns.create(mood: .okay, energy: 50, notes: "Private note", symptoms: [], date: .now)
        let medicine = a.medications.add(name: "Magnesium", dosage: "300 mg", timing: "Evening", method: nil)
        await a.sync()
        b.signIn(account)
        await b.sync()
        a.checkIns.delete(entry)
        a.medications.archive(medicine)
        await a.sync()
        await b.sync()
        XCTAssertTrue(b.checkIns.all().isEmpty)
        XCTAssertNotNil(b.one(CheckIn.self, entry.id)?.deletedAt)
        XCTAssertTrue(b.medications.active().isEmpty)
        XCTAssertTrue(b.outcomes.last?.endedMedicines.contains(medicine.id) == true)
        let tombstone = try await stored(RecordType.checkIn, entry.id)
        XCTAssertNotNil(tombstone?.deletedAt)
        XCTAssertTrue(tombstone?.fields.isEmpty == true, "the real server empties a tombstone")
    }

    func testS7_TheSameDoseFromTwoPhonesIsOneRow() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let medicine = a.medications.add(name: "Estradiol gel", dosage: "2 pumps", timing: "Morning", method: nil)
        await a.sync()
        b.signIn(account)
        await b.sync()
        let onB = try XCTUnwrap(b.one(Medication.self, medicine.id))
        a.medications.setTaken(medicine, on: .now, slot: nil, taken: true)
        b.medications.setTaken(onB, on: .now, slot: nil, taken: true)
        await a.sync()
        await b.sync()
        await a.sync()
        let there = try await serverCounts()
        XCTAssertEqual(there[RecordType.medicationLog], SyncCount(live: 1, tombstones: 0))
        XCTAssertEqual(a.all(MedicationLog.self).count, 1)
        XCTAssertEqual(b.all(MedicationLog.self).count, 1)
    }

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
        XCTAssertNil(b.users.onboardingCompletedAt)
        XCTAssertFalse(b.users.healthKitAuthorized)
        XCTAssertEqual(b.counts(account), a.counts(account))
    }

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
        XCTAssertEqual(b.all(MedicationLog.self).map(\.day), ["2026-03-02"])
        XCTAssertEqual(b.all(MedicationLog.self).map(\.date), [EntryDays.start(of: "2026-03-02")!])
        XCTAssertEqual(b.all(CycleEntry.self).map(\.day), ["2026-03-02"])
        XCTAssertEqual(b.all(ActivityLog.self).map(\.day), ["2026-03-02"])
    }

    // MARK: S12, S13, S14, S15, S16

    func testS12_SigningOutWithUnsentRowsNeedsHerConfirmation() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        a.provider.offline = true
        a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        var erased = 0
        XCTAssertEqual(a.engine.signOut(confirmingLoss: false) { erased += 1 }, .unsentRows(1))
        XCTAssertEqual(erased, 0)
        XCTAssertEqual(a.engine.signOut(confirmingLoss: true) { erased += 1 }, .signedOut)
        XCTAssertEqual(a.engine.mode, .localOnly)
    }

    /// D14 through the real `delete-account` function: the account and every row of it go.
    func testS13_DeletingTheAccountClearsServerAndPhone() async throws {
        let a = phone()
        a.signIn(account)
        a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        await a.sync()
        let before = try await serverCounts()
        XCTAssertEqual(before[RecordType.checkIn]?.live, 1)
        let witness = try await signedInElsewhere()
        var erased = false
        try await a.engine.deleteAccount { erased = true }
        XCTAssertTrue(erased)
        XCTAssertEqual(a.engine.mode, .localOnly)
        XCTAssertNil(backend.accountID, "signed out here too")
        try await assertTheAccountIsGone(witness)
    }

    /// Another session of the same account, still holding its token after this phone's goes.
    private func signedInElsewhere() async throws -> SupabaseSyncProvider {
        let other = SupabaseBackend(url: DevProject.url, key: DevProject.publishableKey,
                                    storage: MemoryAuthStorage(), storageKey: "witness-\(UUID().uuidString)")
        _ = try await SupabaseAccountProvider(backend: other).signIn(email: credentials.email, password: credentials.password)
        return SupabaseSyncProvider(backend: other)
    }

    /// The server deleted the account: its rows are gone (the other session reads nothing) and its
    /// password no longer signs in (P3c review: the old check only saw this phone's own sign-out).
    private func assertTheAccountIsGone(_ witness: SupabaseSyncProvider) async throws {
        if let counts = try? await witness.counts() {
            XCTAssertTrue(counts.values.allSatisfy { $0 == none }, "rows left: \(counts.filter { $0.value != none })")
        }
        let again = SupabaseBackend(url: DevProject.url, key: DevProject.publishableKey,
                                    storage: MemoryAuthStorage(), storageKey: "again-\(UUID().uuidString)")
        do {
            _ = try await SupabaseAccountProvider(backend: again).signIn(email: credentials.email, password: credentials.password)
            XCTFail("the deleted account still signs in")
        } catch SyncError.refused {
            // The server's answer (invalid credentials), not a lost connection.
        }
    }

    /// Asking twice is safe: a reply lost after the server deleted the account doesn't strand her
    /// (the function answers for an account that's gone; P3c review).
    func testAskingToDeleteTwiceIsSafe() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        let token = try await backend.accessToken()
        let ticket = DeletionTicket.make()
        let provider = SupabaseSyncProvider(backend: backend)
        let before = try await provider.deletionStatus(ticket: ticket)
        XCTAssertEqual(before, .unknown, "no request with it yet")
        try await provider.deleteAccount(ticket: ticket)
        // The same token again (deleteAccount signed out here, so no stored session replaces it),
        // as a retry after a lost reply sends it: an answer, not an error.
        try await backend.deleteAccount(accessToken: token)
        // And with no session at all, the ticket says it's done.
        let after = try await provider.deletionStatus(ticket: ticket)
        XCTAssertEqual(after, .deleted)
    }

    /// A lost reply, then a session that's gone: the phone asks the server about its ticket and
    /// leaves sync only because the server says the account is gone (P3c re-review).
    func testALostReplyIsSettledByTheTicket() async throws {
        let a = phone()
        a.signIn(account)
        await a.sync()
        let ticket = DeletionTicket.make()
        try await SupabaseSyncProvider(backend: backend, account: account).deleteAccount(ticket: ticket)
        // As if that reply was lost: the phone still has the ticket and no session.
        let state = try XCTUnwrap(try a.context.fetch(FetchDescriptor<DeviceState>()).first)
        state.deletionTicket = ticket
        try a.context.save()
        a.engine.refresh()
        try await a.engine.stopSyncing()
        XCTAssertEqual(a.engine.mode, .localOnly)
    }

    func testS14_HealthBacksUpOnlyWithHerConsentAndLeavesWhenSheWithdrawsIt() async throws {
        let a = phone()
        a.signIn(account)
        let day = Date()
        let hrvID = NaturalKeys.healthSampleID(typeID: "hrv", day: NaturalKeys.dayKey(day))
        a.context.insert(HealthSample(id: hrvID, typeID: "hrv", day: day, value: 41, unit: "ms", ownerID: account, syncStatus: .pendingUpload))
        let steps = HealthActivitySample(id: NaturalKeys.healthActivitySampleID(activityID: "steps", day: NaturalKeys.dayKey(day)),
                                         date: day, activityID: "steps", amount: 8000, ownerID: account)
        steps.syncStatus = .pendingUpload
        a.context.insert(steps)
        try a.context.save()
        await a.sync()
        var there = try await serverCounts()
        XCTAssertTrue(there.filter { $0.key.hasPrefix("health") }.allSatisfy { $0.value.live == 0 })

        a.engine.setHealthUpload(true)
        await a.sync()
        there = try await serverCounts()
        XCTAssertEqual(there[RecordType.healthSample]?.live, 1)
        XCTAssertEqual(there[RecordType.healthActivitySample]?.live, 1)

        HealthUploadQueue.noteRemoved([steps], in: a.context)
        a.context.delete(steps)
        try a.context.save()
        await a.sync()
        there = try await serverCounts()
        XCTAssertEqual(there[RecordType.healthActivitySample]?.live, 0)

        a.engine.setHealthUpload(false)
        let off = try await a.synced()
        XCTAssertTrue(off.healthDeletedAll)
        there = try await serverCounts()
        XCTAssertTrue(there.filter { $0.key.hasPrefix("health") }.allSatisfy { $0.value.live == 0 })
    }

    func testS15_ARestoreWhileSyncingMergesNewestWins() async throws {
        let old = TestStore.makeContext()
        let kept = UUID(), added = UUID(), replaced = UUID()
        let then = Date().addingTimeInterval(-86_400 * 10)
        old.insert(CheckIn(id: kept, date: then, mood: .low, energy: 20, ownerID: "local-old", createdAt: then, updatedAt: then))
        old.insert(CheckIn(id: added, date: then, mood: .okay, energy: 40, ownerID: "local-old", createdAt: then, updatedAt: then))
        old.insert(CheckIn(id: replaced, date: then, mood: .great, energy: 95, ownerID: "local-old", createdAt: then,
                           updatedAt: Date().addingTimeInterval(-60)))
        try old.save()
        let file = try BackupService.export(context: old)
        let a = phone()
        a.signIn(account)
        a.context.insert(CheckIn(id: kept, date: then, mood: .good, energy: 70, ownerID: account, createdAt: then,
                                 updatedAt: Date().addingTimeInterval(-3_600)))
        a.context.insert(CheckIn(id: replaced, date: then, mood: .okay, energy: 50, ownerID: account, createdAt: then,
                                 updatedAt: Date().addingTimeInterval(-3_600)))
        try a.context.save()
        await a.sync()
        try BackupService.merge(from: file, into: a.context, account: account)
        await a.sync()
        let k = try await stored(RecordType.checkIn, kept), r = try await stored(RecordType.checkIn, replaced), d = try await stored(RecordType.checkIn, added)
        XCTAssertEqual(k?.fields["energy"]?.asInt, 70)
        XCTAssertEqual(r?.fields["energy"]?.asInt, 95)
        XCTAssertEqual(d?.fields["energy"]?.asInt, 40)
        XCTAssertEqual(a.engine.unsentCount, 0)
    }

    /// D10 through the real function: the account goes, the phone keeps everything.
    func testS16_StoppingSyncKeepsHerDataOnThePhone() async throws {
        let a = phone()
        seed(a)
        a.signIn(account)
        await a.sync()
        let before = a.counts(account)
        let witness = try await signedInElsewhere()
        try await a.engine.stopSyncing()
        XCTAssertEqual(a.counts(account), before)
        XCTAssertEqual(a.engine.mode, .localOnly)
        XCTAssertNil(backend.accountID)
        try await assertTheAccountIsGone(witness)
    }

    /// Removing hundreds of health rows reaches the server in requests small enough to be accepted
    /// (P3c review: every id in one URL failed on every pass).
    func testHundredsOfHealthDeletionsAllReachTheServer() async throws {
        let a = phone()
        a.signIn(account)
        let start = Date(timeIntervalSince1970: 1_767_225_600)   // 1 Jan 2026
        var rows: [HealthActivitySample] = []
        for d in 0..<300 {
            let day = start.addingTimeInterval(Double(d) * 86_400)
            let row = HealthActivitySample(id: NaturalKeys.healthActivitySampleID(activityID: "steps", day: NaturalKeys.dayKey(day)),
                                           date: day, activityID: "steps", amount: 1_000, ownerID: account)
            row.syncStatus = .pendingUpload
            a.context.insert(row)
            rows.append(row)
        }
        try a.context.save()
        a.engine.setHealthUpload(true)
        await a.sync()
        let up = try await serverCounts()
        XCTAssertEqual(up[RecordType.healthActivitySample]?.live, 300)

        HealthUploadQueue.noteRemoved(rows, in: a.context)
        for row in rows { a.context.delete(row) }
        try a.context.save()
        let report = try await a.synced()
        XCTAssertNil(report.failure)
        let down = try await serverCounts()
        XCTAssertEqual(down[RecordType.healthActivitySample]?.live, 0)
    }

    // MARK: S18, S19, S20 and the engine's own rules

    func testS18_AMedicineChangedElsewhereReschedulesRemindersHere() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let medicine = a.medications.add(name: "Magnesium", dosage: "300 mg", timing: "Evening", method: nil)
        await a.sync()
        b.signIn(account)
        await b.sync()
        medicine.doseTimesJSON = #"[{"hour":21,"minute":0}]"#
        medicine.touch()
        try a.context.save()
        await a.sync()
        let before = b.outcomes.count
        await b.sync()
        XCTAssertEqual(b.outcomes.count, before + 1)
        XCTAssertEqual(b.outcomes.last?.medicinesChanged, true)
        XCTAssertEqual(b.one(Medication.self, medicine.id)?.doseTimesJSON, #"[{"hour":21,"minute":0}]"#)
    }

    func testS19_BuiltInSymptomLinksResolveOnTheOtherPhone() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let hotFlushes = try XCTUnwrap(a.all(Symptom.self).first { !$0.isCustom && $0.name == "Hot flushes" })
        let entry = a.checkIns.create(mood: .low, energy: 30, notes: nil, symptoms: [(hotFlushes, 3)], date: .now)
        await a.sync()
        b.signIn(account)
        let report = try await b.synced()
        XCTAssertEqual(report.unlinked, 0)
        let link = try XCTUnwrap(b.all(CheckInSymptom.self).first)
        XCTAssertEqual(link.checkIn?.id, entry.id)
        XCTAssertEqual(link.symptom?.name, "Hot flushes")
    }

    func testAChipMovedOnOnePhoneMovesOnTheOther() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let builtIn = try XCTUnwrap(a.all(Symptom.self).first { !$0.isCustom && $0.name == "Hot flushes" })
        a.symptoms.move(builtIn, toCategoryRaw: SymptomCategory.sleep.rawValue)
        await a.sync()
        b.signIn(account)
        await b.sync()
        XCTAssertEqual(b.one(Symptom.self, builtIn.id)?.categoryRaw, SymptomCategory.sleep.rawValue)
    }

    func testS20_HerAccountAndThisPhoneMergeWithNothingLost() async throws {
        let b = phone()
        b.signIn(account)
        let onAccount = b.checkIns.create(mood: .okay, energy: 50, notes: "From the other phone", symptoms: [], date: .now)
        let day = EntryDays.start(of: "2026-03-02")!
        ActivityLogs.setAmount(2, for: "water", on: day, ownerID: b.owner(), in: b.context)
        await b.sync()
        let a = phone()
        let here = a.checkIns.create(mood: .good, energy: 80, notes: "This phone", symptoms: [], date: .now)
        ActivityLogs.setAmount(6, for: "water", on: day, ownerID: a.owner(), in: a.context)
        a.signIn(account)
        let report = try await a.synced()
        await b.sync()
        XCTAssertEqual(report.verified, true)
        XCTAssertEqual(Set(a.checkIns.all().map(\.id)), [onAccount.id, here.id])
        XCTAssertEqual(Set(b.checkIns.all().map(\.id)), [onAccount.id, here.id])
        XCTAssertEqual(b.all(ActivityLog.self).map(\.amount), [6])
    }

    func testAPullIsPagedAndGetsEverything() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        for n in 0..<11 { a.checkIns.create(mood: .okay, energy: n, notes: nil, symptoms: [], date: .now) }
        await a.sync()
        b.engine.pageSize = 3
        b.signIn(account)
        await b.sync()
        XCTAssertEqual(b.checkIns.all().count, 11)
        XCTAssertEqual(b.provider.requests.filter { $0 == "pull check_ins" }.count, 4)
    }

    func testAPullNeverBringsALinkWithoutItsCheckIn() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let custom = a.symptoms.findOrCreateCustom(name: "Restless arms", category: .body)
        await a.sync()
        b.signIn(account)
        await b.sync()
        var written = false
        b.provider.afterPullPage = { [unowned a] table in
            guard table == RecordType.checkIn, !written else { return }
            written = true
            a.checkIns.create(mood: .low, energy: 20, notes: nil, symptoms: [(custom, 2)], date: .now)
            await a.sync()   // another phone uploads a check-in and its link between this phone's pulls
        }
        let during = try await b.synced()
        XCTAssertTrue(written)
        XCTAssertEqual(during.unlinked, 0)
        let next = try await b.synced()
        XCTAssertEqual(next.unlinked, 0)
        XCTAssertTrue(b.all(CheckInSymptom.self).allSatisfy { $0.checkIn != nil && $0.symptom != nil })
        XCTAssertEqual(b.all(CheckInSymptom.self).count, 1)
    }

    /// The real trigger caps a clock more than 5 minutes ahead at the server's time.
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

    /// A record first seen as another phone's removal arrives empty from the real server; answering
    /// it again writes its key's columns (the P3a review's first finding).
    func testARecordFirstPulledAsARemovalComesBackWithItsKey() async throws {
        let a = phone(), b = phone()
        a.signIn(account)
        let day = Date(timeIntervalSince1970: 1_798_588_800)
        EatingLog.set(true, for: "eat.protein", on: day, ownerID: a.owner(), in: a.context)
        EatingLog.set(nil, for: "eat.protein", on: day, ownerID: a.owner(), in: a.context)
        await a.sync()
        b.signIn(account)
        await b.sync()
        EatingLog.set(true, for: "eat.protein", on: day, ownerID: b.owner(), in: b.context)
        await b.sync()
        let id = NaturalKeys.activityLogID(activityID: "eat.protein", day: NaturalKeys.dayKey(day))
        let kept = try await stored(RecordType.activityLog, id)
        XCTAssertEqual(kept?.fields["activity_id"]?.asString, "eat.protein")
        XCTAssertNil(kept?.deletedAt)
    }

    /// supabase-swift gives the id upper case; the engine keeps it lower case, as the server does.
    func testAnUpperCaseAccountIdStillSyncs() async throws {
        let a = phone()
        a.signIn(account.uppercased())
        let entry = a.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [], date: .now)
        let first = try await a.synced()
        XCTAssertEqual(first.verified, true)
        a.checkIns.update(entry, mood: .good, energy: 80, notes: nil, symptoms: [])
        await a.sync()
        let kept = try await stored(RecordType.checkIn, entry.id)
        XCTAssertEqual(kept?.fields["energy"]?.asInt, 80)
    }
}
