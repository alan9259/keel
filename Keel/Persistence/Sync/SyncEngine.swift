import Foundation
import SwiftData
import OSLog

/// Sync between this phone's store and her account (docs/supabase-migration-plan.md §5, §10,
/// P3a). It knows nothing of the backend: it pushes her changed rows through a `SyncProvider`,
/// pulls everyone else's, and checks the server's counts. Screens and repositories never wait on
/// it: they read and write the local store as in local-only mode.
///
/// In local-only mode it does nothing and builds nothing: no provider, no request (S17, §11).
/// Signed in, one `syncNow()`:
/// 1. reads `app_config`: with the kill switch on, or this version below the minimum, it pauses,
///    sends nothing and deletes nothing, and keeps the queue (S11);
/// 2. pushes her pending rows table by table in upload order, in batches, saving after each batch,
///    so a killed app or lost signal resumes where it stopped (S2). A row she changed while its
///    batch was on its way stays pending (R8, S4). A row the server dropped for a newer copy
///    brings that copy back;
/// 3. pulls every table after its cursor (`server_seq`, R3), a page at a time, children before
///    parents so a link's check-in or medicine always comes with it, and applies them by last
///    write wins (`RemoteApplier`); then reminders and insights refresh (S6, S18);
/// 4. backs up her Apple Health imports if she chose to, and deletes the ones she removed (S14);
/// 5. while uploading, compares the server's counts with hers, and only on a match is she
///    backed up (§5 step 6).
@MainActor
@Observable
final class SyncEngine {
    private let context: ModelContext
    private let makeProvider: ((String) -> SyncProvider)?
    /// The backend, once a signed-in pass needed it.
    @ObservationIgnored private(set) var provider: SyncProvider?
    private let appVersion: String
    private let now: () -> Date
    private let logger = Logger(subsystem: "com.therecalibrationyears.keel", category: "sync")

    /// After a pull changed her records: reminders and insights (plan §10).
    @ObservationIgnored var afterPull: (RemoteApplier.Outcome) -> Void = { _ in }
    /// Rows per push request.
    @ObservationIgnored var batchSize = 200
    /// Rows per pull page: the Data API's max rows, so a shorter page is the last (P2).
    @ObservationIgnored var pageSize = 1000

    private(set) var isSyncing = false
    private(set) var lastReport: SyncReport?
    /// Providers built so far. Local-only mode never builds one (S17).
    private(set) var providersBuilt = 0
    /// Bumped when she leaves sync (sign out, stop syncing, delete account): a pass that was waiting
    /// on the server then stops without applying or saving anything, so nothing of hers comes back
    /// to a phone she has just signed out of.
    @ObservationIgnored private var generation = 0

    /// `makeProvider` builds the backend for her account, the first time a signed-in sync needs it.
    /// Nil means this build has none (local-only, as every release build is until P3c).
    init(context: ModelContext, makeProvider: ((String) -> SyncProvider)?,
         appVersion: String = DeviceContext.shortVersion, now: @escaping () -> Date = { Date() }) {
        self.context = context
        self.makeProvider = makeProvider
        self.appVersion = appVersion
        self.now = now
        refresh()
    }

    // MARK: State

    private var state: DeviceState {
        if let existing = try? context.fetch(FetchDescriptor<DeviceState>()).first { return existing }
        let created = DeviceState()
        context.insert(created)
        return created
    }

    private var savedState: DeviceState? { try? context.fetch(FetchDescriptor<DeviceState>()).first }

    /// Where this phone is with sync. What screens read here is mirrored from `DeviceState` after
    /// every change the engine makes ([refresh]): a record fetched inside a computed property isn't
    /// observed, and a fresh install has no record at all, so a screen reading the store directly
    /// never heard the mode change (found on the simulator, P3c). Only the engine writes these fields.
    private(set) var mode: SyncMode = .localOnly

    /// Her account while she's signed in; the owner new rows get (`AppEnvironment`).
    var accountID: String? { mode.isSignedIn ? savedState?.accountID : nil }

