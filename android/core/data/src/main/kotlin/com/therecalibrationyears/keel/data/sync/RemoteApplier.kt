package com.therecalibrationyears.keel.data.sync

import android.util.Log
import androidx.room.withTransaction
import com.therecalibrationyears.keel.data.db.ActivityLogEntity
import com.therecalibrationyears.keel.data.db.CheckInEntity
import com.therecalibrationyears.keel.data.db.CheckInSymptomEntity
import com.therecalibrationyears.keel.data.db.CycleEntryEntity
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.db.MedicationEntity
import com.therecalibrationyears.keel.data.db.MedicationLogEntity
import com.therecalibrationyears.keel.data.db.SymptomChoiceEntity
import com.therecalibrationyears.keel.data.db.SymptomEntity
import com.therecalibrationyears.keel.data.db.SyncDao
import com.therecalibrationyears.keel.data.db.UserProfileEntity
import com.therecalibrationyears.keel.domain.CycleEntryType
import com.therecalibrationyears.keel.domain.EnergyLevel
import com.therecalibrationyears.keel.domain.EntryDays
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.Mood
import com.therecalibrationyears.keel.domain.SymptomCatalog
import com.therecalibrationyears.keel.domain.SymptomCategory
import com.therecalibrationyears.keel.domain.SyncStatus
import com.therecalibrationyears.keel.domain.TreatmentKind
import com.therecalibrationyears.keel.sync.RecordType
import com.therecalibrationyears.keel.sync.RemoteRecord
import com.therecalibrationyears.keel.sync.SyncTables
import com.therecalibrationyears.keel.sync.SyncTime
import java.time.Instant
import java.time.LocalDate

/**
 * Applies pulled rows to her records (port of iOS `RemoteApplier`, plan §10): find or make each row
 * by id, link it to the rows it points at, and keep whichever copy changed last (last write wins on
 * `updatedAt`, to the millisecond, as the server decides it; at the same time the server's copy goes
 * in). A pulled tombstone marks her copy deleted and leaves its fields as they were; the server's
 * copy is empty.
 *
 * Every row of a call is read, weighed and written in one transaction, so an edit she makes at the
 * same moment is either in before the weighing (and wins if it's newer) or after it.
 */
