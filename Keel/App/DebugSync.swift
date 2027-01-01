#if DEBUG
import Foundation
import SwiftData

/// The fake sync backend for DEBUG runs (plan P3a): the unit suite run again "with the fake
/// attached" (L1, `KEEL_SYNC_FAKE=1`), and the simulator probe (`-uitSyncProbe`). Never in a
/// release build, which has no backend at all until P3c.
@MainActor
enum DebugSync {
    /// The account the fake signs in as.
    static let account = "00000000-0000-4000-8000-00000000fa4e"
    /// One fake server per launch, shared by every environment built in it.
    static let server = FakeSyncServer()

    static var isRequested: Bool {
        ProcessInfo.processInfo.environment["KEEL_SYNC_FAKE"] == "1"
            || ProcessInfo.processInfo.arguments.contains("-uitSyncProbe")
    }

    /// A factory for the fake provider when this run asked for it, else nil (local-only).
    static func providerFromEnvironment() -> ((String) -> SyncProvider)? {
        guard isRequested else { return nil }
        return { account in FakeSyncProvider(server: server, account: account) }
    }

    /// `-uitSyncProbe [-uitSyncProbeRestore <path>]` (plan P3a, gate): S1 on this simulator's real
    /// store. Optionally restores a backup first (as a local-only restore does), marks every row
    /// synced as builds up to 1.1.0 did (R14), signs in to the fake, runs one pass, and prints each
    /// table's counts on the phone and the server. Then stops syncing, which keeps the phone's data.
    static func runProbe(env: AppEnvironment) async {
        func say(_ line: String) { print("KEEL_SYNCPROBE \(line)"); fflush(stdout) }
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-uitSyncProbeRestore"), i + 1 < args.count {
            do {
                let summary = try BackupService.restore(data: Data(contentsOf: URL(fileURLWithPath: args[i + 1])), into: env.context)
                env.markOnboarded()   // as the restore screen does: she stays onboarded here
                say("restored checkIns=\(summary.checkIns) medications=\(summary.medications) logs=\(summary.medicationLogs)")
            } catch {
                say("restore failed: \(error)")
                return
            }
        }
        var rows = 0
        func markSynced<T: PersistentModel & Syncable>(_ type: T.Type) {
            for row in (try? env.context.fetch(FetchDescriptor<T>())) ?? [] { row.syncStatus = .synced; rows += 1 }
        }
        markSynced(UserProfile.self); markSynced(CheckIn.self); markSynced(Symptom.self); markSynced(SymptomChoice.self)
        markSynced(CheckInSymptom.self); markSynced(CycleEntry.self); markSynced(Medication.self)
        markSynced(MedicationLog.self); markSynced(ActivityLog.self)
        try? env.context.save()
        say("before mode=\(env.sync.mode.rawValue) rows=\(rows) allMarkedSynced=true providersBuilt=\(env.sync.providersBuilt)")

