import XCTest
import SwiftData
@testable import Keel

/// Her choices for built-in symptoms (docs/supabase-migration-plan.md, P1b, D6): the group she
/// moved one to, or that she removed it from her list. They're kept as their own record
/// (`SymptomChoice`), so a catalog update keeps them and so they can sync as hers; the built-in's
/// row shows their effect.
@MainActor
final class SymptomChoiceTests: XCTestCase {

    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()   // repo root

    override func setUpWithError() throws {
        UserDefaults.standard.removeObject(forKey: "keel.symptomCatalogVersion")
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.removeObject(forKey: "keel.symptomCatalogVersion")
    }

    /// A store as builds up to 1.0.1 left it, at the current catalog version: Palpitations moved
    /// from Body to Mood, Restless legs removed, Hot flushes as the catalog has it.
    private func olderStore() throws -> ModelContext {
        let context = TestStore.makeContext()
        let then = Date(timeIntervalSince1970: 1_790_000_000)
        for (name, category, archived) in [("Hot flushes", SymptomCategory.body, false),
                                           ("Palpitations", .mood, false),
                                           ("Restless legs", .sleep, true)] {
            context.insert(Symptom(name: name, category: category, isCustom: false, isArchived: archived,
                                   ownerID: "", updatedAt: then, syncStatus: .synced))
        }
        try context.save()
        UserDefaults.standard.set(SymptomCatalog.version, forKey: "keel.symptomCatalogVersion")
        return context
    }

    private func repository(_ context: ModelContext) -> SymptomRepository {
        SymptomRepository(context: context, ownerID: TestStore.ownerID)
    }

    private func row(_ name: String, in context: ModelContext) throws -> Symptom {
        try XCTUnwrap(try context.fetch(FetchDescriptor<Symptom>()).first { $0.name == name && !$0.isCustom })
    }

