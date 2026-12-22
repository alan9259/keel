import XCTest
import SwiftData
@testable import Keel

/// Built-in symptom ids (docs/supabase-migration-plan.md, P1b, finding R2). Builds up to 1.0.1 gave
/// each built-in a random id on every phone, so a check-in's symptoms pointed at ids no other phone
/// had. Now a built-in's id comes from its catalog name, the same on every phone and on Android
/// (`fixtures/sync/builtin-symptom-ids.json`, which the Android suite checks too), and a store or
/// backup from an earlier build gets those ids without any check-in losing a symptom.
@MainActor
final class BuiltInSymptomIDTests: XCTestCase {

    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()   // repo root

    override func setUpWithError() throws {
        UserDefaults.standard.removeObject(forKey: "keel.symptomCatalogVersion")
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.removeObject(forKey: "keel.symptomCatalogVersion")
    }

    // MARK: The shared fixture

    private struct Fixture: Decodable {
        struct Entry: Decodable { let name: String; let id: UUID }
        let namespace: UUID
        let builtIns: [Entry]
        let earlierNames: [Entry]
    }

    private func fixture() throws -> Fixture {
        let data = try Data(contentsOf: root.appendingPathComponent("fixtures/sync/builtin-symptom-ids.json"))
        return try JSONDecoder().decode(Fixture.self, from: data)
    }

    /// The fixture's id for each name it lists, current and earlier.
    private func fixtureIDs() throws -> [String: UUID] {
        let f = try fixture()
        return Dictionary(uniqueKeysWithValues: (f.builtIns + f.earlierNames).map { ($0.name, $0.id) })
    }

    func testEveryBuiltInIDMatchesTheSharedFixture() throws {
        let f = try fixture()
        XCTAssertEqual(SymptomCatalog.builtIn.map(\.name), f.builtIns.map(\.name),
                       "the catalog changed: run tools/symptom-ids/make_ids.py")
        XCTAssertEqual(Array(SymptomCatalog.renamed.keys).sorted(), f.earlierNames.map(\.name).sorted())
        XCTAssertEqual(SymptomCatalog.builtInIDNamespace, f.namespace)
        for entry in f.builtIns + f.earlierNames {
            XCTAssertEqual(SymptomCatalog.builtInID(for: entry.name), entry.id, entry.name)
        }
    }

    // MARK: Fresh stores

    private func builtInIDs(_ context: ModelContext) throws -> [String: UUID] {
        let rows = try context.fetch(FetchDescriptor<Symptom>()).filter { !$0.isCustom }
        return Dictionary(rows.map { ($0.name, $0.id) }, uniquingKeysWith: { first, _ in first })
    }

    /// Fails on builds up to 1.0.1: each store drew its own random ids.
    func testTwoFreshStoresGiveEachBuiltInTheFixturesID() throws {
        let first = TestStore.makeContext(), second = TestStore.makeContext()
        SymptomRepository(context: first, ownerID: TestStore.ownerID).syncBuiltIns()
        UserDefaults.standard.removeObject(forKey: "keel.symptomCatalogVersion")
        SymptomRepository(context: second, ownerID: TestStore.ownerID).syncBuiltIns()

        let expected = Dictionary(uniqueKeysWithValues: try fixture().builtIns.map { ($0.name, $0.id) })
        XCTAssertEqual(try builtInIDs(first), expected)
        XCTAssertEqual(try builtInIDs(second), expected)
    }

    // MARK: A store from an earlier build

    /// What she sees on each check-in: the name and severity of every symptom on it.
    private typealias Logged = [UUID: [String]]

