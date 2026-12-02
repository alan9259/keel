import XCTest
import SwiftData
@testable import Keel

/// Builds up to 59 deleted BOTH stores whenever SwiftData couldn't open them, and an
/// open fails while her data is still intact on disk: a full phone during a schema
/// migration, a damaged health store, a file that can't be read yet. Reproduced on the
/// simulator on 2 Dec 2026: damaging only the health store took the main store from
/// seven check-ins to none. The main store is now never deleted to get past a failed
/// open.
final class StoreOpeningTests: XCTestCase {

    private struct OpenError: Error {}

    // MARK: The decision (pure)

    func testOpensFirstTimeWithoutTouchingTheHealthStore() {
        var discarded = 0
        let outcome = StoreOpening.open(attempt: { "container" },
                                        discardHealthStore: { discarded += 1 },
                                        classify: { _ in .couldNotOpen })
        guard case .opened(let container, let rebuilt) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(container, "container")
        XCTAssertFalse(rebuilt)
        XCTAssertEqual(discarded, 0)
    }

    func testRebuildsOnlyTheHealthStoreWhenThatLetsItOpen() {
        var attempts = 0, discarded = 0
        let outcome = StoreOpening.open(attempt: { () throws -> String in
                                            attempts += 1
                                            if attempts == 1 { throw OpenError() }
                                            return "container"
                                        },
                                        discardHealthStore: { discarded += 1 },
                                        classify: { _ in .couldNotOpen })
        guard case .opened(_, let rebuilt) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(rebuilt)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(discarded, 1)
    }

    /// The decision has no way to remove the main store: two failures end in `.failed`.
    func testTwoFailuresReportAndStop() {
        var attempts = 0, discarded = 0
        let outcome = StoreOpening.open(attempt: { () throws -> String in attempts += 1; throw OpenError() },
                                        discardHealthStore: { discarded += 1 },
                                        classify: { _ in .couldNotOpen })
        guard case .failed(let failure) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(failure.reason, .couldNotOpen)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(discarded, 1)
    }

    /// Low storage on either attempt is the reason she's told (freeing the health store
    /// can change the free space between the two).
    func testLowStorageOnEitherAttemptIsTheReason() {
        var calls = 0
        let outcome = StoreOpening.open(attempt: { () throws -> String in throw OpenError() },
                                        discardHealthStore: {},
                                        classify: { _ in calls += 1; return calls == 1 ? .lowStorage : .couldNotOpen })
        guard case .failed(let failure) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(failure.reason, .lowStorage)
    }

    func testLittleFreeSpaceMeansLowStorage() {
        XCTAssertEqual(StoreOpening.reason(errorDescription: "anything", availableBytes: 50 * 1024 * 1024), .lowStorage)
        XCTAssertEqual(StoreOpening.reason(errorDescription: "anything",
                                           availableBytes: StoreOpening.lowStorageBytes - 1), .lowStorage)
    }

    func testEnoughFreeSpaceAndAnOrdinaryErrorMeansCouldNotOpen() {
        XCTAssertEqual(StoreOpening.reason(errorDescription: "loadIssueModelContainer",
                                           availableBytes: StoreOpening.lowStorageBytes), .couldNotOpen)
        XCTAssertEqual(StoreOpening.reason(errorDescription: "loadIssueModelContainer", availableBytes: nil), .couldNotOpen)
    }

    /// The wording SQLite and Core Data used for a full disk in the macOS probe.
    func testDiskFullWordingMeansLowStorage() {
        XCTAssertEqual(StoreOpening.reason(errorDescription: "error during SQL execution : database or disk is full",
                                           availableBytes: nil), .lowStorage)
        XCTAssertEqual(StoreOpening.reason(errorDescription: "UserInfo={NSSQLiteErrorDomain=13, NSFilePath=…}",
                                           availableBytes: 10_000_000_000), .lowStorage)
    }

