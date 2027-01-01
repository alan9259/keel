import Foundation

/// The one seam to a sync backend (docs/supabase-migration-plan.md §10). `SyncEngine` talks only
/// to this; `FakeSyncProvider` (tests and the simulator probe) and, from P3c, a Supabase provider
/// implement it. A provider is built only once she has chosen to sync, never in local-only mode
/// (S17), and it acts as her account: the server only ever shows it her rows.
@MainActor
protocol SyncProvider: AnyObject {
    /// `app_config`: the kill switch and the lowest app version allowed to sync.
    func config() async throws -> SyncConfig

    /// Upserts her rows into one table. Returns the rows the server stored, as stored (its time
    /// if her clock was far ahead, and its `server_seq`). A row it dropped because it holds a
    /// newer one isn't returned.
    func push(_ table: String, _ records: [RemoteRecord]) async throws -> [RemoteRecord]

    /// A pull page: her rows in one table after the cursor, in `server_seq` order, at most `limit`.
    func pull(_ table: String, after cursor: Int64, limit: Int) async throws -> [RemoteRecord]

    /// Her rows with these ids, as the server holds them.
    func fetch(_ table: String, ids: [UUID]) async throws -> [RemoteRecord]

    /// `sync_counts()`: her live rows and tombstones in each table.
    func counts() async throws -> [String: SyncCount]

    /// Apple Health imports: upsert, delete, and delete every one (her consent turned off).
    func pushHealth(_ table: String, _ records: [RemoteRecord]) async throws
    func deleteHealth(_ table: String, ids: [UUID]) async throws
    func deleteAllHealth() async throws

    /// The `delete-account` function: her account and everything on the server. The ticket is a
    /// random secret this phone keeps until the deletion is settled ([DeletionTicket]); the server
    /// keeps its hash, so the phone can ask about it later without a session.
    func deleteAccount(ticket: String) async throws

    /// The `deletion-status` function, which needs no session: whether the account a ticket was
    /// sent for is gone. The only definitive answer to a deletion whose reply was lost, since a
    /// session that can't be renewed looks the same whether the account went or not.
    func deletionStatus(ticket: String) async throws -> DeletionStatus
}

/// What the server knows of a deletion ticket (`deletion-status`).
enum DeletionStatus: String, Decodable {
    /// The ticket's account is gone.
    case deleted
    /// The request arrived and the account is still there (deleting it failed).
    case notDeleted = "not_deleted"
    /// No request with this ticket arrived.
    case unknown
    /// The request arrived and the account is still there, but it may still be deleting (a slow
    /// deletion outlasting the phone's wait): no answer yet.
    case pending
}

/// A deletion ticket: 32 random bytes, base64url without padding (43 characters).
enum DeletionTicket {
    static func make() -> String {
        var generator = SystemRandomNumberGenerator()   // cryptographically secure on Apple platforms
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

struct SyncConfig: Equatable {
    var syncEnabled: Bool
    var minAppVersion: String

    /// Whether this app version may sync: the kill switch is off and it's at least the minimum.
    func allows(appVersion: String) -> Bool {
        syncEnabled && appVersion.compare(minAppVersion, options: .numeric) != .orderedAscending
    }
}

struct SyncCount: Equatable {
    var live: Int
    var tombstones: Int
}

enum SyncError: Error, Equatable {
    /// No connection, or the server didn't answer.
    case offline
    /// The server says her session is gone (signed out elsewhere, revoked, or the account deleted),
    /// or there's none: she signs in again. Never "can't renew it right now", which is `offline`;
    /// and never proof the account was deleted, which only `deletionStatus` gives (P3c review).
    case signedOut
    /// Making an account: the server wants a stronger password.
    case weakPassword
    /// A deletion she asked for may still be running on the server: no answer yet, for a while.
    case notSettled
    /// Another leaving action (Stop syncing, Delete account, Keep my account) is under way.
    case alreadyLeaving
    /// Keep my account with no deletion pending (another action settled it meanwhile).
    case nothingPending
    /// The server refused the request.
    case refused(String)
}
