import XCTest
import SwiftData
@testable import Keel

/// The fixtures both apps share (`fixtures/` at the repo root). The Android suite reads the same
/// files (core/data `GoldenBackupTests`, `IosBackupFixtureTests`).
///
/// The golden backup (`fixtures/sync/golden.keelbackup`, written by
/// `android/tools/ios-backup/run.sh golden`) is the dataset the Supabase work is checked against
/// (docs/supabase-migration-plan.md §12, P1h): every record type the backup carries, with the
/// edge cases sync has to get right. Restoring it and exporting again must give it back unchanged.
///
/// The golden's days are Sydney days, and restoring an activity or a Health reading sets it to
/// the start of its day in the phone's time zone, so these tests run in Sydney time.
@MainActor
final class SharedFixtureTests: XCTestCase {

    private var zoneBefore: TimeZone!

    override func setUp() {
        super.setUp()
        zoneBefore = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Australia/Sydney")!
    }

    override func tearDown() {
        NSTimeZone.default = zoneBefore
        super.tearDown()
    }

    private func fixture(_ relativePath: String) throws -> Data {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()   // repo root
        return try Data(contentsOf: root.appendingPathComponent(relativePath))
    }

    // MARK: The golden backup

    func testTheGoldenBackupRestoresAndExportsUnchanged() throws {
        let golden = try fixture("fixtures/sync/golden.keelbackup")
        let context = TestStore.makeContext()
        try BackupService.restore(data: golden, into: context)
        let again = try BackupService.exportData(context: context)

        let differences = try BackupComparison.differences(golden, again)
        XCTAssertEqual(differences, [], "what changed in the round trip:\n" + differences.joined(separator: "\n"))
    }

