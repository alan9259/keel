package com.therecalibrationyears.keel.data.db

import androidx.room.Dao
import androidx.room.Delete
import androidx.room.Query
import androidx.room.Transaction
import androidx.room.Upsert
import java.time.Instant
import kotlinx.coroutines.flow.Flow

@Dao
interface CheckInDao {
    @Query("SELECT * FROM check_in WHERE deletedAt IS NULL ORDER BY date DESC")
    fun observeLive(): Flow<List<CheckInEntity>>

    /** Live links whose catalog symptom still exists (iOS `loggedSymptoms`). */
    @Query(
        "SELECT l.id AS linkId, l.checkInID AS checkInID, s.name AS name, l.severity AS severity " +
            "FROM check_in_symptom l JOIN symptom s ON s.id = l.symptomID " +
            "WHERE l.deletedAt IS NULL ORDER BY l.createdAt",
    )
    fun observeLoggedSymptoms(): Flow<List<LoggedSymptom>>

    /** Every live check-in, oldest first (the GP summary reads her whole record). */
    @Query("SELECT * FROM check_in WHERE deletedAt IS NULL ORDER BY date")
    suspend fun live(): List<CheckInEntity>

    /** Live links with their catalog symptom's name and whether it's her own (GP summary). */
    @Query(
        "SELECT l.checkInID AS checkInID, s.name AS name, s.isCustom AS isCustom, l.severity AS severity " +
            "FROM check_in_symptom l JOIN symptom s ON s.id = l.symptomID WHERE l.deletedAt IS NULL",
    )
    suspend fun liveSymptomLogs(): List<SymptomLog>

    /** When each live check-in was made, from [since] on (the pattern engine's window). */
    @Query("SELECT date FROM check_in WHERE deletedAt IS NULL AND date >= :since")
    suspend fun liveDatesSince(since: Instant): List<Instant>

    @Upsert suspend fun upsert(checkIn: CheckInEntity)
    @Upsert suspend fun upsertLink(link: CheckInSymptomEntity)

    @Query("SELECT * FROM check_in WHERE id = :id AND deletedAt IS NULL")
    suspend fun byId(id: String): CheckInEntity?

    @Query("SELECT * FROM check_in_symptom WHERE checkInID = :checkInId AND deletedAt IS NULL")
    suspend fun liveLinks(checkInId: String): List<CheckInSymptomEntity>

    /** How many check-ins each symptom is on (live links only), for the quick chips. */
    @Query("SELECT symptomID AS symptomId, COUNT(*) AS uses FROM check_in_symptom WHERE deletedAt IS NULL AND symptomID IS NOT NULL GROUP BY symptomID")
    suspend fun usageCounts(): List<SymptomUse>
}

data class SymptomUse(val symptomId: String, val uses: Int)

@Dao
interface SymptomDao {
    @Query("SELECT * FROM symptom WHERE deletedAt IS NULL ORDER BY createdAt")
    suspend fun allLive(): List<SymptomEntity>

    /** Every row, archived and deleted included (the catalog reconcile needs them all). */
    @Query("SELECT * FROM symptom")
    suspend fun all(): List<SymptomEntity>

    @Query("SELECT COUNT(*) FROM symptom")
    suspend fun count(): Int

    @Query("SELECT * FROM symptom WHERE deletedAt IS NULL AND isArchived = 0 ORDER BY name")
    fun observeActive(): Flow<List<SymptomEntity>>

    @Upsert suspend fun upsert(symptom: SymptomEntity)
    /** One transaction, so readers see all of the rows or none of them. */
    @Upsert suspend fun upsertAll(symptoms: List<SymptomEntity>)

    /** Her choices for built-ins (`SymptomChoiceEntity`), removed ones included. */
    @Query("SELECT * FROM symptom_choice")
    suspend fun choices(): List<SymptomChoiceEntity>

    @Upsert suspend fun upsertChoice(choice: SymptomChoiceEntity)
    @Upsert suspend fun upsertChoices(choices: List<SymptomChoiceEntity>)

    /** A built-in's row and her choice for it, written together. */
    @Transaction
    suspend fun choose(symptom: SymptomEntity, choice: SymptomChoiceEntity) {
        upsert(symptom)
        upsertChoice(choice)
    }

    @Query("UPDATE check_in_symptom SET symptomID = :to WHERE symptomID = :from")
    suspend fun moveLinks(from: String, to: String)

    @Query("DELETE FROM symptom WHERE id = :id")
    suspend fun delete(id: String)

