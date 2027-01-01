#if DEBUG
import Foundation

/// A `SyncProvider` over `FakeSyncServer`, signed in as one account (plan P3a, L4). Every row goes
/// through `SyncWire` both ways, as it will to the real server, and the server's rules decide
/// what's kept. Tests can take it offline, cut it off part way (a killed app or lost signal), or
/// run an edit while a push is on its way.
@MainActor
final class FakeSyncProvider: SyncProvider {
    let server: FakeSyncServer
    let account: String
    /// No connection: every request fails.
    var offline = false
    /// The server says her session is gone: every request that needs one fails as signed out.
    var signedOut = false
    /// Runs after the server deleted the account, before the reply: throw to lose the reply.
    var afterDeleteAccount: (() throws -> Void)?
    /// Runs while the deletion request waits on the server, before it's handled.
    var duringDeleteAccount: (() async -> Void)?
    /// The server records the ticket, fails to delete, and says so (`delete-account`'s 409).
    var refuseDeletion = false
    /// The server records the ticket, fails to delete, and the reply is lost.
    var loseReplyAfterRecording = false
    /// `deletion-status` fails without an answer (the function missing, a garbled reply).
    var statusFails = false
    /// `deletion-status` answers "pending": the deletion may still be running.
    var statusPending = false
    /// Requests that may still succeed; the next one fails, and every one after (S2).
    var requestsLeft: Int?
    /// Runs while a push is on its way, after the server has stored it (S4: an edit made then).
    var duringPush: (() -> Void)?
    /// Runs while a health push is on its way, after the server has stored it (a switch turned then).
    var duringHealthPush: (() -> Void)?
    /// Runs while a health deletion is on its way, after the server has done it (a removal made then).
    var duringHealthDelete: (() -> Void)?
    /// Runs after each table's pull page, with the table: another phone writing in between.
    var afterPullPage: ((String) -> Void)?
    /// Every request made, in order ("push check_ins", "pull medications", …).
    private(set) var requests: [String] = []

    init(server: FakeSyncServer, account: String) {
        self.server = server
        self.account = account
    }

    private func request(_ name: String) throws {
        if offline { throw SyncError.offline }
        if signedOut { throw SyncError.signedOut }
        if let left = requestsLeft {
            guard left > 0 else { throw SyncError.offline }
            requestsLeft = left - 1
        }
        requests.append(name)
    }

    private func records(_ rows: [SyncRow], _ table: String) throws -> [RemoteRecord] {
        try rows.map { try SyncWire.record(from: $0, table: table) }
    }

    func config() async throws -> SyncConfig {
        try request("config")
        return SyncConfig(syncEnabled: server.syncEnabled, minAppVersion: server.minAppVersion)
    }

    func push(_ table: String, _ records: [RemoteRecord]) async throws -> [RemoteRecord] {
        try request("push \(table)")
        let stored = try server.upsert(table, try records.map(SyncWire.row(for:)), as: account)
        duringPush?()
        return try self.records(stored, table)
    }

    func pull(_ table: String, after cursor: Int64, limit: Int) async throws -> [RemoteRecord] {
        try request("pull \(table)")
        let page = try records(server.rows(table, after: cursor, limit: limit, as: account), table)
        afterPullPage?(table)
        return page
    }

    func fetch(_ table: String, ids: [UUID]) async throws -> [RemoteRecord] {
        try request("fetch \(table)")
        return try records(server.rows(table, ids: ids, as: account), table)
    }

    func counts() async throws -> [String: SyncCount] {
        try request("counts")
        return Dictionary(uniqueKeysWithValues: server.counts(as: account).map {
            ($0.table, SyncCount(live: $0.live, tombstones: $0.tombstones))
        })
    }

    func pushHealth(_ table: String, _ records: [RemoteRecord]) async throws {
        try request("push \(table)")
        try server.upsert(table, try records.map(SyncWire.row(for:)), as: account)
        duringHealthPush?()
    }

    func deleteHealth(_ table: String, ids: [UUID]) async throws {
        try request("delete \(table)")
        try server.delete(table, ids: ids, as: account)
        duringHealthDelete?()
    }

    func deleteAllHealth() async throws {
        try request("delete all health")
        for table in SyncTables.health { try server.deleteAll(table.name, as: account) }
        duringHealthDelete?()
    }

    func deleteAccount(ticket: String) async throws {
        try request("delete account")
        await duringDeleteAccount?()
        if refuseDeletion || loseReplyAfterRecording {
            server.recordTicketOnly(ticket, for: account)
            throw loseReplyAfterRecording ? SyncError.offline : SyncError.refused("not_deleted")
        }
        server.deleteAccount(account, ticket: ticket)
        try afterDeleteAccount?()
    }

    /// No session needed, so only the connection matters.
    func deletionStatus(ticket: String) async throws -> DeletionStatus {
        if offline { throw SyncError.offline }
        if statusFails { throw SyncError.refused("deletion-status: 404") }
        if statusPending { requests.append("deletion status"); return .pending }
        requests.append("deletion status")
        return server.deletionStatus(ticket: ticket)
    }
}
#endif
