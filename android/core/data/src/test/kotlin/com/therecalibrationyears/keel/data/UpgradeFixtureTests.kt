package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.backup.BackupService
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.StoreOpening.Outcome
import java.io.File
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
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
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class UpgradeFixtureTests {
    @get:Rule val temp = TemporaryFolder()

    private val root = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "fixtures").isDirectory }
    private val fixtures = File(root, "fixtures/upgrade/android")

    @Test fun everyShippedBuildsDatabasesOpenWithNothingLost() = runBlocking {
        val builds = fixtures.list().orEmpty().mapNotNull { it.toIntOrNull() }.sorted()
        assertEquals("a shipped build's fixture is missing", listOf(2, 3, 4, 5, 6), builds)

        for (build in builds) {
            val saved = File(fixtures, "$build")
            // A copy, so opening them (which can fold in the write-ahead log) never changes the fixture.
            val folder = temp.newFolder("v$build")
            saved.listFiles()!!.filter { it.name.contains(".db") }.forEach { it.copyTo(File(folder, it.name)) }

            val opened = StoreOpener(RuntimeEnvironment.getApplication(), folder).open()
            if (opened !is Outcome.Opened) { fail("versionCode $build didn't open: $opened"); continue }
            assertEquals("versionCode $build's health database had to be rebuilt", false, opened.rebuiltHealthStore)
            val now = BackupService(opened.main, opened.health, KeelClock.System) { "today" }.exportData()
            opened.main.close()
            opened.health.close()

            val differences = BackupComparison.differences(File(saved, "export.keelbackup").readBytes(), now, allowingNewFields = true)
            assertEquals("versionCode $build lost or changed:\n" + differences.joinToString("\n"), emptyList<String>(), differences)
        }
    }
}
