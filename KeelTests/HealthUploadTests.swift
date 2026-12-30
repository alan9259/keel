import XCTest
import SwiftData
@testable import Keel

/// Apple Health imports on their way to her account (docs/supabase-migration-plan.md §10, P3a):
/// each row keyed by measure, day and platform, its day fixed as text, queued for upload when it
/// changes, and noted when it's removed, so the server's copy goes too.
@MainActor
final class HealthUploadTests: XCTestCase {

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

    private func ingestor(_ context: ModelContext) -> HealthIngestor {
        HealthIngestor(context: context, ownerID: { "local-phone" },
                       symptoms: SymptomRepository(context: context, ownerID: { "local-phone" }))
    }

    private let monday = EntryDays.start(of: "2026-03-02")!

    func testImportedRowsGetTheirKeysDayAndAPlaceInTheQueue() throws {
        let context = TestStore.makeContext()
        var snapshot = HealthSnapshot()
        snapshot.activityAmounts = ["steps": [monday: 8123]]
        snapshot.vitals = [.init(typeID: "hrv", unit: "ms", byDay: [monday: 41])]
        snapshot.menstrualFlow = [monday: .light]
        ingestor(context).ingest(snapshot)

        let steps = try XCTUnwrap(context.fetch(FetchDescriptor<HealthActivitySample>()).first)
        XCTAssertEqual(steps.dayKey, "2026-03-02")
        XCTAssertEqual(steps.id, NaturalKeys.healthActivitySampleID(activityID: "steps", day: "2026-03-02"))
        XCTAssertEqual(steps.syncStatus, .pendingUpload)
        let hrv = try XCTUnwrap(context.fetch(FetchDescriptor<HealthSample>()).first)
        XCTAssertEqual(hrv.id, NaturalKeys.healthSampleID(typeID: "hrv", day: "2026-03-02"))
        XCTAssertEqual(hrv.syncStatus, .pendingUpload)
        let flow = try XCTUnwrap(context.fetch(FetchDescriptor<HealthFlowSample>()).first)
        XCTAssertEqual(flow.id, NaturalKeys.healthFlowSampleID(day: "2026-03-02"))
        XCTAssertEqual(flow.syncStatus, .pendingUpload)

        // What goes up: the day as text and the platform, no tombstone column.
        let record = steps.toHealthRecord()
        XCTAssertEqual(try SyncWire.row(for: record)["day"], .string("2026-03-02"))
        XCTAssertEqual(try SyncWire.row(for: record)["platform"], .string("appleHealth"))
        XCTAssertNil(try SyncWire.row(for: record)["deleted_at"])
    }

    /// A day imported in Sydney and imported again after a flight to Los Angeles is one row: rows
    /// match by their day text, which a new time zone doesn't change.
    func testANewTimeZoneDoesNotMakeASecondRowForADay() throws {
        let context = TestStore.makeContext()
        var snapshot = HealthSnapshot()
        snapshot.activityAmounts = ["steps": [monday: 8123]]
        ingestor(context).ingest(snapshot)

        NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles")!
        let mondayThere = EntryDays.start(of: "2026-03-02")!
        snapshot.activityAmounts = ["steps": [mondayThere: 9400]]
        ingestor(context).ingest(snapshot)

        let rows = try context.fetch(FetchDescriptor<HealthActivitySample>())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.amount, 9400)
    }

    /// Rows from builds up to 1.1.0 (random ids, no day text) get their day and key's id at
    /// launch; two for one key become one, the latest kept; a second run changes nothing.
    func testRowsFromEarlierBuildsGetTheirKeysAtLaunch() throws {
        let context = TestStore.makeContext()
        let older = HealthSample(typeID: "hrv", day: monday, value: 38, unit: "ms", ownerID: "local-phone",
                                 updatedAt: Date().addingTimeInterval(-3_600))
        let newer = HealthSample(typeID: "hrv", day: monday, value: 41, unit: "ms", ownerID: "local-phone")
        let steps = HealthActivitySample(date: monday, activityID: "steps", amount: 8123, ownerID: "local-phone")
        for row in [older, newer] { row.dayKey = ""; context.insert(row) }
        steps.dayKey = ""
        context.insert(steps)
        try context.save()

        XCTAssertTrue(try HealthKeys.giveRowsTheirKeys(in: context))
        try context.save()

        let samples = try context.fetch(FetchDescriptor<HealthSample>())
        XCTAssertEqual(samples.map(\.value), [41])
        XCTAssertEqual(samples.first?.id, NaturalKeys.healthSampleID(typeID: "hrv", day: "2026-03-02"))
        XCTAssertEqual(samples.first?.dayKey, "2026-03-02")
        let activity = try context.fetch(FetchDescriptor<HealthActivitySample>())
        XCTAssertEqual(activity.first?.id, NaturalKeys.healthActivitySampleID(activityID: "steps", day: "2026-03-02"))
        XCTAssertFalse(try HealthKeys.giveRowsTheirKeys(in: context))
    }

    /// A removal is noted for the server only while she backs up her Apple Health imports.
    func testRemovalsAreNotedOnlyWhileHealthBacksUp() throws {
        let context = TestStore.makeContext()
        var snapshot = HealthSnapshot()
        snapshot.menstrualFlow = [monday: .light]
        snapshot.flowWindowStart = monday.addingTimeInterval(-86_400 * 30)
        ingestor(context).ingest(snapshot)
        let flowID = try XCTUnwrap(context.fetch(FetchDescriptor<HealthFlowSample>()).first?.id)
        let state = DeviceState()
        context.insert(state)

        // Not backing up: Apple Health dropping the day removes it here and notes nothing.
        snapshot.menstrualFlow = [:]
        ingestor(context).ingest(snapshot)
        XCTAssertNil(state.healthDeletionsJSON)

        snapshot.menstrualFlow = [monday: .light]
        ingestor(context).ingest(snapshot)
        state.healthUploadOn = true
        snapshot.menstrualFlow = [:]
        ingestor(context).ingest(snapshot)
        let queue = HealthUploadQueue(json: state.healthDeletionsJSON)
        XCTAssertEqual(queue.ids[RecordType.healthFlowSample], [flowID])
        XCTAssertFalse(queue.deleteAll)
    }

    func testTheQueueSurvivesTheRoundTripAndEmptiesToNothing() {
        var queue = HealthUploadQueue()
        XCTAssertNil(queue.json)
        queue.ids["health_samples"] = [UUID(uuidString: "C0FFEE00-0000-4000-8000-000000000001")!]
        queue.deleteAll = true
        XCTAssertEqual(HealthUploadQueue(json: queue.json), queue)
        XCTAssertEqual(HealthUploadQueue(json: "not json"), HealthUploadQueue())
    }

    /// Health rows never travel the entries' path: they aren't `RemoteMappable`, so the engine's
    /// entries can't include them, and their own path skips anything already sent.
    func testHealthRowsAreNotHerEntries() {
        XCTAssertFalse((HealthSample.self as Any.Type) is any RemoteMappable.Type)
        XCTAssertFalse((HealthActivitySample.self as Any.Type) is any RemoteMappable.Type)
        XCTAssertFalse((HealthFlowSample.self as Any.Type) is any RemoteMappable.Type)
        XCTAssertFalse(SyncModels.entries.map(\.table).contains { $0.hasPrefix("health") })
        XCTAssertEqual(SyncModels.health.map(\.table), SyncTables.health.map(\.name))
    }
}
