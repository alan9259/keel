import Foundation
import SwiftData

/// A daily activity amount imported from Apple Health (sleep, steps, exercise),
/// kept in the separate health store, apart from her own entries. Mirrors
/// `ActivityLog`'s shape (activityID/day/amount) so readers can union the two: manual
/// entries live in `ActivityLog`, imported ones here. One row per (`activityID`, `day`),
/// deduped on import.
///
/// Deliberately **not** `RemoteMappable`, so her entries' sync can't carry it. It backs up
/// to its own server table only if she chooses to (`HealthUploadable`, plan D2), and is never
/// pulled.
@Model
final class HealthActivitySample: Syncable {
    var id: UUID = UUID()
    var date: Date = Date.now
    /// The day as yyyy-MM-dd, fixed when it was imported (see `HealthSample.dayKey`).
    var dayKey: String = ""
    var activityID: String = ""
    var amount: Double = 0

    // Syncable bookkeeping (the health upload path uses it; never pulled).
    var ownerID: String = ""
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now
    var deletedAt: Date?
    var syncStatusRaw: String = SyncStatus.synced.rawValue

    init(
        id: UUID = UUID(),
        date: Date,
        activityID: String,
        amount: Double,
        ownerID: String,
        createdAt: Date = Date.now,
        updatedAt: Date = Date.now,
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.date = date.startOfDay
        self.dayKey = NaturalKeys.dayKey(date)
        self.activityID = activityID
        self.amount = amount
        self.ownerID = ownerID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.syncStatusRaw = SyncStatus.synced.rawValue
    }
}
