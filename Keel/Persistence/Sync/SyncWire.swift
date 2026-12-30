import Foundation

/// One JSON value in a row on the wire.
enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else { self = .string(try c.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        }
    }

    /// Numbers compare by value: the server may print 2 where the phone sent 2.0.
    static func == (a: JSONValue, b: JSONValue) -> Bool {
        switch (a, b) {
        case (.null, .null): true
        case (.bool(let x), .bool(let y)): x == y
        case (.string(let x), .string(let y)): x == y
        default:
            if let x = a.number, let y = b.number { x == y } else { false }
        }
    }

    var number: Double? {
        switch self {
        case .int(let i): Double(i)
        case .double(let d): d
        default: nil
        }
    }

    var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }
}

/// A row as the Data API sends and receives it: column name to value.
typealias SyncRow = [String: JSONValue]

/// Timestamps on the wire (plan §10): UTC to the millisecond. The phone keeps fractions of a
/// millisecond and Postgres keeps three decimals, so the phone rounds to the millisecond before it
/// sends or compares, and a value that comes back from the server is the one it sent.
enum SyncTime {
    /// Milliseconds since 1970, rounded.
    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    static func date(milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    /// The date rounded to the millisecond.
    static func rounded(_ date: Date) -> Date { self.date(milliseconds: milliseconds(date)) }

    /// As the phone sends it: "2026-03-04T05:06:07.891Z", always three decimals.
    static func phoneText(_ milliseconds: Int64) -> String {
        let (seconds, fraction) = split(milliseconds)
        return seconds + String(format: ".%03dZ", fraction)
    }

    /// As Postgres prints a `timestamptz(3)` in UTC: "+00:00", and no trailing zeros in the
    /// fraction ("2026-03-05T09:00:00.12+00:00", "2026-03-01T00:00:00+00:00").
    static func serverText(_ milliseconds: Int64) -> String {
        let (seconds, fraction) = split(milliseconds)
        var digits = String(format: "%03d", fraction)
        while digits.hasSuffix("0") { digits.removeLast() }
        return seconds + (digits.isEmpty ? "" : "." + digits) + "+00:00"
    }

    /// Reads either form, or any ISO 8601 moment with an offset and up to six decimals, exactly
    /// (a formatter would go through a binary fraction). Nil if it isn't one.
    static func parse(_ text: String) -> Int64? {
        guard let m = moment.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func group(_ i: Int) -> String? {
            Range(m.range(at: i), in: text).map { String(text[$0]) }
        }
        guard let year = group(1).flatMap(Int.init), let month = group(2).flatMap(Int.init),
              let day = group(3).flatMap(Int.init), let hour = group(4).flatMap(Int.init),
              let minute = group(5).flatMap(Int.init), let second = group(6).flatMap(Int.init),
              let zone = group(8) else { return nil }
        var components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        components.timeZone = TimeZone(identifier: "UTC")
        guard let whole = utc.date(from: components) else { return nil }
        var offsetSeconds = 0
        if zone != "Z" {
            let sign = zone.hasPrefix("-") ? -1 : 1
            let parts = zone.dropFirst().split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            offsetSeconds = sign * (parts[0] * 3600 + parts[1] * 60)
        }
        // Microseconds as written, then rounded to the millisecond as Postgres stores them.
        let micro = Int64((group(7) ?? "").padding(toLength: 6, withPad: "0", startingAt: 0)) ?? 0
        let wholeMilliseconds = (Int64(whole.timeIntervalSince1970) - Int64(offsetSeconds)) * 1000
        return wholeMilliseconds + (micro + 500) / 1000
    }

    private static let moment = try! NSRegularExpression(
        pattern: #"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,6}))?(Z|[+-]\d{2}:\d{2})$"#)

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private static func split(_ milliseconds: Int64) -> (String, Int) {
        let seconds = Int64((Double(milliseconds) / 1000).rounded(.down))
        let fraction = Int(milliseconds - seconds * 1000)
        let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                   from: Date(timeIntervalSince1970: TimeInterval(seconds)))
        let text = String(format: "%04d-%02d-%02dT%02d:%02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                          c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        return (text, fraction)
    }
}

/// Rows on the wire, both ways (plan §10, `fixtures/sync/contract/`). The phone sends whole rows:
/// every column it knows, null where it has nothing, ids as it holds them and timestamps as
/// `SyncTime.phoneText`. It reads what the server returns: lower-case uuids, Postgres's timestamps,
/// `server_seq`, and columns a newer app added (ignored).
enum SyncWire {
    enum DecodeError: Error, Equatable {
        case unknownTable(String)
        case missing(String)
        case badValue(column: String)
    }

    /// The row the phone sends for this record.
    static func row(for record: RemoteRecord) throws -> SyncRow {
        guard let table = SyncTables.named(record.recordType) else { throw DecodeError.unknownTable(record.recordType) }
        var row: SyncRow = [
            "id": .string(record.id.uuidString),
            "owner_id": .string(record.ownerID),
            "created_at": .string(SyncTime.phoneText(SyncTime.milliseconds(record.createdAt))),
            "updated_at": .string(SyncTime.phoneText(SyncTime.milliseconds(record.updatedAt))),
        ]
        if table.kind == .entries {
            row["deleted_at"] = record.deletedAt.map { .string(SyncTime.phoneText(SyncTime.milliseconds($0))) } ?? .null
        }
        for column in table.columns {
            row[column.name] = record.fields[column.name].map { value(value: $0, type: column.type) } ?? .null
        }
        return row
    }

    private static func value(value: RemoteValue, type: SyncColumnType) -> JSONValue {
        switch (type, value) {
        case (.timestamp, .date(let d)): .string(SyncTime.phoneText(SyncTime.milliseconds(d)))
        case (.uuid, .uuid(let u)): .string(u.uuidString)
        case (.int, _): value.asInt.map { .int(Int64($0)) } ?? .null
        case (.double, _): value.asDouble.map { .double($0) } ?? .null
        case (.bool, _): value.asBool.map { .bool($0) } ?? .null
        case (_, .string(let s)): .string(s)
        case (_, .uuid(let u)): .string(u.uuidString)
        case (_, .date(let d)): .string(SyncTime.phoneText(SyncTime.milliseconds(d)))
        case (_, .int(let i)): .int(Int64(i))
        case (_, .double(let d)): .double(d)
        case (_, .bool(let b)): .bool(b)
        }
    }

    /// The record a row from the server (or another phone's row) describes. Null columns are left
    /// out of `fields`, as are columns this app doesn't know.
    static func record(from row: SyncRow, table name: String) throws -> RemoteRecord {
        guard let table = SyncTables.named(name) else { throw DecodeError.unknownTable(name) }
        guard let id = row["id"]?.string.flatMap(UUID.init(uuidString:)) else { throw DecodeError.missing("id") }
        guard let owner = row["owner_id"]?.string else { throw DecodeError.missing("owner_id") }
        func time(_ column: String) throws -> Date? {
            switch row[column] {
            case nil, .null?: return nil
            case .string(let s)?:
                guard let ms = SyncTime.parse(s) else { throw DecodeError.badValue(column: column) }
                return SyncTime.date(milliseconds: ms)
            default: throw DecodeError.badValue(column: column)
            }
        }
        guard let created = try time("created_at") else { throw DecodeError.missing("created_at") }
        guard let updated = try time("updated_at") else { throw DecodeError.missing("updated_at") }
        var fields: [String: RemoteValue] = [:]
        for column in table.columns {
            guard let json = row[column.name], json != .null else { continue }
            guard let value = remoteValue(json, type: column.type) else { throw DecodeError.badValue(column: column.name) }
            fields[column.name] = value
        }
        var serverSeq: Int64?
        if case .int(let seq)? = row["server_seq"] { serverSeq = seq }
        return RemoteRecord(recordType: name, id: id, ownerID: owner, createdAt: created, updatedAt: updated,
                            deletedAt: try time("deleted_at"), fields: fields, serverSeq: serverSeq)
    }

    private static func remoteValue(_ json: JSONValue, type: SyncColumnType) -> RemoteValue? {
        switch type {
        case .text, .day: json.string.map(RemoteValue.string)
        case .int: json.number.map { .int(Int($0)) }
        case .double: json.number.map(RemoteValue.double)
        case .bool: if case .bool(let b) = json { .bool(b) } else { nil }
        case .timestamp: json.string.flatMap(SyncTime.parse).map { .date(SyncTime.date(milliseconds: $0)) }
        case .uuid: json.string.flatMap(UUID.init(uuidString:)).map(RemoteValue.uuid)
        }
    }

    /// A value as the server returns it (what `make_contract.py`'s `stored_value` writes): uuid
    /// columns in lower case, timestamps as Postgres prints them, everything else as sent.
    static func serverValue(_ value: JSONValue, type: SyncColumnType?) -> JSONValue {
        switch (type, value) {
        case (.timestamp?, .string(let s)): SyncTime.parse(s).map { .string(SyncTime.serverText($0)) } ?? value
        case (.uuid?, .string(let s)): .string(s.lowercased())
        default: value
        }
    }
}
