import Foundation
import SwiftData
import HealthKit

/// Merges an Apple Health `HealthSnapshot` into the local-only health store, read-only
/// and idempotent: activity into `HealthActivitySample`, vitals into `HealthSample`,
/// menstrual flow into `HealthFlowSample`. **Symptoms are not imported** (she logs them
/// in Keel directly), and nothing imported is written into her own records.
///
/// Rules:
///  - Backfill only. A day she logged herself is never overwritten.
///  - Every projected row is tagged `source = .healthKit` for provenance, and deduped
///    by its natural key so re-running on each launch adds nothing new.
@MainActor
final class HealthIngestor {
    private let context: ModelContext
    private let ownerID: OwnerIDProvider
    private let symptoms: SymptomRepository

    init(context: ModelContext, ownerID: @escaping OwnerIDProvider, symptoms: SymptomRepository) {
        self.context = context
        self.ownerID = ownerID
        self.symptoms = symptoms
    }

    struct Summary {
        var activity = 0
        var vitals = 0
        var symptomsLinked = 0
        var symptomsArchived = 0
        var flow = 0
    }

    @discardableResult
    func ingest(_ snapshot: HealthSnapshot) -> Summary {
        var summary = Summary()

        var amounts = snapshot.activityAmounts
        if !snapshot.sleepByDay.isEmpty { amounts["sleep"] = snapshot.sleepByDay }
        for (activityID, byDay) in amounts {
            summary.activity += ingestActivity(activityID, byDay)
        }

        for series in snapshot.vitals {
            summary.vitals += ingestVitals(series)
        }

        summary.flow = ingestFlow(snapshot.menstrualFlow, windowStart: snapshot.flowWindowStart)

        // Symptoms are not imported from Apple Health; she logs them in Keel directly.
        try? context.save()
        return summary
    }

    /// One-time cleanup of imports earlier builds wrote into her own records: HealthKit
    /// symptom links, `symptom.*` archive samples, HealthKit-sourced `CycleEntry` rows
    /// (flow now imports into `HealthFlowSample` instead) and legacy HealthKit
    /// `ActivityLog` rows (now `HealthActivitySample`). Idempotent: nothing re-creates
    /// them, and the health store re-populates on the next sync. Returns rows removed.
    /// Vitals Keel used to read but never showed, so no longer requests (A3).
    static let discontinuedVitalTypeIDs: Set<String> = ["basalBodyTemperature"]

    @discardableResult
    func purgeDiscontinuedHealthImports() -> Int {
        var removed = 0
        let links = (try? context.fetch(FetchDescriptor<CheckInSymptom>())) ?? []
        for link in links where link.source == .healthKit { context.delete(link); removed += 1 }

        let cycles = (try? context.fetch(FetchDescriptor<CycleEntry>())) ?? []
        for entry in cycles where entry.source == .healthKit { context.delete(entry); removed += 1 }

        let samples = (try? context.fetch(FetchDescriptor<HealthSample>())) ?? []
        // Symptom occurrences, and types no longer read (A3: never shown in Keel).
        let dropped = samples.filter { $0.typeID.hasPrefix("symptom.") || Self.discontinuedVitalTypeIDs.contains($0.typeID) }
        HealthUploadQueue.noteRemoved(dropped, in: context)
        for sample in dropped { context.delete(sample); removed += 1 }

        // Legacy imported activity moves out of ActivityLog into HealthActivitySample.
        let activity = (try? context.fetch(FetchDescriptor<ActivityLog>())) ?? []
        for log in activity where log.source == .healthKit { context.delete(log); removed += 1 }

        // Mindful minutes are no longer imported: drop any imported "meditation" rows.
        // Only the imported copy (HealthActivitySample) — never her own manual entries.
        let meditation = ((try? context.fetch(FetchDescriptor<HealthActivitySample>())) ?? [])
            .filter { $0.activityID == "meditation" }
        HealthUploadQueue.noteRemoved(meditation, in: context)
        for sample in meditation { context.delete(sample); removed += 1 }

        if removed > 0 { try? context.save() }
        return removed
    }

    /// Delete ALL Apple Health imports (activity, vitals, periods) from the local health store,
    /// on her request ("Remove imported Apple Health data"). They re-import on the next
    /// sync if she keeps Health connected. Returns how many rows it removed.
    @discardableResult
    func purgeAllImportedHealthData() -> Int {
        var removed = 0
        let activity = (try? context.fetch(FetchDescriptor<HealthActivitySample>())) ?? []
        let vitals = (try? context.fetch(FetchDescriptor<HealthSample>())) ?? []
        let flow = (try? context.fetch(FetchDescriptor<HealthFlowSample>())) ?? []
        // If she backs them up, the server's copies go too.
        HealthUploadQueue.noteRemoved(activity, in: context)
        HealthUploadQueue.noteRemoved(vitals, in: context)
        HealthUploadQueue.noteRemoved(flow, in: context)
        for row in activity { context.delete(row); removed += 1 }
        for row in vitals { context.delete(row); removed += 1 }
        for row in flow { context.delete(row); removed += 1 }
        if removed > 0 { try? context.save() }
        return removed
    }