    private(set) var healthUploadOn = false

    /// When a pass last ended without failing.
    private(set) var lastSyncedAt: Date?

    /// She asked to delete her account and hasn't heard that it's done (the reply lost, or no
    /// connection since): passes wait, and Back up and sync says so.
    private(set) var deletionPending = false

    /// The last pass found her session gone (signed out elsewhere, revoked, or the account deleted
    /// from another phone): she signs in again to carry on ([sessionRenewed]). Not kept: the next
    /// launch's first pass finds it again.
    private(set) var needsSignIn = false

    /// Reads the mirrored fields back from the store, setting only what changed. The app calls it
    /// after erasing everything, which removes the record behind the engine's back.
    func refresh() {
        let saved = savedState
        let readMode = saved.flatMap { SyncMode(rawValue: $0.syncModeRaw) } ?? .localOnly
        if mode != readMode { mode = readMode }
        let readHealth = saved?.healthUploadOn ?? false
        if healthUploadOn != readHealth { healthUploadOn = readHealth }
        let readLast = saved?.lastSyncedAt
        if lastSyncedAt != readLast { lastSyncedAt = readLast }
        let readPending = saved?.deletionTicket != nil
        if deletionPending != readPending { deletionPending = readPending }
        if !readMode.isSignedIn && needsSignIn { needsSignIn = false }
    }

    private func move(_ event: SyncMode.Event) {
        guard let next = mode.after(event) else { return }
        state.syncModeRaw = next.rawValue
        refresh()
    }

    // MARK: Her choices

    /// She chose Back up and sync (§5 step 1); she signs in next.
    func chooseToSync() {
        move(.chooseToSync)
        try? context.save()
    }

    func cancelConnecting() {
        guard mode == .connecting else { return }
        move(.cancel)
        try? context.save()
    }

    /// She signed in (§5 steps 2 and 3): her rows move to her account, keeping their edit times
    /// (R9), all queued for upload (R14), and the pull starts from the beginning. One save.
    func signedIn(account: String) {
        guard mode == .connecting, !account.isEmpty else { return }
        // Lower case, as the server writes `owner_id`, so the rows a pull brings and hers are one
        // owner (supabase-swift gives the id as `UUID.uuidString`, upper case).
        let account = account.lowercased()
        let state = self.state
        state.accountID = account
        state.syncCursorsJSON = nil
        state.lastSyncedAt = nil
        move(.signedIn)
        OwnershipMigration.adopt(account: account, in: context)   // saves
        needsSignIn = false
        refresh()
    }

    /// She signed in again after her session was lost: only to the account this phone syncs with.
    func sessionRenewed(account: String) throws {
        guard mode.isSignedIn, account.lowercased() == savedState?.accountID else {
            throw SyncError.refused("another account")
        }
        needsSignIn = false
    }

    /// Her Apple Health imports back up from this phone, or stop (plan §6, S14). Turned on, every
    /// one is queued; turned off, nothing more is sent and the server's copies are deleted on the
    /// next sync (all of them, from every phone: the consent is hers). Turning it back on before
    /// that sync keeps the deletion: it runs before anything uploads, so rows removed meanwhile go too.
    func setHealthUpload(_ on: Bool) {
        let state = self.state
        guard state.healthUploadOn != on else { return }
        state.healthUploadOn = on
        var queue = HealthUploadQueue(json: state.healthDeletionsJSON)
        if on {
            for row in (try? context.fetch(FetchDescriptor<HealthSample>())) ?? [] { row.syncStatus = .pendingUpload }
            for row in (try? context.fetch(FetchDescriptor<HealthActivitySample>())) ?? [] { row.syncStatus = .pendingUpload }
            for row in (try? context.fetch(FetchDescriptor<HealthFlowSample>())) ?? [] { row.syncStatus = .pendingUpload }
        } else {
            queue.deleteAll = true
            queue.ids = [:]
        }
        state.healthDeletionsJSON = queue.json
        try? context.save()
        refresh()
    }

