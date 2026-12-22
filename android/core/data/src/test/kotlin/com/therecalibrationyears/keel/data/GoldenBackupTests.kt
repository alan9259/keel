package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.backup.BackupService
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.NaturalKeys
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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

        val differences = BackupComparison.differences(golden, again)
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

        val differences = BackupComparison.differences(golden, changed)
        assertTrue("$differences", differences.any { it.endsWith("two rows with this id") })
        assertTrue("$differences", "checkIns: 9 rows became 10" in differences)
        assertTrue("$differences", differences.any { it.startsWith("cycleEntries ") && it.endsWith(": missing") })
        assertTrue("$differences", "version: 1 became 2" in differences)
        assertEquals(emptyList<String>(), BackupComparison.differences(golden, golden))
    }

    /**
     * The profile's phone fields describe the phone that made the export (plan R5, P1d), so the
     * comparison leaves them out; her own fields it still sees. After restoring the golden (made on
     * an iPhone), an export from this phone says what this phone is.
     */
    @Test fun anExportDescribesThisPhoneNotTheOneTheBackupCameFrom() = runBlocking {
        val service = BackupService(main, health, Phone(ZoneId.of("Australia/Sydney")), { testDevice }) { "1.0.0" }
        service.restore(service.decode(golden))
        val exported = service.export()
        assertEquals(NaturalKeys.PROFILE_ID, exported.profiles.single().id)
        assertEquals("Google Pixel 8", exported.phone.deviceModel)
        assertFalse(exported.phone.healthConnected) // this phone isn't connected, whatever the archive said

        val json = Json.parseToJsonElement(golden.decodeToString()).jsonObject
        val profile = (json.getValue("profiles") as JsonArray).single().jsonObject
        val changed = JsonObject(
            json + ("profiles" to JsonArray(listOf(JsonObject(profile + mapOf(
                "deviceModel" to JsonPrimitive("Pixel 9"), "healthKitAuthorized" to JsonPrimitive(true), "mobile" to JsonPrimitive("0499 999 999"),
            ))))),
        ).toString().toByteArray()
        val differences = BackupComparison.differences(golden, changed)
        assertEquals("$differences", 1, differences.size)
        assertTrue("$differences", differences.single().endsWith(".mobile: \"0400 000 000\" became \"0499 999 999\""))
    }

    /** The counts the server's verify step will compare (plan §5, step 6), as the restore reports them. */
    @Test fun theGoldenBackupRestoresEveryRecord() = runBlocking {
        val service = service("Australia/Sydney")
        val summary = service.restore(service.decode(golden))
        assertEquals(9, summary.checkIns)
        assertEquals(8, summary.symptoms)
        assertEquals(7, summary.cycleEntries)
        assertEquals(6, summary.medications)
        assertEquals(8, summary.medicationLogs)
        assertEquals(7, summary.activityLogs)
        val stored = main.backup().snapshot()
        assertEquals(9, stored.checkInSymptoms.size)
        assertEquals(3, health.samples().all().size)
        // Tombstones come back as tombstones, not as live entries.
        assertEquals(1, stored.checkIns.count { it.deletedAt != null })
    }

    /**
     * Restoring in another time zone keeps every dose, activity and period day on the day the
     * backup gives it (P1e, R6), starting where that day starts here. Here, Brisbane during Sydney's
     * daylight saving, an hour behind: until P1e they kept their Sydney time, so a dose and a period
     * day showed on the day before (an activity, looked up at the exact start of the day, on none).
     * A check-in keeps its moment. A Health reading still moves: imports are this phone's own, read
     * again from Health Connect, and aren't day-keyed records (§3).
     */
    @Test fun restoringInAnotherTimeZoneKeepsEveryEntryOnItsDay() = runBlocking {
        val brisbane = Phone(ZoneId.of("Australia/Brisbane"))
        val service = BackupService(main, health, brisbane) { "1.0.0" }
        service.restore(service.decode(golden))

        val mon5OctInSydney = Instant.parse("2026-10-04T13:00:00Z")
        val mon5OctInBrisbane = Instant.parse("2026-10-04T14:00:00Z")
        val sun4OctInBrisbane = Instant.parse("2026-10-03T14:00:00Z")
        val stored = main.backup().snapshot()
        val protein = stored.activityLogs.single { it.activityID == "eat.protein" }
        assertEquals("2026-10-05" to mon5OctInBrisbane, protein.day to protein.date)
        // Their ids are the golden's, made from Sydney days, and their days the same.
        val mon5Oct = LocalDate.of(2026, 10, 5)
        val flow = stored.cycleEntries.single { it.id == NaturalKeys.cycleEntryId("flow", mon5Oct) }
        assertEquals("2026-10-05" to mon5OctInBrisbane, flow.day to flow.date)
        val doseId = NaturalKeys.medicationLogId(golden(0x50), mon5Oct, "8D1F2A3B-4C5D-4E6F-8A7B-9C0D1E2F3A4B")
        val dose = stored.medicationLogs.single { it.id == doseId }
        assertEquals("2026-10-05" to mon5OctInBrisbane, dose.day to dose.date)
        val medications = MedicationRepository(main.medications(), { "o" }, brisbane)
        assertTrue(medications.isTaken(main.medications().byId(golden(0x50))!!, mon5Oct, "8D1F2A3B-4C5D-4E6F-8A7B-9C0D1E2F3A4B"))
        assertEquals(mon5OctInSydney, stored.checkIns.single { it.energy == 70 }.date)
        assertEquals(sun4OctInBrisbane, health.samples().all().single { it.value == 61.0 }.day)
    }

    /**
     * An archive from 1.0.x has no days, only dates, each the start of its day where it was
     * logged: a restore works the day out from that, so in Brisbane Monday's entries from Sydney are
     * still Monday's (before P1e a dose and a period day showed on Sunday here).
     */
    @Test fun anArchiveWithoutDaysKeepsEachEntryOnTheDayItWasLogged() = runBlocking {
        val archive = File(root, "fixtures/upgrade/android/6/export.keelbackup").readBytes()
        val rows = Json.parseToJsonElement(archive.decodeToString()).jsonObject
        for (table in listOf("medicationLogs", "activityLogs", "cycleEntries")) {
            assertTrue(table, rows.getValue(table).jsonArray.all { "day" !in it.jsonObject })
        }
        val service = service("Australia/Brisbane")
        service.restore(service.decode(archive))

        val mon5Oct = LocalDate.of(2026, 10, 5)
        val mon5OctInBrisbane = Instant.parse("2026-10-04T14:00:00Z")
        val stored = main.backup().snapshot()
        val protein = stored.activityLogs.single { it.activityID == "eat.protein" }
        assertEquals("2026-10-05" to mon5OctInBrisbane, protein.day to protein.date)
        assertEquals(NaturalKeys.activityLogId("eat.protein", mon5Oct), protein.id)
        assertEquals(mon5OctInBrisbane, stored.cycleEntries.single { it.id == NaturalKeys.cycleEntryId("flow", mon5Oct) }.date)
    }
    /** A record's id in the golden (`u(n)` in make_golden.swift). */
    private fun golden(n: Int) = "601DE000-0000-4000-8000-%012X".format(n)
}
