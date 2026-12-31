package com.therecalibrationyears.keel.data

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Port of KeelTests/WritePathGuardTests.swift (plan P1g, finding R10): only the persistence layer
 * (core/data) writes her records. Code anywhere else that reached a DAO or ran SQL itself would skip
 * what the repositories do for sync (a newer `updatedAt`, pending upload, tombstones, key ids).
 * Like iOS's guard, it reads the source: every module's shipping source sets but core/data's.
 */
class WritePathGuardTests {
    private val android = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "fixtures").isDirectory }.resolve("android")
    private val dataMain = File(android, "core/data/src/main/kotlin/com/therecalibrationyears/keel/data")

    /** The databases' DAO accessors (`checkIns()`, `samples()`...), read from the databases themselves. */
    private val accessors: Set<String> = listOf("db/MainDatabase.kt", "db/HealthDatabase.kt")
        .flatMap { Regex("""abstract fun (\w+)\(\): \w+Dao""").findAll(File(dataMain, it).readText()).map { m -> m.groupValues[1] }.toList() }
        .toSet()

    private val rules: List<Pair<String, Regex>> by lazy {
        listOf(
            "reaches a DAO" to Regex("""\.(${accessors.joinToString("|")})\(\)|\b\w+Dao\b"""),
            "runs SQL itself" to Regex("""\b(execSQL|rawQuery|compileStatement|SupportSQLiteDatabase|SQLiteDatabase)\b"""),
            // P3a re-review (iOS): a row stamped with this phone's id while she syncs never uploads.
            // New rows take the container's owner, her account while she syncs.
            "stamps a row with this phone's id instead of the sync-aware owner" to Regex("""\bidentity(::|\.)ownerId\b"""),
        )
    }

    /** Files outside core/data that may, and why. */
    private val allowed = mapOf(
        "app/src/main/kotlin/com/therecalibrationyears/keel/AppContainer.kt" to "builds the repositories from the DAOs (the composition root)",
    )

    /**
     * Lines a rule excuses, as "file: text on the line", so the exception covers that line and no
     * other (the composition root may make the owner from the local id, but nothing else there may).
     */
    private val excusedLines = mapOf(
        "stamps a row with this phone's id instead of the sync-aware owner" to
            listOf("app/src/main/kotlin/com/therecalibrationyears/keel/AppContainer.kt: { sync.accountId() ?: identity.ownerId() }"),
    )

    /** Each offending line in [source], as `file:line: code (what it does)`. Files in [allowed] skip every rule but the owner's. */
    private fun offenders(source: String, file: String): List<String> = source.lines().flatMapIndexed { i, line ->
        val code = line.substringBefore("//").takeUnless { line.trimStart().startsWith("*") || line.trimStart().startsWith("/*") }.orEmpty()
        rules.filter { (what, pattern) ->
            val ownerRule = what in excusedLines
            if (file in allowed && !ownerRule) return@filter false
            val excused = excusedLines[what].orEmpty().any { exception ->
                val (f, text) = exception.split(": ", limit = 2)
                f == file && code.contains(text)
            }
            !excused && pattern.containsMatchIn(code)
        }.map { (what, _) -> "$file:${i + 1}: ${line.trim()} ($what)" }
    }

    /** Every shipping source set (main, release) of every module but core/data; debug and test sources don't ship. */
    private fun shippingSources(): List<File> = android.walkTopDown()
        .onEnter { it.name != "build" && it.name != ".gradle" && !it.path.contains("/core/data/") }
        .filter { it.isFile && it.extension == "kt" && (it.path.contains("/src/main/") || it.path.contains("/src/release/")) }
        .toList()

    @Test fun onlyThePersistenceLayerWritesHerRecords() {
        assertTrue("found no DAO accessors", accessors.containsAll(listOf("checkIns", "medications", "activityLogs", "samples")))
        val files = shippingSources()
        assertTrue("the guard read almost nothing", files.size > 50)
        val found = files.flatMap { file ->
            val relative = file.relativeTo(android).path
            offenders(file.readText(), relative)
        }
        assertEquals("Write her records through a repository in core/data:\n" + found.joinToString("\n"), emptyList<String>(), found)
    }

    /** Every allowed file is still there, so the list doesn't outlive what it excuses. */
    @Test fun everyAllowedFileExists() {
        for (file in allowed.keys) assertTrue(file, File(android, file).isFile)
    }

    /** The guard sees what it should, or it could pass without checking anything. */
    @Test fun theGuardSeesAPlantedWrite() {
        val planted = """
            database.activityLogs().upsert(log)
            private val dao: CheckInDao,
            db.execSQL("DELETE FROM check_in")
            health.samples().deleteAll()
            CheckInRepository(dao, identity::ownerId, clock)
            // database.checkIns() in a comment is fine
             * as is a KDoc line naming CheckInDao
            val logs = activities.observeAll()
        """.trimIndent()
        assertEquals(listOf("1", "2", "3", "4", "5"), offenders(planted, "Planted.kt").map { it.split(":")[1] })
    }

    /** The composition root may make the owner from the local id on that one line, and give no repository the local id directly. */
    @Test fun theOwnerExceptionExcusesOnlyItsLine() {
        val source = """
            private val owner: suspend () -> String = { sync.accountId() ?: identity.ownerId() }
            private val checkIns = CheckInRepository(database.checkIns(), identity::ownerId, clock)
            val x = database.checkIns()
        """.trimIndent()
        val found = offenders(source, "app/src/main/kotlin/com/therecalibrationyears/keel/AppContainer.kt")
        assertEquals(listOf("2"), found.map { it.split(":")[1] })
    }
}
