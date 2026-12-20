package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.HealthSampleEntity
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.domain.Mood
import com.therecalibrationyears.keel.domain.StoreOpening.Outcome
import com.therecalibrationyears.keel.domain.StoreOpening.Reason
import java.io.File
import java.io.RandomAccessFile
import java.time.LocalDateTime
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/StoreOpeningTests.swift (real databases on disk). Reproduced on the emulator
 * on 20 Dec 2026 before the fix: a damaged header on keel-main.db made AndroidX log "deleting
 * the database file", and Keel opened empty at onboarding. Her records are now never deleted to
 * get past a failed open.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class StoreOpenerTests {
    @get:Rule val temp = TemporaryFolder()

    private val context get() = RuntimeEnvironment.getApplication()
    private val folder: File by lazy { temp.newFolder("databases") }
    private val mainFile get() = File(folder, MainDatabase.FILE_NAME)
    private val healthFile get() = File(folder, HealthDatabase.FILE_NAME)

    @Test fun healthyDatabasesOpenWithHerEntries() {
        writeOneCheckInAndOneReading()
        val opened = StoreOpener(context, folder).open() as Outcome.Opened
        assertFalse(opened.rebuiltHealthStore)
        assertEquals(1, checkIns(opened.main))
        assertEquals(1, readings(opened.health))
        opened.close()
    }

    /** The health database is the one that won't open: it's rebuilt empty, her entries are untouched. */
    @Test fun damagedHealthStoreKeepsHerEntries() {
        writeOneCheckInAndOneReading()
        damage(healthFile)

        val opened = StoreOpener(context, folder).open() as Outcome.Opened
        assertTrue(opened.rebuiltHealthStore)
        assertEquals(1, checkIns(opened.main))
        assertEquals(0, readings(opened.health))
        opened.close()
    }

    /**
     * Regression (the bug reproduced on the emulator): her records that won't open used to be
     * deleted by AndroidX and recreated empty. Now nothing is removed or changed, the health
     * database included. (Closed cleanly here, so there's no write-ahead log; see the next test.)
     */
    @Test fun herRecordsThatWontOpenAreNeverDeleted() {
        writeOneCheckInAndOneReading()
        damage(mainFile)
        val main = snapshot(mainFile)
        val health = snapshot(healthFile)

        val outcome = StoreOpener(context, folder).open()
        assertTrue("a damaged keel-main.db opened, so it was replaced by an empty one: $outcome", outcome is Outcome.Failed)
        assertEquals(Reason.COULD_NOT_OPEN, (outcome as Outcome.Failed).failure.reason)
        // Each file, with its write-ahead log (which holds committed rows), byte for byte.
        assertTrue(MainDatabase.FILE_NAME in main)
        assertEquals(main, snapshot(mainFile))
        assertEquals(health, snapshot(healthFile))
    }

    /**
     * A phone usually kills Keel rather than closing it, so her latest entries are still in the
     * write-ahead log. When the damaged file fails to open, SQLite folds that log into the file
     * and removes it (seen on the emulator, 20 Dec 2026): the files change, but no record is lost,
     * and repairing the header brings every one back.
     */
    @Test fun entriesStillInTheWriteAheadLogAreKeptWhenTheOpenFails() {
        writeOneCheckInAndOneReading() // closed cleanly: this one is in the file itself
        val live = StoreOpener(context, folder).open() as Outcome.Opened
        writeOneCheckIn(live.main) // this one only reaches the write-ahead log
        // Copied while the databases are open: what a killed app leaves behind.
        val killed = temp.newFolder("killed")
        folder.listFiles()!!.filter { it.isFile }.forEach { it.copyTo(File(killed, it.name)) }
        live.close()
        val killedMain = File(killed, MainDatabase.FILE_NAME)
        assertTrue("the second entry is in the write-ahead log", File(killed, "${MainDatabase.FILE_NAME}-wal").length() > 0)
        val header = killedMain.readBytes().copyOf(100)
        damage(killedMain)

        val outcome = StoreOpener(context, killed).open()
        assertTrue("the damaged file must not open: $outcome", outcome is Outcome.Failed)

        RandomAccessFile(killedMain, "rw").use { it.write(header) }
        val repaired = StoreOpener(context, killed).open() as Outcome.Opened
        assertEquals(2, checkIns(repaired.main))
        repaired.close()
    }

    /** "Delete all my data" takes the set-aside copies too; the databases in use are left to it. */
    @Test fun deletingSetAsideCopiesLeavesTheCurrentDatabases() {
        writeOneCheckInAndOneReading()
        val setAside = StoreOpener(context, folder).setAside()
        val fresh = StoreOpener(context, folder).open() as Outcome.Opened
        fresh.close()

        StoreOpener(context, folder).deleteSetAside()

        assertFalse(setAside.exists())
        assertFalse(File(folder, StoreOpener.SET_ASIDE).exists())
        assertTrue(mainFile.exists())
        assertTrue(healthFile.exists())
    }

    /** "Start fresh" moves both databases into "Set aside" (never deletes); Keel then opens empty. */
    @Test fun startFreshSetsHerEntriesAsideWithoutDeletingThem() {
        writeOneCheckInAndOneReading()

        val setAside = StoreOpener(context, folder).setAside(LocalDateTime.of(2026, 12, 20, 14, 5, 9))

        assertEquals("Set aside", setAside.parentFile!!.name)
        assertEquals("2026-12-20 140509", setAside.name)
        assertFalse(mainFile.exists())
        assertFalse(healthFile.exists())
        val fresh = StoreOpener(context, folder).open() as Outcome.Opened
        assertEquals(0, checkIns(fresh.main))
        fresh.close()
        val kept = StoreOpener(context, setAside).open() as Outcome.Opened
        assertEquals(1, checkIns(kept.main))
        assertEquals(1, readings(kept.health))
        kept.close()
    }

    /** Start fresh also works when her records are the damaged ones: the damaged files are moved, not deleted. */
    @Test fun startFreshMovesDamagedFilesAsTheyAre() {
        writeOneCheckInAndOneReading()
        damage(mainFile)
        val damaged = snapshot(mainFile)

        val setAside = StoreOpener(context, folder).setAside()

        assertEquals(damaged, snapshot(File(setAside, MainDatabase.FILE_NAME)))
        val fresh = StoreOpener(context, folder).open() as Outcome.Opened
        assertEquals(0, checkIns(fresh.main))
        fresh.close()
    }

    // Helpers

    /** Writes one check-in and one imported reading through the real on-disk setup, then closes both files. */
    private fun writeOneCheckIn(db: MainDatabase) = runBlocking {
        val clock = TestClock()
        CheckInRepository(db.checkIns(), { "local-TEST" }, clock).create(Mood.OKAY, 50, null, emptyList(), clock.now())
    }

    private fun writeOneCheckInAndOneReading() {
        val opened = StoreOpener(context, folder).open() as Outcome.Opened
        val clock = TestClock()
        writeOneCheckIn(opened.main)
        runBlocking {
            val t = clock.now()
            opened.health.samples().upsertAll(
                listOf(HealthSampleEntity("H1", "restingHeartRate", t, 62.0, "bpm", ownerID = "local-TEST", createdAt = t, updatedAt = t)),
            )
        }
        opened.close()
    }

    private fun checkIns(db: MainDatabase) = runBlocking { CheckInRepository(db.checkIns(), { "" }, TestClock()).all().size }

    private fun readings(db: HealthDatabase) = runBlocking { db.samples().all().size }

    private fun Outcome.Opened<MainDatabase, HealthDatabase>.close() {
        main.close()
        health.close()
    }

    /** The database file and whichever of its -wal, -shm and -journal files exist, by name. */
    private fun snapshot(database: File): Map<String, List<Byte>> =
        listOf("", "-wal", "-shm", "-journal").map { File(database.path + it) }.filter { it.exists() }
            .associate { it.name to it.readBytes().toList() }

    /** Overwrites the SQLite header, as a damaged file looks to SQLite. */
    private fun damage(database: File) {
        RandomAccessFile(database, "rw").use { it.write("this is not a database at all...".toByteArray()) }
    }
}