    /**
     * Built-ins onto new ids (`BuiltInSymptomIds`), in one transaction: the rows under their new
     * ids first, then every link moved from each old id ([moved]), then the old rows removed, so no
     * link is ever cleared.
     */
    @Transaction
    suspend fun renumber(renumbered: List<SymptomEntity>, moved: Map<String, String>) {
        upsertAll(renumbered)
        moved.forEach { (from, to) -> moveLinks(from, to) }
        moved.keys.forEach { delete(it) }
    }
}

@Dao
interface MedicationDao {
    @Query("SELECT * FROM medication WHERE deletedAt IS NULL AND isActive = 1 ORDER BY createdAt")
    fun observeActive(): Flow<List<MedicationEntity>>

    @Query("SELECT * FROM medication WHERE deletedAt IS NULL AND isActive = 0 ORDER BY createdAt")
    fun observeStopped(): Flow<List<MedicationEntity>>

    @Query("SELECT * FROM medication WHERE deletedAt IS NULL AND isActive = 1 ORDER BY createdAt")
    suspend fun active(): List<MedicationEntity>

    @Query("SELECT * FROM medication WHERE deletedAt IS NULL AND isActive = 0 ORDER BY createdAt")
    suspend fun stopped(): List<MedicationEntity>

    @Query("SELECT * FROM medication WHERE deletedAt IS NULL ORDER BY createdAt")
    suspend fun live(): List<MedicationEntity>

    @Query("SELECT * FROM medication WHERE id = :id")
    suspend fun byId(id: String): MedicationEntity?

    @Query("SELECT * FROM medication_log WHERE deletedAt IS NULL")
    fun observeLiveLogs(): Flow<List<MedicationLogEntity>>

    @Query(
        "SELECT * FROM medication_log WHERE deletedAt IS NULL AND medicationID = :medicationId " +
            "AND date >= :start AND date < :end",
    )
    suspend fun liveLogsBetween(medicationId: String, start: Instant, end: Instant): List<MedicationLogEntity>

    @Upsert suspend fun upsert(medication: MedicationEntity)
    @Upsert suspend fun upsertLog(log: MedicationLogEntity)

    /** Every dose, removed ones included. */
    @Query("SELECT * FROM medication_log")
    suspend fun allLogs(): List<MedicationLogEntity>

    /** The dose with [id], whatever its state (plan P1c). */
    @Query("SELECT * FROM medication_log WHERE id = :id")
    suspend fun logById(id: String): MedicationLogEntity?

    @Query("DELETE FROM medication_log WHERE id IN (:ids)")
    suspend fun deleteLogs(ids: List<String>)

    @Upsert suspend fun upsertLogs(logs: List<MedicationLogEntity>)

    /** A merge's result ([com.therecalibrationyears.keel.data.NaturalKeyMerge]) in one transaction. */
    @Transaction
    suspend fun renumberLogs(deleted: List<String>, renumbered: List<MedicationLogEntity>) {
        deleteLogs(deleted)
        upsertLogs(renumbered)
    }
}

@Dao
interface ActivityLogDao {
    @Query("SELECT * FROM activity_log WHERE deletedAt IS NULL AND activityID = :activityId")
    fun observeLive(activityId: String): Flow<List<ActivityLogEntity>>

    @Query("SELECT * FROM activity_log WHERE deletedAt IS NULL AND activityID = :activityId AND date = :day LIMIT 1")
    suspend fun liveOn(activityId: String, day: Instant): ActivityLogEntity?

    /** Every live row, any activity (the Activities screen). */
    @Query("SELECT * FROM activity_log WHERE deletedAt IS NULL")
    fun observeAllLive(): Flow<List<ActivityLogEntity>>

    @Query("SELECT * FROM activity_log WHERE activityID = :activityId")
    suspend fun allFor(activityId: String): List<ActivityLogEntity>

    @Upsert suspend fun upsert(log: ActivityLogEntity)

    @Delete suspend fun delete(log: ActivityLogEntity)

    /** Every entry, removed ones included. */
    @Query("SELECT * FROM activity_log")
    suspend fun all(): List<ActivityLogEntity>

    /** The entry with [id], whatever its state (plan P1c). */
    @Query("SELECT * FROM activity_log WHERE id = :id")
    suspend fun byId(id: String): ActivityLogEntity?

    @Query("DELETE FROM activity_log WHERE id IN (:ids)")
    suspend fun deleteIds(ids: List<String>)

    @Upsert suspend fun upsertAll(logs: List<ActivityLogEntity>)

    /** A merge's result ([com.therecalibrationyears.keel.data.NaturalKeyMerge]) in one transaction. */
    @Transaction
    suspend fun renumber(deleted: List<String>, renumbered: List<ActivityLogEntity>) {
        deleteIds(deleted)
        upsertAll(renumbered)
    }
}
