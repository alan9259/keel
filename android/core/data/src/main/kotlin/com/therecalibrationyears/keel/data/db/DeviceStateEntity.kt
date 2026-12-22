package com.therecalibrationyears.keel.data.db

import androidx.room.Dao
import androidx.room.Entity
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Upsert
import java.time.Instant
import kotlinx.coroutines.flow.Flow

/**
 * This phone's own state, kept apart from her profile (iOS `DeviceState`; plan R5, P1d): whether
 * she has finished onboarding here, and whether she connected Health Connect here. Both belong to
 * the phone, so a new phone signed in to her account still onboards and asks about Health Connect,
 * even once her profile syncs. Later this holds the sync mode and cursors too (plan §10).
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
}