    /// Her changes not yet on the server: what sign-out would lose (D5, S12). Apple Health deletions
    /// still to send count too (her consent withdrawn, a row removed): signing out drops them.
    var unsentCount: Int {
        guard let state = savedState, let account = state.accountID else { return 0 }
        var count = SyncModels.entries.reduce(0) { $0 + $1.pending(context, account).count }
        if state.healthUploadOn { count += SyncModels.health.reduce(0) { $0 + $1.pending(context, account).count } }
        let queue = HealthUploadQueue(json: state.healthDeletionsJSON)
        count += queue.ids.values.reduce(0) { $0 + $1.count } + (queue.deleteAll ? 1 : 0)
        return count
    }

    enum SignOutResult: Equatable {
        case signedOut
        /// Rows haven't reached the server; she confirms losing them, or waits (D5, S12).
        case unsentRows(Int)
    }

    /// Sign out (D5): her data leaves this phone (it's safe on the server), after a warning when
    /// something hasn't uploaded. `erase` clears the phone, as Delete all my data does.
    func signOut(confirmingLoss: Bool, erase: () -> Void) -> SignOutResult {
        let unsent = unsentCount
        if unsent > 0 && !confirmingLoss { return .unsentRows(unsent) }
        erase()
        leaveLocally()
        return .signedOut
    }

    /// Stop syncing (D10, S16): the account and the server copy go, this phone keeps everything
    /// and is local-only again. Needs the server; offline it throws and changes nothing.
    func stopSyncing() async throws {
        try await oneAtATime {
            try await deleteTheAccount()
            leaveLocally()
        }
    }

    /// Asks the server to delete her account, with a ticket kept from before the request goes until
    /// the outcome is known. Returns once the account is gone; throws, leaving sync as it was,
    /// otherwise. A lost reply keeps the ticket, and passes wait. If the retry finds no session
    /// (the account's sessions go with it, but so do revoked ones), only the server's answer about
    /// the ticket counts: gone, and it's done; still there, and she signs in again. A session that
    /// can't be renewed right now is offline, and settles nothing (P3c review).
    private func deleteTheAccount() async throws {
        let provider = try signedInProvider()
        generation += 1   // a pass under way stops: nothing more goes up to an account being deleted
        let earlier = savedState?.deletionTicket
        let ticket = earlier ?? DeletionTicket.make()
        if earlier == nil {
            state.deletionTicket = ticket
            try? context.save()
            refresh()
        }
        do {
            try await provider.deleteAccount(ticket: ticket)
        } catch SyncError.signedOut {
            // No session to ask with. If an earlier request with this ticket may have arrived, ask
            // whether its account is gone; no answer throws offline and the ticket stays.
            if earlier != nil, try await askAbout(ticket, provider) == .deleted { return }
            forgetDeletion()
            needsSignIn = true
            throw SyncError.signedOut
        } catch SyncError.offline {
            throw SyncError.offline   // the request may have reached the server: the ticket stays
        } catch is CancellationError {
            throw CancellationError()  // so may this
        } catch {
            forgetDeletion()   // the server answered, and nothing was deleted
            throw error
        }
    }

    private func forgetDeletion() {
        state.deletionTicket = nil
        try? context.save()
        refresh()
    }

