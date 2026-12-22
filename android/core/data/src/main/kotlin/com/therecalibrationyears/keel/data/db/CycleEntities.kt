package com.therecalibrationyears.keel.data.db

import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Transaction
import androidx.room.Upsert
import com.therecalibrationyears.keel.domain.CycleDay
import com.therecalibrationyears.keel.domain.CycleEntryType
import com.therecalibrationyears.keel.domain.FlowLevel
import com.therecalibrationyears.keel.domain.SyncStatus
import java.time.Instant
import kotlinx.coroutines.flow.Flow

/**
 * Port of iOS `CycleEntry` (Keel/Models/CycleEntry.swift): a period day she logged. Only her
 * own entries live here; imported period days go in the separate health store (M7), so no
 * estimate ever reads them.
 */
@Entity(tableName = "cycle_entry", indices = [Index("date")])
data class CycleEntryEntity(
    @PrimaryKey val id: String,
    /** Start of the local day, on this phone. */
    val date: Instant,
    /**
     * The day it's for, yyyy-MM-dd: the date she logged it for, which it keeps on every phone and
     * in every time zone (iOS `day`; plan P1e, R6). [date] is where that day starts on this phone,
     * moved when the phone's time zone changes ([EntryDaysDao]). Empty only until the launch step
     * fills it in for a row an earlier build wrote.
     */
    @ColumnInfo(defaultValue = "")
    val day: String,
    val typeRaw: String,
    /** How heavy; null (a legacy period day) reads as a plain period (`unspecified`). */
    val flowLevelRaw: String? = null,
    /** "manual" or "healthKit" (raw values kept identical to iOS). */
    val sourceRaw: String = "manual",
    val ownerID: String,
    val createdAt: Instant,
    val updatedAt: Instant,
    val deletedAt: Instant? = null,
    val syncStatusRaw: String = SyncStatus.PENDING_UPLOAD.raw,
) {
    val type: CycleEntryType get() = CycleEntryType.fromRaw(typeRaw)
    val flowLevel: FlowLevel get() = FlowLevel.fromRaw(flowLevelRaw)
    val cycleDay: CycleDay get() = CycleDay(type, flowLevel)
}

@Dao
interface CycleDao {
    @Query("SELECT * FROM cycle_entry WHERE deletedAt IS NULL ORDER BY date")
    fun observeLive(): Flow<List<CycleEntryEntity>>

    /** Live entries with `start <= date < end`, oldest first. */
    @Query("SELECT * FROM cycle_entry WHERE deletedAt IS NULL AND date >= :start AND date < :end ORDER BY date")
    suspend fun liveBetween(start: Instant, end: Instant): List<CycleEntryEntity>

    @Upsert suspend fun upsert(entry: CycleEntryEntity)

    /** Every entry, removed ones included. */
    @Query("SELECT * FROM cycle_entry")
    suspend fun all(): List<CycleEntryEntity>

    /** The entry with [id], whatever its state (plan P1c). */
    @Query("SELECT * FROM cycle_entry WHERE id = :id")
    suspend fun byId(id: String): CycleEntryEntity?

    @Query("DELETE FROM cycle_entry WHERE id IN (:ids)")
    suspend fun deleteIds(ids: List<String>)

    @Upsert suspend fun upsertAll(entries: List<CycleEntryEntity>)

    /** A merge's result ([com.therecalibrationyears.keel.data.NaturalKeyMerge]) in one transaction. */
    @Transaction
    suspend fun renumber(deleted: List<String>, renumbered: List<CycleEntryEntity>) {
        deleteIds(deleted)
        upsertAll(renumbered)
    }
}
