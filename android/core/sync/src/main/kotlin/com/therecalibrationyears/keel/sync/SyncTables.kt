package com.therecalibrationyears.keel.sync

/** The server tables (supabase/migrations), as [SyncTables] describes them (iOS `RecordType`). */
object RecordType {
    const val PROFILE = "profiles"
    const val CHECK_IN = "check_ins"
    const val SYMPTOM = "symptoms"
    const val SYMPTOM_CHOICE = "symptom_choices"
    const val CHECK_IN_SYMPTOM = "check_in_symptoms"
    const val CYCLE_ENTRY = "cycle_entries"
    const val MEDICATION = "medications"
    const val MEDICATION_LOG = "medication_logs"
    const val ACTIVITY_LOG = "activity_logs"
    const val HEALTH_SAMPLE = "health_samples"
    const val HEALTH_ACTIVITY_SAMPLE = "health_activity_samples"
    const val HEALTH_FLOW_SAMPLE = "health_flow_samples"
    // Insights are worked out on each phone: they don't sync (plan §3, R13).
}

/** How a column is stored on the server, which fixes how the phone writes and reads it ([SyncWire]). */
enum class SyncColumnType {
    TEXT,
    INT,
    DOUBLE,
    BOOL,
    /** `timestamptz(3)`: UTC to the millisecond. */
    TIMESTAMP,
    UUID,
    /** A `date` column: the day she logged it for, yyyy-MM-dd (plan P1e). */
    DAY,
}

data class SyncColumn(val name: String, val type: SyncColumnType)

/**
 * One server table the phone syncs with (plan §3, §10; port of iOS `SyncTable`). Every row has the
 * envelope (`id`, `owner_id`, `created_at`, `updated_at`; her entries also `deleted_at` and the
 * server's `server_seq`), then the table's own columns, which are the apps' field names in
 * snake_case. `SyncContractTests` holds these to `fixtures/sync/contract/`.
 */
data class SyncTable(val name: String, val kind: Kind, val columns: List<SyncColumn>) {
    enum class Kind {
        /** Her entries: tombstones, a change cursor, pulled by every phone. */
        ENTRIES,
        /** Apple Health or Health Connect imports: upload only, deleted outright, never pulled. */
        HEALTH,
    }

    fun type(column: String): SyncColumnType? = ENVELOPE[column] ?: columns.firstOrNull { it.name == column }?.type

    companion object {
        /** The envelope's columns and their types (`deleted_at` and `server_seq` are entries' only). */
        val ENVELOPE: Map<String, SyncColumnType> = mapOf(
            "id" to SyncColumnType.UUID, "owner_id" to SyncColumnType.UUID, "created_at" to SyncColumnType.TIMESTAMP,
            "updated_at" to SyncColumnType.TIMESTAMP, "deleted_at" to SyncColumnType.TIMESTAMP,
        )
    }
}

/** Every table's columns, from the migration (iOS `SyncTables`). */
object SyncTables {
    private fun c(name: String, type: SyncColumnType) = SyncColumn(name, type)
    private val TEXT = SyncColumnType.TEXT
    private val INT = SyncColumnType.INT
    private val DOUBLE = SyncColumnType.DOUBLE
    private val BOOL = SyncColumnType.BOOL
    private val TIMESTAMP = SyncColumnType.TIMESTAMP
    private val UUID = SyncColumnType.UUID
    private val DAY = SyncColumnType.DAY

