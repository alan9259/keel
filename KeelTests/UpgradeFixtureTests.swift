import XCTest
import SQLite3
import SwiftData
@testable import Keel

/// L3 upgrade tests (docs/supabase-migration-plan.md §12.2, P1h). `fixtures/upgrade/ios/<build>/`
/// holds the store files a shipped build left on the phone after restoring the golden backup and
/// launching once more, and the export it made then (`tools/upgrade-fixtures/make_ios.sh`).
/// Today's build must open every one and lose nothing that build held: every record, and every
/// field of the export that build saved, comes out the same. A field today's format added may
/// appear, with whatever the store holds for it. The one thing let go is generated text: builds 50
/// to 52 wrote a daily reflection at launch, and today's app deletes those and never exports them
/// (V1 has no generated text).
///
/// The launch's symptom step runs too (P1b): every build gave built-ins random ids, so after it
/// each built-in has its catalog id, and every check-in's links follow it. So does its per-day step
/// (P1c): doses, activities and period days get their key's id, and the golden's two duplicates (a
/// dose twice, water twice on a day) become one record each, the one `NaturalKeys.keptFirst` keeps.
/// Each of them gets its day, the Sydney day it shows on (P1e). Her profile goes on the id every
/// phone gives it (P1d). Its phone fields (the exporting phone's
/// Health connection and details) aren't compared: an export writes this phone's own. Everything
/// else is as that build left it. Run in Sydney time, the golden's, so the days are its.
///
/// And every build's install opens onboarded, with its Apple Health connection as it was (P1d).
@MainActor
final class UpgradeFixtureTests: XCTestCase {

    private let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()   // repo root
        .appendingPathComponent("fixtures/upgrade/ios", isDirectory: true)

    private var folders: [URL] = []
    private var environments: [AppEnvironment] = []   // each owns its container; kept to the end
    private var zoneBefore: TimeZone!
    private let legacyOnboardedKey = "keel.hasOnboarded"

    override func setUp() {
        super.setUp()
        zoneBefore = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Australia/Sydney")!
    }

    override func tearDownWithError() throws {
        NSTimeZone.default = zoneBefore
        environments.removeAll()
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        UserDefaults.standard.removeObject(forKey: "keel.symptomCatalogVersion")
        UserDefaults.standard.removeObject(forKey: legacyOnboardedKey)
    }

    private func shippedBuilds() throws -> [Int] {
        let builds = try FileManager.default.contentsOfDirectory(atPath: fixtures.path).compactMap(Int.init).sorted()
        XCTAssertEqual(builds, [50, 51, 52, 53, 54, 55, 56, 57, 59, 60, 61, 62], "a shipped build's fixture is missing")
        return builds
    }

    func testEveryShippedBuildsStoreOpensWithNothingLost() throws {
        for build in try shippedBuilds() {
            let saved = fixtures.appendingPathComponent("\(build)", isDirectory: true)
            let folder = try copyOfStores(in: saved)
            guard case .opened(let container, let rebuilt) = KeelSchema.openStores(in: folder) else {
                XCTFail("build \(build)'s store didn't open"); continue
            }
            XCTAssertFalse(rebuilt, "build \(build)'s health store had to be rebuilt")
            // Every shipped build recorded catalog version 2, so only the id step runs.
            UserDefaults.standard.set(SymptomCatalog.version, forKey: "keel.symptomCatalogVersion")
            SymptomRepository(context: container.mainContext, ownerID: { "" }).syncBuiltIns()
            try EntryDays.keepOnTheirDays(in: container.mainContext)
            try NaturalKeys.giveRecordsTheirIDs(in: container.mainContext)
            try container.mainContext.save()
            let now = try BackupService.exportData(context: container.mainContext)
            let saidThen = try Data(contentsOf: saved.appendingPathComponent("export.keelbackup"))
            let then = try withProfileOnItsID(try withPerDayRecordsMerged(try withBuiltInsOnTheirIDs(try withoutGeneratedText(saidThen))))

            let differences = try BackupComparison.differences(then, now, allowingNewFields: true)
            XCTAssertEqual(differences, [], "build \(build) lost or changed:\n" + differences.joined(separator: "\n"))
        }
    }

