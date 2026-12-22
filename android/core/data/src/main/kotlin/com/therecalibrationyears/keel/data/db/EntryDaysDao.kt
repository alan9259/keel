package com.therecalibrationyears.keel.data.db

import androidx.room.Dao
import androidx.room.Query
import androidx.room.Transaction
import com.therecalibrationyears.keel.domain.EntryDays
import java.time.Instant
import java.time.ZoneId

/** A dose's, activity's or period day's day and where it sits on this phone. */
data class EntryPlacement(val id: String, val day: String, val date: Instant)

/**
 * Keeps every dose, activity and period day on its day where the phone is (iOS
 * `EntryDays.keepOnTheirDays`; plan P1e, R6): gives each row its day (one an earlier build wrote
 * gets the day it was logged for, [EntryDays.dayOfEarlierRecord]) and puts its date at the start
 * of that day in [ZoneId].
 * Runs at launch, after a restore, and when the phone's time zone changes. Neither `updatedAt` nor
 * the sync status changes: the date is this phone's, and her day is unchanged.
 */
@Dao
abstract class EntryDaysDao {
    @Query("SELECT id, day, date FROM medication_log")
    abstract suspend fun medicationLogs(): List<EntryPlacement>

    @Query("SELECT id, day, date FROM activity_log")
    abstract suspend fun activityLogs(): List<EntryPlacement>

    @Query("SELECT id, day, date FROM cycle_entry")
    abstract suspend fun cycleEntries(): List<EntryPlacement>

    @Query("UPDATE medication_log SET day = :day, date = :date WHERE id = :id")
    abstract suspend fun placeMedicationLog(id: String, day: String, date: Instant)

    @Query("UPDATE activity_log SET day = :day, date = :date WHERE id = :id")
    abstract suspend fun placeActivityLog(id: String, day: String, date: Instant)

    @Query("UPDATE cycle_entry SET day = :day, date = :date WHERE id = :id")
    abstract suspend fun placeCycleEntry(id: String, day: String, date: Instant)

    /** Returns whether anything changed. */
    @Transaction
    open suspend fun keepOnTheirDays(zone: ZoneId): Boolean {
        var changed = false
        suspend fun keep(rows: List<EntryPlacement>, place: suspend (String, String, Instant) -> Unit) {
            for (row in rows) {
                val (day, date) = EntryDays.placed(row.day, row.date, zone) ?: continue
                place(row.id, day, date)
                changed = true
            }
        }
        keep(medicationLogs(), ::placeMedicationLog)
        keep(activityLogs(), ::placeActivityLog)
        keep(cycleEntries(), ::placeCycleEntry)
        return changed
    }
}
