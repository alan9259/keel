package com.therecalibrationyears.keel.data.db

import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Entity
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Transaction
import androidx.room.Upsert
import com.therecalibrationyears.keel.sync.HealthUploadQueue
import java.time.Instant
import kotlinx.coroutines.flow.Flow

/**
 * This phone's own state, kept apart from her profile (iOS `DeviceState`; plan R5, P1d): whether
 * she has finished onboarding here, and whether she connected Health Connect here. Both belong to
 * the phone, so a new phone signed in to her account still onboards and asks about Health Connect,
 * even once her profile syncs. It also holds where this phone is with sync (plan §10, P3b): the
 * mode, her account while she's signed in, how far each table's pull got, the last sync, and the
 * Health Connect backup switch with its deletion queue.
 *
 * Local only: no owner, never in a backup's records or sync. It lives in her database so it goes
 * with her data: uninstalling or "Delete all my data" removes it, and the next launch onboards
 * afresh. A restore leaves it as it is. There's one row, [ID].
 */
@Entity(tableName = "device_state")
data class DeviceStateEntity(
    @PrimaryKey val id: Int = ID,
    /** When she finished onboarding on this phone. */
    val onboardingCompletedAt: Instant? = null,
    /** She connected Health Connect on this phone (iOS `healthKitAuthorized`). */
    val healthConnected: Boolean = false,
    /** `SyncMode.raw`: local-only until she chooses to back up and sync (version 3, P3b). */
    @ColumnInfo(defaultValue = "localOnly")
    val syncModeRaw: String = "localOnly",
    /** Her account while she's signed in (Supabase's user id). */
    val accountID: String? = null,
    /** `SyncCursors.json`: the last `server_seq` applied, by table. */
    val syncCursorsJSON: String? = null,
    val lastSyncedAt: Instant? = null,
    /** She backs up her Health Connect imports from this phone (plan §6, S14). */
    @ColumnInfo(defaultValue = "0")
    val healthUploadOn: Boolean = false,
    /** `HealthUploadQueue.json`: health rows the server still has after this phone removed them. */
    val healthDeletionsJSON: String? = null,
    /**
     * She asked to stop syncing or delete her account, and the request may have reached the server
     * (P3c review). Set before the request goes; cleared once she has left sync. If the reply was
     * lost and her session can't be renewed afterwards, the account is gone and leaving is done.
     */
    val deletionRequestedAt: Instant? = null,
) {
    companion object {
        const val ID = 1
    }
}

@Dao
interface DeviceStateDao {
    @Query("SELECT * FROM device_state WHERE id = 1")
    suspend fun get(): DeviceStateEntity?

    @Query("SELECT * FROM device_state WHERE id = 1")
    fun observe(): Flow<DeviceStateEntity?>

    @Upsert
    suspend fun upsert(state: DeviceStateEntity)

    // Each write sets only its own fields: the sync engine and onboarding write this row at the same
    // time, and a whole-row copy from one would undo the other's change.

    /** The one row, made empty if it isn't there yet. */
    @Query("INSERT OR IGNORE INTO device_state (id, healthConnected, syncModeRaw, healthUploadOn) VALUES (1, 0, 'localOnly', 0)")
    suspend fun ensure()

    @Query("UPDATE device_state SET healthConnected = :connected WHERE id = 1")
    suspend fun updateHealthConnected(connected: Boolean)

    /** Keeps the first date. */
    @Query("UPDATE device_state SET onboardingCompletedAt = :at WHERE id = 1 AND onboardingCompletedAt IS NULL")
    suspend fun updateOnboardingCompletedAt(at: Instant)

    @Transaction
    suspend fun setHealthConnected(connected: Boolean) {
        ensure()
        updateHealthConnected(connected)
    }

    @Transaction
    suspend fun markOnboarded(at: Instant) {
        ensure()
        updateOnboardingCompletedAt(at)
    }

    // Sync (plan §10, P3b; written only by `SyncEngine`)

    @Query("UPDATE device_state SET syncModeRaw = :raw WHERE id = 1")
    suspend fun setSyncMode(raw: String)

    /** Signing in: her account, and the pull starts from the beginning. */
    @Query("UPDATE device_state SET accountID = :account, syncCursorsJSON = NULL, lastSyncedAt = NULL WHERE id = 1")
    suspend fun setAccount(account: String)

    @Query("UPDATE device_state SET syncCursorsJSON = :json WHERE id = 1")
    suspend fun setCursors(json: String?)

    @Query("UPDATE device_state SET lastSyncedAt = :at WHERE id = 1")
    suspend fun setLastSyncedAt(at: Instant)

    @Query("UPDATE device_state SET healthUploadOn = :on, healthDeletionsJSON = :queue WHERE id = 1")
    suspend fun setHealthUpload(on: Boolean, queue: String?)

    @Query("UPDATE device_state SET healthDeletionsJSON = :queue WHERE id = 1")
    suspend fun setHealthDeletions(queue: String?)

    /** Health rows this phone removed, queued for the server only while she backs them up (S14). Read and written together. */
    @Transaction
    suspend fun noteHealthRemovals(table: String, ids: List<String>) {
        val state = get() ?: return
        if (!state.healthUploadOn) return
        setHealthDeletions(HealthUploadQueue.of(state.healthDeletionsJSON).noting(table, ids).json)
    }

    /**
     * After a sync sent the queue's deletions: takes off what it sent, keeping anything queued since
     * (a removal while it was on its way, or her turning the backup off again).
     */
    @Transaction
    suspend fun healthDeletionsSent(deletedAll: Boolean, sent: Map<String, List<String>>) {
        val state = get() ?: return
        val queue = HealthUploadQueue.of(state.healthDeletionsJSON)
        val left = queue.ids.mapValues { (table, ids) -> ids - sent[table].orEmpty().toSet() }.filterValues { it.isNotEmpty() }
        // A deletion of every row sent this pass leaves nothing of hers there: nothing uploads before it ends.
        setHealthDeletions(HealthUploadQueue(deleteAll = queue.deleteAll && !deletedAll, ids = left).json)
    }

    @Query("UPDATE device_state SET deletionRequestedAt = :at WHERE id = 1")
    suspend fun setDeletionRequested(at: Instant)

    @Query("UPDATE device_state SET deletionRequestedAt = NULL WHERE id = 1")
    suspend fun clearDeletionRequested()

    /** Back to local-only: no account, no cursors, no Health Connect backup, no deletion pending. */
    @Query(
        "UPDATE device_state SET syncModeRaw = 'localOnly', accountID = NULL, syncCursorsJSON = NULL, lastSyncedAt = NULL, " + // not-copy: SQL
            "healthUploadOn = 0, healthDeletionsJSON = NULL, deletionRequestedAt = NULL WHERE id = 1", // not-copy: SQL
    )
    suspend fun leaveSync()
}
