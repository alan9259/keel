import XCTest

/// Guard (docs/supabase-migration-plan.md, P1g, finding R10): only the persistence layer
/// (`Keel/Persistence/`) adds, deletes or marks her records. A view or service that writes a
/// record itself skips what the repositories do for sync (a newer `updatedAt`, pending upload,
/// tombstones, key ids), which is how an amount edited on Activities never uploaded and a cleared
/// eating answer vanished. Like the theme-colour guard, it reads the source.
final class WritePathGuardTests: XCTestCase {

    /// What only the persistence layer does.
    private static let rules: [(what: String, pattern: NSRegularExpression, except: Set<String>)] = [
        ("adds or deletes through a model context", #"\b\w*(context|Context|ctx)\s*\.\s*(insert|delete)\s*\("#, []),
        ("marks a record for upload itself", #"\.\s*(touch|softDelete)\s*\("#, []),
        // P3a re-review: rows stamped with this phone's id while she syncs never upload, and
        // sign-out then erases them unwarned. `env.ownerID()` is her account while she syncs.
        ("stamps a row with this phone's id instead of `env.ownerID()`", #"\bauth\??\.ownerID\b"#,
         ["App/AppEnvironment.swift: sync?.accountID ?? auth?.ownerID"]),   // only the line that makes `ownerID` from it
    ].map { ($0.0, try! NSRegularExpression(pattern: $0.1), $0.2) }

    /// Files outside `Keel/Persistence/` that may, and why.
    private static let allowed: [String: String] = [
        "Services/Backup/BackupService.swift": "a restore replaces every record (R11: it merges once she syncs)",
        "Services/HealthIngestor.swift": "Health imports, the health store's own records, and removing imports Keel no longer keeps",
        "App/DebugHarness.swift": "debug only, never ships",
    ]

    /// Each offending line in `source`, as `file:line: code (what it does)`.
    private static func offenders(in source: String, file: String) -> [String] {
        var found: [String] = []
        for (i, line) in source.components(separatedBy: "\n").enumerated() {
            let code = line.components(separatedBy: "//").first ?? line
            let range = NSRange(code.startIndex..., in: code)
            for rule in rules {
                // An exception is "file: text on the line", so it excuses that line and no other.
                let excused = rule.except.contains { exception in
                    let parts = exception.split(separator: ": ", maxSplits: 1).map(String.init)
                    return parts.count == 2 && parts[0] == file && code.contains(parts[1])
                }
                guard !excused, rule.pattern.firstMatch(in: code, range: range) != nil else { continue }
                found.append("\(file):\(i + 1): \(line.trimmingCharacters(in: .whitespaces)) (\(rule.what))")
            }
        }
        return found
    }

    func testOnlyThePersistenceLayerWritesHerRecords() throws {
        let appDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Keel").resolvingSymlinksInPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: appDir.path), "source dir not found: \(appDir.path)")
        var offenders: [String] = []
        var scanned = 0
        let files = FileManager.default.enumerator(at: appDir, includingPropertiesForKeys: nil)
        while let next = files?.nextObject() as? URL {
            let url = next.resolvingSymlinksInPath()
            guard url.pathExtension == "swift" else { continue }
            let relative = String(url.path.dropFirst(appDir.path.count + 1))
            guard !relative.hasPrefix("Persistence/"), Self.allowed[relative] == nil else { continue }
            scanned += 1
            offenders += Self.offenders(in: try String(contentsOf: url, encoding: .utf8), file: relative)
        }
        XCTAssertGreaterThan(scanned, 50, "the guard read almost nothing")
        XCTAssertEqual(offenders, [], "Write her records through a repository (Keel/Persistence/):\n" + offenders.joined(separator: "\n"))
    }

    /// Every allowed file is still there, so the list doesn't outlive what it excuses.
    func testEveryAllowedFileExists() {
        let appDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Keel").resolvingSymlinksInPath()
        for file in Self.allowed.keys {
            XCTAssertTrue(FileManager.default.fileExists(atPath: appDir.appendingPathComponent(file).path), file)
        }
    }

    /// The guard sees what it should, or it could pass without checking anything.
    func testTheGuardSeesAPlantedWrite() {
        let planted = """
            context.insert(ActivityLog(date: day, activityID: "water", amount: 2, ownerID: owner))
            env.context.delete(entry)
            try? modelContext.delete(model: CheckIn.self)
            log.amount = 4; log.touch()
            entry.softDelete()
            // context.insert(x) in a comment is fine
            let inserted = ids.insert(id)
            EatingLog.set(true, for: id, on: day, ownerID: env.auth.ownerID, in: context)
            """
        let found = Self.offenders(in: planted, file: "Planted.swift")
        XCTAssertEqual(found.map { $0.components(separatedBy: ":")[1] }, ["1", "2", "3", "4", "5", "8"])
    }

    /// The environment may make its owner from this phone's id on that one line, and nowhere else.
    func testTheOwnerExceptionExcusesOnlyItsLine() {
        let source = """
            let ownerID: OwnerIDProvider = { [weak auth, weak sync] in sync?.accountID ?? auth?.ownerID ?? "" }
            let owner = auth.ownerID
            let deviceOwner: OwnerIDProvider = { auth.ownerID }
            """
        let found = Self.offenders(in: source, file: "App/AppEnvironment.swift")
        XCTAssertEqual(found.map { $0.components(separatedBy: ":")[1] }, ["2", "3"])
    }
}
