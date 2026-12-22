import Foundation
import OSLog
import SwiftData

/// Central definition of the SwiftData schema + container construction.
///
/// SwiftData is the on-device source of truth, and it is deliberately **local-only**:
/// CloudKit mirroring is off, so no personal health information is stored in iCloud
/// (App Store Review Guideline 5.1.3(ii)). Any future cross-device sync must go through
/// a first-party backend, not iCloud.
enum KeelSchema {
    /// User-entered models, which may sync to a first-party backend later, and this phone's own
    /// state (`DeviceState`, never synced). All live in the main store, so they go together.
    static let mainModels: [any PersistentModel.Type] = [
        UserProfile.self,
        CheckIn.self,
        Symptom.self,
        CheckInSymptom.self,
        CycleEntry.self,
        Medication.self,
        MedicationLog.self,
        Insight.self,
        ChatMessage.self,
        ActivityLog.self,
        DailySummary.self,
        SymptomChoice.self,
        DeviceState.self,
    ]

    /// Apple Health imports. These live in a separate, local-only store and are NOT
    /// `RemoteMappable`, so they are structurally excluded from any sync (5.1.3(ii)).
    static let healthModels: [any PersistentModel.Type] = [
        HealthSample.self,
        HealthActivitySample.self,
        HealthFlowSample.self,
    ]

    static let models: [any PersistentModel.Type] = mainModels + healthModels

    static var schema: Schema { Schema(versionedSchema: KeelSchemaV2.self) }

    /// An in-memory container for tests and previews. The app itself opens its stores
    /// with `openStores()`.
    static func makeInMemoryContainer() -> ModelContainer {
        let main = ModelConfiguration(schema: Schema(mainModels), isStoredInMemoryOnly: true,
                                      cloudKitDatabase: .none)
        let health = ModelConfiguration("health", schema: Schema(healthModels), isStoredInMemoryOnly: true,
                                        cloudKitDatabase: .none)
        do {
            return try ModelContainer(for: schema, migrationPlan: KeelMigrationPlan.self,
                                      configurations: main, health)
        } catch {
            fatalError("Failed to create an in-memory ModelContainer: \(error)")
        }
    }

    /// Opens her two on-disk stores, both local-only (CloudKit mirroring off): the main
    /// store for what she enters, at SwiftData's default URL where every build has kept
    /// it, and a separate "health" store for Apple Health imports. Health models are not
    /// `RemoteMappable`, so health data is structurally excluded from the entry sync
    /// path (App Store Guideline 5.1.3(ii)).
    ///
    /// This NEVER deletes the main store. Builds up to 59 deleted both stores whenever
    /// the open failed, and an open fails for reasons that leave her data intact on disk:
    /// a full phone during a schema migration, a damaged health store, a file it can't
    /// read yet. If the open fails, the health store (re-importable from Apple Health) is
    /// rebuilt and the open retried; if it still fails, she gets `StoreRecoveryView` and
    /// her entries stay exactly as they are.
    ///
    /// `folder` puts both stores in one folder (tests); nil is the app's real location.
    static func openStores(in folder: URL? = nil) -> StoreOpenResult {
        let (main, health) = configurations(in: folder)
        let outcome = StoreOpening.open(
            attempt: {
                try ModelContainer(for: schema, migrationPlan: KeelMigrationPlan.self,
                                   configurations: main, health)
            },
            discardHealthStore: { removeStoreFiles(at: health.url) },
            classify: { error in
                StoreOpening.reason(errorDescription: String(describing: error),
                                    availableBytes: availableBytes(near: main.url))
            }
        )
        switch outcome {
        case .opened(let container, let rebuiltHealthStore):
            if rebuiltHealthStore {
                storeLog.error("Health store could not be opened; rebuilt it (Apple Health re-imports it). Her entries are untouched.")
            }
            return .opened(container, rebuiltHealthStore: rebuiltHealthStore)
        case .failed(let failure):
            storeLog.error("Store could not be opened (\(failure.detail, privacy: .public)). Nothing was deleted.")
            return .failed(failure)
        }
    }