    /// The comparison itself has to see a record twice, a missing record and a format change, or
    /// the round trip above could pass without checking anything (found in review, 21 Dec 2026).
    func testTheComparisonSeesWhatItShould() throws {
        let golden = try fixture("fixtures/sync/golden.keelbackup")
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: golden) as? [String: Any])
        var checkIns = try XCTUnwrap(json["checkIns"] as? [[String: Any]])
        checkIns.append(checkIns[0])
        json["checkIns"] = checkIns
        var cycle = try XCTUnwrap(json["cycleEntries"] as? [[String: Any]])
        cycle.removeLast()
        json["cycleEntries"] = cycle
        json["version"] = 2
        let changed = try JSONSerialization.data(withJSONObject: json)

        let differences = try BackupComparison.differences(golden, changed)
        XCTAssertTrue(differences.contains { $0.hasSuffix("two rows with this id") }, "\(differences)")
        XCTAssertTrue(differences.contains("checkIns: 9 rows became 10"), "\(differences)")
        XCTAssertTrue(differences.contains { $0.hasPrefix("cycleEntries ") && $0.hasSuffix(": missing") }, "\(differences)")
        XCTAssertTrue(differences.contains("version: 1 became 2"), "\(differences)")
        XCTAssertEqual(try BackupComparison.differences(golden, golden), [])
    }

    /// The profile's phone fields are this phone's, now (plan R5, P1d): after restoring the golden
    /// (made on an iPhone 17 with iOS 26.5), the export says what this phone is and that it isn't
    /// connected to Apple Health, whatever the archive said. The round trip above leaves them out.
    func testAnExportDescribesThisPhoneNotTheOneTheBackupCameFrom() throws {
        let context = TestStore.makeContext()
        try BackupService.restore(data: try fixture("fixtures/sync/golden.keelbackup"), into: context)
        context.insert(DeviceState(healthKitAuthorized: true))
        let profile = try XCTUnwrap(try BackupService.export(context: context).profiles.first)

        XCTAssertEqual(profile.firstName, "Mischa")
        XCTAssertEqual(profile.id, NaturalKeys.profileID)
        XCTAssertTrue(profile.healthKitAuthorized)
        XCTAssertEqual(profile.localeID, DeviceContext.localeID)
        XCTAssertEqual(profile.timeZoneID, DeviceContext.timeZoneID)
        XCTAssertEqual(profile.appVersion, DeviceContext.appVersion)
        XCTAssertEqual(profile.deviceModel, DeviceContext.deviceModel)
        XCTAssertEqual(profile.osVersion, DeviceContext.osVersion)
        XCTAssertEqual(profile.region, "AU")   // hers: comes through as she had it

        // The comparison doesn't count them as her data, and still sees her own fields.
        let golden = try fixture("fixtures/sync/golden.keelbackup")
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: golden) as? [String: Any])
        var profiles = try XCTUnwrap(json["profiles"] as? [[String: Any]])
        profiles[0]["deviceModel"] = "Pixel 9"
        profiles[0]["healthKitAuthorized"] = true
        profiles[0]["mobile"] = "0499 999 999"
        json["profiles"] = profiles
        let differences = try BackupComparison.differences(golden, try JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(differences.count, 1, "\(differences)")
        XCTAssertTrue(differences[0].hasSuffix(".mobile: 0400 000 000 became 0499 999 999"), "\(differences)")
    }

    /// The counts the server's verify step will compare (plan §5, step 6), as the restore reports them.
    func testTheGoldenBackupRestoresEveryRecord() throws {
        let context = TestStore.makeContext()
        let summary = try BackupService.restore(data: try fixture("fixtures/sync/golden.keelbackup"), into: context)
        XCTAssertEqual(summary.checkIns, 9)
        XCTAssertEqual(summary.symptoms, 8)
        XCTAssertEqual(summary.cycleEntries, 7)
        XCTAssertEqual(summary.medications, 6)
        XCTAssertEqual(summary.medicationLogs, 8)
        XCTAssertEqual(summary.activityLogs, 7)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CheckInSymptom>()), 9)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<HealthSample>()), 3)
        // Tombstones come back as tombstones, not as live entries.
        XCTAssertEqual(try context.fetch(FetchDescriptor<CheckIn>()).filter { $0.deletedAt != nil }.count, 1)
    }

    /// Restoring in another time zone keeps every dose, activity and period day on the day the
    /// backup gives it (P1e, R6), starting where that day starts here. Here, Brisbane during
    /// Sydney's daylight saving, an hour behind: until P1e an activity moved to the day before, and
    /// a dose and a period day kept their Sydney time, so they showed on the day before too (found
    /// by this golden on 21 Dec 2026, the Mac running the tests being on Brisbane time). A check-in
    /// keeps its moment. A Health reading still moves: imports are this phone's own, read again
    /// from Health, and aren't day-keyed records (§3).
    func testRestoringInAnotherTimeZoneKeepsEveryEntryOnItsDay() throws {
        NSTimeZone.default = TimeZone(identifier: "Australia/Brisbane")!
        let context = TestStore.makeContext()
        try BackupService.restore(data: try fixture("fixtures/sync/golden.keelbackup"), into: context)

        let mon5OctInSydney = ISO8601DateFormatter().date(from: "2026-10-04T13:00:00Z")!
        let mon5OctInBrisbane = ISO8601DateFormatter().date(from: "2026-10-04T14:00:00Z")!
        let sun4OctInBrisbane = ISO8601DateFormatter().date(from: "2026-10-03T14:00:00Z")!
        let protein = try XCTUnwrap(try context.fetch(FetchDescriptor<ActivityLog>()).first { $0.activityID == "eat.protein" })
        XCTAssertEqual(protein.day, "2026-10-05")
        XCTAssertEqual(protein.date, mon5OctInBrisbane)
        // Their ids are the golden's, made from Sydney days, and their days the same.
        let flowID = NaturalKeys.cycleEntryID(typeRaw: "flow", day: "2026-10-05")
        let flow = try XCTUnwrap(try context.fetch(FetchDescriptor<CycleEntry>()).first { $0.id == flowID })
        XCTAssertEqual(flow.day, "2026-10-05")
        XCTAssertEqual(flow.date, mon5OctInBrisbane)
        let doseID = NaturalKeys.medicationLogID(medicationID: Self.golden(0x50), day: "2026-10-05",
                                                 slot: "8D1F2A3B-4C5D-4E6F-8A7B-9C0D1E2F3A4B")
        let dose = try XCTUnwrap(try context.fetch(FetchDescriptor<MedicationLog>()).first { $0.id == doseID })
        XCTAssertEqual(dose.day, "2026-10-05")
        XCTAssertEqual(dose.date, mon5OctInBrisbane)
        let gel = try XCTUnwrap(try context.fetch(FetchDescriptor<Medication>()).first { $0.id == Self.golden(0x50) })
        XCTAssertTrue(MedicationRepository(context: context, ownerID: TestStore.ownerID)
            .isTaken(gel, on: mon5OctInBrisbane, slot: "8D1F2A3B-4C5D-4E6F-8A7B-9C0D1E2F3A4B"))
        let checkIn = try XCTUnwrap(try context.fetch(FetchDescriptor<CheckIn>()).first { $0.energy == 70 })
        XCTAssertEqual(checkIn.date, mon5OctInSydney)
        let heartRate = try XCTUnwrap(try context.fetch(FetchDescriptor<HealthSample>()).first { $0.value == 61 })
        XCTAssertEqual(heartRate.day, sun4OctInBrisbane)
    }

    /// An archive from 1.0.x has no days, only dates, each the start of its day where it was logged:
    /// a restore works the day out from that, so in Brisbane Monday's entries from Sydney are still
    /// Monday's (before P1e an activity landed on Sunday here, and a dose and a period day showed
    /// there).
    func testAnArchiveWithoutDaysKeepsEachEntryOnTheDayItWasLogged() throws {
        NSTimeZone.default = TimeZone(identifier: "Australia/Brisbane")!
        let context = TestStore.makeContext()
        let archive = try fixture("fixtures/upgrade/ios/61/export.keelbackup")
        let rows = try XCTUnwrap(try JSONSerialization.jsonObject(with: archive) as? [String: Any])
        for table in ["medicationLogs", "activityLogs", "cycleEntries"] {
            XCTAssertTrue(try XCTUnwrap(rows[table] as? [[String: Any]]).allSatisfy { $0["day"] == nil }, table)
        }
        try BackupService.restore(data: archive, into: context)

        let mon5OctInBrisbane = ISO8601DateFormatter().date(from: "2026-10-04T14:00:00Z")!
        let protein = try XCTUnwrap(try context.fetch(FetchDescriptor<ActivityLog>()).first { $0.activityID == "eat.protein" })
        XCTAssertEqual(protein.day, "2026-10-05")
        XCTAssertEqual(protein.date, mon5OctInBrisbane)
        XCTAssertEqual(protein.id, NaturalKeys.activityLogID(activityID: "eat.protein", day: "2026-10-05"))
        let flowID = NaturalKeys.cycleEntryID(typeRaw: "flow", day: "2026-10-05")
        XCTAssertEqual(try context.fetch(FetchDescriptor<CycleEntry>()).first { $0.id == flowID }?.date, mon5OctInBrisbane)
    }

    /// A record's id in the golden (`u(n)` in make_golden.swift).
    private static func golden(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "601DE000-0000-4000-8000-%012X", n))!
    }

    // MARK: What Android writes

    /// Android's export of the iPhone sample (core/data `IosBackupFixtureTests` keeps it current)
    /// restores here: the iOS side of the shared backup fixtures.
    func testAnAndroidBackupRestoresHere() throws {
        let context = TestStore.makeContext()
        let summary = try BackupService.restore(data: try fixture("fixtures/backup/v1-android-export.keelbackup"),
                                                into: context)
        XCTAssertEqual(summary.checkIns, 3)
        XCTAssertEqual(try context.fetch(FetchDescriptor<UserProfile>()).first?.firstName, "Mischa")
        let notes = try context.fetch(FetchDescriptor<CheckIn>()).compactMap(\.notes)
        XCTAssertTrue(notes.contains("Slept badly 😴, ok after café"))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Medication>()), 3)
    }
}

