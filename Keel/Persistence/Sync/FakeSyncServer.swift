#if DEBUG
import Foundation

/// The dev server's rules, in memory, for the engine's tests and the simulator probe (plan P3a,
/// L4). It keeps rows as the server does, JSON by column, and applies what the migration's write
/// trigger and row-level security do (supabase/migrations/20261230130012_sync_schema.sql):
///
/// - a row belongs to the account that writes it, and nobody else can read or write it;
/// - last write wins on `updated_at`: an older change is dropped, the same time goes through;
/// - an `updated_at` more than 5 minutes ahead of the server's clock becomes the server's time;
/// - a tombstone keeps its envelope and loses everything else;
/// - every write to her entries gets the next `server_seq`, the change cursor pulls follow;
/// - an upsert sets only the columns it sends, and one request is all or nothing.
///
/// `SyncContractTests` holds it to `fixtures/sync/contract/`, the cases P2's pgTAP tests hold the
/// real server to, so a scenario that passes here means the same there.
final class FakeSyncServer {
    enum Failure: Error, Equatable {
        /// Row-level security: another account's row, or not signed in (HTTP 401/403).
        case notAllowed
        /// The same row twice in one request (Postgres 21000), or a second profile (23505).
        case conflict(String)
        /// A row without a usable id or time (HTTP 400).
        case badRow(String)
    }

    /// The server's clock.
    var now: () -> Date
    /// `app_config`: the kill switch and the lowest app version allowed to sync.
    var syncEnabled = true
    var minAppVersion = "1.1.0"
    /// The Data API's max rows: a select returns at most this many.
    var maxRows = 1000

    /// table → owner → id (lower case) → row, as stored.
    private var tables: [String: [String: [String: SyncRow]]] = [:]
    private var lastSeq: Int64 = 0

    init(now: @escaping () -> Date = { Date() }) {
        self.now = now
    }

    // MARK: Writes

    /// `POST /rest/v1/<table>?on_conflict=owner_id,id` with merge-duplicates and
    /// return=representation: the rows the server stored. A dropped row (older than the stored
    /// one) isn't returned.
    @discardableResult
    func upsert(_ table: String, _ rows: [SyncRow], as owner: String) throws -> [SyncRow] {
        guard let spec = SyncTables.named(table) else { throw Failure.badRow("no table \(table)") }
        let owner = owner.lowercased()
        var working = tables[table] ?? [:]
        var seq = lastSeq
        var seen: Set<String> = []
        var stored: [SyncRow] = []
        for sent in rows {
            // The policy's check: her own rows only. A row without an owner takes hers.
            if let given = sent["owner_id"], given != .null, given.string?.lowercased() != owner {
                throw Failure.notAllowed
            }
            guard let id = sent["id"]?.string.flatMap(UUID.init(uuidString:))?.uuidString.lowercased() else {
                throw Failure.badRow("id")
            }
            guard seen.insert(id).inserted else { throw Failure.conflict("the same row twice in one request") }
            let old = working[owner]?[id]
            var row = old ?? blankRow(spec, owner: owner)
            for (column, value) in sent where column != "server_seq" {
                guard let type = spec.type(of: column), column != "deleted_at" || spec.kind == .entries else { continue }
                row[column] = SyncWire.serverValue(value, type: type)
            }
            row["id"] = .string(id)
            row["owner_id"] = .string(owner)
            if old == nil {
                let stamp = JSONValue.string(SyncTime.serverText(SyncTime.milliseconds(now())))
                if row["created_at"] == .null { row["created_at"] = stamp }
                if row["updated_at"] == .null { row["updated_at"] = stamp }
            }
            guard var updated = row["updated_at"]?.string.flatMap(SyncTime.parse) else { throw Failure.badRow("updated_at") }
            // The trigger: a clock far ahead becomes the server's (truncated to the millisecond).
            let serverNow = now()
            if updated > SyncTime.milliseconds(serverNow.addingTimeInterval(5 * 60)) {
                updated = Int64((serverNow.timeIntervalSince1970 * 1000).rounded(.down))
                row["updated_at"] = .string(SyncTime.serverText(updated))
            }
            if let old, let before = old["updated_at"]?.string.flatMap(SyncTime.parse), updated < before {
                continue   // last write wins: the server keeps its newer row
            }
            if spec.kind == .entries {
                if let deleted = row["deleted_at"], deleted != .null {
                    for column in spec.columns { row[column.name] = .null }
                }
                seq += 1
                row["server_seq"] = .int(seq)
            }
            if table == RecordType.profile,
               let other = working[owner]?.values.first(where: { $0["id"] != .string(id) }), other["id"] != nil {
                throw Failure.conflict("one profile per account")
            }
            working[owner, default: [:]][id] = row
            stored.append(row)
        }
        tables[table] = working
        lastSeq = seq
        return stored
    }

