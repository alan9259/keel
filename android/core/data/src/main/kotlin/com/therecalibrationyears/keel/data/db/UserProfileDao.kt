package com.therecalibrationyears.keel.data.db

import androidx.room.Dao
import androidx.room.Query
import androidx.room.Transaction
import androidx.room.Upsert
import kotlinx.coroutines.flow.Flow

@Dao
interface UserProfileDao {
    /** Her profile: normally the only one; if a restore brought several, the oldest wins. */
    @Query("SELECT * FROM user_profile WHERE deletedAt IS NULL ORDER BY createdAt LIMIT 1")
    suspend fun current(): UserProfileEntity?

    @Query("SELECT * FROM user_profile WHERE deletedAt IS NULL ORDER BY createdAt LIMIT 1")
    fun observeCurrent(): Flow<UserProfileEntity?>

    @Upsert
    suspend fun upsert(profile: UserProfileEntity)

    /** Every profile, removed ones included. */
    @Query("SELECT * FROM user_profile")
    suspend fun all(): List<UserProfileEntity>

    @Query("DELETE FROM user_profile WHERE id IN (:ids)")
    suspend fun deleteIds(ids: List<String>)

    @Upsert suspend fun upsertAll(profiles: List<UserProfileEntity>)

    /** A merge's result ([com.therecalibrationyears.keel.data.NaturalKeyMerge.profiles]) in one transaction. */
    @Transaction
    suspend fun renumber(deleted: List<String>, renumbered: List<UserProfileEntity>) {
        deleteIds(deleted)
        upsertAll(renumbered)
    }
}
