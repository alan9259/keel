package com.therecalibrationyears.keel.data.db

import androidx.room.Dao
import androidx.room.Query
import androidx.room.Upsert
import java.time.Instant

/** One table's rows of one account, as the server counts them (plan §5 step 6). */
data class RowCounts(val live: Int, val tombstones: Int)

/**
 * What sync reads and writes in her records (plan §10, P3b; `com.therecalibrationyears.keel.data.sync`).
 * One query per table and job, so Room checks every one: her rows waiting to go up, her counts, a
 * row by id whatever its state, writing a pulled row, marking a sent row synced only if she hasn't
 * changed it since (R8), and moving every row to her account when she signs in (R9, R14). Built-in
 * symptoms are reference data: they never move to her account or upload.
 */
@Dao
interface SyncDao {
    // user_profile
    @Query("SELECT * FROM user_profile WHERE ownerID = :owner AND syncStatusRaw = 'pendingUpload'")
    suspend fun pendingProfiles(owner: String): List<UserProfileEntity>

    @Query("SELECT COUNT(*) - COUNT(deletedAt) AS live, COUNT(deletedAt) AS tombstones FROM user_profile WHERE ownerID = :owner")
    suspend fun countProfiles(owner: String): RowCounts

    @Query("SELECT * FROM user_profile WHERE id = :id")
    suspend fun oneProfile(id: String): UserProfileEntity?

    @Upsert suspend fun putProfile(row: UserProfileEntity)

    @Query("UPDATE user_profile SET syncStatusRaw = 'synced', updatedAt = :kept WHERE id = :id AND updatedAt = :sent")
    suspend fun sentProfile(id: String, sent: Instant, kept: Instant): Int

    @Query("UPDATE user_profile SET ownerID = :account, syncStatusRaw = 'pendingUpload'")
    suspend fun adoptProfiles(account: String): Int

    // symptom
    @Query("SELECT * FROM symptom WHERE ownerID = :owner AND syncStatusRaw = 'pendingUpload'")
    suspend fun pendingSymptoms(owner: String): List<SymptomEntity>

    @Query("SELECT COUNT(*) - COUNT(deletedAt) AS live, COUNT(deletedAt) AS tombstones FROM symptom WHERE ownerID = :owner")
    suspend fun countSymptoms(owner: String): RowCounts

    @Query("SELECT * FROM symptom WHERE id = :id")
    suspend fun oneSymptom(id: String): SymptomEntity?

    @Upsert suspend fun putSymptom(row: SymptomEntity)

    @Query("UPDATE symptom SET syncStatusRaw = 'synced', updatedAt = :kept WHERE id = :id AND updatedAt = :sent")
    suspend fun sentSymptom(id: String, sent: Instant, kept: Instant): Int

    @Query("UPDATE symptom SET ownerID = :account, syncStatusRaw = 'pendingUpload' WHERE isCustom = 1")
    suspend fun adoptSymptoms(account: String): Int

    // symptom_choice
    @Query("SELECT * FROM symptom_choice WHERE ownerID = :owner AND syncStatusRaw = 'pendingUpload'")
    suspend fun pendingSymptomChoices(owner: String): List<SymptomChoiceEntity>

    @Query("SELECT COUNT(*) - COUNT(deletedAt) AS live, COUNT(deletedAt) AS tombstones FROM symptom_choice WHERE ownerID = :owner")
    suspend fun countSymptomChoices(owner: String): RowCounts

    @Query("SELECT * FROM symptom_choice WHERE id = :id")
    suspend fun oneSymptomChoice(id: String): SymptomChoiceEntity?

    @Upsert suspend fun putSymptomChoice(row: SymptomChoiceEntity)

    @Query("UPDATE symptom_choice SET syncStatusRaw = 'synced', updatedAt = :kept WHERE id = :id AND updatedAt = :sent")
    suspend fun sentSymptomChoice(id: String, sent: Instant, kept: Instant): Int

    @Query("UPDATE symptom_choice SET ownerID = :account, syncStatusRaw = 'pendingUpload'")
    suspend fun adoptSymptomChoices(account: String): Int

    // medication
    @Query("SELECT * FROM medication WHERE ownerID = :owner AND syncStatusRaw = 'pendingUpload'")
    suspend fun pendingMedications(owner: String): List<MedicationEntity>

    @Query("SELECT COUNT(*) - COUNT(deletedAt) AS live, COUNT(deletedAt) AS tombstones FROM medication WHERE ownerID = :owner")
    suspend fun countMedications(owner: String): RowCounts

