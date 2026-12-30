import Foundation

/// A single value in a synced record.
enum RemoteValue: Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case date(Date)
    case uuid(UUID)

    // Tolerant accessors: read through whatever representation came back.
    var asString: String? {
        switch self {
        case .string(let v): v
        case .uuid(let v): v.uuidString
        default: nil
        }
    }

    var asInt: Int? {
        switch self {
        case .int(let v): v
        case .double(let v): Int(v)
        case .bool(let v): v ? 1 : 0
        default: nil
        }
    }

    var asDouble: Double? {
        switch self {
        case .double(let v): v
        case .int(let v): Double(v)
        default: nil
        }
    }

    var asBool: Bool? {
        switch self {
        case .bool(let v): v
        case .int(let v): v != 0
        case .double(let v): v != 0
        default: nil
        }
    }

    var asDate: Date? {
        if case .date(let v) = self { return v }
        return nil
    }

    var asUUID: UUID? {
        switch self {
        case .uuid(let v): v
        case .string(let v): UUID(uuidString: v)
        default: nil
        }
    }
}

/// One row of a server table, backend-neutral: the envelope, then the table's own columns by
/// their server names (`SyncTables`). `SyncWire` turns it into the JSON the Data API takes and
/// back; nothing above the provider sees a server row.
struct RemoteRecord: Equatable {
    /// The server table (`SyncTables`).
    let recordType: String
    let id: UUID
    var ownerID: String
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    /// The table's own columns by server name; a column with no value is left out.
    var fields: [String: RemoteValue]
    /// The server's change cursor for this row, on rows it returns (her entries only).
    var serverSeq: Int64? = nil
}