    /// P1e: a shipped build's store first opened by today's build in another zone (she updated in
    /// Perth) keeps each dose, activity and period day on the day she logged it in Sydney, worked
    /// out from its date (`EntryDays.dayOfEarlierRecord`), with its date at the start of that day
    /// in Perth.
    func testEveryShippedBuildsEntriesKeepTheirDaysWhenFirstOpenedInAnotherZone() throws {
        var sydney = Calendar(identifier: .gregorian)
        sydney.timeZone = TimeZone(identifier: "Australia/Sydney")!
        NSTimeZone.default = TimeZone(identifier: "Australia/Perth")!
        for build in try shippedBuilds() {
            let folder = try copyOfStores(in: fixtures.appendingPathComponent("\(build)", isDirectory: true))
            guard case .opened(let container, _) = KeelSchema.openStores(in: folder) else {
                XCTFail("build \(build)'s store didn't open"); continue
            }
            let context = container.mainContext
            let before = try context.fetch(FetchDescriptor<MedicationLog>()).map { ($0.id, NaturalKeys.dayKey($0.date, calendar: sydney)) }
                + context.fetch(FetchDescriptor<ActivityLog>()).map { ($0.id, NaturalKeys.dayKey($0.date, calendar: sydney)) }
                + context.fetch(FetchDescriptor<CycleEntry>()).map { ($0.id, NaturalKeys.dayKey($0.date, calendar: sydney)) }
            // The golden's 24, or fewer from build 62 on, whose own launch merged two for one key (P1c).
            XCTAssertEqual(before.count, build >= 62 ? try perDayRecordsExported(by: build) : 24, "build \(build)")
            XCTAssertTrue(try EntryDays.keepOnTheirDays(in: context), "build \(build)")
            let after = Dictionary(uniqueKeysWithValues:
                try context.fetch(FetchDescriptor<MedicationLog>()).map { ($0.id, ($0.day, $0.date)) }
                + context.fetch(FetchDescriptor<ActivityLog>()).map { ($0.id, ($0.day, $0.date)) }
                + context.fetch(FetchDescriptor<CycleEntry>()).map { ($0.id, ($0.day, $0.date)) })
            for (id, day) in before {
                XCTAssertEqual(after[id]?.0, day, "build \(build)")
                XCTAssertEqual(after[id]?.1, EntryDays.start(of: day), "build \(build)")
            }
        }
    }

    /// P1d's gate (R5): an onboarded install from every shipped build opens to Home, not the
    /// welcome screen, with its Apple Health connection as it was, both now in `DeviceState` and
    /// gone from the profile, and still so on the launch after. Build 62 kept both in DeviceState;
    /// builds 53 to 61 kept the onboarding date on the profile; 50 to 52 kept a flag in the Keychain (stood in for by its UserDefaults
    /// copy: the unsigned simulator has no Keychain), which carries over dated when she joined.
    /// Every fixture was made disconnected, so each opens a second time with the profile's
    /// connection switched on in the file first.
    func testEveryShippedBuildOpensOnboardedWithItsHealthConnection() throws {
        for build in try shippedBuilds() {
            let saved = fixtures.appendingPathComponent("\(build)", isDirectory: true)
            for connected in [false, true] {
                let folder = try copyOfStores(in: saved)
                // From build 62 (1.1.0) both are this phone's, in DeviceState (P1d).
                let table = build >= 62 ? "ZDEVICESTATE" : "ZUSERPROFILE"
                let stored = build >= 53 ? try sqlite(folder, "SELECT ZONBOARDINGCOMPLETEDAT FROM \(table)") : nil
                if build >= 53 { XCTAssertNotNil(stored, "build \(build)'s fixture isn't onboarded") }
                if connected { _ = try sqlite(folder, "UPDATE \(table) SET ZHEALTHKITAUTHORIZED = 1") }
                if build < 53 { UserDefaults.standard.set(true, forKey: legacyOnboardedKey) }
                guard case .opened(let container, _) = KeelSchema.openStores(in: folder) else {
                    XCTFail("build \(build)'s store didn't open"); continue
                }
                let env = AppEnvironment(container: container)
                environments.append(env)
                let label = "build \(build), \(connected ? "connected" : "not connected")"

                XCTAssertTrue(env.hasCompletedOnboarding, "\(label) would open to the welcome screen")
                XCTAssertEqual(env.users.healthKitAuthorized, connected, label)
                let profile = try XCTUnwrap(env.users.currentProfile(), label)
                XCTAssertEqual(env.users.onboardingCompletedAt,
                               stored.map(Date.init(timeIntervalSinceReferenceDate:)) ?? profile.createdAt, label)
                XCTAssertEqual(profile.firstName, "Mischa", label)
                XCTAssertFalse(profile.legacyHealthKitAuthorized, label)
                XCTAssertNil(profile.legacyOnboardingCompletedAt, label)

                let next = AppEnvironment(container: container)   // the launch after
                environments.append(next)
                XCTAssertTrue(next.hasCompletedOnboarding, label)
                XCTAssertEqual(next.users.healthKitAuthorized, connected, label)
                UserDefaults.standard.removeObject(forKey: legacyOnboardedKey)
            }
        }
    }

