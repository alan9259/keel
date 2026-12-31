package com.therecalibrationyears.keel.data

import android.database.sqlite.SQLiteDatabase
import com.therecalibrationyears.keel.data.backup.BackupService
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.NaturalKeys
import com.therecalibrationyears.keel.domain.StoreOpening.Outcome
import com.therecalibrationyears.keel.domain.SymptomCatalog
import java.io.File
import java.time.Instant
import java.time.ZoneId
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/UpgradeFixtureTests.swift: L3 upgrade tests (docs/supabase-migration-plan.md
 * §12.2, P1h). `fixtures/upgrade/android/<versionCode>/` holds the database files a shipped build
 * left on the phone after restoring the golden backup and launching once more, and the export it
 * made then (`tools/upgrade-fixtures/make_android.sh`). Today's build must open every one and lose
 * nothing that build held: every record, and every field of the export that build saved, comes
 * out the same. A field today's format added may appear, with whatever the database holds for it.
 *
 * The launch's symptom step runs too (P1b): every build gave built-ins random ids, so after it each
 * built-in has its catalog id, and every check-in's links follow it. So does its per-day step (P1c):
 * doses, activities and period days get their key's id, and the golden's two duplicates (a dose
 * twice, water twice on a day) become one record each, the one [NaturalKeys.keptFirst] keeps.
 * Each of them gets its day, the Sydney day it shows on (P1e). Her profile goes on the id every
 * phone gives it (P1d). Its phone fields (the exporting phone's
 * Health Connect connection and details) aren't compared: an export writes this phone's own.
 * Everything else is as that build left it. Run in Sydney time, the golden's, so the days are its.
 *
 * And every build's install opens onboarded, with its Health Connect connection as it was (P1d).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class UpgradeFixtureTests {
    @get:Rule val temp = TemporaryFolder()

    private val root = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "fixtures").isDirectory }
    private val fixtures = File(root, "fixtures/upgrade/android")

    private fun shippedBuilds(): List<Int> {
        val builds = fixtures.list().orEmpty().mapNotNull { it.toIntOrNull() }.sorted()
        assertEquals("a shipped build's fixture is missing", listOf(2, 3, 4, 5, 6, 7, 8), builds)
        return builds
    }

    /** A copy of a fixture's databases, so opening them (which can fold in the write-ahead log) never changes the fixture. */
    private fun copyOf(saved: File, name: String): File {
        val folder = temp.newFolder(name)
        saved.listFiles()!!.filter { it.name.contains(".db") }.forEach { it.copyTo(File(folder, it.name)) }
        return folder
    }

    @Test fun everyShippedBuildsDatabasesOpenWithNothingLost() = runBlocking {
        for (build in shippedBuilds()) {
            val saved = File(fixtures, "$build")
            val folder = copyOf(saved, "v$build")

            val opened = StoreOpener(RuntimeEnvironment.getApplication(), folder).open()
            if (opened !is Outcome.Opened) { fail("versionCode $build didn't open: $opened"); continue }
            assertEquals("versionCode $build's health database had to be rebuilt", false, opened.rebuiltHealthStore)
            // Every shipped build recorded catalog version 2, so only the id step runs.
            val settings = SettingsStore(tempDataStore(temp.newFolder("settings$build"))).apply { setSymptomCatalogVersion(SymptomCatalog.VERSION) }
            SymptomRepository(opened.main.symptoms(), opened.main.checkIns(), settings, { "" }, sydney).syncBuiltIns()
            opened.main.entryDays().keepOnTheirDays(sydney.zone())
            MedicationRepository(opened.main.medications(), { "" }, sydney).giveRecordsTheirIds()
            ActivityRepository(opened.main.activityLogs(), sydney) { "" }.giveRecordsTheirIds()
            CycleRepository(opened.main.cycle(), { "" }, sydney).giveRecordsTheirIds()
            users(opened.main).giveProfileItsId()
            val now = BackupService(opened.main, opened.health, sydney) { "today" }.exportData()
            opened.main.close()
            opened.health.close()

            val then = withProfileOnItsId(withPerDayRecordsMerged(withBuiltInsOnTheirIds(File(saved, "export.keelbackup").readBytes())))
            val differences = BackupComparison.differences(then, now, allowingNewFields = true)
            assertEquals("versionCode $build lost or changed:\n" + differences.joinToString("\n"), emptyList<String>(), differences)
        }
    }

    /**
     * P1d's gate (R5): an onboarded install from every shipped build opens to Home, not the welcome
     * screen, with its Health Connect connection as it was, both now in `device_state`, and still so
     * when it opens again. Every fixture was made disconnected, so each opens a second time with the
     * profile's connection switched on in the file first.
     */
    @Test fun everyShippedBuildOpensOnboardedWithItsHealthConnection() = runBlocking {
        for (build in shippedBuilds()) {
            for (connected in listOf(false, true)) {
                val label = "versionCode $build, ${if (connected) "connected" else "not connected"}"
                val folder = copyOf(File(fixtures, "$build"), "v$build-$connected")
                val stored = SQLiteDatabase.openDatabase(File(folder, "keel-main.db").path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
                    // Version 1 (up to versionCode 6) kept both on her profile; version 2 (1.1.0) on device_state.
                    val table = if (db.version >= 2) "device_state" else "user_profile"
                    if (connected) db.execSQL("UPDATE $table SET healthConnected = 1")
                    db.rawQuery("SELECT onboardingCompletedAt FROM $table", null).use { c -> c.moveToFirst(); Instant.ofEpochMilli(c.getLong(0)) }
                }
                repeat(2) { launch ->
                    val opened = StoreOpener(RuntimeEnvironment.getApplication(), folder).open()
                    if (opened !is Outcome.Opened) { fail("$label didn't open: $opened"); return@repeat }
                    val users = users(opened.main)
                    assertEquals("$label would open to the welcome screen (launch ${launch + 1})", true, users.observeOnboarded().first())
                    assertEquals(label, stored, users.onboardingCompletedAt())
                    assertEquals(label, connected, users.healthConnected())
                    assertEquals(label, "Mischa", users.currentProfile()?.firstName)
                    opened.main.close()
                    opened.health.close()
                }
            }
        }
    }

    /**
     * P1e: a shipped build's database first opened by today's build in another zone (she updated
     * in Perth) keeps each dose, activity and period day on the day she logged it in Sydney, worked
     * out from its date ([com.therecalibrationyears.keel.domain.EntryDays.dayOfEarlierRecord]),
     * with its date at the start of that day in Perth.
     */
    @Test fun everyShippedBuildsEntriesKeepTheirDaysWhenFirstOpenedInAnotherZone() = runBlocking {
        val perth = ZoneId.of("Australia/Perth")
        for (build in shippedBuilds()) {
            val opened = StoreOpener(RuntimeEnvironment.getApplication(), copyOf(File(fixtures, "$build"), "perth$build")).open()
            if (opened !is Outcome.Opened) { fail("versionCode $build didn't open: $opened"); continue }
            fun sydneyDay(at: Instant) = at.atZone(sydney.zone()).toLocalDate()
            val before = opened.main.backup().snapshot().let { r ->
                r.medicationLogs.map { it.id to sydneyDay(it.date) } + r.activityLogs.map { it.id to sydneyDay(it.date) } + r.cycleEntries.map { it.id to sydneyDay(it.date) }
            }
            // The golden's 24, or fewer from 1.1.0 on, whose own launch merged two for one key (P1c).
            val exported = Json.parseToJsonElement(File(fixtures, "$build/export.keelbackup").readText()).jsonObject
                .let { e -> listOf("medicationLogs", "activityLogs", "cycleEntries").sumOf { e.getValue(it).jsonArray.size } }
            assertEquals("versionCode $build", if (build <= 6) 24 else exported, before.size)
            assertTrue("versionCode $build", opened.main.entryDays().keepOnTheirDays(perth))
            val after = opened.main.backup().snapshot().let { r ->
                (r.medicationLogs.map { it.id to (it.day to it.date) } + r.activityLogs.map { it.id to (it.day to it.date) } + r.cycleEntries.map { it.id to (it.day to it.date) }).toMap()
            }
            for ((id, day) in before) assertEquals("versionCode $build", day.toString() to day.atStartOfDay(perth).toInstant(), after[id])
            opened.main.close()
            opened.health.close()
        }
    }

    private fun users(main: MainDatabase) =
        UserRepository(main.userProfiles(), main.deviceState(), { "" }, sydney) { testDevice }

    /** The export with her profile on the id every phone gives it. */
    private fun withProfileOnItsId(data: ByteArray): ByteArray {
        val json = Json.parseToJsonElement(data.toString(Charsets.UTF_8)).jsonObject
        val profiles = json.getValue("profiles").jsonArray.map { JsonObject(it.jsonObject + ("id" to JsonPrimitive(NaturalKeys.PROFILE_ID))) }
        assertEquals(1, profiles.size)
        return JsonObject(json + ("profiles" to JsonArray(profiles))).toString().toByteArray()
    }

    private val sydney = object : KeelClock {
        override fun now(): Instant = Instant.now()
        override fun zone(): ZoneId = ZoneId.of("Australia/Sydney")
    }

    /** The export with each dose, activity and period day on its key's id, and one record per key. */
    private fun withPerDayRecordsMerged(data: ByteArray): ByteArray {
        val json = Json.parseToJsonElement(data.toString(Charsets.UTF_8)).jsonObject
        fun JsonObject.text(name: String) = get(name)?.jsonPrimitive?.contentOrNull
        fun JsonObject.day() = Instant.parse(text("date")!!).atZone(sydney.zone()).toLocalDate()
        fun merged(table: String, key: (JsonObject) -> String?): JsonArray {
            val kept = linkedMapOf<String, JsonObject>() // as the build wrote them, ids included
            val unkeyed = mutableListOf<JsonObject>()
            for (row in json.getValue(table).jsonArray.map { it.jsonObject }) {
                val id = key(row) ?: run { unkeyed += row; null } ?: continue
                fun candidate(r: JsonObject) = NaturalKeys.Candidate(r["deletedAt"] == null, Instant.parse(r.text("updatedAt")!!), r.text("id") == id, r.text("id")!!)
                val other = kept[id]
                if (other == null || NaturalKeys.keptFirst.compare(candidate(row), candidate(other)) < 0) kept[id] = row
            }
            // Each with its day (P1e): the Sydney day it shows on.
            return JsonArray((unkeyed + kept.map { (id, row) -> JsonObject(row + ("id" to JsonPrimitive(id))) }).map { JsonObject(it + ("day" to JsonPrimitive(it.day().toString()))) })
        }
        val result = json + mapOf(
            "medicationLogs" to merged("medicationLogs") { r -> r.text("medicationID")?.let { NaturalKeys.medicationLogId(it, r.day(), r.text("slot")) } },
            "activityLogs" to merged("activityLogs") { NaturalKeys.activityLogId(it.text("activityID")!!, it.day()) },
            "cycleEntries" to merged("cycleEntries") { NaturalKeys.cycleEntryId(it.text("typeRaw")!!, it.day()) },
        )
        return JsonObject(result).toString().toByteArray()
    }

    /** The export with each built-in on its catalog id, and every link to it moved with it. */
    private fun withBuiltInsOnTheirIds(data: ByteArray): ByteArray {
        val json = Json.parseToJsonElement(data.toString(Charsets.UTF_8)).jsonObject
        val moved = mutableMapOf<String, String>()
        val symptoms = json.getValue("symptoms").jsonArray.map { element ->
            val symptom = element.jsonObject
            if (symptom.getValue("isCustom").jsonPrimitive.boolean) return@map symptom
            val to = SymptomCatalog.builtInId(symptom.getValue("name").jsonPrimitive.content)
            moved[symptom.getValue("id").jsonPrimitive.content] = to
            JsonObject(symptom + ("id" to JsonPrimitive(to)))
        }
        assertTrue(moved.isNotEmpty())
        val links = json.getValue("checkInSymptoms").jsonArray.map { element ->
            val link = element.jsonObject
            val to = link["symptomID"]?.jsonPrimitive?.contentOrNull?.let(moved::get) ?: return@map link
            JsonObject(link + ("symptomID" to JsonPrimitive(to)))
        }
        return JsonObject(json + mapOf("symptoms" to JsonArray(symptoms), "checkInSymptoms" to JsonArray(links))).toString().toByteArray()
    }
}
