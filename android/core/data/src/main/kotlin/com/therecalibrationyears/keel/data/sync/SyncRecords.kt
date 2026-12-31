package com.therecalibrationyears.keel.data.sync

import com.therecalibrationyears.keel.data.db.ActivityLogEntity
import com.therecalibrationyears.keel.data.db.CheckInEntity
import com.therecalibrationyears.keel.data.db.CheckInSymptomEntity
import com.therecalibrationyears.keel.data.db.CycleEntryEntity
import com.therecalibrationyears.keel.data.db.HealthActivitySampleEntity
import com.therecalibrationyears.keel.data.db.HealthFlowSampleEntity
import com.therecalibrationyears.keel.data.db.HealthSampleEntity
import com.therecalibrationyears.keel.data.db.MedicationEntity
import com.therecalibrationyears.keel.data.db.MedicationLogEntity
import com.therecalibrationyears.keel.data.db.SymptomChoiceEntity
import com.therecalibrationyears.keel.data.db.SymptomEntity
import com.therecalibrationyears.keel.data.db.UserProfileEntity
import com.therecalibrationyears.keel.domain.NaturalKeys
import com.therecalibrationyears.keel.sync.RecordType
import com.therecalibrationyears.keel.sync.RemoteRecord
import com.therecalibrationyears.keel.sync.RemoteValue
import java.time.Instant

/**
 * Her records as the server's rows (port of iOS `RemoteMappable`, plan §10): each gives its table's
 * own columns by their server names, leaving out a column with no value; [com.therecalibrationyears.keel.sync.SyncWire]
 * sends every column of the table, null where the record has nothing.
 */
private fun fields(vararg pairs: Pair<String, RemoteValue?>): Map<String, RemoteValue> =
    pairs.mapNotNull { (k, v) -> v?.let { k to it } }.toMap()

private fun record(
    table: String, id: String, owner: String, created: Instant, updated: Instant, deleted: Instant?, fields: Map<String, RemoteValue>,
) = RemoteRecord(table, id, owner, created, updated, deleted, fields)

/**
 * Her profile only. This phone's Health Connect connection and onboarding are `device_state`, and
 * an old Apple sign-in id carried from an iPhone backup isn't kept on the server (P2).
 */
fun UserProfileEntity.toRemoteRecord() = record(
    RecordType.PROFILE, id, ownerID, createdAt, updatedAt, deletedAt,
    fields(
        "first_name" to RemoteValue.of(firstName), "tracking_start_date" to RemoteValue.of(trackingStartDate),
        "last_name" to RemoteValue.of(lastName), "birth_year" to RemoteValue.of(birthYear), "mobile" to RemoteValue.of(mobile),
        "email" to RemoteValue.of(email), "periods_not_applicable_reason" to RemoteValue.of(periodsNotApplicableReason),
        "hysterectomy_raw" to RemoteValue.of(hysterectomyRaw), "hysterectomy_year" to RemoteValue.of(hysterectomyYear),
        "pathway_raw" to RemoteValue.of(pathwayRaw), "region" to RemoteValue.of(region),
    ),
)

fun CheckInEntity.toRemoteRecord() = record(
    RecordType.CHECK_IN, id, ownerID, createdAt, updatedAt, deletedAt,
    fields(
        "date" to RemoteValue.of(date), "mood_raw" to RemoteValue.of(moodRaw), "energy" to RemoteValue.of(energy),
        "notes" to RemoteValue.of(notes), "alcohol_count" to RemoteValue.of(alcoholCount),
    ),
)

fun SymptomEntity.toRemoteRecord() = record(
    RecordType.SYMPTOM, id, ownerID, createdAt, updatedAt, deletedAt,
    fields(
        "name" to RemoteValue.of(name), "category_raw" to RemoteValue.of(categoryRaw), "is_custom" to RemoteValue.of(isCustom),
        "is_archived" to RemoteValue.of(isArchived), "is_default_chip" to RemoteValue.of(isDefaultChip),
    ),
)

fun SymptomChoiceEntity.toRemoteRecord() = record(
    RecordType.SYMPTOM_CHOICE, id, ownerID, createdAt, updatedAt, deletedAt,
    fields("is_hidden" to RemoteValue.of(isHidden), "category_raw" to RemoteValue.of(categoryRaw)),
)

fun CheckInSymptomEntity.toRemoteRecord() = record(
    RecordType.CHECK_IN_SYMPTOM, id, ownerID, createdAt, updatedAt, deletedAt,
    fields(
        "severity" to RemoteValue.of(severity), "source_raw" to RemoteValue.of(sourceRaw),
        "check_in_id" to RemoteValue.uuid(checkInID), "symptom_id" to RemoteValue.uuid(symptomID),
    ),
)