    /// The server's answer about a ticket. Anything but an answer (no connection, the function
    /// missing, a garbled reply) is offline: the outcome is still unknown (P3c, third review).
    /// "Pending" is `notSettled`: the server answered, but the deletion may still be running (fourth
    /// and fifth reviews).
    private func askAbout(_ ticket: String, _ provider: SyncProvider) async throws -> DeletionStatus {
        let status: DeletionStatus
        do { status = try await provider.deletionStatus(ticket: ticket) } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SyncError.offline
        }
        if status == .pending { throw SyncError.notSettled }
        return status
    }

    /// A deletion or "Keep my account" is under way: one at a time, whatever the screens do (a
    /// second one could forget a ticket the first still needs; fourth review). Observed, so a
    /// screen she comes back to knows (seventh review).
    private(set) var isLeaving = false

    private func oneAtATime<T>(_ work: () async throws -> T) async throws -> T {
        guard !isLeaving else { throw SyncError.alreadyLeaving }
        isLeaving = true
        defer { isLeaving = false }
        return try await work()
    }

    /// Apple Health deletions she asked for (her consent turned off, a row removed) that haven't
    /// reached the server: leaving without her account can't send them.
    var healthDeletionQueued: Bool {
        guard let state = savedState else { return false }
        let queue = HealthUploadQueue(json: state.healthDeletionsJSON)
        return queue.deleteAll || queue.ids.values.contains { !$0.isEmpty }
    }

    /// She changed her mind about a deletion that hasn't been settled ("Keep my account"). The
    /// server says whether it happened: if it didn't, the ticket goes and backups start again
    /// (false); if it did, there's no account to keep, and this phone leaves sync keeping
    /// everything (true). No answer throws offline and changes nothing.
    @discardableResult
    func keepAccount() async throws -> Bool {
        try await oneAtATime {
            // Nothing pending (another action settled it meanwhile): nothing to keep, and no claim.
            guard mode.isSignedIn, let ticket = savedState?.deletionTicket else { throw SyncError.nothingPending }
            let provider = try signedInProvider()
            if try await askAbout(ticket, provider) == .deleted {
                leaveLocally()
                return true
            }
            forgetDeletion()
            return false
        }
    }

    /// Her session is gone and Keel can't tell whether her account is (it may have been deleted
    /// from another phone): this phone stops syncing and keeps everything. If the account still
    /// exists, its copy stays there until she signs in and deletes it. Without this, her only way
    /// out was Sign out, which erases the phone (P3c, third review).
    func leaveWithoutAccount() throws {
        guard !isLeaving else { throw SyncError.alreadyLeaving }
        guard mode.isSignedIn, needsSignIn else { throw SyncError.refused("her session is fine") }
        guard savedState?.deletionTicket == nil else { throw SyncError.refused("a deletion isn't settled") }
        leaveLocally()
    }

    /// Everything on this phone was erased behind the engine's back (Delete all my data, or the
    /// erase step of signing out): nothing of a pass under way may be applied, and nothing cached
    /// is kept.
    func forgetEverything() {
        generation += 1
        provider = nil
        needsSignIn = false
        refresh()
    }

    /// Delete account (D14, S13): the account, the server copy, then this phone's data, back to
    /// onboarding. Offline it throws and deletes nothing.
    func deleteAccount(erase: () -> Void) async throws {
        try await oneAtATime {
            try await deleteTheAccount()
            erase()
            leaveLocally()
        }
    }

    private func signedInProvider() throws -> SyncProvider {
        guard mode.isSignedIn, let account = savedState?.accountID, let provider = provider(for: account) else {
            throw SyncError.refused("not signed in")
        }
        return provider
    }

    /// Back to local-only. Her rows keep their owner and are queued, so if she signs in again they
    /// all upload (R14).
    private func leaveLocally() {
        generation += 1
        let state = self.state
        if mode != .localOnly { state.syncModeRaw = SyncMode.localOnly.rawValue }
        state.accountID = nil
        state.syncCursorsJSON = nil
        state.lastSyncedAt = nil
        state.healthUploadOn = false
        state.healthDeletionsJSON = nil
        state.deletionTicket = nil
        provider = nil
        needsSignIn = false
        try? context.save()
        refresh()
    }

    private func provider(for account: String) -> SyncProvider? {
        if let provider { return provider }
        guard let makeProvider else { return nil }
        providersBuilt += 1
        let made = makeProvider(account)
        provider = made
        return made
    }

    // MARK: Sync

    /// One pass (see the type's comment). Nil when it didn't run: local-only, connecting, no
    /// backend in this build, a pass already running, or a deletion she asked for not settled
    /// (nothing more goes up to an account she asked to delete). Failures are logged, never
    /// thrown: whatever wasn't sent stays queued for the next pass.
    @discardableResult
    func syncNow() async -> SyncReport? {
        guard !isSyncing, mode.isSignedIn, let saved = savedState, saved.deletionTicket == nil,
              let account = saved.accountID, let provider = provider(for: account) else { return nil }
        isSyncing = true
        defer { isSyncing = false }
        let pass = generation
        var report = SyncReport()
        do {
            let config = try await provider.config()
            try stillHers(pass)
            guard config.allows(appVersion: appVersion) else {
                move(.killSwitchOn)
                try context.save()
                report.mode = mode
                lastReport = report
                logger.info("Sync paused by the server (kill switch or minimum version).")
                return report
            }
            if mode == .paused { move(.killSwitchOff) }
            try await push(provider, account, pass, &report)
            try await pull(provider, account, pass, &report)
            try await syncHealth(provider, account, pass, &report)
            if mode == .uploading {
                let verified = try await countsMatch(provider, account)
                try stillHers(pass)
                report.verified = verified
                if verified { move(.countsMatched) }
            }
            state.lastSyncedAt = now()
            try context.save()
            needsSignIn = false
            refresh()
        } catch {
            if case SyncError.signedOut = error { needsSignIn = true }
            report.failure = String(describing: error)
            logger.error("Sync stopped: \(String(describing: error), privacy: .public)")
        }
        report.mode = mode
        lastReport = report
        return report
    }

    /// She left sync while the pass waited on the server: stop, applying and saving nothing.
    private func stillHers(_ pass: Int) throws {
        guard generation == pass else { throw SyncError.refused("left sync during the pass") }
    }

    private func push(_ provider: SyncProvider, _ account: String, _ pass: Int, _ report: inout SyncReport) async throws {
        var dropped: [String: [UUID]] = [:]
        // Every table's rows from one snapshot, before the first request: a check-in and its link
        // saved while check-ins are on their way both wait for the next pass, never the link alone.
        let pending = SyncModels.entries.map { ($0, $0.pending(context, account)) }
        for (model, rows) in pending {
            for start in stride(from: 0, to: rows.count, by: batchSize) {
                let batch = Array(rows[start..<min(start + batchSize, rows.count)])
                let sent = batch.map(\.record)
                let stored = Dictionary(try await provider.push(model.table, sent).map { ($0.id, $0) },
                                        uniquingKeysWith: { first, _ in first })
                try stillHers(pass)
                for (row, record) in zip(batch, sent) {
                    guard let kept = stored[record.id] else {
                        // The server kept a newer copy. It's fetched and applied below, which marks
                        // the row synced (or leaves an edit she made since to go up). Not marked
                        // here, so a fetch that's cut off loses nothing: it's sent again next pass.
                        dropped[model.table, default: []].append(record.id)
                        report.dropped += 1
                        continue
                    }
                    // R8: a row she changed while it was on its way stays queued with her change.
                    guard SyncTime.milliseconds(row.syncable.updatedAt) == SyncTime.milliseconds(record.updatedAt) else { continue }
                    // The server's time if her clock was far ahead (plan §10).
                    row.syncable.updatedAt = kept.updatedAt
                    row.syncable.syncStatus = .synced
                    report.pushed += 1
                }
                try context.save()   // the checkpoint: this batch is done
            }
        }
        // The server kept a newer copy than hers: bring it here, so the two agree.
        for (table, ids) in dropped {
            let newer = try await provider.fetch(table, ids: ids)
            try stillHers(pass)
            let outcome = RemoteApplier(context: context, mode: .pull(account: account)).apply(newer)
            report.applied += outcome.applied
            if outcome.applied > 0 { afterPull(outcome) }
        }
    }

    private func pull(_ provider: SyncProvider, _ account: String, _ pass: Int, _ report: inout SyncReport) async throws {
        var cursors = SyncCursors(json: state.syncCursorsJSON)
        var pulled: [RemoteRecord] = []
        // Children first: a link's check-in or medicine commits before the link on the phone
        // that wrote them, so pulling parents last brings every parent a pulled link points at.
        for table in SyncTables.entries.reversed() {
            var cursor = cursors[table.name]
            while true {
                let page = try await provider.pull(table.name, after: cursor, limit: pageSize)
                try stillHers(pass)
                pulled += page
                if let last = page.compactMap(\.serverSeq).max() { cursor = max(cursor, last) }
                if page.count < pageSize { break }
            }
            cursors[table.name] = cursor
        }
        report.pulled = pulled.count
        // The cursors go in the same save as the rows they cover.
        state.syncCursorsJSON = cursors.json
        let outcome = RemoteApplier(context: context, mode: .pull(account: account)).apply(pulled)
        report.applied += outcome.applied
        report.unlinked += outcome.unlinked
        if outcome.unlinked > 0 { logger.error("Pulled \(outcome.unlinked) link(s) whose check-in, symptom or medicine isn't here.") }
        if outcome.applied > 0 { afterPull(outcome) }
    }

    private func syncHealth(_ provider: SyncProvider, _ account: String, _ pass: Int, _ report: inout SyncReport) async throws {
        try await sendHealthDeletions(provider, pass, &report)
        if state.healthUploadOn {
            upload: for model in SyncModels.health {
                let rows = model.pending(context, account)
                for start in stride(from: 0, to: rows.count, by: batchSize) {
                    let batch = Array(rows[start..<min(start + batchSize, rows.count)])
                    let sent = batch.map(\.record)
                    try await provider.pushHealth(model.table, sent)
                    try stillHers(pass)
                    // She turned the backup off (or off and on again) while this was on its way:
                    // nothing more goes up, and nothing is marked sent, since the deletion she asked
                    // for is still to come.
                    guard state.healthUploadOn, !HealthUploadQueue(json: state.healthDeletionsJSON).deleteAll else { break upload }
                    for (row, record) in zip(batch, sent)
                    where SyncTime.milliseconds(row.syncable.updatedAt) == SyncTime.milliseconds(record.updatedAt) {
                        row.syncable.syncStatus = .synced
                        report.healthPushed += 1
                    }
                    try context.save()
                }
            }
        }
        // A deletion queued while this pass ran (her consent withdrawn, a row removed) goes now, not
        // at some later pass.
        if !HealthUploadQueue(json: state.healthDeletionsJSON).isEmpty {
            try await sendHealthDeletions(provider, pass, &report)
        }
    }

    /// Queues the Apple Health rows whose ids match for upload again. Throws if it can't read them,
    /// so the deletion stays queued and the next pass tries again.
    private func requeueHealth(_ matches: (UUID) -> Bool) throws {
        for row in try context.fetch(FetchDescriptor<HealthSample>()) where matches(row.id) { row.syncStatus = .pendingUpload }
        for row in try context.fetch(FetchDescriptor<HealthActivitySample>()) where matches(row.id) { row.syncStatus = .pendingUpload }
        for row in try context.fetch(FetchDescriptor<HealthFlowSample>()) where matches(row.id) { row.syncStatus = .pendingUpload }
    }

    /// Sends the queued Apple Health deletions, then takes off only what it sent.
    private func sendHealthDeletions(_ provider: SyncProvider, _ pass: Int, _ report: inout SyncReport) async throws {
        let queue = HealthUploadQueue(json: state.healthDeletionsJSON)
        guard !queue.isEmpty else { return }
        if queue.deleteAll {
            try await provider.deleteAllHealth()
            report.healthDeletedAll = true
        }
        var sent: [String: [UUID]] = [:]
        for (table, ids) in queue.ids where !ids.isEmpty {
            try await provider.deleteHealth(table, ids: ids)
            report.healthDeleted += ids.count
            sent[table] = ids
        }
        try stillHers(pass)
        // Read again: a removal noted, or the backup turned off again, while these were on their
        // way stays queued. Only what was sent comes off.
        var now = HealthUploadQueue(json: state.healthDeletionsJSON)
        if queue.deleteAll {
            now.deleteAll = false
            // The server has none of her health rows now: every one here goes up again if she
            // backs them up (turning it back on queued them, but a pass may have marked some sent).
            try requeueHealth { _ in true }
        }
        // A row removed and imported again while its deletion waited (the same key, so the same
        // id) has just been deleted on the server: it goes up again.
        let deleted = Set(sent.values.joined())
        if !deleted.isEmpty { try requeueHealth { deleted.contains($0) } }
        for (table, ids) in sent {
            let done = Set(ids)
            now.ids[table] = now.ids[table]?.filter { !done.contains($0) }
            if now.ids[table]?.isEmpty == true { now.ids[table] = nil }
        }
        state.healthDeletionsJSON = now.json
        try context.save()
    }

    /// §5 step 6: the server's live rows and tombstones per table against hers.
    private func countsMatch(_ provider: SyncProvider, _ account: String) async throws -> Bool {
        let server = try await provider.counts()
        for model in SyncModels.entries {
            let mine = model.count(context, account)
            let theirs = server[model.table] ?? SyncCount(live: 0, tombstones: 0)
            if mine != theirs {
                logger.error("Counts differ for \(model.table, privacy: .public): phone \(mine.live)+\(mine.tombstones), server \(theirs.live)+\(theirs.tombstones)")
                return false
            }
        }
        return true
    }
}

