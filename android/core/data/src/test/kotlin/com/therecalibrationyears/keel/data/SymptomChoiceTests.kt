package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.backup.BackupService
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.db.SymptomChoiceEntity
import com.therecalibrationyears.keel.data.db.SymptomEntity
import com.therecalibrationyears.keel.domain.SymptomCatalog
import java.io.File
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/SymptomChoiceTests.swift: her choices for built-in symptoms (plan P1b, D6),
 * the group she moved one to or that she removed it from her list. They're kept as their own record
 * ([SymptomChoiceEntity]), so a catalog update keeps them and so they can sync as hers; the
 * built-in's row shows their effect.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SymptomChoiceTests {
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

    private val repository get() = SymptomRepository(db.symptoms(), db.checkIns(), settings, { "local-TEST" }, clock)
    private val then = Instant.parse("2026-09-21T08:53:20Z")

    private fun builtIn(name: String, category: String, archived: Boolean = false) = SymptomEntity(
        id = UUID.randomUUID().toString().uppercase(), name = name, categoryRaw = category, isArchived = archived, ownerID = "",
        createdAt = then, updatedAt = then, syncStatusRaw = "synced",
    )

    /**
     * A database as builds up to versionCode 6 left it, at the current catalog version: Palpitations
     * moved from Body to Mood, Restless legs removed, Hot flushes as the catalog has it.
     */
    private suspend fun olderDatabase() {
        db.symptoms().upsertAll(listOf(builtIn("Hot flushes", "body"), builtIn("Palpitations", "mood"), builtIn("Restless legs", "sleep", archived = true)))
        settings.setSymptomCatalogVersion(SymptomCatalog.VERSION)
    }

    private suspend fun row(name: String) = db.symptoms().all().single { it.name == name && !it.isCustom }

    private suspend fun choices(): Map<String, SymptomChoiceEntity> {
        val names = SymptomCatalog.builtIn.associate { SymptomCatalog.builtInId(it.name) to it.name }
        return db.symptoms().choices().associateBy { names[it.id] ?: "?" }
    }

    /** Fails on builds up to versionCode 6: a catalog update put every built-in back in its catalog group. */
    @Test fun aCatalogUpdateKeepsTheChipsSheMovedAndRemoved() = runBlocking {
        olderDatabase()
        settings.setSymptomCatalogVersion(SymptomCatalog.VERSION - 1)

        repository.syncBuiltIns()

        assertEquals("mood", row("Palpitations").categoryRaw)
        assertTrue(row("Restless legs").isArchived)
        assertEquals("body", row("Hot flushes").categoryRaw)
        assertFalse(row("Hot flushes").isArchived)
    }

    /** On the update, each chip she changed gets a choice, read from its row. */
    @Test fun anOlderDatabaseGetsAChoiceForEachChipSheChanged() = runBlocking {
        olderDatabase()
        repository.syncBuiltIns()

        val choices = choices()
        assertEquals(setOf("Palpitations", "Restless legs"), choices.keys)
        assertEquals("mood", choices.getValue("Palpitations").categoryRaw)
        assertFalse(choices.getValue("Palpitations").isHidden)
        assertNull(choices.getValue("Restless legs").categoryRaw)
        assertTrue(choices.getValue("Restless legs").isHidden)
        choices.values.forEach {
            assertEquals("local-TEST", it.ownerID)
            assertEquals("her choice wasn't queued to upload", "pendingUpload", it.syncStatusRaw)
            assertEquals("when she made it, as far as the row says", then, it.updatedAt)
        }
    }

    @Test fun runningAgainAddsNoSecondChoice() = runBlocking {
        olderDatabase()
        repository.syncBuiltIns()
        val once = db.symptoms().choices()
        repository.syncBuiltIns()
        assertEquals(once, db.symptoms().choices())
        assertEquals(2, once.size)
    }

    @Test fun movingABuiltInRecordsHerChoice() = runBlocking {
        olderDatabase()
        repository.syncBuiltIns()

        repository.move(row("Hot flushes"), "mood")
        assertEquals("mood", row("Hot flushes").categoryRaw)
        assertEquals("a built-in is reference data, never uploaded", "synced", row("Hot flushes").syncStatusRaw)
        assertEquals("mood", choices().getValue("Hot flushes").categoryRaw)
        assertEquals("pendingUpload", choices().getValue("Hot flushes").syncStatusRaw)

        // Back to its catalog group: the choice says so, and the row follows.
        repository.move(row("Hot flushes"), "body")
        assertEquals("body", row("Hot flushes").categoryRaw)
        assertNotNull(choices()["Hot flushes"])
        assertNull(choices().getValue("Hot flushes").categoryRaw)
    }

    @Test fun removingABuiltInRecordsHerChoice() = runBlocking {
        olderDatabase()
        repository.syncBuiltIns()

        repository.archive(row("Palpitations"))
        assertTrue(row("Palpitations").isArchived)
        assertTrue(choices().getValue("Palpitations").isHidden)
        assertEquals("removing it forgot where she'd moved it", "mood", choices().getValue("Palpitations").categoryRaw)
    }

    /** Her own symptoms are hers already: moving one changes its row, and queues it. */
    @Test fun movingHerOwnSymptomChangesItsRow() = runBlocking {
        olderDatabase()
        val mine = repository.findOrCreateCustom("Sore heels", "aches")
        db.symptoms().upsert(mine.copy(syncStatusRaw = "synced"))

        repository.move(db.symptoms().all().single { it.isCustom }, "body")
        repository.archive(db.symptoms().all().single { it.isCustom })
        val moved = db.symptoms().all().single { it.isCustom }
        assertEquals("body", moved.categoryRaw)
        assertTrue(moved.isArchived)
        assertEquals("pendingUpload", moved.syncStatusRaw)
        assertTrue(db.symptoms().choices().isEmpty())
    }

    /** The backup carries what her chips look like; restoring it gives her choices back, owned as the backup's records are. */
    @Test fun restoringABackupGivesHerChoicesBack() = runBlocking {
        olderDatabase()
        repository.syncBuiltIns()
        repository.move(row("Hot flushes"), "mood")
        val health = HealthDatabase.inMemory(RuntimeEnvironment.getApplication())
        try {
            val service = BackupService(db, health, clock) { "today" }
            service.restore(service.decode(File(root, "fixtures/sync/golden.keelbackup").readBytes()))
        } finally {
            health.close()
        }

        val choices = choices()
        assertEquals("a choice from before the restore stayed", setOf("Palpitations", "Restless legs"), choices.keys)
        assertEquals("mood", choices.getValue("Palpitations").categoryRaw)
        assertTrue(choices.getValue("Restless legs").isHidden)
        assertEquals(setOf("local-0B5E1A2C-6D7E-4F80-9A1B-2C3D4E5F6A7B"), choices.values.map { it.ownerID }.toSet())
    }

    /** A built-in under an earlier name (renamed in a catalog update) keeps the group she put it in. */
    @Test fun aChipSheMovedUnderItsEarlierNameKeepsItsGroup() = runBlocking {
        db.symptoms().upsert(builtIn("Insomnia", "mood"))
        settings.setSymptomCatalogVersion(SymptomCatalog.VERSION - 1)

        repository.syncBuiltIns()

        assertEquals("mood", row("Trouble sleeping").categoryRaw)
        assertEquals("mood", choices().getValue("Trouble sleeping").categoryRaw)
    }
}
