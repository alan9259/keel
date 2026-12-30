import XCTest
import SwiftData
@testable import Keel

/// The sync contract (docs/supabase-migration-plan.md §10, P3a): `fixtures/sync/contract/` lists,
/// for every server table, rows a phone sends and the row the server keeps. P2's pgTAP tests hold
/// the dev server to the same cases (supabase/tests/060_contract.sql), and Android's suite reads
/// them too (P3b).
///
/// Here: the phone knows every column; it writes and reads the wire exactly; `FakeSyncServer`
/// keeps what the server keeps, so a scenario that passes on it means the same on the server; and
/// her records carry every column through a pull and back.
@MainActor
final class SyncContractTests: XCTestCase {

    private struct Fixture: Decodable {
        struct Case: Decodable {
            let name: String
            let writes: [SyncRow]
            let stored: SyncRow
        }
        let table: String
        let kind: String
        let cases: [Case]
    }

    /// Her account id, as Supabase gives it (lower case).
    private let owner = "6f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c00"
    /// The fixtures' times are March 2026; the server's clock is later, as it was for pgTAP.
    private let serverNow = Date(timeIntervalSince1970: 1_798_675_200)   // 2026-12-31
    private var zoneBefore: TimeZone!

    override func setUp() {
        super.setUp()
        zoneBefore = NSTimeZone.default
        // The fixtures' per-day dates start their days in Sydney (13:00 UTC the day before).
        NSTimeZone.default = TimeZone(identifier: "Australia/Sydney")!
    }

    override func tearDown() {
        NSTimeZone.default = zoneBefore
        super.tearDown()
    }

