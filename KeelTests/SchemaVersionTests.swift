import XCTest
import SwiftData
@testable import Keel

/// Schema versions (docs/supabase-migration-plan.md, P1f). Once `KeelMigrationPlan` has a second
/// version with a stage, SwiftData opens a store only if it matches one version's shape exactly
/// (shown with a macOS probe on 21 Dec 2026: anything else fails with `unknownDataStoreSchema`,
/// and with P1a she sees the recovery screen). So a model can't change quietly inside a version,
/// even by one optional field: every change gets a new version and a stage.
///
/// `fixtures/schema/ios/<version>.txt` records each version's shape. A model change without a new
/// version fails here; the upgrade tests can't catch it, because an in-place change still opens.
final class SchemaVersionTests: XCTestCase {

    private let snapshots = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()   // repo root
        .appendingPathComponent("fixtures/schema/ios", isDirectory: true)

    func testEveryVersionMatchesItsRecordedShape() throws {
        for version in KeelMigrationPlan.schemas {
            let name = "\(version.versionIdentifier)"
            let shape = SchemaShape.describe(version.models)
            let file = snapshots.appendingPathComponent("\(name).txt")
            guard let recorded = try? String(contentsOf: file, encoding: .utf8) else {
                let written = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).txt")
                try shape.write(to: written, atomically: true, encoding: .utf8)
                return XCTFail("No recorded shape for schema \(name). If this is a new version, copy \(written.path) to \(file.path)")
            }
            XCTAssertEqual(shape, recorded, """
                Schema \(name) no longer matches its recorded shape. A model changed inside a shipped \
                version: stores from builds with the old shape would stop opening once a later version \
                exists. Freeze the old models as a new VersionedSchema and add a MigrationStage \
                (docs/supabase-migration-plan.md, P1f) instead of editing them in place.
                """)
        }
    }

    func testEachVersionAfterTheFirstHasAStage() {
        XCTAssertEqual(KeelMigrationPlan.stages.count, KeelMigrationPlan.schemas.count - 1)
    }

    func testVersionsGoUp() {
        let versions = KeelMigrationPlan.schemas.map { $0.versionIdentifier }
        XCTAssertEqual(versions, versions.sorted())
        XCTAssertEqual(Set(versions).count, versions.count)
    }

    /// The live models are the newest version's: nothing is stored outside a version.
    func testTheLiveModelsAreTheNewestVersion() throws {
        let newest = try XCTUnwrap(KeelMigrationPlan.schemas.last)
        XCTAssertEqual(SchemaShape.describe(KeelSchema.models), SchemaShape.describe(newest.models))
    }
}

/// A model set's shape as stable text, one line per entity, attribute and relationship, sorted:
/// what SwiftData compares when it recognises a store.
enum SchemaShape {
    static func describe(_ models: [any PersistentModel.Type]) -> String {
        var lines: [String] = []
        for entity in Schema(models).entities.sorted(by: { $0.name < $1.name }) {
            lines.append("entity \(entity.name)")
            for attribute in entity.attributes.sorted(by: { $0.name < $1.name }) {
                var parts = ["  attribute \(attribute.name): \(attribute.valueType)"]
                if attribute.isOptional { parts.append("optional") }
                if attribute.isUnique { parts.append("unique") }
                if !attribute.originalName.isEmpty, attribute.originalName != attribute.name {
                    parts.append("was \(attribute.originalName)")
                }
                lines.append(parts.joined(separator: " "))
            }
            for relationship in entity.relationships.sorted(by: { $0.name < $1.name }) {
                var parts = ["  relationship \(relationship.name): \(relationship.destination)",
                             relationship.isToOneRelationship ? "to one" : "to many",
                             "delete \(relationship.deleteRule)"]
                if relationship.isOptional { parts.append("optional") }
                if let inverse = relationship.inverseName { parts.append("inverse \(inverse)") }
                lines.append(parts.joined(separator: " "))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