        env.sync.chooseToSync()
        env.sync.signedIn(account: account)
        guard let report = await env.sync.syncNow() else { return say("no pass ran") }
        say("pass mode=\(report.mode.rawValue) verified=\(String(describing: report.verified)) pushed=\(report.pushed) "
            + "pulled=\(report.pulled) applied=\(report.applied) unlinked=\(report.unlinked) failure=\(report.failure ?? "none")")
        let serverCounts = Dictionary(uniqueKeysWithValues: server.counts(as: account).map { ($0.table, $0) })
        var allMatch = true
        for model in SyncModels.entries {
            let phone = model.count(env.context, account)
            let there = serverCounts[model.table]
            let match = phone.live == there?.live && phone.tombstones == there?.tombstones
            allMatch = allMatch && match
            say("table \(model.table) phone=\(phone.live)+\(phone.tombstones) server=\(there?.live ?? -1)+\(there?.tombstones ?? -1) match=\(match)")
        }
        say("counts allMatch=\(allMatch) providersBuilt=\(env.sync.providersBuilt) unsent=\(env.sync.unsentCount)")
        do {
            try await env.sync.stopSyncing()
            let left = server.counts(as: account).reduce(0) { $0 + $1.live + $1.tombstones }
            say("stopped mode=\(env.sync.mode.rawValue) serverRows=\(left) phoneCheckIns=\(env.checkIns.all().count)")
        } catch {
            say("stop failed: \(error)")
        }
    }

    /// `-uitRestore <path>` (P4's script): restores a backup file as the restore screen does on a
    /// local-only phone (replacing), and keeps her onboarded. Signed in, the screen merges instead;
    /// this route refuses rather than replace under her account.
    static func restore(env: AppEnvironment, path: String) {
        func say(_ line: String) { print("KEEL_RESTORE \(line)"); fflush(stdout) }
        guard env.sync.mode == .localOnly else { return say("restore failed: signed in (this route restores only on a local-only phone)") }
        do {
            let summary = try BackupService.restore(data: Data(contentsOf: URL(fileURLWithPath: path)), into: env.context)
            env.markOnboarded()
            say("restored checkIns=\(summary.checkIns) medications=\(summary.medications) logs=\(summary.medicationLogs)")
        } catch {
            say("restore failed: \(error)")
        }
    }

    /// `-uitSyncNow` (P4's script): one pass on a phone already signed in (its session kept).
    static func syncNow(env: AppEnvironment) async {
        func say(_ line: String) { print("KEEL_SYNCNOW \(line)"); fflush(stdout) }
        // The app's own launch pass may be running: wait for it, then run this one.
        for _ in 0..<60 where env.sync.isSyncing { try? await Task.sleep(for: .milliseconds(500)) }
        guard let report = await env.sync.syncNow() else { return say("no pass ran mode=\(env.sync.mode.rawValue)") }
        say("mode=\(report.mode.rawValue) verified=\(String(describing: report.verified)) pushed=\(report.pushed) "
            + "pulled=\(report.pulled) failure=\(report.failure ?? "none")")
    }

    /// `-uitExportTo <path>` (P4's script): this phone's backup, written to the path (a path in the
    /// app's container, which the script finds with `simctl get_app_container`).
    static func export(env: AppEnvironment, path: String) {
        func say(_ line: String) { print("KEEL_EXPORT \(line)"); fflush(stdout) }
        do {
            let data = try BackupService.exportData(context: env.context)
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            say("wrote bytes=\(data.count) path=\(path)")
        } catch {
            say("export failed: \(error)")
        }
    }

    /// `-uitSignIn <email> <password>`: the Back up screen's sign-in, then one pass, for the simulator
    /// gate and P4's script. Dev test accounts only (tools/sync, accounts.mjs).
    static func signIn(env: AppEnvironment, email: String, password: String) async {
        func say(_ line: String) { print("KEEL_SIGNIN \(line)"); fflush(stdout) }
        guard let account = env.account() else { return say("no backend in this build") }
        if env.sync.mode == .localOnly { env.sync.chooseToSync() }
        do {
            let id = try await account.signIn(email: email, password: password)
            env.sync.signedIn(account: id)
            guard let report = await env.sync.syncNow() else { return say("signed in; no pass ran") }
            say("signed in mode=\(report.mode.rawValue) verified=\(String(describing: report.verified)) pushed=\(report.pushed) "
                + "pulled=\(report.pulled) failure=\(report.failure ?? "none")")
        } catch {
            env.sync.cancelConnecting()
            say("sign-in failed: \(error)")
        }
    }

    /// With `KEEL_SYNC_FAKE=1`, every environment starts signed in to the fake, so the whole suite
    /// runs with sync attached and every `requestSync()` really syncs (L1, second run).
    static func attachForTheSuite(_ sync: SyncEngine) {
        guard ProcessInfo.processInfo.environment["KEEL_SYNC_FAKE"] == "1", sync.mode == .localOnly else { return }
        sync.chooseToSync()
        sync.signedIn(account: account)
    }
}
#endif
