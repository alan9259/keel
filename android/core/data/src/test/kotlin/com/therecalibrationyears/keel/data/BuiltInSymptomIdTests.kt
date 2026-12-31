package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.backup.BackupService
import com.therecalibrationyears.keel.data.backup.KeelBackup
import com.therecalibrationyears.keel.data.db.CheckInEntity
import com.therecalibrationyears.keel.data.db.CheckInSymptomEntity
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.db.RecordSnapshot
import com.therecalibrationyears.keel.data.db.SymptomEntity
import com.therecalibrationyears.keel.domain.SymptomCatalog
import java.io.File
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/BuiltInSymptomIDTests.swift (plan P1b, finding R2). Builds up to versionCode 6
 * gave each built-in a random id on every phone, so a check-in's symptoms pointed at ids no other
 * phone had. Now a built-in's id comes from its catalog name, the same on every phone and on iOS
 * (`fixtures/sync/builtin-symptom-ids.json`), and a database or backup from an earlier build gets
 * those ids without any check-in losing a symptom.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class BuiltInSymptomIdTests {
    @get:Rule val tmp = TemporaryFolder()
    private lateinit var db: MainDatabase
    private lateinit var settings: SettingsStore
    private val clock = TestClock()

    private val root = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "fixtures").isDirectory }

    @Before fun setUp() {
        db = inMemoryDatabase()
        settings = SettingsStore(tempDataStore(tmp.root))
    }

    @After fun tearDown() = db.close()

    private fun repository(database: MainDatabase = db, store: SettingsStore = settings) =
        SymptomRepository(database.symptoms(), database.checkIns(), store, { "local-TEST" }, clock)

    // The shared fixture

    private val fixture by lazy { JSONObject(File(root, "fixtures/sync/builtin-symptom-ids.json").readText()) }

    private fun entries(key: String): List<Pair<String, String>> {
        val list = fixture.getJSONArray(key)
        return (0 until list.length()).map { list.getJSONObject(it).let { e -> e.getString("name") to e.getString("id") } }
    }

    /** The fixture's id for each name it lists, current and earlier. */
    private val fixtureIds by lazy { (entries("builtIns") + entries("earlierNames")).toMap() }

    @Test fun everyBuiltInIdMatchesTheSharedFixture() {
        assertEquals("the catalog changed: run tools/symptom-ids/make_ids.py", entries("builtIns").map { it.first }, SymptomCatalog.builtIn.map { it.name })
        assertEquals(entries("earlierNames").map { it.first }.sorted(), SymptomCatalog.renamed.keys.sorted())
        assertEquals(fixture.getString("namespace"), SymptomCatalog.BUILT_IN_ID_NAMESPACE.toString().uppercase())
        (entries("builtIns") + entries("earlierNames")).forEach { (name, id) -> assertEquals(name, id, SymptomCatalog.builtInId(name)) }
    }

    // Fresh databases

    private suspend fun builtInIds(database: MainDatabase) =
        database.symptoms().all().filter { !it.isCustom }.associate { it.name to it.id }

    /** Fails on builds up to versionCode 6: each database drew its own random ids. */
    @Test fun twoFreshDatabasesGiveEachBuiltInTheFixturesId() = runBlocking {
        val second = inMemoryDatabase()
        try {
            repository().syncBuiltIns()
            repository(second, SettingsStore(tempDataStore(tmp.newFolder()))).syncBuiltIns()
            val expected = entries("builtIns").toMap()
            assertEquals(expected, builtInIds(db))
            assertEquals(expected, builtInIds(second))
        } finally {
            second.close()
        }
    }

    // A database from an earlier build

    /** What she sees on each check-in: the name and severity of every symptom on it. */
    private fun logged(symptoms: List<SymptomEntity>, checkIns: List<CheckInEntity>, links: List<CheckInSymptomEntity>): Map<String, List<String>> {
        val names = symptoms.associate { it.id to it.name }
        val ids = checkIns.map { it.id }.toSet()
        return links.filter { it.deletedAt == null && it.checkInID in ids }
            .mapNotNull { link -> link.checkInID?.let { checkIn -> names[link.symptomID]?.let { checkIn to "$it ${link.severity}" } } }
            .groupBy({ it.first }, { it.second }).mapValues { it.value.sorted() }
    }

    private suspend fun logged(database: MainDatabase) =
        database.backup().snapshot().let { logged(it.symptoms, it.checkIns, it.checkInSymptoms) }

    private fun logged(backup: KeelBackup) = logged(backup.symptoms, backup.checkIns, backup.checkInSymptoms)

    private val then = Instant.parse("2026-09-01T00:00:00Z")
    private fun randomId() = UUID.randomUUID().toString().uppercase()
    private fun builtIn(name: String, category: String, archived: Boolean = false, updatedAt: Instant = then) = SymptomEntity(
        id = randomId(), name = name, categoryRaw = category, isArchived = archived, ownerID = "",
        createdAt = then, updatedAt = updatedAt, syncStatusRaw = "synced",
    )
    private fun checkIn(day: Long) = CheckInEntity(
        id = randomId(), date = then.plusSeconds(day * 86_400), moodRaw = "okay", ownerID = "local-TEST", createdAt = then, updatedAt = then,
    )
    private fun link(checkIn: CheckInEntity, symptom: SymptomEntity, severity: Int) = CheckInSymptomEntity(
        id = randomId(), checkInID = checkIn.id, symptomID = symptom.id, severity = severity, ownerID = "local-TEST",
        createdAt = then, updatedAt = then,
    )

    private val flushes = builtIn("Hot flushes", "body")
    private val fog = builtIn("Brain fog", "cognition")
    private val palpitations = builtIn("Palpitations", "mood") // she moved it from Body
    private val legs = builtIn("Restless legs", "sleep", archived = true) // she hid it
    private val mine = SymptomEntity(
        id = randomId(), name = "Sore heels", categoryRaw = "aches", isCustom = true, ownerID = "local-TEST", createdAt = then, updatedAt = then,
    )
    private val monday = checkIn(0)
    private val tuesday = checkIn(1)

    /**
     * A database as builds up to versionCode 6 left it: built-ins with random ids, already at the
     * current catalog version, with check-ins on them, a chip she moved and one she hid.
     */
    private suspend fun olderDatabase(extraSymptoms: List<SymptomEntity> = emptyList(), extraLinks: List<CheckInSymptomEntity> = emptyList()) {
        db.backup().replaceAll(
            RecordSnapshot(
                profiles = emptyList(), symptoms = listOf(flushes, fog, palpitations, legs, mine) + extraSymptoms,
                checkIns = listOf(monday, tuesday),
                checkInSymptoms = listOf(
                    link(monday, flushes, 3), link(monday, fog, 1), link(monday, mine, 2), link(tuesday, flushes, 2), link(tuesday, palpitations, 1),
                ) + extraLinks,
                cycleEntries = emptyList(), medications = emptyList(), medicationLogs = emptyList(), insights = emptyList(), activityLogs = emptyList(),
            ),
        )
        settings.setSymptomCatalogVersion(SymptomCatalog.VERSION)
    }

    /** Fails on builds up to versionCode 6: the random ids stayed. */
    @Test fun anOlderDatabasesBuiltInsGetTheirIdsAndEveryCheckInKeepsItsSymptoms() = runBlocking {
        olderDatabase()
        val before = logged(db)

        repository().syncBuiltIns()

        val symptoms = db.symptoms().all()
        symptoms.filter { !it.isCustom }.forEach { assertEquals(it.name, fixtureIds[it.name], it.id) }
        assertEquals(before, logged(db))
        assertEquals("the chip she moved moved back", "mood", symptoms.single { it.name == "Palpitations" }.categoryRaw)
        assertEquals("the chip she hid came back", true, symptoms.single { it.name == "Restless legs" }.isArchived)
        assertEquals("her own symptom's id changed", mine.id, symptoms.single { it.isCustom }.id)
        assertEquals(5, symptoms.size)
    }

    /**
     * Two rows for one built-in (no build is known to have made them, but a database could hold
     * them) become one, with every check-in's link on it. The one changed last is kept.
     */
    @Test fun twoRowsForOneBuiltInBecomeOne() = runBlocking {
        val second = builtIn("Hot flushes", "mood", updatedAt = then.plusSeconds(60))
        olderDatabase(extraSymptoms = listOf(second), extraLinks = listOf(link(monday, second, 2).copy(checkInID = tuesday.id)))
        val before = logged(db)

        repository().syncBuiltIns()

        val rows = db.symptoms().all().filter { it.name == "Hot flushes" }
        assertEquals(1, rows.size)
        assertEquals(fixtureIds["Hot flushes"], rows.single().id)
        assertEquals("the row changed last wasn't the one kept", "mood", rows.single().categoryRaw)
        assertEquals(before, logged(db))
    }

    @Test fun runningAgainChangesNothing() = runBlocking {
        olderDatabase()
        repository().syncBuiltIns()
        val once = db.backup().snapshot()
        repository().syncBuiltIns()
        assertEquals(once, db.backup().snapshot())
    }

    // Restoring a backup from an earlier build

    private suspend fun assertRestoreGivesBuiltInsTheirIds(relativePath: String) {
        val health = HealthDatabase.inMemory(RuntimeEnvironment.getApplication())
        try {
            val service = BackupService(db, health, clock) { "today" }
            val backup = service.decode(File(root, relativePath).readBytes())
            service.restore(backup)

            val builtIns = db.symptoms().all().filter { !it.isCustom }
            assertFalse(builtIns.isEmpty())
            builtIns.forEach { assertEquals("$relativePath: ${it.name}", fixtureIds[it.name], it.id) }
            assertEquals(relativePath, logged(backup), logged(db))
            assertFalse(logged(db).isEmpty())
        } finally {
            health.close()
        }
    }

    /** Fails on builds up to versionCode 6: the backup's random ids were restored as they were. */
    @Test fun restoringAnEarlierAndroidExportGivesBuiltInsTheirIds() = runBlocking {
        assertRestoreGivesBuiltInsTheirIds("fixtures/upgrade/android/6/export.keelbackup")
        assertRestoreGivesBuiltInsTheirIds("fixtures/upgrade/android/2/export.keelbackup")
    }

    /** An iPhone's export, restored on an Android phone. */
    @Test fun restoringAnIPhoneExportGivesBuiltInsTheirIds() = runBlocking {
        assertRestoreGivesBuiltInsTheirIds("fixtures/upgrade/ios/61/export.keelbackup")
        assertRestoreGivesBuiltInsTheirIds("fixtures/upgrade/ios/50/export.keelbackup")
    }
}