fun CycleEntryEntity.toRemoteRecord() = record(
    RecordType.CYCLE_ENTRY, id, ownerID, createdAt, updatedAt, deletedAt,
    fields(
        "date" to RemoteValue.of(date), "day" to RemoteValue.of(day), "type_raw" to RemoteValue.of(typeRaw),
        "source_raw" to RemoteValue.of(sourceRaw), "flow_level_raw" to RemoteValue.of(flowLevelRaw),
    ),
)

fun MedicationEntity.toRemoteRecord() = record(
    RecordType.MEDICATION, id, ownerID, createdAt, updatedAt, deletedAt,
    fields(
        "name" to RemoteValue.of(name), "dosage" to RemoteValue.of(dosage), "timing" to RemoteValue.of(timing),
        "is_active" to RemoteValue.of(isActive), "is_tracked" to RemoteValue.of(isTracked),
        "auto_log_doses" to RemoteValue.of(autoLogDoses), "weekdays_mask" to RemoteValue.of(weekdaysMask),
        "cycle_length" to RemoteValue.of(cycleLength), "cycle_pause_days" to RemoteValue.of(cyclePauseDays),
        "kind_raw" to RemoteValue.of(kindRaw), "is_off_label" to RemoteValue.of(isOffLabel),
        "is_compounded" to RemoteValue.of(isCompounded), "dose_amount" to RemoteValue.of(doseAmount),
        "dose_unit_raw" to RemoteValue.of(doseUnitRaw), "method_raw" to RemoteValue.of(methodRaw),
        "schedule_kind_raw" to RemoteValue.of(scheduleKindRaw), "cycle_anchor" to RemoteValue.of(cycleAnchor),
        "dose_times_json" to RemoteValue.of(doseTimesJSON), "dose_time" to RemoteValue.of(doseTime),
        "catalog_group_id" to RemoteValue.of(catalogGroupID), "frequency_raw" to RemoteValue.of(frequencyRaw),
        "time_of_day_raw" to RemoteValue.of(timeOfDayRaw), "date" to RemoteValue.of(date),
        "dose_changed_at" to RemoteValue.of(doseChangedAt), "stopped_at" to RemoteValue.of(stoppedAt),
        "note" to RemoteValue.of(note),
    ),
)

fun MedicationLogEntity.toRemoteRecord() = record(
    RecordType.MEDICATION_LOG, id, ownerID, createdAt, updatedAt, deletedAt,
    fields(
        "date" to RemoteValue.of(date), "day" to RemoteValue.of(day), "taken" to RemoteValue.of(taken),
        "slot" to RemoteValue.of(slot), "medication_id" to RemoteValue.uuid(medicationID),
    ),
)

fun ActivityLogEntity.toRemoteRecord() = record(
    RecordType.ACTIVITY_LOG, id, ownerID, createdAt, updatedAt, deletedAt,
    fields(
        "date" to RemoteValue.of(date), "day" to RemoteValue.of(day), "activity_id" to RemoteValue.of(activityID),
        "amount" to RemoteValue.of(amount), "source_raw" to RemoteValue.of(sourceRaw),
    ),
)

// Health Connect imports (plan §3, D2): their own tables, no tombstone column, never pulled.

fun HealthSampleEntity.toHealthRecord() = record(
    RecordType.HEALTH_SAMPLE, id, ownerID, createdAt, updatedAt, null,
    fields(
        "type_id" to RemoteValue.of(typeID), "day" to RemoteValue.of(dayKey), "value" to RemoteValue.of(value),
        "unit" to RemoteValue.of(unit), "platform" to RemoteValue.of(NaturalKeys.HEALTH_CONNECT_PLATFORM),
    ),
)

fun HealthActivitySampleEntity.toHealthRecord() = record(
    RecordType.HEALTH_ACTIVITY_SAMPLE, id, ownerID, createdAt, updatedAt, null,
    fields(
        "activity_id" to RemoteValue.of(activityID), "day" to RemoteValue.of(dayKey), "amount" to RemoteValue.of(amount),
        "platform" to RemoteValue.of(NaturalKeys.HEALTH_CONNECT_PLATFORM),
    ),
)

fun HealthFlowSampleEntity.toHealthRecord() = record(
    RecordType.HEALTH_FLOW_SAMPLE, id, ownerID, createdAt, updatedAt, null,
    fields(
        "day" to RemoteValue.of(dayKey), "flow_raw" to RemoteValue.of(flowRaw),
        "platform" to RemoteValue.of(NaturalKeys.HEALTH_CONNECT_PLATFORM),
    ),
)
