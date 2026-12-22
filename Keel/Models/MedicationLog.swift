import Foundation
import SwiftData

/// A per-day "taken / not taken" record for a medication.
@Model
final class MedicationLog: Syncable {
    var id: UUID = UUID()
    /// Start-of-day the log applies to, on this phone.
    var date: Date = Date.now
    /// The day it's for, yyyy-MM-dd: the date she logged it for, which it keeps on every phone
    /// and in every time zone (plan P1e, R6). `date` is where that day starts on this phone, moved
    /// when the phone's time zone changes (`EntryDays`). Empty only until the launch step fills it
    /// in for a record an earlier build wrote.
    var day: String = ""
    /// Which dose of that day, as the `ScheduledTime` id. Nil is the whole day,
    /// which is what an entry with no set times has.
    var slot: String?
    var taken: Bool = false
    var medication: Medication?

    // Syncable
    var ownerID: String = ""
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now
    var deletedAt: Date?
    var syncStatusRaw: String = SyncStatus.pendingUpload.rawValue

    init(
        id: UUID = UUID(),
        date: Date,
        day: String? = nil,
        slot: String? = nil,
        taken: Bool,
        medication: Medication?,
        ownerID: String,
        createdAt: Date = Date.now,
        updatedAt: Date = Date.now,
        deletedAt: Date? = nil,
        syncStatus: SyncStatus = .pendingUpload
    ) {
        self.id = id
        self.date = date
        self.day = day ?? NaturalKeys.dayKey(date)
        self.slot = slot
        self.taken = taken
        self.medication = medication
        self.ownerID = ownerID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.syncStatusRaw = syncStatus.rawValue
    }

    var medicationID: UUID? { medication?.id }
}
