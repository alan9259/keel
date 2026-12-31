package com.therecalibrationyears.keel.data.sync

import com.therecalibrationyears.keel.data.db.HealthActivitySampleEntity
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.HealthFlowSampleEntity
import com.therecalibrationyears.keel.data.db.HealthSampleEntity
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.domain.NaturalKeys
import com.therecalibrationyears.keel.sync.RecordType
import java.time.Instant
import java.time.ZoneId

/**
 * Health rows' days and ids (plan §10, P3b; port of iOS `HealthKeys`). Each row's key is its
 * measure, day and platform, and its id a name-based UUID of that key, so re-importing or
 * reinstalling updates the same row and two Android phones share one. Builds up to versionCode 8
 * gave each a random id and no day text: they get them here, the day read from the row's date where
 * the phone is now (as for P1e's earlier records). Two rows for one key become one, the latest kept.
 * Nothing has uploaded health rows before this, so no server row changes id. Runs at every launch
 * and changes nothing the second time.
 */
object HealthKeys {
    /** Returns whether it changed anything. */
    suspend fun giveRowsTheirKeys(health: HealthDatabase, zone: ZoneId): Boolean {
        val dao = health.sync()
        val samples = key(dao.allSamples(), { it.updatedAt }, { it.id }, { it.dayKey }, { it.day }, zone,
            id = { row, day -> NaturalKeys.healthSampleId(row.typeID, day) }, with = { row, id, day -> row.copy(id = id, dayKey = day) })
        val activity = key(dao.allActivity(), { it.updatedAt }, { it.id }, { it.dayKey }, { it.date }, zone,
            id = { row, day -> NaturalKeys.healthActivitySampleId(row.activityID, day) }, with = { row, id, day -> row.copy(id = id, dayKey = day) })
        val flow = key(dao.allFlow(), { it.updatedAt }, { it.id }, { it.dayKey }, { it.date }, zone,
            id = { _, day -> NaturalKeys.healthFlowSampleId(day) }, with = { row, id, day -> row.copy(id = id, dayKey = day) })
        val changed = listOf(samples, activity, flow).any { it.first.isNotEmpty() || it.second.isNotEmpty() }
        if (changed) dao.rekey(samples, activity, flow)
        return changed
    }

    /** The ids to delete (duplicates, and rows moving to their key's id) and the rows to write. */
    private fun <T> key(
        rows: List<T>,
        updatedAt: (T) -> Instant,
        idOf: (T) -> String,
        dayKeyOf: (T) -> String,
        dateOf: (T) -> Instant,
        zone: ZoneId,
        id: (T, String) -> String,
        with: (T, String, String) -> T,
    ): Pair<List<String>, List<T>> {
        val deleted = mutableListOf<String>()
        val written = mutableListOf<T>()
        val kept = mutableSetOf<String>()
        // Latest first, so the row kept for a key is the one Health Connect revised last.
        for (row in rows.sortedByDescending(updatedAt)) {
            val day = dayKeyOf(row).ifEmpty { dateOf(row).atZone(zone).toLocalDate().toString() }
            val keyed = id(row, day)
            if (!kept.add(keyed)) {
                deleted += idOf(row)
                continue
            }
            if (idOf(row) != keyed) deleted += idOf(row)
            if (idOf(row) != keyed || dayKeyOf(row) != day) written += with(row, keyed, day)
        }
        // A row moving onto an id another row held is written after that row is deleted (rekey's order).
        return deleted.filter { d -> written.none { idOfWritten -> idOf(idOfWritten) == d } } to written
    }
}

/**
 * Notes health rows this phone removed, if she backs up her Health Connect imports, so the next
 * sync deletes the server's copies (plan §6, S14; iOS `HealthUploadQueue.noteRemoved`).
 */
object HealthRemovals {
    suspend fun note(main: MainDatabase, table: String, ids: List<String>) {
        if (ids.isNotEmpty()) main.deviceState().noteHealthRemovals(table, ids)
    }

    suspend fun noteSamples(main: MainDatabase, rows: List<HealthSampleEntity>) = note(main, RecordType.HEALTH_SAMPLE, rows.map { it.id })
    suspend fun noteActivity(main: MainDatabase, rows: List<HealthActivitySampleEntity>) = note(main, RecordType.HEALTH_ACTIVITY_SAMPLE, rows.map { it.id })
    suspend fun noteFlow(main: MainDatabase, rows: List<HealthFlowSampleEntity>) = note(main, RecordType.HEALTH_FLOW_SAMPLE, rows.map { it.id })
}