    /// "Start fresh" on `StoreRecoveryView`, only ever at her request: move both stores
    /// (with their -wal/-shm files, which hold committed data) into a dated folder under
    /// "Set aside", so Keel opens empty while her old entries stay on this phone for
    /// support to recover. Moves, never deletes. Returns the folder they went to.
    @discardableResult
    static func setAsideStores(in folder: URL? = nil, now: Date = .now) throws -> URL {
        let (main, health) = configurations(in: folder)
        let fm = FileManager.default
        let stamp = setAsideStamp.string(from: now)
        let destination = main.url.deletingLastPathComponent()
            .appendingPathComponent("Set aside", isDirectory: true)
            .appendingPathComponent(stamp, isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for store in [main.url, health.url] {
            for file in storeFiles(at: store) where fm.fileExists(atPath: file.path) {
                try fm.moveItem(at: file, to: destination.appendingPathComponent(file.lastPathComponent))
            }
        }
        return destination
    }

    /// The real configurations when `folder` is nil, built exactly as every shipped build
    /// built them (so the files and their names never move); explicit URLs in `folder`.
    private static func configurations(in folder: URL?) -> (main: ModelConfiguration, health: ModelConfiguration) {
        guard let folder else {
            return (ModelConfiguration(schema: Schema(mainModels), isStoredInMemoryOnly: false,
                                       cloudKitDatabase: .none),
                    ModelConfiguration("health", schema: Schema(healthModels), isStoredInMemoryOnly: false,
                                       cloudKitDatabase: .none))
        }
        return (ModelConfiguration(schema: Schema(mainModels),
                                   url: folder.appendingPathComponent("default.store"), cloudKitDatabase: .none),
                ModelConfiguration("health", schema: Schema(healthModels),
                                   url: folder.appendingPathComponent("health.store"), cloudKitDatabase: .none))
    }

    /// The SQLite store and its write-ahead-log sidecars.
    private static func storeFiles(at url: URL) -> [URL] {
        ["", "-wal", "-shm"].map { URL(fileURLWithPath: url.path + $0) }
    }

    private static func removeStoreFiles(at url: URL) {
        for file in storeFiles(at: url) { try? FileManager.default.removeItem(at: file) }
    }

    /// Free space for important work on the volume holding the stores (nil if unknown).
    private static func availableBytes(near url: URL) -> Int64? {
        let values = try? url.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private static let setAsideStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        return f
    }()

    private static let storeLog = Logger(subsystem: "com.keel", category: "store")
}

/// Result of opening the on-disk stores at launch.
enum StoreOpenResult {
    case opened(ModelContainer, rebuiltHealthStore: Bool)
    case failed(StoreOpenFailure)
}

/// Why the stores couldn't be opened. Her data is still on disk in every case.
struct StoreOpenFailure: Equatable, Error {
    enum Reason: Equatable {
        /// The phone is (nearly) out of space, which stops a schema migration.
        case lowStorage
        /// Anything else: a damaged file, one that can't be read yet, a schema mismatch.
        case couldNotOpen
    }

    let reason: Reason
    /// The underlying error, for the log only.
    let detail: String
}

/// The open-and-recover decision, kept pure so every branch is unit tested without
/// SwiftData or a real disk (see `StoreOpeningTests`).
enum StoreOpening {
    enum Outcome<Container> {
        case opened(Container, rebuiltHealthStore: Bool)
        case failed(StoreOpenFailure)
    }

    /// Below this much free space, a failed open is put down to storage. iOS warns about
    /// storage at around this level too, and a migration needs room to write.
    static let lowStorageBytes: Int64 = 200 * 1024 * 1024

    /// Try to open; on failure rebuild only the health store and try once more; on a
    /// second failure report why. Nothing here can remove the main store.
    static func open<Container>(
        attempt: () throws -> Container,
        discardHealthStore: () -> Void,
        classify: (Error) -> StoreOpenFailure.Reason
    ) -> Outcome<Container> {
        do {
            return .opened(try attempt(), rebuiltHealthStore: false)
        } catch let first {
            discardHealthStore()
            do {
                return .opened(try attempt(), rebuiltHealthStore: true)
            } catch let second {
                let lowStorage = classify(first) == .lowStorage || classify(second) == .lowStorage
                return .failed(StoreOpenFailure(reason: lowStorage ? .lowStorage : .couldNotOpen,
                                                detail: String(describing: second)))
            }
        }
    }

    /// Low storage if there's little free space, or if the error says the disk is full
    /// (SQLite error 13). SwiftData wraps the SQLite error in an opaque `SwiftDataError`,
    /// so its description is the only place that cause shows; free space is the main test.
    static func reason(errorDescription: String, availableBytes: Int64?) -> StoreOpenFailure.Reason {
        if let availableBytes, availableBytes < lowStorageBytes { return .lowStorage }
        let text = errorDescription.lowercased()
        if text.contains("disk is full") || text.contains("nssqliteerrordomain=13") { return .lowStorage }
        return .couldNotOpen
    }
}

/// The schema 1.1.0 ships: builds 53 to 61's models (`KeelSchemaV1`) plus her chip choices
/// (`SymptomChoice`, plan P1b) and this phone's own state (`DeviceState`, P1d). The profile's
/// Health connection and onboarding date are renamed to their legacy names (moved into
/// `DeviceState` after the open), and the phone details it stored are gone. These are the live
/// model classes.
///
/// Never change a model inside a version that has reached a phone, not even by one optional
/// field: with more than one version, SwiftData opens a store only if it matches one version's
/// shape exactly (shown with a probe on 21 Dec 2026; anything else fails with
/// `unknownDataStoreSchema` and she sees `StoreRecoveryView`). `SchemaVersionTests` fails on an
/// in-place change. V2 is still open while P1 is built (no build with it has gone to TestFlight or
/// the App Store); P1's later slices change it and re-record `fixtures/schema/ios/2.0.0.txt`. Once
/// a build carries it, freeze it like V1 and add V3 for the next change.
enum KeelSchemaV2: VersionedSchema {
    static var versionIdentifier = Schema.Version(2, 0, 0)
    static var models: [any PersistentModel.Type] { KeelSchema.models }
}

/// Every shape a phone can hold, oldest first, and the stages between them. Both stages are
/// lightweight (fields and models added, two fields renamed with `originalName`, the profile's
/// phone details dropped); data work happens in app code after the open.
/// `UpgradeFixtureTests` opens a store from every shipped build through them.
enum KeelMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [KeelSchemaV0.self, KeelSchemaV1.self, KeelSchemaV2.self] }
    static var stages: [MigrationStage] {
        [.lightweight(fromVersion: KeelSchemaV0.self, toVersion: KeelSchemaV1.self),
         .lightweight(fromVersion: KeelSchemaV1.self, toVersion: KeelSchemaV2.self)]
    }
}

/// Supplies the current owner id (stable Sign in with Apple user id) to
/// repositories so every write is stamped for row-level ownership.
typealias OwnerIDProvider = () -> String