class RemoteApplier(
    private val main: MainDatabase,
    private val clock: KeelClock,
    private val mode: Mode = Mode.Pull(),
) {
    sealed class Mode {
        /**
         * Rows from the server: they're synced once applied, and at the same time the server's copy
         * goes in. They're owned by [account] (the engine's, lower case, as the server writes it), or
         * by the row's owner when none is given.
         */
        data class Pull(val account: String? = null) : Mode()

        /**
         * Rows from a backup restored while she syncs (D11, S15; newest wins, owner 31 Dec 2026): only
         * a newer row changes hers, and what changes is hers to upload, under her account.
         */
        data class Restore(val account: String) : Mode()
    }

    data class Outcome(
        /** Rows that changed this phone's records. */
        val applied: Int = 0,
        /**
         * Rows whose link (a check-in, symptom or medicine) isn't on this phone: applied without it
         * where the link may be empty, else left out, and logged. The engines send a pass's rows from
         * one snapshot in upload order and pull parents after children, so a link's check-in or
         * medicine is always there; a symptom may not be (a built-in from a newer catalog).
         */
        val unlinked: Int = 0,
        /** A medicine or a dose changed, so reminders need scheduling again (S18). */
        val medicinesChanged: Boolean = false,
        /** Medicines deleted or stopped on another phone: their reminders go here too (S6). */
        val endedMedicines: Set<String> = emptySet(),
    )

    private val dao: SyncDao = main.sync()

    private var applied = 0
    private var unlinked = 0
    private var medicinesChanged = false
    private val ended = mutableSetOf<String>()

    /**
     * Applies in upload order, so a link's check-in, symptom or medicine is there first, in one
     * transaction with [alsoInTransaction] (the pull's cursors, which go in with the rows they cover).
     */
    suspend fun apply(records: List<RemoteRecord>, alsoInTransaction: suspend () -> Unit = {}): Outcome {
        val order = SyncTables.entries.map { it.name }
        val sorted = records.withIndex().sortedWith(
            compareBy({ order.indexOf(it.value.recordType).let { i -> if (i < 0) order.size else i } }, { it.index }),
        ).map { it.value }
        applied = 0; unlinked = 0; medicinesChanged = false; ended.clear()
        main.withTransaction {
            for (record in sorted) apply(record)
            alsoInTransaction()
        }
        return Outcome(applied, unlinked, medicinesChanged, ended.toSet())
    }

    private suspend fun apply(r: RemoteRecord) {
        val changed = when (r.recordType) {
            RecordType.PROFILE -> upsert(r, dao.oneProfile(r.id), ::makeProfile, ::fillProfile, ::envelopeProfile)?.let { dao.putProfile(it) }
            RecordType.CHECK_IN -> upsert(r, dao.oneCheckIn(r.id), ::makeCheckIn, ::fillCheckIn, ::envelopeCheckIn)?.let { dao.putCheckIn(it) }
            RecordType.SYMPTOM -> upsert(r, dao.oneSymptom(r.id), ::makeSymptom, ::fillSymptom, ::envelopeSymptom)?.let { dao.putSymptom(it) }
            RecordType.SYMPTOM_CHOICE -> applySymptomChoice(r)
            RecordType.CHECK_IN_SYMPTOM -> applyCheckInSymptom(r)
            RecordType.CYCLE_ENTRY -> upsert(r, dao.oneCycleEntry(r.id), ::makeCycleEntry, ::fillCycleEntry, ::envelopeCycleEntry)?.let { dao.putCycleEntry(it) }
            RecordType.MEDICATION -> upsert(r, dao.oneMedication(r.id), ::makeMedication, ::fillMedication, ::envelopeMedication)?.let { dao.putMedication(it) }
            RecordType.MEDICATION_LOG -> applyMedicationLog(r)
            RecordType.ACTIVITY_LOG -> upsert(r, dao.oneActivityLog(r.id), ::makeActivityLog, ::fillActivityLog, ::envelopeActivityLog)?.let { dao.putActivityLog(it) }
            else -> null
        } != null
        if (!changed) return
        applied += 1
        if (r.recordType == RecordType.MEDICATION || r.recordType == RecordType.MEDICATION_LOG) medicinesChanged = true
        if (r.recordType == RecordType.MEDICATION && (r.deletedAt != null || r.fields["is_active"]?.asBool == false)) ended += r.id
    }

    /** The envelope as this mode writes it: the record's times, and its owner and status. */
    private data class Envelope(val owner: String, val created: Instant, val updated: Instant, val deleted: Instant?, val status: String)

    /**
     * The row to write, unless hers is newer (the server's rule, so the phone keeps what the server
     * keeps; the same time is the server's copy) or, restoring, not older. [fill] writes every column
     * from the record, absent ones as null or their default; it doesn't run for a tombstone over a copy
     * she has, which keeps her fields ([envelope] only).
     */
    private fun <T> upsert(
        r: RemoteRecord,
        existing: T?,
        make: (RemoteRecord, Envelope) -> T,
        fill: (T, RemoteRecord, Envelope) -> T,
        envelope: (T, Envelope) -> T,
    ): T? {
        if (existing != null) {
            val incoming = SyncTime.milliseconds(r.updatedAt)
            val hers = SyncTime.milliseconds(updatedAtOf(existing))
            when (mode) {
                is Mode.Pull -> if (incoming < hers) return null
                is Mode.Restore -> if (incoming <= hers) return null
            }
        }
        val e = when (mode) {
            is Mode.Pull -> Envelope(mode.account ?: r.ownerID, r.createdAt, r.updatedAt, r.deletedAt, SyncStatus.SYNCED.raw)
            is Mode.Restore -> Envelope(mode.account, r.createdAt, r.updatedAt, r.deletedAt, SyncStatus.PENDING_UPLOAD.raw)
        }
        return when {
            existing == null -> make(r, e)
            r.deletedAt == null -> fill(existing, r, e)
            else -> envelope(existing, e)
        }
    }

    private fun updatedAtOf(row: Any?): Instant = when (row) {
        is UserProfileEntity -> row.updatedAt
        is CheckInEntity -> row.updatedAt
        is SymptomEntity -> row.updatedAt
        is SymptomChoiceEntity -> row.updatedAt
        is CheckInSymptomEntity -> row.updatedAt
        is CycleEntryEntity -> row.updatedAt
        is MedicationEntity -> row.updatedAt
        is MedicationLogEntity -> row.updatedAt
        is ActivityLogEntity -> row.updatedAt
        else -> Instant.EPOCH
    }

    private fun f(r: RemoteRecord, column: String) = r.fields[column]

    // Profile

    private fun makeProfile(r: RemoteRecord, e: Envelope) = fillProfile(
        UserProfileEntity(id = r.id, firstName = "", trackingStartDate = r.createdAt, ownerID = e.owner, createdAt = e.created, updatedAt = e.updated),
        r, e,
    )

    /** An Apple sign-in id carried from an iPhone backup isn't on the server: hers stays. */
    private fun fillProfile(p: UserProfileEntity, r: RemoteRecord, e: Envelope) = envelopeProfile(
        p.copy(
            firstName = f(r, "first_name")?.asString ?: "",
            lastName = f(r, "last_name")?.asString,
            birthYear = f(r, "birth_year")?.asInt,
            mobile = f(r, "mobile")?.asString,
            email = f(r, "email")?.asString,
            periodsNotApplicableReason = f(r, "periods_not_applicable_reason")?.asString,
            hysterectomyRaw = f(r, "hysterectomy_raw")?.asString,
            hysterectomyYear = f(r, "hysterectomy_year")?.asInt,
            pathwayRaw = f(r, "pathway_raw")?.asString,
            region = f(r, "region")?.asString,
            trackingStartDate = f(r, "tracking_start_date")?.asInstant ?: r.createdAt,
        ),
        e,
    )

    private fun envelopeProfile(p: UserProfileEntity, e: Envelope) =
        p.copy(ownerID = e.owner, createdAt = e.created, updatedAt = e.updated, deletedAt = e.deleted, syncStatusRaw = e.status)

    // Check-in

    private fun makeCheckIn(r: RemoteRecord, e: Envelope) = fillCheckIn(
        CheckInEntity(id = r.id, date = r.createdAt, moodRaw = Mood.OKAY.raw, ownerID = e.owner, createdAt = e.created, updatedAt = e.updated),
        r, e,
    )

    private fun fillCheckIn(c: CheckInEntity, r: RemoteRecord, e: Envelope) = envelopeCheckIn(
        c.copy(
            date = f(r, "date")?.asInstant ?: r.createdAt,
            // Kept as sent, so a mood a newer app added survives her editing it here.
            moodRaw = f(r, "mood_raw")?.asString ?: Mood.OKAY.raw,
            energy = f(r, "energy")?.asInt ?: EnergyLevel.NOT_RECORDED,
            notes = f(r, "notes")?.asString,
            alcoholCount = f(r, "alcohol_count")?.asInt,
        ),
        e,
    )

    private fun envelopeCheckIn(c: CheckInEntity, e: Envelope) =
        c.copy(ownerID = e.owner, createdAt = e.created, updatedAt = e.updated, deletedAt = e.deleted, syncStatusRaw = e.status)

    // Symptom (her own; built-ins never travel)

    private fun makeSymptom(r: RemoteRecord, e: Envelope) = fillSymptom(
        SymptomEntity(id = r.id, name = "", categoryRaw = SymptomCategory.BODY.raw, isCustom = true, ownerID = e.owner, createdAt = e.created, updatedAt = e.updated),
        r, e,
    )

    private fun fillSymptom(s: SymptomEntity, r: RemoteRecord, e: Envelope) = envelopeSymptom(
        s.copy(
            name = f(r, "name")?.asString ?: "",
            // Kept as sent, so a group she made survives the round trip.
            categoryRaw = f(r, "category_raw")?.asString ?: SymptomCategory.BODY.raw,
            isCustom = f(r, "is_custom")?.asBool ?: true,
            isArchived = f(r, "is_archived")?.asBool ?: false,
            isDefaultChip = f(r, "is_default_chip")?.asBool ?: false,
        ),
        e,
    )

    private fun envelopeSymptom(s: SymptomEntity, e: Envelope) =
        s.copy(ownerID = e.owner, createdAt = e.created, updatedAt = e.updated, deletedAt = e.deleted, syncStatusRaw = e.status)

    /** Her choice for a built-in, and the built-in's row, which shows it (`SymptomRepository`). */
    private suspend fun applySymptomChoice(r: RemoteRecord): Unit? {
        val choice = upsert(
            r, dao.oneSymptomChoice(r.id),
            make = { rec, e -> SymptomChoiceEntity(id = rec.id, ownerID = e.owner, createdAt = e.created, updatedAt = e.updated).let { fillChoice(it, rec, e) } },
            fill = ::fillChoice,
            envelope = ::envelopeChoice,
        ) ?: return null
        dao.putSymptomChoice(choice)
        val builtIn = dao.oneSymptom(r.id)?.takeIf { !it.isCustom } ?: return Unit
        val catalogGroup = SymptomCatalog.entry(builtIn.name)?.category?.raw ?: builtIn.categoryRaw
        val active = choice.deletedAt == null
        // Reference data: nothing of it uploads (`SymptomRepository`'s `reference`).
        dao.showChoice(
            builtIn.id, (if (active) choice.categoryRaw else null) ?: catalogGroup, active && choice.isHidden, clock.now(),
        )
        return Unit
    }

    private fun fillChoice(c: SymptomChoiceEntity, r: RemoteRecord, e: Envelope) = envelopeChoice(
        c.copy(categoryRaw = f(r, "category_raw")?.asString, isHidden = f(r, "is_hidden")?.asBool ?: false), e,
    )

    private fun envelopeChoice(c: SymptomChoiceEntity, e: Envelope) =
        c.copy(ownerID = e.owner, createdAt = e.created, updatedAt = e.updated, deletedAt = e.deleted, syncStatusRaw = e.status)

    // Check-in symptom (a link)

    /**
     * A link needs its check-in on this phone (the database won't hold one without it); its symptom
     * may be missing (a built-in from a newer catalog), and then it's applied without it.
     */
    private suspend fun applyCheckInSymptom(r: RemoteRecord): Unit? {
        val checkInId = f(r, "check_in_id")?.asUuid
        val symptomId = f(r, "symptom_id")?.asUuid
        val existing = dao.oneCheckInSymptom(r.id)
        val parent = checkInId?.let { dao.oneCheckIn(it)?.id } ?: existing?.checkInID?.takeIf { r.deletedAt != null }
        if (parent == null) {
            if (r.deletedAt == null) unlink(r)
            return null
        }
        val symptom = symptomId?.let { dao.oneSymptom(it)?.id }
        val row = upsert(
            r, existing,
            make = { rec, e ->
                CheckInSymptomEntity(id = rec.id, checkInID = parent, symptomID = symptom, ownerID = e.owner, createdAt = e.created, updatedAt = e.updated)
                    .let { fillLink(it, rec, e, parent, symptom) }
            },
            fill = { link, rec, e -> fillLink(link, rec, e, parent, symptom) },
            envelope = ::envelopeLink,
        ) ?: return null
        dao.putCheckInSymptom(row)
        if (r.deletedAt == null && symptomId != null && symptom == null) unlink(r)
        return Unit
    }

    private fun fillLink(link: CheckInSymptomEntity, r: RemoteRecord, e: Envelope, checkInId: String, symptomId: String?) = envelopeLink(
        link.copy(
            checkInID = checkInId,
            symptomID = symptomId,
            severity = f(r, "severity")?.asInt ?: 1,
            sourceRaw = f(r, "source_raw")?.asString ?: MANUAL,
        ),
        e,
    )

    private fun envelopeLink(c: CheckInSymptomEntity, e: Envelope) =
        c.copy(ownerID = e.owner, createdAt = e.created, updatedAt = e.updated, deletedAt = e.deleted, syncStatusRaw = e.status)

    private fun unlink(r: RemoteRecord) {
        unlinked += 1
        Log.w(TAG, "Pulled ${r.recordType} ${r.id} whose check-in, symptom or medicine isn't here.") // not-copy: log
    }

    // Per-day records: their day, and where it starts on this phone (plan P1e).

    /**
     * A dose's, activity's or period day's day and date: its day, starting where that day starts on
     * this phone. Without one, the day worked out from its date as for a record an earlier build wrote.
     */
    private fun dayAndDate(r: RemoteRecord): Pair<String, Instant> {
        val zone = clock.zone()
        val given = f(r, "day")?.asString?.let { runCatching { LocalDate.parse(it) }.getOrNull() }
        val day = given ?: EntryDays.dayOfEarlierRecord(f(r, "date")?.asInstant ?: r.createdAt, zone)
        return day.toString() to EntryDays.start(day, zone)
    }

    private fun makeCycleEntry(r: RemoteRecord, e: Envelope) = dayAndDate(r).let { (day, date) ->
        fillCycleEntry(
            CycleEntryEntity(id = r.id, date = date, day = day, typeRaw = CycleEntryType.FLOW.raw, ownerID = e.owner, createdAt = e.created, updatedAt = e.updated),
            r, e,
        )
    }

    private fun fillCycleEntry(c: CycleEntryEntity, r: RemoteRecord, e: Envelope): CycleEntryEntity {
        val (day, date) = dayAndDate(r)
        return envelopeCycleEntry(
            c.copy(
                day = day, date = date,
                typeRaw = f(r, "type_raw")?.asString ?: CycleEntryType.FLOW.raw,
                flowLevelRaw = f(r, "flow_level_raw")?.asString,
                sourceRaw = f(r, "source_raw")?.asString ?: MANUAL,
            ),
            e,
        )
    }

    private fun envelopeCycleEntry(c: CycleEntryEntity, e: Envelope) =
        c.copy(ownerID = e.owner, createdAt = e.created, updatedAt = e.updated, deletedAt = e.deleted, syncStatusRaw = e.status)

    // Medication

    private fun makeMedication(r: RemoteRecord, e: Envelope) = fillMedication(
        MedicationEntity(id = r.id, name = "", ownerID = e.owner, createdAt = e.created, updatedAt = e.updated), r, e,
    )

    private fun fillMedication(m: MedicationEntity, r: RemoteRecord, e: Envelope) = envelopeMedication(
        m.copy(
            name = f(r, "name")?.asString ?: "",
            dosage = f(r, "dosage")?.asString ?: "",
            doseAmount = f(r, "dose_amount")?.asDouble,
            doseUnitRaw = f(r, "dose_unit_raw")?.asString,
            timing = f(r, "timing")?.asString ?: "",
            methodRaw = f(r, "method_raw")?.asString,
            isActive = f(r, "is_active")?.asBool ?: true,
            isTracked = f(r, "is_tracked")?.asBool ?: true,
            autoLogDoses = f(r, "auto_log_doses")?.asBool ?: false,
            scheduleKindRaw = f(r, "schedule_kind_raw")?.asString,
            weekdaysMask = f(r, "weekdays_mask")?.asInt ?: 0,
            cycleLength = f(r, "cycle_length")?.asInt ?: 28,
            cyclePauseDays = f(r, "cycle_pause_days")?.asInt ?: 7,
            cycleAnchor = f(r, "cycle_anchor")?.asInstant,
            doseTimesJSON = f(r, "dose_times_json")?.asString,
            doseTime = f(r, "dose_time")?.asInstant,
            kindRaw = f(r, "kind_raw")?.asString ?: TreatmentKind.SUPPLEMENT.raw,
            catalogGroupID = f(r, "catalog_group_id")?.asString,
            frequencyRaw = f(r, "frequency_raw")?.asString,
            timeOfDayRaw = f(r, "time_of_day_raw")?.asString,
            date = f(r, "date")?.asInstant,
            doseChangedAt = f(r, "dose_changed_at")?.asInstant,
            stoppedAt = f(r, "stopped_at")?.asInstant,
            note = f(r, "note")?.asString,
            isOffLabel = f(r, "is_off_label")?.asBool ?: false,
            isCompounded = f(r, "is_compounded")?.asBool ?: false,
        ),
        e,
    )

    private fun envelopeMedication(m: MedicationEntity, e: Envelope) =
        m.copy(ownerID = e.owner, createdAt = e.created, updatedAt = e.updated, deletedAt = e.deleted, syncStatusRaw = e.status)

    // Medication log (a dose)

    /** A dose whose medicine isn't on this phone is applied without it, as iOS does. */
    private suspend fun applyMedicationLog(r: RemoteRecord): Unit? {
        val medicationId = f(r, "medication_id")?.asUuid
        val medicine = medicationId?.let { dao.oneMedication(it)?.id }
        val row = upsert(
            r, dao.oneMedicationLog(r.id),
            make = { rec, e ->
                val (day, date) = dayAndDate(rec)
                MedicationLogEntity(id = rec.id, date = date, day = day, taken = false, medicationID = medicine, ownerID = e.owner, createdAt = e.created, updatedAt = e.updated)
                    .let { fillLog(it, rec, e, medicine) }
            },
            fill = { log, rec, e -> fillLog(log, rec, e, medicine) },
            envelope = ::envelopeLog,
        ) ?: return null
        dao.putMedicationLog(row)
        if (r.deletedAt == null && medicationId != null && medicine == null) unlink(r)
        return Unit
    }

    private fun fillLog(log: MedicationLogEntity, r: RemoteRecord, e: Envelope, medicationId: String?): MedicationLogEntity {
        val (day, date) = dayAndDate(r)
        return envelopeLog(
            log.copy(day = day, date = date, slot = f(r, "slot")?.asString, taken = f(r, "taken")?.asBool ?: false, medicationID = medicationId),
            e,
        )
    }

    private fun envelopeLog(l: MedicationLogEntity, e: Envelope) =
        l.copy(ownerID = e.owner, createdAt = e.created, updatedAt = e.updated, deletedAt = e.deleted, syncStatusRaw = e.status)

    // Activity log

    private fun makeActivityLog(r: RemoteRecord, e: Envelope) = dayAndDate(r).let { (day, date) ->
        fillActivityLog(
            ActivityLogEntity(id = r.id, date = date, day = day, activityID = "", ownerID = e.owner, createdAt = e.created, updatedAt = e.updated),
            r, e,
        )
    }

    private fun fillActivityLog(a: ActivityLogEntity, r: RemoteRecord, e: Envelope): ActivityLogEntity {
        val (day, date) = dayAndDate(r)
        return envelopeActivityLog(
            a.copy(
                day = day, date = date,
                activityID = f(r, "activity_id")?.asString ?: "",
                amount = f(r, "amount")?.asDouble ?: 0.0,
                sourceRaw = f(r, "source_raw")?.asString ?: MANUAL,
            ),
            e,
        )
    }

    private fun envelopeActivityLog(a: ActivityLogEntity, e: Envelope) =
        a.copy(ownerID = e.owner, createdAt = e.created, updatedAt = e.updated, deletedAt = e.deleted, syncStatusRaw = e.status)

    private companion object {
        const val TAG = "KeelSync" // not-copy: log tag
        const val MANUAL = "manual"
    }
}
