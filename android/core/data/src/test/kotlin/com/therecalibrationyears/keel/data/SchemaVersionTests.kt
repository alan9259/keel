package com.therecalibrationyears.keel.data

import androidx.room.RoomDatabase
import androidx.room.migration.Migration
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.MainDatabase
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/SchemaVersionTests.swift (plan P1f): every database version has its committed
 * schema and a step from the version before, so an older database always has a way forward.
 *
 * A change to an entity without a new version is caught by `UpgradeFixtureTests`: Room refuses a
 * database whose recorded identity no longer matches the entities, so every shipped build's
 * fixture fails to open (shown on 22 Dec 2026, then reverted).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SchemaVersionTests {
    private val schemas = File(
        generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "fixtures").isDirectory },
        "android/core/data/schemas",
    )

    private val context get() = RuntimeEnvironment.getApplication()

    @Test fun herRecordsHaveEverySchemaAndStep() =
        check(MainDatabase.inMemory(context), MainDatabase::class.java, MainDatabase.MIGRATIONS)

    @Test fun theHealthDatabaseHasEverySchemaAndStep() =
        check(HealthDatabase.inMemory(context), HealthDatabase::class.java, HealthDatabase.MIGRATIONS)

    /** [opened]'s version is the one Room writes (SQLite's user_version), so the check can't drift from it. */
    private fun check(opened: RoomDatabase, database: Class<out RoomDatabase>, migrations: Array<Migration>) {
        val version = opened.openHelper.writableDatabase.version.also { opened.close() }
        val name = database.simpleName
        for (v in 1..version) {
            assertTrue("$name: no committed schema for version $v", File(schemas, "${database.name}/$v.json").isFile)
        }
        for (v in 2..version) {
            assertTrue("$name: no migration from ${v - 1} to $v", migrations.any { it.startVersion == v - 1 && it.endVersion == v })
        }
        assertEquals("$name: a migration goes past version $version", emptyList<Migration>(), migrations.filter { it.endVersion > version })
    }
}
