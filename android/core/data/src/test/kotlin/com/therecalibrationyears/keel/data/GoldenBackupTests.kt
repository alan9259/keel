package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.backup.BackupService
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.domain.KeelClock
import java.io.File
import java.time.Instant
import java.time.ZoneId
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/SharedFixtureTests.swift (the golden backup). `fixtures/sync/golden.keelbackup`
 * (written by `tools/ios-backup/run.sh golden`) is the dataset the Supabase work is checked against
 * (docs/supabase-migration-plan.md §12, P1h): every record type the backup carries, with the edge
 * cases sync has to get right. Restoring it and exporting again must give it back unchanged.
 *
 * The golden's days are Sydney days, and a restore sets a Health reading to the start of its day
 * in the phone's time zone, so the phone here is in Sydney.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class GoldenBackupTests {
    private class Phone(private val zone: ZoneId) : KeelClock {
        override fun now(): Instant = Instant.parse("2026-12-21T10:00:00Z")
        override fun zone(): ZoneId = zone
    }

    private val main: MainDatabase = inMemoryDatabase()
    private val health: HealthDatabase = HealthDatabase.inMemory(RuntimeEnvironment.getApplication())
    private val root = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "fixtures").isDirectory }
    private val golden get() = File(root, "fixtures/sync/golden.keelbackup").readBytes()

    @After fun tearDown() { main.close(); health.close() }

    private fun service(zone: String) = BackupService(main, health, Phone(ZoneId.of(zone))) { "1.0.0" }

    @Test fun theGoldenBackupRestoresAndExportsUnchanged() = runBlocking {
        val service = service("Australia/Sydney")
        service.restore(service.decode(golden))
        val again = service.exportData()

        val differences = differences(golden, again)
        assertEquals("what changed in the round trip:\n" + differences.joinToString("\n"), emptyList<String>(), differences)
    }

    /**
     * The comparison itself has to see a record twice, a missing record and a format change, or the
     * round trip above could pass without checking anything (found in review, 21 Dec 2026).
     */
    @Test fun theComparisonSeesWhatItShould() {
        val json = Json.parseToJsonElement(golden.decodeToString()).jsonObject
        val checkIns = json.getValue("checkIns") as JsonArray
        val cycle = json.getValue("cycleEntries") as JsonArray
        val changed = JsonObject(
            json + mapOf(
                "checkIns" to JsonArray(checkIns + checkIns.first()),
                "cycleEntries" to JsonArray(cycle.dropLast(1)),
                "version" to JsonPrimitive(2),
            ),
        ).toString().toByteArray()

        val differences = differences(golden, changed)
        assertTrue("$differences", differences.any { it.endsWith("two rows with this id") })
        assertTrue("$differences", "checkIns: 9 rows became 10" in differences)
        assertTrue("$differences", differences.any { it.startsWith("cycleEntries ") && it.endsWith(": missing") })
        assertTrue("$differences", "version: 1 became 2" in differences)
        assertEquals(emptyList<String>(), differences(golden, golden))
    }

    /** The counts the server's verify step will compare (plan §5, step 6), as the restore reports them. */
    @Test fun theGoldenBackupRestoresEveryRecord() = runBlocking {
        val service = service("Australia/Sydney")
        val summary = service.restore(service.decode(golden))
        assertEquals(9, summary.checkIns)
        assertEquals(8, summary.symptoms)
        assertEquals(7, summary.cycleEntries)
        assertEquals(6, summary.medications)
        assertEquals(9, summary.medicationLogs)
        assertEquals(8, summary.activityLogs)
        val stored = main.backup().snapshot()
        assertEquals(9, stored.checkInSymptoms.size)
        assertEquals(3, health.samples().all().size)
        // Tombstones come back as tombstones, not as live entries.
        assertEquals(1, stored.checkIns.count { it.deletedAt != null })
    }

    /**
     * Today's behaviour, written down for P1e (R6, days across time zones): restoring sets a Health
     * reading to the start of its day in the phone's zone, so on a phone in a zone behind the one
     * the backup was made in, it moves to the day before. Here, Brisbane during Sydney's daylight
     * saving (Perth would move it all year). Unlike iOS, an activity keeps its exact time here, as
     * do check-ins, cycle entries and doses. P1e decides what both apps should do.
     */
    @Test fun restoringInAnotherTimeZoneMovesHealthDaysToday() = runBlocking {
        val service = service("Australia/Brisbane")
        service.restore(service.decode(golden))

        val mon5OctInSydney = Instant.parse("2026-10-04T13:00:00Z")
        val sun4OctInBrisbane = Instant.parse("2026-10-03T14:00:00Z")
        assertEquals(sun4OctInBrisbane, health.samples().all().single { it.value == 61.0 }.day)
        val stored = main.backup().snapshot()
        assertEquals(mon5OctInSydney, stored.activityLogs.single { it.activityID == "eat.protein" }.date)
        assertEquals(mon5OctInSydney, stored.checkIns.single { it.energy == 70 }.date)
        assertEquals(mon5OctInSydney, stored.cycleEntries.single { it.id == golden(0x41) }.date)
        assertEquals(mon5OctInSydney, stored.medicationLogs.single { it.id == golden(0x62) }.date)
    }

    /** A record's id in the golden (`u(n)` in make_golden.swift). */
    private fun golden(n: Int) = "601DE000-0000-4000-8000-%012X".format(n)

    /**
     * One line per difference, empty when both hold the same records: the same top-level fields, and
     * in each table the same records (by id, in any order) with the same fields. The archive's own
     * `exportedAt` and `appVersion` describe the export, not her data. Duplicate ids, rows without
     * one and a change in row count are differences too. Numbers compare by value.
     */
    private fun differences(expected: ByteArray, actual: ByteArray): List<String> {
        val want = Archive(expected)
        val got = Archive(actual)
        fun same(a: JsonElement?, b: JsonElement?): Boolean {
            if (a is JsonPrimitive && b is JsonPrimitive && !a.isString && !b.isString) {
                val x = a.doubleOrNull
                val y = b.doubleOrNull
                if (x != null && y != null) return x == y
            }
            return a == b
        }
        val lines = (want.problems.map { "expected $it" } + got.problems.map { "actual $it" }).toMutableList()
        for (key in (want.fields.keys + got.fields.keys).sorted()) {
            if (!same(want.fields[key], got.fields[key])) lines += "$key: ${want.fields[key] ?: "(absent)"} became ${got.fields[key] ?: "(absent)"}"
        }
        for (table in (want.counts.keys + got.counts.keys).sorted()) {
            if (want.counts[table] != got.counts[table]) lines += "$table: ${want.counts[table] ?: 0} rows became ${got.counts[table] ?: 0}"
            val a = want.tables[table].orEmpty()
            val b = got.tables[table].orEmpty()
            (a.keys - b.keys).sorted().forEach { lines += "$table $it: missing" }
            (b.keys - a.keys).sorted().forEach { lines += "$table $it: extra" }
            for (id in (a.keys intersect b.keys).sorted()) {
                val x = a.getValue(id)
                val y = b.getValue(id)
                for (key in (x.keys + y.keys).sorted()) {
                    if (!same(x[key], y[key])) lines += "$table $id.$key: ${x[key] ?: "(absent)"} became ${y[key] ?: "(absent)"}"
                }
            }
        }
        return lines
    }

    private class Archive(data: ByteArray) {
        val fields = mutableMapOf<String, JsonElement>()
        val tables = mutableMapOf<String, Map<String, JsonObject>>()
        val counts = mutableMapOf<String, Int>()
        val problems = mutableListOf<String>()

        init {
            for ((key, value) in Json.parseToJsonElement(data.decodeToString()).jsonObject) {
                if (value is JsonArray) {
                    counts[key] = value.size
                    val byId = mutableMapOf<String, JsonObject>()
                    for (row in value) {
                        val id = (row.jsonObject["id"] as? JsonPrimitive)?.content
                        if (id == null) { problems += "$key: a row with no id"; continue }
                        if (id in byId) problems += "$key $id: two rows with this id"
                        byId[id] = row.jsonObject
                    }
                    tables[key] = byId
                } else if (key != "exportedAt" && key != "appVersion") {
                    fields[key] = value
                }
            }
        }
    }
}
