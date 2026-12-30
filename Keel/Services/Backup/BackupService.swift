import Foundation
import SwiftData

/// Real local backup. Serialises every SwiftData model to a portable JSON
/// archive and restores it back — fully offline, no CloudKit/signing required.
/// The exported `.keelbackup` file is a faithful, re-importable snapshot: it
/// captures the Syncable bookkeeping (ids, ownerID, timestamps, tombstones) and
/// reconstructs the object graph (check-in↔symptom links, medication logs) on
/// restore, so round-tripping loses nothing.
@MainActor
enum BackupService {
    /// Bumped whenever the archive shape changes; restore refuses newer versions.
    static let currentVersion = 1

    struct Summary {
        var checkIns = 0
        var symptoms = 0
        var cycleEntries = 0
        var medications = 0
        var medicationLogs = 0
        var activityLogs = 0
        var chatMessages = 0
    }

    enum BackupError: LocalizedError {
        case unsupportedVersion(Int)

        var errorDescription: String? {
            switch self {
            case .unsupportedVersion(let v):
                "This backup was made by a newer version of Keel (format \(v)). Update the app to restore it."
            }
        }
    }

    // MARK: - Export

    /// Snapshot the whole store into a Codable archive.
    static func export(context: ModelContext) throws -> KeelBackup {
        func all<T: PersistentModel>(_ type: T.Type) throws -> [T] {
            try context.fetch(FetchDescriptor<T>())
        }

        // What the profile carries about the phone is this phone's, now (plan R5).
        let phone = ExportingPhone.current(in: context)
        return KeelBackup(
            version: currentVersion,
            exportedAt: .now,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
            profiles: try all(UserProfile.self).map { ProfileDTO($0, phone: phone) },
            symptoms: try all(Symptom.self).map(SymptomDTO.init),
            checkIns: try all(CheckIn.self).map(CheckInDTO.init),
            checkInSymptoms: try all(CheckInSymptom.self).map(CheckInSymptomDTO.init),
            cycleEntries: try all(CycleEntry.self).map(CycleEntryDTO.init),
            medications: try all(Medication.self).map(MedicationDTO.init),
            medicationLogs: try all(MedicationLog.self).map(MedicationLogDTO.init),
            insights: try all(Insight.self).map(InsightDTO.init),
            activityLogs: try all(ActivityLog.self).map(ActivityLogDTO.init),
            chatMessages: [],     // companion chat (generated text) is no longer kept
            dailySummaries: [],   // reflections are no longer kept (V1 has no generated text)
            healthSamples: try all(HealthSample.self).map(HealthSampleDTO.init)
        )
    }

    /// Pretty-printed JSON `Data` for a ShareLink / file write.
    static func exportData(context: ModelContext) throws -> Data {
        try encode(export(context: context))
    }

