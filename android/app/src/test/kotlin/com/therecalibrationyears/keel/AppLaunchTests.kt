package com.therecalibrationyears.keel

import android.app.Application
import com.therecalibrationyears.keel.data.CheckInRepository
import com.therecalibrationyears.keel.data.StoreOpener
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.domain.Mood
import com.therecalibrationyears.keel.domain.StoreOpening.Reason
import java.io.File
import java.io.RandomAccessFile
import java.time.Instant
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/StoreOpeningTests.swift (`testTryAgainOpensTheAppOnceTheStoreIsReadable`)
 * and the rest of the recovery screen's launch side: what [AppLaunch] builds, when, and what the
 * screen is told. Real databases on disk; "the app" is a stand-in that counts the check-ins.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class AppLaunchTests {
    @get:Rule val temp = TemporaryFolder()

    private val context get() = RuntimeEnvironment.getApplication()
    private val folder: File by lazy { temp.newFolder("databases") }
    private val mainFile get() = File(folder, MainDatabase.FILE_NAME)
    private val opened = mutableListOf<Int>()

    /** The stand-in app: how many check-ins her records held when it was built. */
    private fun launch() = AppLaunch(
        StoreOpener(context, folder),
        build = { main, health ->
            health.close()
            val count = runBlocking { CheckInRepository(main.checkIns()).all().size }
            main.close()
            count
        },
        onOpened = { opened += it },
    )

    @Test fun healthyDatabasesBuildTheAppOnce() {
        writeOneCheckIn()
        val launch = launch()
        launch.open()
        launch.retry(userInitiated = true) // already open: nothing happens
        assertEquals(1, launch.app)
        assertEquals(listOf(1), opened)
    }

    /** The recovery screen's Try again: fails while her records can't be read, says so when she asked, opens the app once they can. */
    @Test fun tryAgainOpensTheAppOnceTheStoreIsReadable() {
        writeOneCheckIn()
        val good = mainFile.readBytes()
        damage(mainFile)

        val launch = launch()
        launch.open()
        assertNull(launch.app)
        val failed = launch.state.value as AppLaunch.State.Failed
        assertEquals(Reason.COULD_NOT_OPEN, failed.failure.reason)
        assertFalse(failed.retryFailed)

        launch.retry(userInitiated = true)
        assertNull(launch.app)
        assertTrue((launch.state.value as AppLaunch.State.Failed).retryFailed)

        mainFile.writeBytes(good)
        launch.retry(userInitiated = true)
        assertEquals(1, launch.app)
        assertEquals(listOf(1), opened)
    }

    /** Coming back to Keel tries again quietly: it never adds "Still not opening" itself, and keeps it once she's seen it. */
    @Test fun anAutomaticRetryDoesntChangeWhatSheWasTold() {
        writeOneCheckIn()
        damage(mainFile)
        val launch = launch()
        launch.open()

        launch.retry(userInitiated = false)
        assertFalse((launch.state.value as AppLaunch.State.Failed).retryFailed)
        launch.retry(userInitiated = true)
        launch.retry(userInitiated = false)
        assertTrue((launch.state.value as AppLaunch.State.Failed).retryFailed)
    }

    /** Start fresh: the damaged files go aside, Keel opens empty, and the app is built. */
    @Test fun startFreshOpensAnEmptyApp() {
        writeOneCheckIn()
        damage(mainFile)
        val launch = launch()
        launch.open()

        launch.startFresh()

        assertEquals(0, launch.app)
        assertNotNull(File(folder, StoreOpener.SET_ASIDE).listFiles()?.single()?.let { File(it, MainDatabase.FILE_NAME) }?.takeIf { it.exists() })
    }

    private fun writeOneCheckIn() {
        val launch = AppLaunch(StoreOpener(context, folder), build = { main, health ->
            runBlocking { CheckInRepository(main.checkIns(), { "local-TEST" }).create(Mood.OKAY, 50, null, emptyList(), Instant.now()) }
            main.close()
            health.close()
        })
        launch.open()
        assertNotNull(launch.app)
    }

    /** Overwrites the SQLite header, as a damaged file looks to SQLite. */
    private fun damage(database: File) {
        RandomAccessFile(database, "rw").use { it.write("this is not a database at all...".toByteArray()) }
    }
}
