package com.therecalibrationyears.keel.data.backup

import com.therecalibrationyears.keel.data.BuiltInSymptomIds
import com.therecalibrationyears.keel.data.DeviceContext
import com.therecalibrationyears.keel.data.NaturalKeyMerge
import com.therecalibrationyears.keel.data.SymptomChoices
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.db.RecordSnapshot
import com.therecalibrationyears.keel.data.db.SymptomChoiceEntity
import com.therecalibrationyears.keel.data.sync.RemoteApplier
import com.therecalibrationyears.keel.data.sync.toRemoteRecord
import com.therecalibrationyears.keel.domain.EntryDays
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.NaturalKeys
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** A backup made by a newer Keel, which this one can't read (the iOS message, verbatim). */
class UnsupportedBackupVersionException(val version: Int) :
    Exception("This backup was made by a newer version of Keel (format $version). Update the app to restore it.")

/**
 * Real local backup (port of iOS `BackupService`): every record to a portable JSON archive and
 * back, fully offline. The file is a faithful snapshot (ids, owner, timestamps, removed rows)
 * and a restore rebuilds the links (check-in symptoms, medicine logs), so a round trip loses
 * nothing.
 */
class BackupService(
    private val main: MainDatabase,
    private val health: HealthDatabase,
    private val clock: KeelClock,
    /** This phone's details, which the archive's profile carries ([ExportingPhone]); none in tests that don't care. */
    private val device: DeviceContext.Source? = null,
    /** The app's version (iOS writes `CFBundleShortVersionString`). */
    private val appVersion: () -> String,
) {
    /** What a restore brought back (iOS `BackupService.Summary`). */
    data class Summary(
        val checkIns: Int, val symptoms: Int, val cycleEntries: Int, val medications: Int, val medicationLogs: Int, val activityLogs: Int,
    )

    /** Snapshot everything into an archive. */
    suspend fun export(): KeelBackup = withContext(Dispatchers.IO) {
        val r = main.backup().snapshot()
        // What the profile carries about the phone is this phone's, now (plan R5).
        val d = device?.current()
        val phone = ExportingPhone(
            healthConnected = main.deviceState().get()?.healthConnected == true,
            localeID = d?.localeID, timeZoneID = d?.timeZoneID, appVersion = d?.appVersion, deviceModel = d?.deviceModel, osVersion = d?.osVersion,
        )
        KeelBackup(
            version = CURRENT_VERSION, exportedAt = clock.now().truncatedTo(ChronoUnit.SECONDS), appVersion = appVersion(),
            profiles = r.profiles, symptoms = r.symptoms, checkIns = r.checkIns, checkInSymptoms = r.checkInSymptoms,
            cycleEntries = r.cycleEntries, medications = r.medications, medicationLogs = r.medicationLogs,
            insights = r.insights, activityLogs = r.activityLogs, healthSamples = health.samples().all(), phone = phone,
        )
    }

    /** The archive as the `.keelbackup` file's bytes. */
    suspend fun exportData(): ByteArray = BackupCodec.encode(export()).toByteArray(Charsets.UTF_8)

    /** Read a file she chose; throws [BackupFormatException] if it isn't a Keel backup. */
    fun decode(data: ByteArray): KeelBackup = BackupCodec.decode(data.toString(Charsets.UTF_8), clock.zone(), clock.now())

    /**
     * Replace everything with the archive's contents. Refuses a newer format. This phone's own
     * state (`device_state`) isn't replaced or taken from the archive ([ExportingPhone]): a backup
     * made while connected must not switch reading on here, and she is restoring from inside the
     * app, so she stays onboarded.
     */
    suspend fun restore(backup: KeelBackup): Summary = withContext(Dispatchers.IO) {
        if (backup.version > CURRENT_VERSION) throw UnsupportedBackupVersionException(backup.version)
        val (records, choices) = prepare(backup)
        main.backup().replaceAll(records, choices)
        health.samples().deleteAll()
        health.samples().insertAll(backup.healthSamples)
        summary(backup)
    }

    /**
     * Restore while she syncs (D11, S15; port of iOS `BackupService.merge`): merge, never replace.
     * Each record in the archive is added if this phone doesn't have it, and replaces hers only if
     * it's newer (newest wins, owner 31 Dec 2026); nothing is deleted, here or on her other phones.
     * What changes is queued to upload under her [account].
     *
     * The archive is prepared exactly as a local-only restore prepares it (built-in ids, her chip
     * choices, each record's day and key), then its records are merged with the mapping a pull uses,
     * in one transaction. Health Connect imports in the archive aren't merged: Health Connect brings
     * them back.
     */
    suspend fun merge(backup: KeelBackup, account: String): Summary = withContext(Dispatchers.IO) {
        if (backup.version > CURRENT_VERSION) throw UnsupportedBackupVersionException(backup.version)
        val (r, choices) = prepare(backup)
        val all = r.profiles.map { it.toRemoteRecord() } +
            r.symptoms.filter { it.isCustom }.map { it.toRemoteRecord() } + // built-ins are each phone's own
            choices.map { it.toRemoteRecord() } + r.medications.map { it.toRemoteRecord() } +
            r.checkIns.map { it.toRemoteRecord() } + r.checkInSymptoms.map { it.toRemoteRecord() } +
            r.cycleEntries.map { it.toRemoteRecord() } + r.medicationLogs.map { it.toRemoteRecord() } +
            r.activityLogs.map { it.toRemoteRecord() }
        RemoteApplier(main, clock, RemoteApplier.Mode.Restore(account)).apply(all)
        summary(backup)
    }

    private fun summary(backup: KeelBackup) = Summary(
        checkIns = backup.checkIns.size, symptoms = backup.symptoms.size, cycleEntries = backup.cycleEntries.size,
        medications = backup.medications.size, medicationLogs = backup.medicationLogs.size, activityLogs = backup.activityLogs.size,
    )

    /** The archive's records as a restore writes them, and her chip choices. */
    private fun prepare(backup: KeelBackup): Pair<RecordSnapshot, List<SymptomChoiceEntity>> {
        // A backup from an earlier build, or from an iPhone, holds random built-in ids: give them
        // the ids every phone uses, with the check-ins still linked. Her chip choices come from the
        // rows (the backup carries how her chips look), owned as its records are (plan P1b).
        val ids = BuiltInSymptomIds.plan(backup.symptoms)
        val owner = (backup.profiles.firstOrNull { it.deletedAt == null } ?: backup.profiles.firstOrNull())?.ownerID.orEmpty()
        val choices = SymptomChoices.recorded(ids.symptoms, emptySet(), owner)
        val links = backup.checkInSymptoms.map { link -> ids.moved[link.symptomID]?.let { link.copy(symptomID = it) } ?: link }
        val checkInIds = backup.checkIns.map { it.id }.toSet()
        val symptomIds = ids.symptoms.map { it.id }.toSet()
        val medicationIds = backup.medications.map { it.id }.toSet()
        // Its doses, activities and period days keep the day the archive gives each, starting where
        // that day starts here (P1e); an archive from 1.0.x has no days, so each is given the day it
        // was logged for, from its date. Then each gets its key's id, one record per key (P1c).
        val zone = clock.zone()
        fun day(day: String, date: Instant) = EntryDays.dayOf(day, date, zone)
        val logs = NaturalKeyMerge.plan(
            // A log whose medicine isn't in the archive keeps its day, unlinked (and has no key).
            backup.medicationLogs.map { if (it.medicationID in medicationIds) it else it.copy(medicationID = null) }
                .map { val d = day(it.day, it.date); it.copy(day = d.toString(), date = EntryDays.start(d, zone)) },
            id = { it.id }, live = { it.deletedAt == null }, updatedAt = { it.updatedAt }, withId = { log, id -> log.copy(id = id) },
            key = { log -> log.medicationID?.let { NaturalKeys.medicationLogId(it, LocalDate.parse(log.day), log.slot) } },
        ).rows
        val activityLogs = NaturalKeyMerge.plan(
            backup.activityLogs.map { val d = day(it.day, it.date); it.copy(day = d.toString(), date = EntryDays.start(d, zone)) },
            id = { it.id }, live = { it.deletedAt == null }, updatedAt = { it.updatedAt }, withId = { log, id -> log.copy(id = id) },
            key = { NaturalKeys.activityLogId(it.activityID, LocalDate.parse(it.day)) },
        ).rows
        val cycleEntries = NaturalKeyMerge.plan(
            backup.cycleEntries.map { val d = day(it.day, it.date); it.copy(day = d.toString(), date = EntryDays.start(d, zone)) },
            id = { it.id }, live = { it.deletedAt == null }, updatedAt = { it.updatedAt }, withId = { e, id -> e.copy(id = id) },
            key = { NaturalKeys.cycleEntryId(it.typeRaw, LocalDate.parse(it.day)) },
        ).rows
        return RecordSnapshot(
                // Her profile on the id every phone gives it, one per account (P1d).
                profiles = NaturalKeyMerge.profiles(backup.profiles).rows,
                symptoms = ids.symptoms,
                checkIns = backup.checkIns,
                // A link whose check-in or symptom isn't in the archive is skipped.
                checkInSymptoms = links.filter { it.checkInID in checkInIds && it.symptomID in symptomIds },
                cycleEntries = cycleEntries,
                medications = backup.medications,
                medicationLogs = logs,
                insights = backup.insights,
                activityLogs = activityLogs,
            ) to choices
    }

    /** The file name she saves it as: `Keel-backup-2026-10-22-1045.keelbackup` (plan D17). */
    fun fileName(): String =
        "Keel-backup-" + LocalDateTime.ofInstant(clock.now(), clock.zone()).format(STAMP) + ".keelbackup" // not-copy: file name

    companion object {
        /** Bumped whenever the archive's shape changes; a restore refuses newer versions. */
        const val CURRENT_VERSION = 1
        private val STAMP = DateTimeFormatter.ofPattern("yyyy-MM-dd-HHmm")
    }
}
