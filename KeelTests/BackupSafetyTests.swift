import XCTest
import SwiftData
@testable import Keel

/// Two gaps found in the pre-launch sweep (2 Dec 2026):
/// - A restore that failed after its wipe was never rolled back, so the main context's
///   autosave could write the deletions later with none of the backup in their place.
///   (Android's restore was already one transaction.)
/// - Every visit to Backup & restore left a full, readable copy of her data in the temp
///   folder, and nothing ever removed them.
final class BackupSafetyTests: XCTestCase {

    private struct RestoreFailed: Error {}

    // MARK: Restore is all or nothing

    /// Regression: wipe, then fail, then a later save (what autosave does) used to write
    /// the wipe. Now the failure rolls it back and her records are all still there.
    @MainActor
    func testFailedRestoreLeavesHerDataAsItWas() throws {
        let context = TestStore.makeContext()
        context.insert(CheckIn(date: .now, mood: .okay, energy: 50, ownerID: "test-owner"))
        context.insert(Medication(name: "Magnesium", dosage: "", timing: "", ownerID: "test-owner"))
        try context.save()

        XCTAssertThrowsError(try BackupService.allOrNothing(context) {
            try BackupService.wipeAll(context)
            throw RestoreFailed()
        })
        try context.save() // autosave, later

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CheckIn>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Medication>()), 1)
    }

    @MainActor
    func testWorkThatSucceedsIsKept() throws {
        let context = TestStore.makeContext()
        let result = try BackupService.allOrNothing(context) { () throws -> Int in
            context.insert(CheckIn(date: .now, mood: .good, energy: 60, ownerID: "test-owner"))
            try context.save()
            return 7
        }
        XCTAssertEqual(result, 7)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CheckIn>()), 1)
    }

    /// The real restore still replaces everything when nothing goes wrong.
    @MainActor
    func testRestoreStillReplacesEverything() throws {
        let source = TestStore.makeContext()
        source.insert(CheckIn(date: .now, mood: .good, energy: 60, ownerID: "test-owner"))
        try source.save()
        let backup = try BackupService.export(context: source)

        let target = TestStore.makeContext()
        target.insert(CheckIn(date: .now, mood: .low, energy: 20, ownerID: "test-owner"))
        target.insert(CheckIn(date: .now, mood: .low, energy: 30, ownerID: "test-owner"))
        try target.save()

        try BackupService.restore(from: backup, into: target)
        let checkIns = try target.fetch(FetchDescriptor<CheckIn>())
        XCTAssertEqual(checkIns.count, 1)
        XCTAssertEqual(checkIns.first?.energy, 60)
    }

    // MARK: Exports don't pile up

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupSafetyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    @MainActor
    func testExportIsAReadableArchiveInTheGivenFolder() throws {
        let context = TestStore.makeContext()
        context.insert(CheckIn(date: .now, mood: .okay, energy: 50, ownerID: "test-owner"))
        try context.save()

        let url = try BackupService.exportFile(context: context, in: folder)

        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, folder.standardizedFileURL)
        XCTAssertTrue(url.lastPathComponent.hasPrefix("Keel-backup-"))
        XCTAssertEqual(url.pathExtension, "keelbackup")
        XCTAssertEqual(try BackupService.decode(Data(contentsOf: url)).checkIns.count, 1)
    }

    /// Regression: exports were never removed. Clearing takes this build's export and
    /// any an earlier build left (same name pattern), and nothing else in the folder.
    @MainActor
    func testRemoveExportsClearsEveryExportAndNothingElse() throws {
        let context = TestStore.makeContext()
        try BackupService.exportFile(context: context, in: folder)
        for name in ["Keel-backup-2026-10-01-0900.keelbackup", "GP-summary.pdf", "Keel-backup-notes.txt"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }

        XCTAssertEqual(BackupService.removeExports(in: folder), 2)

        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(left, ["GP-summary.pdf", "Keel-backup-notes.txt"])
    }

    @MainActor
    func testRemovingFromAFolderWithNoExportsIsHarmless() {
        XCTAssertEqual(BackupService.removeExports(in: folder), 0)
        XCTAssertEqual(BackupService.removeExports(in: folder.appendingPathComponent("missing")), 0)
    }
}

/// House style: ranges read "58 to 70" and "1 Dec to 7 Dec", never with a dash, the
/// same words Android uses. Both used an en dash on iOS until 2 Dec 2026.
final class RangeWordingTests: XCTestCase {

    @MainActor
    func testVitalRangeUsesToNotADash() {
        XCTAssertEqual(ReportsView.rangeText([58, 70.4, 63]), "58 to 70")
    }

    /// Halves round away from zero, like Android's `roundHalfAwayFromZero`.
    @MainActor
    func testVitalRangeRoundsHalvesAwayFromZero() {
        XCTAssertEqual(ReportsView.rangeText([57.5, 70.5]), "58 to 71")
    }

    @MainActor
    func testNoRangeForOneValueOrNone() {
        XCTAssertNil(ReportsView.rangeText([60]))
        XCTAssertNil(ReportsView.rangeText([60, 60]))
        XCTAssertNil(ReportsView.rangeText([]))
    }

    @MainActor
    func testWeekRangeUsesToNotADash() {
        let start = Date(timeIntervalSince1970: 1_764_547_200) // 1 Dec 2025, 00:00 UTC
        let label = ActivitiesView.weekRangeLabel(from: start, to: start.addingTimeInterval(6 * 86_400))
        XCTAssertTrue(label.contains(" to "), label)
        XCTAssertFalse(label.contains("\u{2013}"), label)
        XCTAssertFalse(label.contains("\u{2014}"), label)
    }
}
