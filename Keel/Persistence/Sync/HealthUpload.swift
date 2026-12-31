import Foundation
import SwiftData

/// An Apple Health import that backs up to its own server table (plan §3, D2): upload only, never
/// pulled, behind her own consent (`DeviceState.healthUploadOn`), deleted outright rather than
/// tombstoned. Deliberately not `RemoteMappable`, so the path that sends her entries can't send
/// one, and her entries and Apple Health's data never mix.
protocol HealthUploadable: Syncable {
    static var recordType: String { get }
    func healthFields() -> [String: RemoteValue]
    /// The id its key gives it (measure, day, platform). It goes up only once it has it: a row
    /// restored from an older backup keeps its random id until the launch step keys it, and
    /// uploading it first would leave a copy on the server under an id nothing deletes.
    var keyedID: UUID { get }
}

extension HealthUploadable {
    func toHealthRecord() -> RemoteRecord {
        RemoteRecord(recordType: Self.recordType, id: id, ownerID: ownerID, createdAt: createdAt,
                     updatedAt: updatedAt, deletedAt: nil, fields: healthFields())
    }
}

extension HealthSample: HealthUploadable {
    static var recordType: String { RecordType.healthSample }
    var keyedID: UUID { NaturalKeys.healthSampleID(typeID: typeID, day: dayKey) }
    func healthFields() -> [String: RemoteValue] {
        ["type_id": .string(typeID), "day": .string(dayKey), "value": .double(value), "unit": .string(unit),
         "platform": .string(NaturalKeys.applePlatform)]
    }
}

extension HealthActivitySample: HealthUploadable {
    static var recordType: String { RecordType.healthActivitySample }
    var keyedID: UUID { NaturalKeys.healthActivitySampleID(activityID: activityID, day: dayKey) }
    func healthFields() -> [String: RemoteValue] {
        ["activity_id": .string(activityID), "day": .string(dayKey), "amount": .double(amount),
         "platform": .string(NaturalKeys.applePlatform)]
    }
}

extension HealthFlowSample: HealthUploadable {
    static var recordType: String { RecordType.healthFlowSample }
    var keyedID: UUID { NaturalKeys.healthFlowSampleID(day: dayKey) }
    func healthFields() -> [String: RemoteValue] {
        ["day": .string(dayKey), "flow_raw": .string(flowRaw), "platform": .string(NaturalKeys.applePlatform)]
    }
}

/// Health rows' days and ids (plan §10, P3a). Each row's key is its measure, day and platform, and
/// its id a name-based UUID of that key, so re-importing or reinstalling updates the same row and
/// two iPhones share one. Builds up to 1.1.0 gave each a random id and no day text: they get them
/// here, the day read from the row's date where the phone is now (as for P1e's earlier records).
/// Two rows for one key become one, the latest kept. Nothing has uploaded health rows before
/// this, so no server row changes id. Runs at every launch and changes nothing the second time.
enum HealthKeys {
    @MainActor
    @discardableResult
    static func giveRowsTheirKeys(in context: ModelContext, calendar: Calendar = .current) throws -> Bool {
        var changed = false
        changed = try key(HealthSample.self, in: context, date: \.day,
                          id: { NaturalKeys.healthSampleID(typeID: $0.typeID, day: $1) }, calendar: calendar) || changed
        changed = try key(HealthActivitySample.self, in: context, date: \.date,
                          id: { NaturalKeys.healthActivitySampleID(activityID: $0.activityID, day: $1) },
                          calendar: calendar) || changed
        changed = try key(HealthFlowSample.self, in: context, date: \.date,
                          id: { NaturalKeys.healthFlowSampleID(day: $1) }, calendar: calendar) || changed
        return changed
    }

    @MainActor
    private static func key<T: PersistentModel & Syncable & DayKeyed>(
        _ type: T.Type, in context: ModelContext, date: KeyPath<T, Date>, id: (T, String) -> UUID, calendar: Calendar
    ) throws -> Bool {
        var changed = false
        var kept: [UUID: T] = [:]
        // Latest first, so the row kept for a key is the one Apple Health revised last.
        for row in try context.fetch(FetchDescriptor<T>()).sorted(by: { $0.updatedAt > $1.updatedAt }) {
            if row.dayKey.isEmpty {
                row.dayKey = NaturalKeys.dayKey(row[keyPath: date], calendar: calendar)
                changed = true
            }
            let keyed = id(row, row.dayKey)
            if kept[keyed] != nil {
                context.delete(row)
                changed = true
                continue
            }
            if row.id != keyed {
                row.id = keyed
                changed = true
            }
            kept[keyed] = row
        }
        return changed
    }
}

/// A health row with its day as text.
protocol DayKeyed: AnyObject {
    var id: UUID { get set }
    var dayKey: String { get set }
}

extension HealthSample: DayKeyed {}
extension HealthActivitySample: DayKeyed {}
extension HealthFlowSample: DayKeyed {}

/// Health rows the server still has after this phone removed them (plan §6, S14), kept in
/// `DeviceState.healthDeletionsJSON` until a sync deletes them there. Only while she backs up her
/// Apple Health imports; turning that off asks the server to delete every one.
struct HealthUploadQueue: Equatable, Codable {
    /// Delete every health row of hers on the server (she turned health backup off).
    var deleteAll = false
    /// Ids to delete, by table.
    var ids: [String: [UUID]] = [:]

    var isEmpty: Bool { !deleteAll && ids.values.allSatisfy(\.isEmpty) }

    init() {}

    init(json: String?) {
        guard let data = json?.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(HealthUploadQueue.self, from: data) else { return }
        self = decoded
    }

    var json: String? {
        guard !isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Notes rows this phone removed, if she backs up her Apple Health imports. The caller saves.
    @MainActor
    static func noteRemoved<T: HealthUploadable>(_ rows: [T], in context: ModelContext) {
        guard !rows.isEmpty, let state = try? context.fetch(FetchDescriptor<DeviceState>()).first,
              state.healthUploadOn else { return }
        var queue = HealthUploadQueue(json: state.healthDeletionsJSON)
        queue.ids[T.recordType, default: []].append(contentsOf: rows.map(\.id))
        state.healthDeletionsJSON = queue.json
    }
}
