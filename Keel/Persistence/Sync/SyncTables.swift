import Foundation

/// How a column is stored on the server (`supabase/migrations`), which fixes how the phone writes
/// and reads it (`SyncWire`).
enum SyncColumnType: Equatable {
    case text
    case int
    case double
    case bool
    /// `timestamptz(3)`: UTC to the millisecond.
    case timestamp
    case uuid
    /// A `date` column: the day she logged it for, yyyy-MM-dd (plan P1e).
    case day
}

struct SyncColumn: Equatable {
    let name: String
    let type: SyncColumnType

    init(_ name: String, _ type: SyncColumnType) {
        self.name = name
        self.type = type
    }
}

/// One server table the phone syncs with (docs/supabase-migration-plan.md §3, §10). Every row has
/// the envelope (`id`, `owner_id`, `created_at`, `updated_at`; her entries also `deleted_at` and
/// the server's `server_seq`), then the table's own columns, which are the apps' field names in
/// snake_case. `SyncContractTests` holds these to `fixtures/sync/contract/`.
struct SyncTable: Equatable {
    enum Kind: Equatable {
        /// Her entries: tombstones, a change cursor, pulled by every phone.
        case entries
        /// Apple Health or Health Connect imports: upload only, deleted outright, never pulled.
        case health
    }

    let name: String
    let kind: Kind
    /// The table's own columns, in the migration's order.
    let columns: [SyncColumn]

    func type(of column: String) -> SyncColumnType? {
        if let envelope = SyncTable.envelope[column] { return envelope }
        return columns.first { $0.name == column }?.type
    }

    /// The envelope's columns and their types (`deleted_at` and `server_seq` are entries' only).
    static let envelope: [String: SyncColumnType] = [
        "id": .uuid, "owner_id": .uuid, "created_at": .timestamp, "updated_at": .timestamp,
        "deleted_at": .timestamp,
    ]
}

enum SyncTables {
    static let profiles = SyncTable(name: RecordType.profile, kind: .entries, columns: [
        SyncColumn("first_name", .text), SyncColumn("last_name", .text), SyncColumn("birth_year", .int),
        SyncColumn("mobile", .text), SyncColumn("email", .text),
        SyncColumn("periods_not_applicable_reason", .text), SyncColumn("hysterectomy_raw", .text),
        SyncColumn("hysterectomy_year", .int), SyncColumn("pathway_raw", .text), SyncColumn("region", .text),
        SyncColumn("tracking_start_date", .timestamp),
    ])
    static let checkIns = SyncTable(name: RecordType.checkIn, kind: .entries, columns: [
        SyncColumn("date", .timestamp), SyncColumn("mood_raw", .text), SyncColumn("energy", .int),
        SyncColumn("notes", .text), SyncColumn("alcohol_count", .int),
    ])
    static let symptoms = SyncTable(name: RecordType.symptom, kind: .entries, columns: [
        SyncColumn("name", .text), SyncColumn("category_raw", .text), SyncColumn("is_custom", .bool),
        SyncColumn("is_archived", .bool), SyncColumn("is_default_chip", .bool),
    ])
    static let symptomChoices = SyncTable(name: RecordType.symptomChoice, kind: .entries, columns: [
        SyncColumn("category_raw", .text), SyncColumn("is_hidden", .bool),
    ])
    static let checkInSymptoms = SyncTable(name: RecordType.checkInSymptom, kind: .entries, columns: [
        SyncColumn("check_in_id", .uuid), SyncColumn("symptom_id", .uuid), SyncColumn("severity", .int),
        SyncColumn("source_raw", .text),
    ])
    static let cycleEntries = SyncTable(name: RecordType.cycleEntry, kind: .entries, columns: [
        SyncColumn("date", .timestamp), SyncColumn("day", .day), SyncColumn("type_raw", .text),
        SyncColumn("flow_level_raw", .text), SyncColumn("source_raw", .text),
    ])
    static let medications = SyncTable(name: RecordType.medication, kind: .entries, columns: [
        SyncColumn("name", .text), SyncColumn("dosage", .text), SyncColumn("dose_amount", .double),
        SyncColumn("dose_unit_raw", .text), SyncColumn("timing", .text), SyncColumn("method_raw", .text),
        SyncColumn("is_active", .bool), SyncColumn("is_tracked", .bool), SyncColumn("auto_log_doses", .bool),
        SyncColumn("schedule_kind_raw", .text), SyncColumn("weekdays_mask", .int),
        SyncColumn("cycle_length", .int), SyncColumn("cycle_pause_days", .int),
        SyncColumn("cycle_anchor", .timestamp), SyncColumn("dose_times_json", .text),
        SyncColumn("dose_time", .timestamp), SyncColumn("kind_raw", .text),
        SyncColumn("catalog_group_id", .text), SyncColumn("frequency_raw", .text),
        SyncColumn("time_of_day_raw", .text), SyncColumn("date", .timestamp),
        SyncColumn("dose_changed_at", .timestamp), SyncColumn("stopped_at", .timestamp),
        SyncColumn("note", .text), SyncColumn("is_off_label", .bool), SyncColumn("is_compounded", .bool),
    ])
    static let medicationLogs = SyncTable(name: RecordType.medicationLog, kind: .entries, columns: [
        SyncColumn("date", .timestamp), SyncColumn("day", .day), SyncColumn("slot", .text),
        SyncColumn("taken", .bool), SyncColumn("medication_id", .uuid),
    ])
    static let activityLogs = SyncTable(name: RecordType.activityLog, kind: .entries, columns: [
        SyncColumn("date", .timestamp), SyncColumn("day", .day), SyncColumn("activity_id", .text),
        SyncColumn("amount", .double), SyncColumn("source_raw", .text),
    ])

    static let healthSamples = SyncTable(name: RecordType.healthSample, kind: .health, columns: [
        SyncColumn("type_id", .text), SyncColumn("day", .day), SyncColumn("value", .double),
        SyncColumn("unit", .text), SyncColumn("platform", .text),
    ])
    static let healthActivitySamples = SyncTable(name: RecordType.healthActivitySample, kind: .health, columns: [
        SyncColumn("activity_id", .text), SyncColumn("day", .day), SyncColumn("amount", .double),
        SyncColumn("platform", .text),
    ])
    static let healthFlowSamples = SyncTable(name: RecordType.healthFlowSample, kind: .health, columns: [
        SyncColumn("day", .day), SyncColumn("flow_raw", .text), SyncColumn("platform", .text),
    ])

    /// Her entries in upload order (plan §5 step 4): a row goes up after the rows it points at, so
    /// another phone never pulls a link before what it links.
    static let entries = [
        profiles, symptoms, symptomChoices, medications, checkIns, checkInSymptoms, cycleEntries,
        medicationLogs, activityLogs,
    ]
    static let health = [healthSamples, healthActivitySamples, healthFlowSamples]
    static let all = entries + health

    static func named(_ name: String) -> SyncTable? { all.first { $0.name == name } }
}