    private func fixtures() throws -> [Fixture] {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/sync/contract", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
        let all = try files.map { try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: $0)) }
        XCTAssertEqual(all.count, 12)
        XCTAssertEqual(all.map(\.cases.count).reduce(0, +), 63)
        return all
    }

    /// "{owner}" is her account id.
    private func hers(_ row: SyncRow) -> SyncRow {
        row.mapValues { $0 == .string("{owner}") ? .string(owner) : $0 }
    }

    private func id(_ row: SyncRow) throws -> UUID {
        try XCTUnwrap(row["id"]?.string.flatMap(UUID.init(uuidString:)))
    }

    // MARK: Columns

    func testThePhoneKnowsEveryServerTableAndColumn() throws {
        let fixtures = try fixtures()
        XCTAssertEqual(Set(fixtures.map(\.table)), Set(SyncTables.all.map(\.name)))
        for fixture in fixtures {
            let table = try XCTUnwrap(SyncTables.named(fixture.table))
            XCTAssertEqual(table.kind == .entries ? "entries" : "health", fixture.kind, fixture.table)
            var expected = Set(["id", "owner_id", "created_at", "updated_at"] + table.columns.map(\.name))
            if table.kind == .entries { expected.insert("deleted_at") }
            for c in fixture.cases {
                for write in c.writes { XCTAssertEqual(Set(write.keys), expected, "\(fixture.table): \(c.name)") }
            }
        }
    }

    // MARK: The wire

    /// Every row a phone sends, read and written back by the phone, is exactly the row: ids in
    /// upper case, timestamps to three decimals with a Z, null where there's nothing.
    func testThePhoneWritesTheWireExactly() throws {
        for fixture in try fixtures() {
            for c in fixture.cases {
                for write in c.writes.map(hers) {
                    let record = try SyncWire.record(from: write, table: fixture.table)
                    XCTAssertEqual(try SyncWire.row(for: record), write, "\(fixture.table): \(c.name)")
                }
            }
        }
    }

    /// What the server returns (lower-case ids, Postgres's timestamps) reads as the row the phone
    /// sent: a live row comes back as the last write the server kept.
    func testThePhoneReadsWhatTheServerReturns() throws {
        for fixture in try fixtures() {
            for c in fixture.cases {
                let stored = try SyncWire.record(from: hers(c.stored), table: fixture.table)
                let resent = try SyncWire.row(for: stored)
                if stored.deletedAt == nil {
                    let kept = try XCTUnwrap(c.writes.map(hers).last { ($0["updated_at"]) == resent["updated_at"] })
                    XCTAssertEqual(resent, kept, "\(fixture.table): \(c.name)")
                } else {
                    XCTAssertTrue(stored.fields.isEmpty, "\(fixture.table): \(c.name): a tombstone arrives empty")
                }
            }
        }
    }

    func testTimesAreUTCToTheMillisecond() throws {
        XCTAssertEqual(SyncTime.parse("2026-03-04T05:06:07.891Z"), 1_772_600_767_891)
        XCTAssertEqual(SyncTime.parse("2026-03-04T05:06:07.891+00:00"), 1_772_600_767_891)
        XCTAssertEqual(SyncTime.parse("2026-03-05T09:00:00.12+00:00"), SyncTime.parse("2026-03-05T09:00:00.120Z"))
        XCTAssertEqual(SyncTime.parse("2026-03-01T00:00:00+00:00"), SyncTime.parse("2026-03-01T00:00:00.000Z"))
        XCTAssertEqual(SyncTime.parse("2026-03-04T16:06:07.891+11:00"), 1_772_600_767_891)
        // Postgres keeps microseconds when it prints a plain timestamptz: rounded, as timestamptz(3) does.
        XCTAssertEqual(SyncTime.parse("2026-03-04T05:06:07.891500Z"), 1_772_600_767_892)
        XCTAssertNil(SyncTime.parse("2026-03-04 05:06:07"))
        XCTAssertNil(SyncTime.parse("2026-03-04T05:06:07.891"))

        // A phone keeps fractions of a millisecond; it sends and compares them rounded.
        let date = Date(timeIntervalSince1970: 1_772_600_767.8915)
        XCTAssertEqual(SyncTime.phoneText(SyncTime.milliseconds(date)), "2026-03-04T05:06:07.892Z")
        XCTAssertEqual(SyncTime.serverText(1_772_600_767_120), "2026-03-04T05:06:07.12+00:00")
        XCTAssertEqual(SyncTime.serverText(1_772_600_767_000), "2026-03-04T05:06:07+00:00")
        XCTAssertEqual(SyncTime.phoneText(SyncTime.milliseconds(SyncTime.rounded(date))), "2026-03-04T05:06:07.892Z")
        // Before 1970 too.
        XCTAssertEqual(SyncTime.phoneText(-1), "1969-12-31T23:59:59.999Z")
        XCTAssertEqual(SyncTime.parse("1969-12-31T23:59:59.999Z"), -1)
    }

    // MARK: The fake server

    /// The fake keeps what the server keeps, case by case (each write its own request, as the
    /// pgTAP test sends them).
    func testTheFakeServerKeepsWhatTheServerKeeps() throws {
        for fixture in try fixtures() {
            for c in fixture.cases {
                let server = FakeSyncServer(now: { self.serverNow })
                for write in c.writes { try server.upsert(fixture.table, [hers(write)], as: owner) }
                var stored = try XCTUnwrap(server.stored(fixture.table, owner: owner, id: try id(c.stored)), c.name)
                if fixture.kind == "entries" {
                    guard case .int? = stored["server_seq"] else { return XCTFail("\(fixture.table): no server_seq") }
                } else {
                    XCTAssertNil(stored["server_seq"])
                }
                stored["server_seq"] = nil
                XCTAssertEqual(stored, hers(c.stored), "\(fixture.table): \(c.name)")
            }
        }
    }

    /// What the fake returns for an upsert: the stored row, or nothing for a dropped one (the Data
    /// API's 200 and an empty list, P2).
    func testTheFakeReturnsStoredRowsAndNothingForADroppedOne() throws {
        let fixture = try XCTUnwrap(try fixtures().first { $0.table == "check_ins" })
        let c = try XCTUnwrap(fixture.cases.first { $0.name.hasPrefix("a newer change wins") })
        let server = FakeSyncServer(now: { self.serverNow })
        XCTAssertEqual(try server.upsert("check_ins", [hers(c.writes[0])], as: owner).count, 1)
        XCTAssertEqual(try server.upsert("check_ins", [hers(c.writes[1])], as: owner).count, 1)
        XCTAssertEqual(try server.upsert("check_ins", [hers(c.writes[2])], as: owner), [])
    }

    func testTheFakeServerKeepsEachAccountToItself() throws {
        let fixture = try XCTUnwrap(try fixtures().first { $0.table == "check_ins" })
        let write = hers(fixture.cases[0].writes[0])
        let server = FakeSyncServer(now: { self.serverNow })
        let other = "0b0b0b0b-0000-4000-8000-000000000001"
        XCTAssertThrowsError(try server.upsert("check_ins", [write], as: other)) {
            XCTAssertEqual($0 as? FakeSyncServer.Failure, .notAllowed)
        }
        try server.upsert("check_ins", [write], as: owner)
        XCTAssertEqual(server.rows("check_ins", after: 0, as: other), [])
        XCTAssertEqual(server.rows("check_ins", after: 0, as: owner).count, 1)
        // One request is all or nothing: a row of someone else's stops the rows before it too.
        var theirs = write
        theirs["id"] = .string(UUID().uuidString)
        theirs["owner_id"] = .string(other)
        var mine = write
        mine["id"] = .string(UUID().uuidString)
        XCTAssertThrowsError(try server.upsert("check_ins", [mine, theirs], as: owner))
        XCTAssertEqual(server.rows("check_ins", after: 0, as: owner).count, 1)
        // Her entries can't be deleted outright; her health rows can.
        XCTAssertThrowsError(try server.delete("check_ins", ids: [try id(write)], as: owner))
    }

    func testTheFakeServerCapsAClockFarAhead() throws {
        let fixture = try XCTUnwrap(try fixtures().first { $0.table == "check_ins" })
        var write = hers(fixture.cases[0].writes[0])
        let server = FakeSyncServer(now: { self.serverNow })
        write["updated_at"] = .string(SyncTime.phoneText(SyncTime.milliseconds(serverNow.addingTimeInterval(86_400))))
        let stored = try XCTUnwrap(try server.upsert("check_ins", [write], as: owner).first)
        XCTAssertEqual(stored["updated_at"], .string(SyncTime.serverText(SyncTime.milliseconds(serverNow))))
        // Four minutes ahead is believed.
        write["updated_at"] = .string(SyncTime.phoneText(SyncTime.milliseconds(serverNow.addingTimeInterval(240))))
        let believed = try XCTUnwrap(try server.upsert("check_ins", [write], as: owner).first)
        XCTAssertEqual(believed["updated_at"], .string(SyncTime.serverText(SyncTime.milliseconds(serverNow.addingTimeInterval(240)))))
    }

    func testTheFakeServerRefusesTheSameRowTwiceInOneRequest() throws {
        let fixture = try XCTUnwrap(try fixtures().first { $0.table == "check_ins" })
        let write = hers(fixture.cases[0].writes[0])
        let server = FakeSyncServer(now: { self.serverNow })
        XCTAssertThrowsError(try server.upsert("check_ins", [write, write], as: owner))
    }

    func testTheFakeServerKeepsOneProfilePerAccount() throws {
        let fixture = try XCTUnwrap(try fixtures().first { $0.table == "profiles" })
        let server = FakeSyncServer(now: { self.serverNow })
        try server.upsert("profiles", [hers(fixture.cases[0].writes[0])], as: owner)
        XCTAssertThrowsError(try server.upsert("profiles", [hers(fixture.cases[1].writes[0])], as: owner))
    }

    func testAPullIsPagedInServerOrder() throws {
        let server = FakeSyncServer(now: { self.serverNow })
        server.maxRows = 2
        let fixture = try XCTUnwrap(try fixtures().first { $0.table == "check_ins" })
        var ids: [String] = []
        for n in 0..<5 {
            var write = hers(fixture.cases[0].writes[0])
            let id = UUID().uuidString
            write["id"] = .string(id)
            ids.append(id.lowercased())
            try server.upsert("check_ins", [write], as: owner)
        }
        var cursor: Int64 = 0
        var pulled: [String] = []
        while true {
            let page = server.rows("check_ins", after: cursor, as: owner)
            XCTAssertLessThanOrEqual(page.count, 2)
            guard let last = page.last, case .int(let seq)? = last["server_seq"] else { break }
            pulled += page.compactMap { $0["id"]?.string }
            cursor = seq
        }
        XCTAssertEqual(pulled, ids)
    }

    // MARK: Her records

    /// Her records carry every column: the writes, pulled into a store in order, leave the row the
    /// server keeps, and that row sends as exactly what the server holds. A tombstone keeps her
    /// copy's fields on the phone (only its envelope is compared).
    func testHerRecordsCarryEveryColumnThroughAPullAndBack() throws {
        for fixture in try fixtures() where fixture.kind == "entries" {
            for c in fixture.cases {
                let context = TestStore.makeContext()
                insertWhatTheRowsPointAt(c.writes, into: context)
                for write in c.writes {
                    RemoteApplier(context: context).apply([try SyncWire.record(from: hers(write), table: fixture.table)])
                }
                let expected = try SyncWire.row(for: try SyncWire.record(from: hers(c.stored), table: fixture.table))
                let record = try XCTUnwrap(try record(fixture.table, id: try id(c.stored), in: context), c.name)
                var sent = try SyncWire.row(for: record)
                var wanted = expected
                if record.deletedAt != nil {
                    let envelope: Set<String> = ["id", "owner_id", "created_at", "updated_at", "deleted_at"]
                    sent = sent.filter { envelope.contains($0.key) }
                    wanted = wanted.filter { envelope.contains($0.key) }
                }
                XCTAssertEqual(sent, wanted, "\(fixture.table): \(c.name)")
            }
        }
    }

    /// The check-ins, symptoms and medicines the fixtures' links point at.
    private func insertWhatTheRowsPointAt(_ rows: [SyncRow], into context: ModelContext) {
        for row in rows {
            if let id = row["check_in_id"]?.string.flatMap(UUID.init(uuidString:)) {
                context.insert(CheckIn(id: id, mood: .okay, energy: 50, ownerID: owner))
            }
            if let id = row["symptom_id"]?.string.flatMap(UUID.init(uuidString:)) {
                context.insert(Symptom(id: id, name: "Linked \(id)", category: .body, isCustom: true, ownerID: owner))
            }
            if let id = row["medication_id"]?.string.flatMap(UUID.init(uuidString:)) {
                context.insert(Medication(id: id, name: "Linked", dosage: "", timing: "", ownerID: owner))
            }
        }
        try? context.save()
    }

    private func record(_ table: String, id: UUID, in context: ModelContext) throws -> RemoteRecord? {
        func one<T: PersistentModel & RemoteMappable>(_ type: T.Type) throws -> RemoteRecord? {
            try context.fetch(FetchDescriptor<T>()).first { $0.id == id }?.toRemoteRecord()
        }
        switch table {
        case RecordType.profile: return try one(UserProfile.self)
        case RecordType.checkIn: return try one(CheckIn.self)
        case RecordType.symptom: return try one(Symptom.self)
        case RecordType.symptomChoice: return try one(SymptomChoice.self)
        case RecordType.checkInSymptom: return try one(CheckInSymptom.self)
        case RecordType.cycleEntry: return try one(CycleEntry.self)
        case RecordType.medication: return try one(Medication.self)
        case RecordType.medicationLog: return try one(MedicationLog.self)
        case RecordType.activityLog: return try one(ActivityLog.self)
        default: return nil
        }
    }
}