    val profiles = SyncTable(RecordType.PROFILE, SyncTable.Kind.ENTRIES, listOf(
        c("first_name", TEXT), c("last_name", TEXT), c("birth_year", INT), c("mobile", TEXT), c("email", TEXT),
        c("periods_not_applicable_reason", TEXT), c("hysterectomy_raw", TEXT), c("hysterectomy_year", INT),
        c("pathway_raw", TEXT), c("region", TEXT), c("tracking_start_date", TIMESTAMP),
    ))
    val checkIns = SyncTable(RecordType.CHECK_IN, SyncTable.Kind.ENTRIES, listOf(
        c("date", TIMESTAMP), c("mood_raw", TEXT), c("energy", INT), c("notes", TEXT), c("alcohol_count", INT),
    ))
    val symptoms = SyncTable(RecordType.SYMPTOM, SyncTable.Kind.ENTRIES, listOf(
        c("name", TEXT), c("category_raw", TEXT), c("is_custom", BOOL), c("is_archived", BOOL), c("is_default_chip", BOOL),
    ))
    val symptomChoices = SyncTable(RecordType.SYMPTOM_CHOICE, SyncTable.Kind.ENTRIES, listOf(
        c("category_raw", TEXT), c("is_hidden", BOOL),
    ))
    val checkInSymptoms = SyncTable(RecordType.CHECK_IN_SYMPTOM, SyncTable.Kind.ENTRIES, listOf(
        c("check_in_id", UUID), c("symptom_id", UUID), c("severity", INT), c("source_raw", TEXT),
    ))
    val cycleEntries = SyncTable(RecordType.CYCLE_ENTRY, SyncTable.Kind.ENTRIES, listOf(
        c("date", TIMESTAMP), c("day", DAY), c("type_raw", TEXT), c("flow_level_raw", TEXT), c("source_raw", TEXT),
    ))
    val medications = SyncTable(RecordType.MEDICATION, SyncTable.Kind.ENTRIES, listOf(
        c("name", TEXT), c("dosage", TEXT), c("dose_amount", DOUBLE), c("dose_unit_raw", TEXT), c("timing", TEXT),
        c("method_raw", TEXT), c("is_active", BOOL), c("is_tracked", BOOL), c("auto_log_doses", BOOL),
        c("schedule_kind_raw", TEXT), c("weekdays_mask", INT), c("cycle_length", INT), c("cycle_pause_days", INT),
        c("cycle_anchor", TIMESTAMP), c("dose_times_json", TEXT), c("dose_time", TIMESTAMP), c("kind_raw", TEXT),
        c("catalog_group_id", TEXT), c("frequency_raw", TEXT), c("time_of_day_raw", TEXT), c("date", TIMESTAMP),
        c("dose_changed_at", TIMESTAMP), c("stopped_at", TIMESTAMP), c("note", TEXT), c("is_off_label", BOOL),
        c("is_compounded", BOOL),
    ))
    val medicationLogs = SyncTable(RecordType.MEDICATION_LOG, SyncTable.Kind.ENTRIES, listOf(
        c("date", TIMESTAMP), c("day", DAY), c("slot", TEXT), c("taken", BOOL), c("medication_id", UUID),
    ))
    val activityLogs = SyncTable(RecordType.ACTIVITY_LOG, SyncTable.Kind.ENTRIES, listOf(
        c("date", TIMESTAMP), c("day", DAY), c("activity_id", TEXT), c("amount", DOUBLE), c("source_raw", TEXT),
    ))

    val healthSamples = SyncTable(RecordType.HEALTH_SAMPLE, SyncTable.Kind.HEALTH, listOf(
        c("type_id", TEXT), c("day", DAY), c("value", DOUBLE), c("unit", TEXT), c("platform", TEXT),
    ))
    val healthActivitySamples = SyncTable(RecordType.HEALTH_ACTIVITY_SAMPLE, SyncTable.Kind.HEALTH, listOf(
        c("activity_id", TEXT), c("day", DAY), c("amount", DOUBLE), c("platform", TEXT),
    ))
    val healthFlowSamples = SyncTable(RecordType.HEALTH_FLOW_SAMPLE, SyncTable.Kind.HEALTH, listOf(
        c("day", DAY), c("flow_raw", TEXT), c("platform", TEXT),
    ))

    /**
     * Her entries in upload order (plan §5 step 4): a row goes up after the rows it points at, so
     * another phone never pulls a link before what it links.
     */
    val entries: List<SyncTable> = listOf(
        profiles, symptoms, symptomChoices, medications, checkIns, checkInSymptoms, cycleEntries, medicationLogs, activityLogs,
    )
    val health: List<SyncTable> = listOf(healthSamples, healthActivitySamples, healthFlowSamples)
    val all: List<SyncTable> = entries + health

    fun named(name: String): SyncTable? = all.firstOrNull { it.name == name }
}