    /// `DELETE /rest/v1/<table>?id=in.(…)`: her health rows only (she can't delete her entries).
    func delete(_ table: String, ids: [UUID], as owner: String) throws {
        guard SyncTables.named(table)?.kind == .health else { throw Failure.notAllowed }
        for id in ids { tables[table]?[owner.lowercased()]?[id.uuidString.lowercased()] = nil }
    }

    /// Every health row of hers in the table (her consent turned off, plan §6, S14).
    func deleteAll(_ table: String, as owner: String) throws {
        guard SyncTables.named(table)?.kind == .health else { throw Failure.notAllowed }
        tables[table]?[owner.lowercased()] = nil
    }

    /// The `delete-account` function: her account and, through it, every row. The ticket is
    /// recorded first, as the real function records its hash.
    func deleteAccount(_ owner: String, ticket: String? = nil) {
        if let ticket, tickets[ticket] == nil { tickets[ticket] = owner.lowercased() }
        for table in tables.keys { tables[table]?[owner.lowercased()] = nil }
        deleted.insert(owner.lowercased())
    }

    /// The `deletion-status` function.
    func deletionStatus(ticket: String) -> DeletionStatus {
        guard let owner = tickets[ticket] else { return .unknown }
        return deleted.contains(owner) ? .deleted : .notDeleted
    }

    /// Deletion tickets, by ticket: the account each was sent for.
    private var tickets: [String: String] = [:]
    /// Accounts deleted.
    private var deleted: Set<String> = []

    /// Records a ticket without deleting (the server failed after recording it).
    func recordTicketOnly(_ ticket: String, for owner: String) { tickets[ticket] = owner.lowercased() }

    // MARK: Reads

    /// A pull page: her rows after the cursor, in `server_seq` order, at most `maxRows`.
    func rows(_ table: String, after cursor: Int64, limit: Int? = nil, as owner: String) -> [SyncRow] {
        let all = (tables[table]?[owner.lowercased()] ?? [:]).values
        let after = all.filter { seq($0) > cursor }.sorted { seq($0) < seq($1) }
        return Array(after.prefix(min(limit ?? maxRows, maxRows)))
    }

    /// Her rows with these ids, as stored.
    func rows(_ table: String, ids: [UUID], as owner: String) -> [SyncRow] {
        let mine = tables[table]?[owner.lowercased()] ?? [:]
        return ids.compactMap { mine[$0.uuidString.lowercased()] }
    }

    /// The row as stored, whoever's it is (for tests).
    func stored(_ table: String, owner: String, id: UUID) -> SyncRow? {
        tables[table]?[owner.lowercased()]?[id.uuidString.lowercased()]
    }

    /// `sync_counts()`: her live rows and tombstones in every table, in the server's order.
    func counts(as owner: String) -> [(table: String, live: Int, tombstones: Int)] {
        SyncTables.all.map { spec in
            let mine = (tables[spec.name]?[owner.lowercased()] ?? [:]).values
            let tombstones = mine.filter { ($0["deleted_at"] ?? .null) != .null }.count
            return (spec.name, mine.count - tombstones, tombstones)
        }
    }

    // MARK: -

    private func blankRow(_ spec: SyncTable, owner: String) -> SyncRow {
        var row: SyncRow = ["id": .null, "owner_id": .string(owner), "created_at": .null, "updated_at": .null]
        if spec.kind == .entries { row["deleted_at"] = .null }
        for column in spec.columns { row[column.name] = .null }
        return row
    }

    private func seq(_ row: SyncRow) -> Int64 {
        if case .int(let s)? = row["server_seq"] { return s }
        return 0
    }
}
#endif