/// Compares two backups record by record: the same top-level fields, and in each table the same
/// records (by id, in any order) with the same fields. The archive's own `exportedAt` and
/// `appVersion` describe the export, not her data, and so do the profile's phone fields
/// (`ExportingPhone`: the exporting phone's Health connection and details, plan R5), which every
/// export writes afresh. Duplicate ids, rows without one and a change in row count are differences
/// too. `allowingNewFields` (the upgrade tests) lets the second archive
/// carry fields the first lacks, for fields an older build's format didn't have.
enum BackupComparison {
    private struct Archive {
        var fields: [String: AnyHashable] = [:]
        var tables: [String: [String: [String: AnyHashable]]] = [:]
        var counts: [String: Int] = [:]
        var problems: [String] = []
    }

    /// One line per difference, empty when the two hold the same records.
    static func differences(_ expected: Data, _ actual: Data, allowingNewFields: Bool = false) throws -> [String] {
        let want = try parse(expected), got = try parse(actual)
        var lines = want.problems.map { "expected \($0)" } + got.problems.map { "actual \($0)" }
        for key in Set(want.fields.keys).union(got.fields.keys).sorted() where want.fields[key] != got.fields[key] {
            lines.append("\(key): \(describe(want.fields[key])) became \(describe(got.fields[key]))")
        }
        for table in Set(want.counts.keys).union(got.counts.keys).sorted() {
            if want.counts[table] != got.counts[table] {
                lines.append("\(table): \(want.counts[table] ?? 0) rows became \(got.counts[table] ?? 0)")
            }
            let a = want.tables[table] ?? [:], b = got.tables[table] ?? [:]
            for id in Set(a.keys).subtracting(b.keys).sorted() { lines.append("\(table) \(id): missing") }
            for id in Set(b.keys).subtracting(a.keys).sorted() { lines.append("\(table) \(id): extra") }
            for id in Set(a.keys).intersection(b.keys).sorted() {
                let x = a[id]!, y = b[id]!
                for key in Set(x.keys).union(y.keys).sorted() where x[key] != y[key] && !(allowingNewFields && x[key] == nil) {
                    lines.append("\(table) \(id).\(key): \(describe(x[key])) became \(describe(y[key]))")
                }
            }
        }
        return lines
    }

    private static func parse(_ data: Data) throws -> Archive {
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var archive = Archive()
        for (key, value) in json {
            if let rows = value as? [[String: Any]] {
                archive.counts[key] = rows.count
                var byID: [String: [String: AnyHashable]] = [:]
                for row in rows {
                    guard let id = row["id"] as? String else { archive.problems.append("\(key): a row with no id"); continue }
                    if byID[id] != nil { archive.problems.append("\(key) \(id): two rows with this id") }
                    var fields = row.compactMapValues { $0 as? AnyHashable }
                    if key == "profiles" { for phoneField in phoneFields { fields[phoneField] = nil } }
                    byID[id] = fields
                }
                archive.tables[key] = byID
            } else if key != "exportedAt" && key != "appVersion" {
                archive.fields[key] = value as? AnyHashable
            }
        }
        return archive
    }

    /// The profile fields that describe the exporting phone (`ExportingPhone`).
    static let phoneFields = ["healthKitAuthorized", "localeID", "timeZoneID", "appVersion", "deviceModel", "osVersion"]

    private static func describe(_ value: AnyHashable?) -> String {
        value.map { "\($0)" } ?? "(absent)"
    }
}
