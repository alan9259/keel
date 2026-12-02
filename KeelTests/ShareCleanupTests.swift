import XCTest
import UIKit
@testable import Keel

/// Files handed to the share sheet are copies of her data. They're deleted when the share
/// ends, and anything an earlier build left behind is cleared at launch. On the simulator
/// (2 Dec 2026) a GP summary PDF was still in the temp folder after its sheet closed: the
/// old cleanup read the sheet's item in `onDismiss`, after SwiftUI had cleared it.
final class ShareCleanupTests: XCTestCase {

    @MainActor
    func testFinishRunsWhenTheShareCompletes() {
        var finished = 0
        let controller = ShareSheet.makeController(items: ["x"], onFinish: { finished += 1 })
        controller.completionWithItemsHandler?(.copyToPasteboard, true, nil, nil)
        XCTAssertEqual(finished, 1)
    }

    @MainActor
    func testFinishRunsWhenSheCancels() {
        var finished = 0
        let controller = ShareSheet.makeController(items: ["x"], onFinish: { finished += 1 })
        controller.completionWithItemsHandler?(nil, false, nil, nil)
        XCTAssertEqual(finished, 1)
    }

    @MainActor
    func testNoFinishHandlerIsFine() {
        let controller = ShareSheet.makeController(items: ["x"], onFinish: nil)
        controller.completionWithItemsHandler?(nil, false, nil, nil) // must not crash
    }

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShareCleanupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Regression: every GP summary she shared stayed in the temp folder. Launch clears
    /// them, and only them.
    @MainActor
    func testLaunchCleanupRemovesOnlyGPSummaryPDFs() throws {
        let names = ["GP-Visit-Summary-2026-09-01.pdf", "GP-Visit-Summary-2026-11-20.pdf",
                     "Other.pdf", "GP-Visit-Summary-notes.txt"]
        for name in names { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }

        XCTAssertEqual(GPSummaryPDFRenderer.removeTemporaryFiles(in: folder), 2)

        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(left, ["GP-Visit-Summary-notes.txt", "Other.pdf"])
    }

    /// The name the renderer writes is one the cleanup recognises.
    @MainActor
    func testTheRenderersFileNameIsCleanedUp() throws {
        let name = GPSummaryPDFRenderer.fileName(for: Date(timeIntervalSince1970: 1_764_547_200))
        try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        XCTAssertEqual(GPSummaryPDFRenderer.removeTemporaryFiles(in: folder), 1)
    }
}