    @Query("SELECT * FROM medication WHERE id = :id")
    suspend fun oneMedication(id: String): MedicationEntity?

    @Upsert suspend fun putMedication(row: MedicationEntity)

    @Query("UPDATE medication SET syncStatusRaw = 'synced', updatedAt = :kept WHERE id = :id AND updatedAt = :sent")
    suspend fun sentMedication(id: String, sent: Instant, kept: Instant): Int

    @Query("UPDATE medication SET ownerID = :account, syncStatusRaw = 'pendingUpload'")
    suspend fun adoptMedications(account: String): Int

    // check_in
    @Query("SELECT * FROM check_in WHERE ownerID = :owner AND syncStatusRaw = 'pendingUpload'")
    suspend fun pendingCheckIns(owner: String): List<CheckInEntity>

    @Query("SELECT COUNT(*) - COUNT(deletedAt) AS live, COUNT(deletedAt) AS tombstones FROM check_in WHERE ownerID = :owner")
    suspend fun countCheckIns(owner: String): RowCounts

    @Query("SELECT * FROM check_in WHERE id = :id")
    suspend fun oneCheckIn(id: String): CheckInEntity?

    @Upsert suspend fun putCheckIn(row: CheckInEntity)

    @Query("UPDATE check_in SET syncStatusRaw = 'synced', updatedAt = :kept WHERE id = :id AND updatedAt = :sent")
    suspend fun sentCheckIn(id: String, sent: Instant, kept: Instant): Int

    @Query("UPDATE check_in SET ownerID = :account, syncStatusRaw = 'pendingUpload'")
    suspend fun adoptCheckIns(account: String): Int

    // check_in_symptom
    @Query("SELECT * FROM check_in_symptom WHERE ownerID = :owner AND syncStatusRaw = 'pendingUpload'")
    suspend fun pendingCheckInSymptoms(owner: String): List<CheckInSymptomEntity>

    @Query("SELECT COUNT(*) - COUNT(deletedAt) AS live, COUNT(deletedAt) AS tombstones FROM check_in_symptom WHERE ownerID = :owner")
    suspend fun countCheckInSymptoms(owner: String): RowCounts

    @Query("SELECT * FROM check_in_symptom WHERE id = :id")
    suspend fun oneCheckInSymptom(id: String): CheckInSymptomEntity?

    @Upsert suspend fun putCheckInSymptom(row: CheckInSymptomEntity)

    @Query("UPDATE check_in_symptom SET syncStatusRaw = 'synced', updatedAt = :kept WHERE id = :id AND updatedAt = :sent")
    suspend fun sentCheckInSymptom(id: String, sent: Instant, kept: Instant): Int

    @Query("UPDATE check_in_symptom SET ownerID = :account, syncStatusRaw = 'pendingUpload'")
    suspend fun adoptCheckInSymptoms(account: String): Int

    // cycle_entry
    @Query("SELECT * FROM cycle_entry WHERE ownerID = :owner AND syncStatusRaw = 'pendingUpload'")
    suspend fun pendingCycleEntries(owner: String): List<CycleEntryEntity>

    @Query("SELECT COUNT(*) - COUNT(deletedAt) AS live, COUNT(deletedAt) AS tombstones FROM cycle_entry WHERE ownerID = :owner")
    suspend fun countCycleEntries(owner: String): RowCounts

    @Query("SELECT * FROM cycle_entry WHERE id = :id")
    suspend fun oneCycleEntry(id: String): CycleEntryEntity?

    @Upsert suspend fun putCycleEntry(row: CycleEntryEntity)

    @Query("UPDATE cycle_entry SET syncStatusRaw = 'synced', updatedAt = :kept WHERE id = :id AND updatedAt = :sent")
    suspend fun sentCycleEntry(id: String, sent: Instant, kept: Instant): Int

    @Query("UPDATE cycle_entry SET ownerID = :account, syncStatusRaw = 'pendingUpload'")
    suspend fun adoptCycleEntries(account: String): Int

    // medication_log
    @Query("SELECT * FROM medication_log WHERE ownerID = :owner AND syncStatusRaw = 'pendingUpload'")
    suspend fun pendingMedicationLogs(owner: String): List<MedicationLogEntity>

    @Query("SELECT COUNT(*) - COUNT(deletedAt) AS live, COUNT(deletedAt) AS tombstones FROM medication_log WHERE ownerID = :owner")
    suspend fun countMedicationLogs(owner: String): RowCounts

