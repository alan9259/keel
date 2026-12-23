import Foundation
import SwiftData

/// Deletes rows outright, for "Delete all my data" and the generated text earlier builds kept
/// (Android `RecordEraser`; plan R11). Anything she removes otherwise is a tombstone, so her other
/// phones hear about it (R10). (A restore also replaces every row, and the id steps drop
/// duplicates nothing has uploaded.)
@MainActor
enum RecordEraser {
    /// "Delete all my data": every record in both stores, this phone's own state included, so she
    /// onboards again. Keel is local-only, so this is all of it. While she syncs, this isn't
    /// offered: Delete account goes through the server instead (plan D12). The caller saves.
    static func eraseEverything(in context: ModelContext) {
        // Each object through the context: the bulk `delete(model:)` removes rows in the store but
        // can leave objects the context already holds, so a profile or entry occasionally survived
        // (caught by EraseAllDataTests run repeatedly).
        deleteAll(CheckInSymptom.self, in: context)
        deleteAll(MedicationLog.self, in: context)
        deleteAll(CheckIn.self, in: context)
        deleteAll(Medication.self, in: context)
        deleteAll(Symptom.self, in: context)
        deleteAll(SymptomChoice.self, in: context)
        deleteAll(UserProfile.self, in: context)
        deleteAll(DeviceState.self, in: context)   // onboarding and the Health connection, so she onboards again
        deleteAll(CycleEntry.self, in: context)
        deleteAll(Insight.self, in: context)
        deleteAll(ChatMessage.self, in: context)
        deleteAll(ActivityLog.self, in: context)
        deleteAll(DailySummary.self, in: context)
        deleteAll(HealthSample.self, in: context)
        deleteAll(HealthActivitySample.self, in: context)
        deleteAll(HealthFlowSample.self, in: context)
    }

    /// Every daily reflection and companion chat message earlier builds stored (generated text,
    /// which V1 doesn't keep; neither ever syncs). Returns whether there were any; the caller saves.
    @discardableResult
    static func removeGeneratedText(in context: ModelContext) -> Bool {
        let reflections = (try? context.fetch(FetchDescriptor<DailySummary>())) ?? []
        let messages = (try? context.fetch(FetchDescriptor<ChatMessage>())) ?? []
        reflections.forEach { context.delete($0) }
        messages.forEach { context.delete($0) }
        return !reflections.isEmpty || !messages.isEmpty
    }

    private static func deleteAll<T: PersistentModel>(_ type: T.Type, in context: ModelContext) {
        for object in (try? context.fetch(FetchDescriptor<T>())) ?? [] { context.delete(object) }
    }
}