/// What one pass did.
struct SyncReport: Equatable {
    var pushed = 0
    /// Rows the server already had a newer copy of.
    var dropped = 0
    var pulled = 0
    /// Pulled rows that changed this phone.
    var applied = 0
    var unlinked = 0
    var healthPushed = 0
    var healthDeleted = 0
    var healthDeletedAll = false
    /// Whether the counts matched, when they were checked (while uploading).
    var verified: Bool?
    var failure: String?
    var mode: SyncMode = .localOnly
}

/// Each synced model with its table: its pending rows and its counts, for one account.
@MainActor
struct SyncModels {
    /// A row on its way, with the record sent for it.
    struct Row {
        let syncable: any Syncable
        let record: RemoteRecord
    }

    let table: String
    let pending: (ModelContext, String) -> [Row]
    let count: (ModelContext, String) -> SyncCount

    /// Her entries in upload order (`SyncTables.entries`).
    static let entries: [SyncModels] = [
        entry(UserProfile.self), entry(Symptom.self), entry(SymptomChoice.self), entry(Medication.self),
        entry(CheckIn.self), entry(CheckInSymptom.self), entry(CycleEntry.self), entry(MedicationLog.self),
        entry(ActivityLog.self),
    ]

    static let health: [SyncModels] = [
        health(HealthSample.self), health(HealthActivitySample.self), health(HealthFlowSample.self),
    ]

