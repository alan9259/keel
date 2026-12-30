import Foundation
import SwiftData

/// Moves her rows to her account when she signs in to back up and sync (plan §5 step 3), so they
/// upload under it. Local reads don't filter by owner, so nothing she sees changes.
///
/// Each row keeps its `updatedAt` (R9): a second phone, or the same backup restored on two phones,
/// then merges by when things were really edited, not by when she signed in. Every row of hers is
/// queued for upload whatever its status says (R14: phones up to 1.1.0 marked rows synced that
/// never left the phone). Built-in symptoms are reference data (`ownerID == ""`) and stay as they
/// are; every other row is hers, whichever owner it had (a `local-…` id, or an Apple id from an
/// early TestFlight build, plan §5 group B). One save, so it can't half happen.
enum OwnershipMigration {
    /// Returns how many rows it moved or queued.
    @MainActor
    @discardableResult
    static func adopt(account: String, in context: ModelContext) -> Int {
        guard !account.isEmpty else { return 0 }
        var moved = 0
        moved += restamp(UserProfile.self, in: context, to: account)
        moved += restamp(CheckIn.self, in: context, to: account)
        moved += restamp(Symptom.self, in: context, to: account) { $0.isCustom }
        moved += restamp(SymptomChoice.self, in: context, to: account)
        moved += restamp(CheckInSymptom.self, in: context, to: account)
        moved += restamp(CycleEntry.self, in: context, to: account)
        moved += restamp(Medication.self, in: context, to: account)
        moved += restamp(MedicationLog.self, in: context, to: account)
        moved += restamp(ActivityLog.self, in: context, to: account)
        moved += restamp(HealthSample.self, in: context, to: account)
        moved += restamp(HealthActivitySample.self, in: context, to: account)
        moved += restamp(HealthFlowSample.self, in: context, to: account)
        // Kept on the phone only, but stamped too so every row has one owner.
        moved += restamp(Insight.self, in: context, to: account)
        moved += restamp(DailySummary.self, in: context, to: account)
        moved += restamp(ChatMessage.self, in: context, to: account)
        try? context.save()
        return moved
    }

    @MainActor
    private static func restamp<T: PersistentModel & Syncable>(
        _ type: T.Type, in context: ModelContext, to account: String, isHers: (T) -> Bool = { _ in true }
    ) -> Int {
        let rows = (try? context.fetch(FetchDescriptor<T>())) ?? []
        var moved = 0
        for row in rows where isHers(row) {
            row.ownerID = account
            row.syncStatus = .pendingUpload   // queued, with her edit time kept (R9)
            moved += 1
        }
        return moved
    }
}