    static func encode(_ backup: KeelBackup) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(backup)
    }

    /// Writes the archive to a temp file and returns its URL (for a file-based
    /// ShareLink so the user gets a real `.keelbackup` document, not raw text).
    /// Each file is a full, readable copy of her data; `removeExports` clears them.
    static func exportFile(context: ModelContext,
                           in directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let data = try exportData(context: context)
        let name = "\(exportPrefix)\(Self.fileStamp()).\(exportExtension)"
        let url = directory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Deletes every export left in `directory`, including ones earlier builds left
    /// behind (same name pattern; before this nothing removed them). Called at launch and
    /// when Backup & restore opens, never while a share sheet could still be reading one:
    /// tapping Export shares the file made on opening while writing a fresh one.
    @discardableResult
    static func removeExports(in directory: URL = FileManager.default.temporaryDirectory) -> Int {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var removed = 0
        for file in files where file.lastPathComponent.hasPrefix(exportPrefix)
            && file.pathExtension == exportExtension {
            if (try? fm.removeItem(at: file)) != nil { removed += 1 }
        }
        return removed
    }

    static let exportPrefix = "Keel-backup-"
    static let exportExtension = "keelbackup"

    // MARK: - Import

    static func decode(_ data: Data) throws -> KeelBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(KeelBackup.self, from: data)
    }

    /// Replace ALL local data with the archive's contents. Wipes every model,
    /// then reinserts and re-links, all or nothing: it saves once at the end, and if
    /// anything fails first, every change is rolled back so her data is as it was.
    @discardableResult
    static func restore(from backup: KeelBackup, into context: ModelContext) throws -> Summary {
        guard backup.version <= currentVersion else {
            throw BackupError.unsupportedVersion(backup.version)
        }
        // Save what she'd already changed, so undoing a failed restore can't take it too.
        try context.save()
        return try allOrNothing(context) { try replaceAll(with: backup, in: context) }
    }

    /// Runs `work`, which ends by saving. If it throws, every unsaved change is rolled
    /// back. Without this, a restore that failed after its wipe left the deletions
    /// pending, and the main context's autosave could write them later, with none of
    /// the backup in their place.
    static func allOrNothing<T>(_ context: ModelContext, _ work: () throws -> T) throws -> T {
        do {
            return try work()
        } catch {
            context.rollback()
            throw error
        }
    }

    private static func replaceAll(with backup: KeelBackup, in context: ModelContext) throws -> Summary {
        // This phone's own state (`DeviceState`) isn't wiped or taken from the archive: Apple
        // Health access belongs to this phone's HealthKit grant, so restoring a "connected"
        // backup onto a fresh install must not switch syncing on (the next foreground sync
        // would raise the HealthKit prompt without her tapping Connect), and she's restoring
        // from inside the app, so she stays onboarded here. Nor are the archive's phone details.
        try wipeAll(context)

        // Insert parents first so relationships can be resolved by id.
        for dto in backup.symptoms { context.insert(dto.model()) }
        for dto in backup.profiles { context.insert(dto.model()) }
        for dto in backup.cycleEntries { context.insert(dto.model()) }
        for dto in backup.insights { context.insert(dto.model()) }
        for dto in backup.activityLogs { context.insert(dto.model()) }
        // Older archives may carry companion chat and daily reflections (generated text
        // from earlier builds); neither is restored.
        for dto in backup.healthSamples { context.insert(dto.model()) }

        var checkInsByID: [UUID: CheckIn] = [:]
        for dto in backup.checkIns {
            let model = dto.model()
            context.insert(model)
            checkInsByID[model.id] = model
        }

        // Re-fetch the symptoms we just inserted so links point at live objects.
        var symptomsByID: [UUID: Symptom] = [:]
        for symptom in try context.fetch(FetchDescriptor<Symptom>()) { symptomsByID[symptom.id] = symptom }

        var medicationsByID: [UUID: Medication] = [:]
        for dto in backup.medications {
            let model = dto.model()
            context.insert(model)
            medicationsByID[model.id] = model
        }

        // Join rows: resolve both FKs, skip dangling links.
        for dto in backup.checkInSymptoms {
            guard let checkIn = dto.checkInID.flatMap({ checkInsByID[$0] }),
                  let symptom = dto.symptomID.flatMap({ symptomsByID[$0] }) else { continue }
            context.insert(dto.model(checkIn: checkIn, symptom: symptom))
        }

        for dto in backup.medicationLogs {
            let med = dto.medicationID.flatMap { medicationsByID[$0] }
            context.insert(dto.model(medication: med))
        }

        // A backup from an earlier build, or from Android, holds random built-in ids: give
        // them the ids every phone uses, with the check-ins still linked. Her chip choices
        // come from the rows (the backup carries how her chips look), owned as its records
        // are (plan P1b).
        try SymptomRepository.giveBuiltInsTheirIDs(in: context)
        let owner = backup.profiles.first { $0.deletedAt == nil }?.ownerID ?? backup.profiles.first?.ownerID ?? ""
        try SymptomRepository.recordChoices(in: context, ownerID: owner)
        // Its doses, activities and period days keep the day the archive gives each, starting
        // where that day starts here (P1e); an archive from 1.0.x has no days, so each is given
        // the day it was logged for, from its date. Then each gets its key's id, one record per
        // key (P1c).
        try EntryDays.keepOnTheirDays(in: context)
        try NaturalKeys.giveRecordsTheirIDs(in: context)

        try context.save()

        return Summary(
            checkIns: backup.checkIns.count,
            symptoms: backup.symptoms.count,
            cycleEntries: backup.cycleEntries.count,
            medications: backup.medications.count,
            medicationLogs: backup.medicationLogs.count,
            activityLogs: backup.activityLogs.count,
            chatMessages: 0
        )
    }

    static func restore(data: Data, into context: ModelContext) throws -> Summary {
        try restore(from: decode(data), into: context)
    }

    /// Restore while she syncs (D11, S15): merge, never replace. Each record in the archive is
    /// added if this phone doesn't have it, and replaces hers only if it's newer (newest wins,
    /// owner 31 Dec 2026); nothing is deleted, here or on her other phones. What changes is
    /// queued to upload under her account.
    ///
    /// The archive is restored into a scratch store first, exactly as a local-only restore does
    /// it (built-in ids, her chip choices, each record's day and key), then its records are
    /// merged with the mapping a pull uses. Apple Health imports in the archive aren't merged:
    /// Apple Health brings them back. All or nothing.
    @discardableResult
    static func merge(from backup: KeelBackup, into context: ModelContext, account: String) throws -> Summary {
        guard backup.version <= currentVersion else {
            throw BackupError.unsupportedVersion(backup.version)
        }
        let scratch = KeelSchema.makeInMemoryContainer()
        let restored = scratch.mainContext
        let summary = try replaceAll(with: backup, in: restored)
        func records<T: PersistentModel & RemoteMappable>(_ type: T.Type, _ isHers: (T) -> Bool = { _ in true }) throws -> [RemoteRecord] {
            try restored.fetch(FetchDescriptor<T>()).filter(isHers).map { $0.toRemoteRecord() }
        }
        var all: [RemoteRecord] = []
        all += try records(UserProfile.self)
        all += try records(Symptom.self) { $0.isCustom }   // built-ins are each phone's own
        all += try records(SymptomChoice.self)
        all += try records(Medication.self)
        all += try records(CheckIn.self)
        all += try records(CheckInSymptom.self)
        all += try records(CycleEntry.self)
        all += try records(MedicationLog.self)
        all += try records(ActivityLog.self)
        try context.save()
        return try allOrNothing(context) {
            RemoteApplier(context: context, mode: .restore(account: account)).apply(all)
            try context.save()
            return summary
        }
    }

    // MARK: - Helpers

    /// Hard-delete every row of every model type. Deletes objects individually
    /// (not batch `delete(model:)`) in child→parent order, because a batch delete
    /// trips SwiftData's mandatory nullify-inverse constraint between
    /// `CheckInSymptom` and `CheckIn`. Individual deletes honour the cascade rules.
    /// Every record of hers. Not this phone's own state (`DeviceState`), which a restore keeps.
    static func wipeAll(_ context: ModelContext) throws {
        func purge<T: PersistentModel>(_ type: T.Type) throws {
            for object in try context.fetch(FetchDescriptor<T>()) { context.delete(object) }
        }
        try purge(CheckInSymptom.self)
        try purge(MedicationLog.self)
        try purge(CheckIn.self)
        try purge(Medication.self)
        try purge(Symptom.self)
        try purge(SymptomChoice.self)
        try purge(CycleEntry.self)
        try purge(Insight.self)
        try purge(ActivityLog.self)
        try purge(ChatMessage.self)
        try purge(DailySummary.self)
        try purge(HealthSample.self)
        try purge(UserProfile.self)
    }

    private static func fileStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmm"
        return f.string(from: .now)
    }
}

extension ExportingPhone {
    /// This phone, now: its Apple Health connection (`DeviceState`) and its current details.
    @MainActor
    static func current(in context: ModelContext) -> ExportingPhone {
        ExportingPhone(
            healthKitAuthorized: (try? context.fetch(FetchDescriptor<DeviceState>()).first)?.healthKitAuthorized ?? false,
            localeID: DeviceContext.localeID, timeZoneID: DeviceContext.timeZoneID,
            appVersion: DeviceContext.appVersion, deviceModel: DeviceContext.deviceModel,
            osVersion: DeviceContext.osVersion
        )
    }
}
