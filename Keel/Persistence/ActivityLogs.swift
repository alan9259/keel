import Foundation
import SwiftData

/// Writes for her own activity entries (`ActivityLog`): the Activities screen's amounts and the
/// check-in's sleep (Android `ActivityRepository`). The eating panel writes through `EatingLog`.
@MainActor
enum ActivityLogs {
    /// The Activities screen: the day's row takes the new amount, even 0, and a row is only
    /// created for an amount above 0. Saves.
    static func setAmount(_ amount: Double, for activityID: String, on day: Date, ownerID: String,
                          in context: ModelContext) {
        if let existing = row(activityID, on: day, in: context) {
            existing.amount = amount
            existing.touch() // R10: without it the edit never uploaded
        } else if amount > 0 {
            write(activityID, on: day, amount: amount, source: .manual, ownerID: ownerID, in: context)
        }
        try? context.save()
    }

    /// The check-in's sleep: set or update her own entry for the night, or remove it when she
    /// cleared it. An imported value is never touched. Saves.
    static func saveManualSleep(_ hours: Double?, on date: Date, ownerID: String, in context: ModelContext) {
        let day = date.startOfDay
        let descriptor = FetchDescriptor<ActivityLog>(
            predicate: #Predicate { $0.activityID == "sleep" && $0.date == day && $0.deletedAt == nil }
        )
        let existing = try? context.fetch(descriptor).first
        if let hours {
            if let existing {
                existing.amount = hours
                existing.source = .manual
                existing.touch()
            } else {
                write("sleep", on: day, amount: hours, source: .manual, ownerID: ownerID, in: context)
            }
        } else if let existing, existing.source == .manual {
            existing.softDelete() // she cleared her own entry
        }
        try? context.save()
    }

    /// A new entry for an activity on a day, on its key's id (plan P1c), so a second phone saving
    /// it makes the same record. One from before (removed) comes back. The caller saves.
    @discardableResult
    static func write(_ activityID: String, on day: Date, amount: Double, source: DataSource,
                      ownerID: String, in context: ModelContext) -> ActivityLog {
        let start = day.startOfDay
        let key = NaturalKeys.dayKey(start)
        let id = NaturalKeys.activityLogID(activityID: activityID, day: key)
        if let earlier = NaturalKeys.activityLog(id, in: context) {
            // Every column, the key's too: a record first seen here as another phone's removal came
            // empty (the server empties a tombstone, plan §10).
            earlier.date = start
            earlier.day = key
            earlier.activityID = activityID
            earlier.amount = amount
            earlier.source = source
            earlier.deletedAt = nil
            earlier.touch()
            return earlier
        }
        let row = ActivityLog(id: id, date: start, day: key, activityID: activityID, amount: amount, source: source, ownerID: ownerID)
        context.insert(row)
        return row
    }

    /// Her live entry for an activity on a day.
    static func row(_ activityID: String, on day: Date, in context: ModelContext) -> ActivityLog? {
        let start = day.startOfDay
        let end = start.adding(days: 1)
        let descriptor = FetchDescriptor<ActivityLog>(
            predicate: #Predicate { $0.deletedAt == nil && $0.activityID == activityID && $0.date >= start && $0.date < end }
        )
        return (try? context.fetch(descriptor))?.first
    }
}