    private static func rows<T: PersistentModel & Syncable>(_ type: T.Type, _ context: ModelContext, _ account: String) -> [T] {
        // A `#Predicate` over a generic model type traps in optimized builds (seen in Release on
        // the simulator), so fetch the type and filter here; one person's rows are few.
        ((try? context.fetch(FetchDescriptor<T>())) ?? []).filter { $0.ownerID == account }
    }

    private static func entry<T: PersistentModel & RemoteMappable>(_ type: T.Type) -> SyncModels {
        SyncModels(
            table: T.recordType,
            pending: { context, account in
                rows(T.self, context, account).filter { $0.syncStatus == .pendingUpload }
                    .map { Row(syncable: $0, record: $0.toRemoteRecord()) }
            },
            count: { context, account in
                let mine = rows(T.self, context, account)
                let tombstones = mine.filter { $0.deletedAt != nil }.count
                return SyncCount(live: mine.count - tombstones, tombstones: tombstones)
            })
    }

    private static func health<T: PersistentModel & HealthUploadable>(_ type: T.Type) -> SyncModels {
        SyncModels(
            table: T.recordType,
            pending: { context, account in
                rows(T.self, context, account).filter { $0.syncStatus == .pendingUpload && $0.deletedAt == nil && $0.id == $0.keyedID }
                    .map { Row(syncable: $0, record: $0.toHealthRecord()) }
            },
            count: { context, account in SyncCount(live: rows(T.self, context, account).count, tombstones: 0) })
    }
}
