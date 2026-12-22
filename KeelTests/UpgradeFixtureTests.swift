import XCTest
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
/// Everything else is as that build left it. Run in Sydney time, the golden's, so the days are its.
@MainActor
final class UpgradeFixtureTests: XCTestCase {

    private let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()   // repo root
        .appendingPathComponent("fixtures/upgrade/ios", isDirectory: true)

    private var folders: [URL] = []
    private var zoneBefore: TimeZone!

    override func setUp() {
        super.setUp()
        zoneBefore = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Australia/Sydney")!
    }

    override func tearDownWithError() throws {
        NSTimeZone.default = zoneBefore
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        UserDefaults.standard.removeObject(forKey: "keel.symptomCatalogVersion")
    }

    func testEveryShippedBuildsStoreOpensWithNothingLost() throws {
        let builds = try FileManager.default.contentsOfDirectory(atPath: fixtures.path)
            .compactMap(Int.init).sorted()
        XCTAssertEqual(builds, [50, 51, 52, 53, 54, 55, 56, 57, 59, 60, 61], "a shipped build's fixture is missing")

        for build in builds {
            let saved = fixtures.appendingPathComponent("\(build)", isDirectory: true)
            let folder = try copyOfStores(in: saved)
            guard case .opened(let container, let rebuilt) = KeelSchema.openStores(in: folder) else {
                XCTFail("build \(build)'s store didn't open"); continue
            }
            XCTAssertFalse(rebuilt, "build \(build)'s health store had to be rebuilt")
            // Every shipped build recorded catalog version 2, so only the id step runs.
            UserDefaults.standard.set(SymptomCatalog.version, forKey: "keel.symptomCatalogVersion")
            SymptomRepository(context: container.mainContext, ownerID: { "" }).syncBuiltIns()
            try NaturalKeys.giveRecordsTheirIDs(in: container.mainContext)
            try container.mainContext.save()
            let now = try BackupService.exportData(context: container.mainContext)
            let saidThen = try Data(contentsOf: saved.appendingPathComponent("export.keelbackup"))
            let then = try withPerDayRecordsMerged(try withBuiltInsOnTheirIDs(try withoutGeneratedText(saidThen)))

            let differences = try BackupComparison.differences(then, now, allowingNewFields: true)
            XCTAssertEqual(differences, [], "build \(build) lost or changed:\n" + differences.joined(separator: "\n"))
        }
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
            return unkeyed + kept.map { id, row in row.merging(["id": id.uuidString]) { $1 } }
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