    // MARK: Activity log (sleep, steps, exercise, meditation)

    private func ingestActivity(_ activityID: String, _ byDay: [Date: Double]) -> Int {
        var wrote = 0
        // Imported activity lives in the local-only health store (`HealthActivitySample`),
        // kept separate from her manual `ActivityLog` entries; readers merge the two,
        // with her manual value winning for a day. One fetch for the whole type, indexed
        // by day (per-day fetches over a year froze the UI). A row's day is its day text, fixed
        // when it was imported, so a new time zone doesn't make a second row for a day (P3a).
        let descriptor = FetchDescriptor<HealthActivitySample>(
            predicate: #Predicate { $0.deletedAt == nil && $0.activityID == activityID }
        )
        let existingByDay = Dictionary(
            ((try? context.fetch(descriptor)) ?? []).map { ($0.dayKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for (rawDay, rawValue) in byDay where rawValue > 0 {
            let day = rawDay.startOfDay
            let dayKey = NaturalKeys.dayKey(day)
            let value = (rawValue * 10).rounded() / 10
            if let existing = existingByDay[dayKey] {
                // Health-authored: refresh to the latest (Apple revises recent days).
                if existing.amount != value {
                    existing.amount = value
                    existing.touch()
                    wrote += 1
                }
            } else {
                let made = HealthActivitySample(id: NaturalKeys.healthActivitySampleID(activityID: activityID, day: dayKey),
                                                date: day, activityID: activityID, amount: value, ownerID: ownerID())
                made.syncStatus = .pendingUpload   // uploads if she backs up her Apple Health imports
                context.insert(made)
                wrote += 1
            }
        }
        return wrote
    }

    // MARK: Vitals / workload → HealthSample

    private func ingestVitals(_ series: HealthSnapshot.VitalSeries) -> Int {
        var wrote = 0
        let typeID = series.typeID
        // One fetch per type, indexed by day (see ingestActivity): a year of vitals
        // across several series is thousands of rows, and a fetch per day froze the UI.
        let descriptor = FetchDescriptor<HealthSample>(
            predicate: #Predicate { $0.deletedAt == nil && $0.typeID == typeID }
        )
        let existingByDay = Dictionary(
            ((try? context.fetch(descriptor)) ?? []).map { ($0.dayKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for (rawDay, rawValue) in series.byDay {
            let day = rawDay.startOfDay
            let dayKey = NaturalKeys.dayKey(day)
            let value = (rawValue * 10).rounded() / 10
            if let existing = existingByDay[dayKey] {
                // Vitals (heart rate, HRV, …) are Health-authored; refresh to the latest.
                if existing.value != value { existing.value = value; existing.touch(); wrote += 1 }
            } else {
                context.insert(HealthSample(id: NaturalKeys.healthSampleID(typeID: typeID, day: dayKey),
                                            typeID: typeID, day: day, value: value, unit: series.unit,
                                            ownerID: ownerID(), syncStatus: .pendingUpload))
                wrote += 1
            }
        }
        return wrote
    }

    // MARK: Menstrual flow → HealthFlowSample

    /// Imported period days. Kept apart from her own `CycleEntry` rows (never written
    /// into them), refreshed to Apple Health's latest level for a day. With a window
    /// start, a day in the window that Apple Health no longer has is removed.
    private func ingestFlow(_ byDay: [Date: FlowLevel], windowStart: Date?) -> Int {
        var wrote = 0
        let existing = (try? context.fetch(FetchDescriptor<HealthFlowSample>(
            predicate: #Predicate { $0.deletedAt == nil }))) ?? []
        let healthDays = Set(byDay.keys.map { NaturalKeys.dayKey($0.startOfDay) })
        if let start = windowStart?.startOfDay {
            let gone = existing.filter { $0.date.startOfDay >= start && !healthDays.contains($0.dayKey) }
            HealthUploadQueue.noteRemoved(gone, in: context)
            for row in gone {
                context.delete(row)
                wrote += 1
            }
        }
        guard !byDay.isEmpty else { return wrote }
        let existingByDay = Dictionary(
            existing.map { ($0.dayKey, $0) },   // removed rows are never looked up again
            uniquingKeysWith: { first, _ in first })
        for (rawDay, level) in byDay {
            let day = rawDay.startOfDay
            let dayKey = NaturalKeys.dayKey(day)
            if let existing = existingByDay[dayKey] {
                if existing.flowLevel != level { existing.flowLevel = level; existing.touch(); wrote += 1 }
            } else {
                let made = HealthFlowSample(id: NaturalKeys.healthFlowSampleID(day: dayKey), date: day,
                                            flowLevel: level, ownerID: ownerID())
                made.syncStatus = .pendingUpload
                context.insert(made)
                wrote += 1
            }
        }
        return wrote
    }
}