    private func logged(_ context: ModelContext) throws -> Logged {
        let links = try context.fetch(FetchDescriptor<CheckInSymptom>(predicate: #Predicate { $0.deletedAt == nil }))
        var result: Logged = [:]
        for link in links {
            guard let checkIn = link.checkIn, let symptom = link.symptom else { continue }
            result[checkIn.id, default: []].append("\(symptom.name) \(link.severity)")
        }
        return result.mapValues { $0.sorted() }
    }

    /// The same from a backup file, as a restore would link it.
    private func logged(inBackup data: Data) throws -> Logged {
        let backup = try BackupService.decode(data)
        let names = Dictionary(uniqueKeysWithValues: backup.symptoms.map { ($0.id, $0.name) })
        let checkIns = Set(backup.checkIns.map(\.id))
        var result: Logged = [:]
        for link in backup.checkInSymptoms where link.deletedAt == nil {
            guard let checkIn = link.checkInID, checkIns.contains(checkIn),
                  let name = link.symptomID.flatMap({ names[$0] }) else { continue }
            result[checkIn, default: []].append("\(name) \(link.severity ?? 1)")
        }
        return result.mapValues { $0.sorted() }
    }

    /// A store as builds up to 1.0.1 left it: built-ins with random ids, already at the current
    /// catalog version, with check-ins on them, a chip she moved and one she hid.
    private func olderStore() throws -> ModelContext {
        let context = TestStore.makeContext()
        func builtIn(_ name: String, _ category: SymptomCategory, archived: Bool = false) -> Symptom {
            let s = Symptom(name: name, category: category, isCustom: false, isArchived: archived,
                            ownerID: "", syncStatus: .synced)
            context.insert(s)
            return s
        }
        let flushes = builtIn("Hot flushes", .body)
        let fog = builtIn("Brain fog", .cognition)
        let palpitations = builtIn("Palpitations", .mood)              // she moved it from Body
        _ = builtIn("Restless legs", .sleep, archived: true)            // she hid it
        let mine = Symptom(name: "Sore heels", category: .aches, isCustom: true, ownerID: "test-owner")
        context.insert(mine)

        let monday = CheckIn(date: Date(timeIntervalSince1970: 1_790_000_000), mood: .low, energy: 2, ownerID: "test-owner")
        let tuesday = CheckIn(date: Date(timeIntervalSince1970: 1_790_086_400), mood: .okay, energy: 3, ownerID: "test-owner")
        context.insert(monday)
        context.insert(tuesday)
        for (checkIn, symptom, severity) in [(monday, flushes, 3), (monday, fog, 1), (monday, mine, 2),
                                             (tuesday, flushes, 2), (tuesday, palpitations, 1)] {
            context.insert(CheckInSymptom(checkIn: checkIn, symptom: symptom, severity: severity, ownerID: "test-owner"))
        }
        try context.save()
        UserDefaults.standard.set(SymptomCatalog.version, forKey: "keel.symptomCatalogVersion")
        return context
    }

    /// Fails on builds up to 1.0.1: the random ids stayed.
    func testAnOlderStoresBuiltInsGetTheirIDsAndEveryCheckInKeepsItsSymptoms() throws {
        let context = try olderStore()
        let before = try logged(context)
        let customBefore = try context.fetch(FetchDescriptor<Symptom>()).first { $0.isCustom }?.id

        SymptomRepository(context: context, ownerID: TestStore.ownerID).syncBuiltIns()

        let ids = try fixtureIDs()
        let symptoms = try context.fetch(FetchDescriptor<Symptom>())
        for s in symptoms where !s.isCustom { XCTAssertEqual(s.id, ids[s.name], s.name) }
        XCTAssertEqual(try logged(context), before)
        XCTAssertEqual(symptoms.first { $0.name == "Palpitations" }?.categoryRaw, "mood", "the chip she moved moved back")
        XCTAssertEqual(symptoms.first { $0.name == "Restless legs" }?.isArchived, true, "the chip she hid came back")
        XCTAssertEqual(symptoms.first { $0.isCustom }?.id, customBefore, "her own symptom's id changed")
        XCTAssertEqual(symptoms.count, 5)
    }

    /// Two rows for one built-in (no build is known to have made them, but a store could hold
    /// them) become one, with every check-in's link on it. The one changed last is kept.
    func testTwoRowsForOneBuiltInBecomeOne() throws {
        let context = try olderStore()
        let flushes = try XCTUnwrap(try context.fetch(FetchDescriptor<Symptom>()).first { $0.name == "Hot flushes" })
        let second = Symptom(name: "Hot flushes", category: .mood, isCustom: false, ownerID: "",
                             updatedAt: flushes.updatedAt.addingTimeInterval(60), syncStatus: .synced)
        context.insert(second)
        let wednesday = CheckIn(date: Date(timeIntervalSince1970: 1_790_172_800), mood: .good, energy: 4, ownerID: "test-owner")
        context.insert(wednesday)
        context.insert(CheckInSymptom(checkIn: wednesday, symptom: second, severity: 2, ownerID: "test-owner"))
        try context.save()
        let before = try logged(context)

        SymptomRepository(context: context, ownerID: TestStore.ownerID).syncBuiltIns()

        let rows = try context.fetch(FetchDescriptor<Symptom>()).filter { $0.name == "Hot flushes" }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.id, try fixtureIDs()["Hot flushes"])
        XCTAssertEqual(rows.first?.categoryRaw, "mood", "the row changed last wasn't the one kept")
        XCTAssertEqual(try logged(context), before)
    }

    func testRunningAgainChangesNothing() throws {
        let context = try olderStore()
        let repo = SymptomRepository(context: context, ownerID: TestStore.ownerID)
        repo.syncBuiltIns()
        let once = try context.fetch(FetchDescriptor<Symptom>()).map { "\($0.id) \($0.name) \($0.updatedAt)" }.sorted()
        repo.syncBuiltIns()
        let twice = try context.fetch(FetchDescriptor<Symptom>()).map { "\($0.id) \($0.name) \($0.updatedAt)" }.sorted()
        XCTAssertEqual(twice, once)
        XCTAssertFalse(context.hasChanges)
    }

    // MARK: Restoring a backup from an earlier build

    private func assertRestoreGivesBuiltInsTheirIDs(_ relativePath: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try Data(contentsOf: root.appendingPathComponent(relativePath))
        let context = TestStore.makeContext()
        try BackupService.restore(data: data, into: context)

        let ids = try fixtureIDs()
        let builtIns = try context.fetch(FetchDescriptor<Symptom>()).filter { !$0.isCustom }
        XCTAssertFalse(builtIns.isEmpty, file: file, line: line)
        for s in builtIns { XCTAssertEqual(s.id, ids[s.name], s.name, file: file, line: line) }
        XCTAssertEqual(try logged(context), try logged(inBackup: data), file: file, line: line)
        XCTAssertFalse(try logged(context).isEmpty, file: file, line: line)
    }

    /// Fails on builds up to 1.0.1: the backup's random ids were restored as they were.
    func testRestoringAnEarlierIPhoneExportGivesBuiltInsTheirIDs() throws {
        try assertRestoreGivesBuiltInsTheirIDs("fixtures/upgrade/ios/61/export.keelbackup")
        try assertRestoreGivesBuiltInsTheirIDs("fixtures/upgrade/ios/50/export.keelbackup")
    }

    /// An Android phone's export, restored on an iPhone.
    func testRestoringAnAndroidExportGivesBuiltInsTheirIDs() throws {
        try assertRestoreGivesBuiltInsTheirIDs("fixtures/upgrade/android/6/export.keelbackup")
    }
}
