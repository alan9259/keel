import XCTest

/// Supabase stays in one folder (docs/supabase-migration-plan.md §10, P3c): only
/// `Keel/Persistence/Sync/Supabase/` imports the SDK, so everything else sees `SyncProvider` and
/// `AccountProvider`, and an SDK upgrade (supabase-swift v3 is in alpha) stays in that folder.
final class SupabaseImportGuardTests: XCTestCase {
    /// supabase-swift's targets and the packages it brings, every one importable from any app file.
    private static let sdkModules = ["Supabase", "Auth", "PostgREST", "Functions", "Realtime", "RealtimeV2", "Storage", "Helpers",
                                     "HTTPRuntime", "HTTPTypes", "HTTPTypesFoundation", "ConcurrencyExtras", "Clocks",
                                     "IssueReporting", "XCTestDynamicOverlay", "Crypto", "_CryptoExtras", "SwiftASN1"]

    private static func importsTheSDK(_ source: String) -> [Int] {
        source.components(separatedBy: "\n").enumerated().compactMap { i, line in
            let code = line.components(separatedBy: "//").first ?? line
            // Any whitespace or a semicolon separates the words (`import\tSupabase`, `; import Auth`).
            let words = code.split(whereSeparator: { $0.isWhitespace || $0 == ";" })
            guard let at = words.firstIndex(of: "import") else { return nil }
            // `import struct Auth.Session` names the module after the kind.
            let kinds: Set<Substring> = ["struct", "class", "enum", "protocol", "typealias", "func", "var", "let"]
            guard let name = words[(at + 1)...].first(where: { !kinds.contains($0) }) else { return nil }
            let module = name.split(separator: ".").first.map(String.init) ?? ""
            return sdkModules.contains(module) ? i + 1 : nil
        }
    }

    func testOnlyTheSupabaseFolderImportsTheSDK() throws {
        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Keel").resolvingSymlinksInPath()
        var found: [String] = []
        var scanned = 0
        let files = FileManager.default.enumerator(at: appDir, includingPropertiesForKeys: nil)
        while let next = files?.nextObject() as? URL {
            let url = next.resolvingSymlinksInPath()
            guard url.pathExtension == "swift" else { continue }
            let relative = String(url.path.dropFirst(appDir.path.count + 1))
            guard !relative.hasPrefix("Persistence/Sync/Supabase/") else { continue }
            scanned += 1
            found += Self.importsTheSDK(try String(contentsOf: url, encoding: .utf8)).map { "\(relative):\($0)" }
        }
        XCTAssertGreaterThan(scanned, 50, "the guard read almost nothing")
        XCTAssertEqual(found, [], "Only Keel/Persistence/Sync/Supabase/ imports Supabase")
    }

    func testTheGuardSeesAPlantedImport() {
        let planted = """
            import Foundation
            import Supabase
            @preconcurrency import PostgREST
            import struct Auth.Session
            // import Supabase in a comment is fine
            import\tRealtimeV2
            let x = 1; import Clocks
            """
        XCTAssertEqual(Self.importsTheSDK(planted), [2, 3, 4, 6, 7])
    }
}