    @Query("SELECT * FROM medication_log WHERE id = :id")
    suspend fun oneMedicationLog(id: String): MedicationLogEntity?

    @Upsert suspend fun putMedicationLog(row: MedicationLogEntity)

    @Query("UPDATE medication_log SET syncStatusRaw = 'synced', updatedAt = :kept WHERE id = :id AND updatedAt = :sent")
    suspend fun sentMedicationLog(id: String, sent: Instant, kept: Instant): Int

    @Query("UPDATE medication_log SET ownerID = :account, syncStatusRaw = 'pendingUpload'")
    suspend fun adoptMedicationLogs(account: String): Int

    // activity_log
    @Query("SELECT * FROM activity_log WHERE ownerID = :owner AND syncStatusRaw = 'pendingUpload'")
    suspend fun pendingActivityLogs(owner: String): List<ActivityLogEntity>

    @Query("SELECT COUNT(*) - COUNT(deletedAt) AS live, COUNT(deletedAt) AS tombstones FROM activity_log WHERE ownerID = :owner")
    suspend fun countActivityLogs(owner: String): RowCounts

    @Query("SELECT * FROM activity_log WHERE id = :id")
    suspend fun oneActivityLog(id: String): ActivityLogEntity?

    @Upsert suspend fun putActivityLog(row: ActivityLogEntity)

    @Query("UPDATE activity_log SET syncStatusRaw = 'synced', updatedAt = :kept WHERE id = :id AND updatedAt = :sent")
    suspend fun sentActivityLog(id: String, sent: Instant, kept: Instant): Int

    @Query("UPDATE activity_log SET ownerID = :account, syncStatusRaw = 'pendingUpload'")
    suspend fun adoptActivityLogs(account: String): Int


    // Strays: rows a write gave this phone's local id while she was signing in (it read the owner
    // before her account was recorded and committed after the sign-in moved her rows). Each pass
    // moves them too, queued, with their times kept (R9).
    @Query("UPDATE user_profile SET ownerID = :account, syncStatusRaw = 'pendingUpload' WHERE ownerID != :account")
    suspend fun adoptStrayProfiles(account: String): Int
    @Query("UPDATE symptom SET ownerID = :account, syncStatusRaw = 'pendingUpload' WHERE ownerID != :account AND isCustom = 1")
    suspend fun adoptStraySymptoms(account: String): Int
    @Query("UPDATE symptom_choice SET ownerID = :account, syncStatusRaw = 'pendingUpload' WHERE ownerID != :account")
    suspend fun adoptStraySymptomChoices(account: String): Int
    @Query("UPDATE medication SET ownerID = :account, syncStatusRaw = 'pendingUpload' WHERE ownerID != :account")
    suspend fun adoptStrayMedications(account: String): Int
    @Query("UPDATE check_in SET ownerID = :account, syncStatusRaw = 'pendingUpload' WHERE ownerID != :account")
    suspend fun adoptStrayCheckIns(account: String): Int
    @Query("UPDATE check_in_symptom SET ownerID = :account, syncStatusRaw = 'pendingUpload' WHERE ownerID != :account")
    suspend fun adoptStrayCheckInSymptoms(account: String): Int
    @Query("UPDATE cycle_entry SET ownerID = :account, syncStatusRaw = 'pendingUpload' WHERE ownerID != :account")
    suspend fun adoptStrayCycleEntries(account: String): Int
    @Query("UPDATE medication_log SET ownerID = :account, syncStatusRaw = 'pendingUpload' WHERE ownerID != :account")
    suspend fun adoptStrayMedicationLogs(account: String): Int
    @Query("UPDATE activity_log SET ownerID = :account, syncStatusRaw = 'pendingUpload' WHERE ownerID != :account")
    suspend fun adoptStrayActivityLogs(account: String): Int

    /** Insights are worked out on this phone and never sync (R13), but carry one owner like every row. */
    @Query("UPDATE insight SET ownerID = :account")
    suspend fun adoptInsights(account: String): Int

    /** A built-in's row showing her pulled choice (reference data: synced, never uploaded). */
    @Query("UPDATE symptom SET categoryRaw = :categoryRaw, isArchived = :isArchived, updatedAt = :now, syncStatusRaw = 'synced' WHERE id = :id AND isCustom = 0")
    suspend fun showChoice(id: String, categoryRaw: String, isArchived: Boolean, now: Instant): Int
}