    // MARK: Real stores on disk

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoreOpeningTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Regression (the bug reproduced on the simulator): a damaged health store made
    /// the whole open fail and both stores were deleted. Now the health store is rebuilt
    /// and her entries are untouched.
    @MainActor
    func testDamagedHealthStoreKeepsHerEntries() throws {
        try writeOneCheckIn(in: folder)
        try damage(folder.appendingPathComponent("health.store"))

        guard case .opened(let container, let rebuilt) = KeelSchema.openStores(in: folder) else {
            return XCTFail("expected the stores to open after rebuilding the health store")
        }
        XCTAssertTrue(rebuilt)
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<CheckIn>()), 1)
    }

    /// Regression: a main store that won't open used to be deleted. Now nothing is
    /// removed or changed, so her entries are there once it can be opened.
    @MainActor
    func testMainStoreThatWontOpenIsNeverDeleted() throws {
        try writeOneCheckIn(in: folder)
        let main = folder.appendingPathComponent("default.store")
        try damage(main)
        let before = try snapshot(main)

        guard case .failed(let failure) = KeelSchema.openStores(in: folder) else {
            return XCTFail("a damaged main store must not open")
        }
        XCTAssertEqual(failure.reason, .couldNotOpen)
        // The store and its write-ahead log (which holds committed rows) are all still
        // there, byte for byte.
        XCTAssertEqual(try snapshot(main), before)
        XCTAssertNotNil(before["default.store"])
    }

    /// "Start fresh" moves both stores into "Set aside" (never deletes), Keel then opens
    /// empty, and the set-aside copy still holds her entries.
    @MainActor
    func testStartFreshSetsHerEntriesAsideWithoutDeletingThem() throws {
        try writeOneCheckIn(in: folder)
        let now = Date(timeIntervalSince1970: 1_796_000_000)

        let setAside = try KeelSchema.setAsideStores(in: folder, now: now)

        XCTAssertEqual(setAside.deletingLastPathComponent().lastPathComponent, "Set aside")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("default.store").path))
        guard case .opened(let fresh, _) = KeelSchema.openStores(in: folder) else { return XCTFail("fresh open") }
        XCTAssertEqual(try fresh.mainContext.fetchCount(FetchDescriptor<CheckIn>()), 0)
        guard case .opened(let kept, _) = KeelSchema.openStores(in: setAside) else { return XCTFail("set-aside open") }
        XCTAssertEqual(try kept.mainContext.fetchCount(FetchDescriptor<CheckIn>()), 1)
    }

    /// The recovery screen's Try again: fails while the store can't be read, says so when
    /// she asked, and opens the app with her entries once it can.
    @MainActor
    func testTryAgainOpensTheAppOnceTheStoreIsReadable() throws {
        try writeOneCheckIn(in: folder)
        let main = folder.appendingPathComponent("default.store")
        let good = try snapshot(main)
        try damage(main)

        let launch = AppLaunch(folder: folder)
        XCTAssertNil(launch.env)
        XCTAssertEqual(launch.failure?.reason, .couldNotOpen)

        launch.retry(userInitiated: true)
        XCTAssertNil(launch.env)
        XCTAssertTrue(launch.retryFailed)

        try restore(good, beside: main)
        launch.retry(userInitiated: true)
        XCTAssertNotNil(launch.env)
        XCTAssertFalse(launch.retryFailed)
        XCTAssertNil(launch.failure)
        XCTAssertEqual(launch.env?.checkIns.all().count, 1)
    }

    // MARK: Helpers

    /// Writes one check-in through the real on-disk setup, then lets the container go so
    /// the files are closed before the test touches them.
    @MainActor
    private func writeOneCheckIn(in folder: URL) throws {
        try autoreleasepool {
            guard case .opened(let container, _) = KeelSchema.openStores(in: folder) else {
                return XCTFail("fresh stores should open")
            }
            let context = container.mainContext
            context.insert(CheckIn(date: .now, mood: .okay, energy: 50, ownerID: "test-owner"))
            try context.save()
        }
    }

    /// The store file and whichever of its -wal/-shm files exist, by file name.
    private func snapshot(_ store: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for suffix in ["", "-wal", "-shm"] {
            let url = URL(fileURLWithPath: store.path + suffix)
            if FileManager.default.fileExists(atPath: url.path) {
                files[url.lastPathComponent] = try Data(contentsOf: url)
            }
        }
        return files
    }

    private func restore(_ files: [String: Data], beside store: URL) throws {
        let dir = store.deletingLastPathComponent()
        for (name, data) in files { try data.write(to: dir.appendingPathComponent(name)) }
    }

    /// Overwrites the SQLite header, as a damaged or unreadable file looks to SwiftData.
    private func damage(_ store: URL) throws {
        let handle = try FileHandle(forWritingTo: store)
        try handle.write(contentsOf: Data("this is not a database at all...".utf8))
        try handle.close()
    }
}