    private func choices(_ context: ModelContext) throws -> [String: SymptomChoice] {
        let names = Dictionary(uniqueKeysWithValues: SymptomCatalog.builtIn.map { (SymptomCatalog.builtInID(for: $0.name), $0.name) })
        return Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<SymptomChoice>()).map { (names[$0.id] ?? "?", $0) })
    }

    /// Fails on builds up to 1.0.1: a catalog update put every built-in back in its catalog group.
    func testACatalogUpdateKeepsTheChipsSheMovedAndRemoved() throws {
        let context = try olderStore()
        UserDefaults.standard.set(SymptomCatalog.version - 1, forKey: "keel.symptomCatalogVersion")

        repository(context).syncBuiltIns()

        XCTAssertEqual(try row("Palpitations", in: context).categoryRaw, "mood")
        XCTAssertTrue(try row("Restless legs", in: context).isArchived)
        XCTAssertEqual(try row("Hot flushes", in: context).categoryRaw, "body")
        XCTAssertFalse(try row("Hot flushes", in: context).isArchived)
    }

    /// On the update, each chip she changed gets a choice, read from its row.
    func testAnOlderStoreGetsAChoiceForEachChipSheChanged() throws {
        let context = try olderStore()
        repository(context).syncBuiltIns()

        let choices = try choices(context)
        XCTAssertEqual(Set(choices.keys), ["Palpitations", "Restless legs"])
        XCTAssertEqual(choices["Palpitations"]?.categoryRaw, "mood")
        XCTAssertEqual(choices["Palpitations"]?.isHidden, false)
        XCTAssertNil(choices["Restless legs"]?.categoryRaw)
        XCTAssertEqual(choices["Restless legs"]?.isHidden, true)
        for choice in choices.values {
            XCTAssertEqual(choice.ownerID, "test-owner")
            XCTAssertEqual(choice.syncStatus, .pendingUpload, "her choice wasn't queued to upload")
            XCTAssertEqual(choice.updatedAt, Date(timeIntervalSince1970: 1_790_000_000), "when she made it, as far as the row says")
        }
    }

    func testRunningAgainAddsNoSecondChoice() throws {
        let context = try olderStore()
        repository(context).syncBuiltIns()
        repository(context).syncBuiltIns()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SymptomChoice>()), 2)
        XCTAssertFalse(context.hasChanges)
    }

    func testMovingABuiltInRecordsHerChoice() throws {
        let context = try olderStore()
        let repo = repository(context)
        repo.syncBuiltIns()

        repo.move(try row("Hot flushes", in: context), toCategoryRaw: "mood")
        let flushes = try row("Hot flushes", in: context)
        XCTAssertEqual(flushes.categoryRaw, "mood")
        XCTAssertEqual(flushes.syncStatus, .synced, "a built-in is reference data, never uploaded")
        XCTAssertEqual(try choices(context)["Hot flushes"]?.categoryRaw, "mood")
        XCTAssertEqual(try choices(context)["Hot flushes"]?.syncStatus, .pendingUpload)

        // Back to its catalog group: the choice says so, and the row follows.
        repo.move(flushes, toCategoryRaw: "body")
        XCTAssertEqual(try row("Hot flushes", in: context).categoryRaw, "body")
        XCTAssertNotNil(try choices(context)["Hot flushes"])
        XCTAssertNil(try choices(context)["Hot flushes"]?.categoryRaw)
        XCTAssertFalse(context.hasChanges, "not saved")
    }

    func testRemovingABuiltInRecordsHerChoice() throws {
        let context = try olderStore()
        let repo = repository(context)
        repo.syncBuiltIns()

        repo.remove(try row("Palpitations", in: context))
        XCTAssertTrue(try row("Palpitations", in: context).isArchived)
        XCTAssertEqual(try choices(context)["Palpitations"]?.isHidden, true)
        XCTAssertEqual(try choices(context)["Palpitations"]?.categoryRaw, "mood", "removing it forgot where she'd moved it")
        XCTAssertFalse(context.hasChanges, "not saved")
    }

    /// Her own symptoms are hers already: moving one changes its row, and queues it.
    func testMovingHerOwnSymptomChangesItsRow() throws {
        let context = try olderStore()
        let repo = repository(context)
        let mine = repo.findOrCreateCustom(name: "Sore heels", category: .aches)
        mine.syncStatus = .synced

        repo.move(mine, toCategoryRaw: "body")
        repo.remove(mine)
        XCTAssertEqual(mine.categoryRaw, "body")
        XCTAssertTrue(mine.isArchived)
        XCTAssertEqual(mine.syncStatus, .pendingUpload)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SymptomChoice>()), 0)
    }

    /// The backup carries what her chips look like; restoring it gives her choices back, owned
    /// as the backup's records are.
    func testRestoringABackupGivesHerChoicesBack() throws {
        let context = try olderStore()
        repository(context).move(try row("Hot flushes", in: context), toCategoryRaw: "mood")
        try context.save()

        let golden = try Data(contentsOf: root.appendingPathComponent("fixtures/sync/golden.keelbackup"))
        try BackupService.restore(data: golden, into: context)

        let choices = try choices(context)
        XCTAssertEqual(Set(choices.keys), ["Palpitations", "Restless legs"], "a choice from before the restore stayed")
        XCTAssertEqual(choices["Palpitations"]?.categoryRaw, "mood")
        XCTAssertEqual(choices["Restless legs"]?.isHidden, true)
        XCTAssertEqual(Set(choices.values.map(\.ownerID)), ["local-0B5E1A2C-6D7E-4F80-9A1B-2C3D4E5F6A7B"])
    }

    /// A built-in under an earlier name (renamed in a catalog update) keeps the group she put it in.
    func testAChipSheMovedUnderItsEarlierNameKeepsItsGroup() throws {
        let context = TestStore.makeContext()
        context.insert(Symptom(name: "Insomnia", category: .mood, isCustom: false, ownerID: "", syncStatus: .synced))
        try context.save()
        UserDefaults.standard.set(SymptomCatalog.version - 1, forKey: "keel.symptomCatalogVersion")

        repository(context).syncBuiltIns()

        XCTAssertEqual(try row("Trouble sleeping", in: context).categoryRaw, "mood")
        XCTAssertEqual(try choices(context)["Trouble sleeping"]?.categoryRaw, "mood")
    }
}
