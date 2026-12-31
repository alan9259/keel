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

    /// The `delete-account` function: her account and everything on the server.
    func deleteAccount() async throws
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
    /// Her session is gone and can't be renewed (signed out, or the account no longer exists): she
    /// signs in again, or, if she asked to delete the account, it's done.
    case signedOut
    /// The server refused the request.
    case refused(String)
}
