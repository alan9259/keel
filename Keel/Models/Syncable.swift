import Foundation

/// Upload state for a record's local changes.
enum SyncStatus: String, Codable {
    case pendingUpload
    case synced
}

/// Every persisted entity conforms to `Syncable`: the envelope sync needs, which maps 1:1 onto a
/// row of the server's table (docs/supabase-migration-plan.md §10):
///
/// - `id`            → `id uuid`, with her account in the primary key `(owner_id, id)`
/// - `ownerID`       → `owner_id` (row-level security: `= auth.uid()`)
/// - `createdAt/updatedAt` → `created_at` / `updated_at`; last write wins on `updated_at`
/// - `deletedAt`     → `deleted_at`, a tombstone (a delete has to reach her other phones)
/// - `syncStatus`    → this phone's own bookkeeping, never sent
protocol Syncable: AnyObject {
    var id: UUID { get }
    var ownerID: String { get set }
    var createdAt: Date { get set }
    var updatedAt: Date { get set }
    var deletedAt: Date? { get set }
    var syncStatusRaw: String { get set }
}

extension Syncable {
    var syncStatus: SyncStatus {
        get { SyncStatus(rawValue: syncStatusRaw) ?? .pendingUpload }
        set { syncStatusRaw = newValue.rawValue }
    }

    /// True once the record has been tombstoned (soft-deleted).
    var isTombstoned: Bool { deletedAt != nil }

    /// Mark the record dirty so the next sync pass uploads it.
    func touch(_ now: Date = Date.now) {
        updatedAt = now
        syncStatusRaw = SyncStatus.pendingUpload.rawValue
    }

    /// Soft-delete: write a tombstone and queue it for upload.
    func softDelete(_ now: Date = Date.now) {
        deletedAt = now
        touch(now)
    }
}