    /// The doses, activities and period days the build's own export holds.
    private func perDayRecordsExported(by build: Int) throws -> Int {
        let data = try Data(contentsOf: fixtures.appendingPathComponent("\(build)/export.keelbackup"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return ["medicationLogs", "activityLogs", "cycleEntries"].reduce(0) { $0 + ((json[$1] as? [Any])?.count ?? 0) }
    }

    /// Runs one SQL statement on the copied main store before the app opens it, and returns the
    /// first column of the first row, if any.
    private func sqlite(_ folder: URL, _ sql: String) throws -> Double? {
        var db: OpaquePointer?
        guard sqlite3_open(folder.appendingPathComponent("default.store").path, &db) == SQLITE_OK else {
            throw NSError(domain: "sqlite", code: 1, userInfo: [NSLocalizedDescriptionKey: "can't open the store"])
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw NSError(domain: "sqlite", code: 2, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
        }
        defer { sqlite3_finalize(statement) }
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return sqlite3_column_type(statement, 0) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 0)
        case SQLITE_DONE: return nil
        default: throw NSError(domain: "sqlite", code: 3, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
        }
    }

    /// The export with her profile on the id every phone gives it.
    private func withProfileOnItsID(_ data: Data) throws -> Data {
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let profiles = try XCTUnwrap(json["profiles"] as? [[String: Any]])
        XCTAssertEqual(profiles.count, 1)
        json["profiles"] = profiles.map { $0.merging(["id": NaturalKeys.profileID.uuidString]) { $1 } }
        return try JSONSerialization.data(withJSONObject: json)
    }

    /// The export with its daily reflections and companion chat left out: generated text that
    /// today's app removes on purpose.
    private func withoutGeneratedText(_ data: Data) throws -> Data {
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["dailySummaries"] = [Any]()
        json["chatMessages"] = [Any]()
        return try JSONSerialization.data(withJSONObject: json)
    }

    /// The export with each built-in on its catalog id, and every link to it moved with it.
    private func withBuiltInsOnTheirIDs(_ data: Data) throws -> Data {
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var moved: [String: String] = [:]
        json["symptoms"] = try XCTUnwrap(json["symptoms"] as? [[String: Any]]).map { symptom in
            guard symptom["isCustom"] as? Bool == false, let name = symptom["name"] as? String,
                  let id = symptom["id"] as? String else { return symptom }
            var symptom = symptom
            moved[id] = SymptomCatalog.builtInID(for: name).uuidString
            symptom["id"] = moved[id]
            return symptom
        }
        XCTAssertFalse(moved.isEmpty)
        json["checkInSymptoms"] = try XCTUnwrap(json["checkInSymptoms"] as? [[String: Any]]).map { link in
            guard let id = link["symptomID"] as? String, let to = moved[id] else { return link }
            var link = link
            link["symptomID"] = to
            return link
        }
        return try JSONSerialization.data(withJSONObject: json)
    }

    /// The export with each dose, activity and period day on its key's id, and one record per key.
    private func withPerDayRecordsMerged(_ data: Data) throws -> Data {
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let dates = ISO8601DateFormatter()
        func day(_ row: [String: Any]) -> String { NaturalKeys.dayKey(dates.date(from: row["date"] as! String)!) }
        func merged(_ table: String, key: ([String: Any]) -> UUID?) throws -> [[String: Any]] {
            let rows = try XCTUnwrap(json[table] as? [[String: Any]])
            var kept: [UUID: [String: Any]] = [:]   // as the build wrote them, ids included
            var unkeyed: [[String: Any]] = []
            for row in rows {
                guard let id = key(row) else { unkeyed.append(row); continue }
                func candidate(_ r: [String: Any]) -> NaturalKeys.Candidate {
                    (live: r["deletedAt"] == nil, updatedAt: dates.date(from: r["updatedAt"] as! String)!,
                     onID: r["id"] as? String == id.uuidString, id: UUID(uuidString: r["id"] as! String)!)
                }
                if let other = kept[id], !NaturalKeys.keptFirst(candidate(row), candidate(other)) { continue }
                kept[id] = row
            }
            // Each with its day (P1e): the Sydney day it shows on.
            return (unkeyed + kept.map { id, row in row.merging(["id": id.uuidString]) { $1 } }).map { $0.merging(["day": day($0)]) { $1 } }
        }
        json["medicationLogs"] = try merged("medicationLogs") { row in
            (row["medicationID"] as? String).flatMap(UUID.init(uuidString:)).map {
                NaturalKeys.medicationLogID(medicationID: $0, day: day(row), slot: row["slot"] as? String)
            }
        }
        json["activityLogs"] = try merged("activityLogs") { NaturalKeys.activityLogID(activityID: $0["activityID"] as! String, day: day($0)) }
        json["cycleEntries"] = try merged("cycleEntries") { NaturalKeys.cycleEntryID(typeRaw: $0["typeRaw"] as! String, day: day($0)) }
        return try JSONSerialization.data(withJSONObject: json)
    }

    /// The fixture's store files, copied so opening them (which can fold in the write-ahead log)
    /// never changes the committed files.
    private func copyOfStores(in saved: URL) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("UpgradeFixtureTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        for name in try FileManager.default.contentsOfDirectory(atPath: saved.path) where name.contains(".store") {
            try FileManager.default.copyItem(at: saved.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
        return folder
    }
}
