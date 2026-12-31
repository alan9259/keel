package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.backup.BackupService
import com.therecalibrationyears.keel.data.backup.KeelBackup
import com.therecalibrationyears.keel.data.db.ActivityLogEntity
import com.therecalibrationyears.keel.data.db.CycleEntryEntity
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.db.MedicationEntity
import com.therecalibrationyears.keel.data.db.MedicationLogEntity
import com.therecalibrationyears.keel.domain.DoseSchedule
import com.therecalibrationyears.keel.domain.DoseSlot
import com.therecalibrationyears.keel.domain.FlowLevel
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.NameBasedUuid
import com.therecalibrationyears.keel.domain.NaturalKeys
import com.therecalibrationyears.keel.domain.TreatmentDraft
import com.therecalibrationyears.keel.domain.TreatmentKind
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/NaturalKeyTests.swift (plan P1c, finding R4): a dose, an activity and a period
 * day have one record per day, so their id comes from that key. Builds up to versionCode 6 gave each
 * a random id, so two phones logging the same dose made two records; and a database can already hold
 * two for one key. `fixtures/sync/natural-keys.json` (written by Python's `uuid5`) is checked by the
 * iOS suite too.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class NaturalKeyTests {
    private class Phone(var zone: ZoneId = ZoneId.of("Australia/Sydney"), var now: Instant = Instant.parse("2026-10-05T01:00:00Z")) : KeelClock {
        override fun now(): Instant = now
        override fun zone(): ZoneId = zone
    }

    private val root = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "fixtures").isDirectory }
    private val phone = Phone()
    private val today: LocalDate get() = phone.now.atZone(phone.zone).toLocalDate()
    private val opened = mutableListOf<MainDatabase>()

    @After fun tearDown() = opened.forEach { it.close() }

    private fun database() = inMemoryDatabase().also { opened += it }
    private fun medications(db: MainDatabase) = MedicationRepository(db.medications(), { "o" }, phone)
    private fun activities(db: MainDatabase) = ActivityRepository(db.activityLogs(), phone) { "o" }
    private fun cycle(db: MainDatabase) = CycleRepository(db.cycle(), { "o" }, phone)

    // The shared fixture

    @Test fun everyIdMatchesTheSharedFixture() {
        val f = JSONObject(File(root, "fixtures/sync/natural-keys.json").readText())
        assertEquals(f.getString("namespace"), NaturalKeys.NAMESPACE.toString().uppercase())
        fun each(key: String, check: (JSONObject) -> Unit) = f.getJSONArray(key).let { a -> (0 until a.length()).forEach { check(a.getJSONObject(it)) } }
        each("medicationLogs") {
            val slot = if (it.isNull("slot")) null else it.getString("slot")
            assertEquals(it.getString("id"), NaturalKeys.medicationLogId(it.getString("medicationID"), LocalDate.parse(it.getString("day")), slot))
        }
        each("activityLogs") { assertEquals(it.getString("id"), NaturalKeys.activityLogId(it.getString("activityID"), LocalDate.parse(it.getString("day")))) }
        each("cycleEntries") { assertEquals(it.getString("id"), NaturalKeys.cycleEntryId(it.getString("type"), LocalDate.parse(it.getString("day")))) }
        val profile = f.getJSONObject("profile") // her profile (P1d, R12)
        assertEquals("user-profile", profile.getString("key"))
        assertEquals(profile.getString("id"), NaturalKeys.PROFILE_ID)
        // Health imports (P3b): measure, day and platform, Apple Health's and Health Connect's apart.
        each("healthSamples") { assertEquals(it.getString("id"), NaturalKeys.healthSampleId(it.getString("typeID"), it.getString("day"), it.getString("platform"))) }
        each("healthActivitySamples") { assertEquals(it.getString("id"), NaturalKeys.healthActivitySampleId(it.getString("activityID"), it.getString("day"), it.getString("platform"))) }
        each("healthFlowSamples") { assertEquals(it.getString("id"), NaturalKeys.healthFlowSampleId(it.getString("day"), it.getString("platform"))) }
        assertEquals(3, f.getJSONArray("healthSamples").length())
        val platforms = (0 until f.getJSONArray("healthSamples").length()).map { f.getJSONArray("healthSamples").getJSONObject(it).getString("platform") }.toSet()
        assertEquals(setOf(NaturalKeys.APPLE_HEALTH_PLATFORM, NaturalKeys.HEALTH_CONNECT_PLATFORM), platforms)
    }

    @Test fun onlyIdsMadeFromAKeyAreNameBased() {
        assertTrue(NameBasedUuid.isNameBased(NaturalKeys.activityLogId("water", LocalDate.of(2026, 10, 3))))
        assertFalse(NameBasedUuid.isNameBased(UUID.randomUUID().toString().uppercase()))
        assertFalse(NameBasedUuid.isNameBased("601DE000-0000-4000-8000-000000000060"))
    }

    // Two phones

    private suspend fun gel(db: MainDatabase): MedicationEntity = medications(db).add(
        TreatmentDraft(
            name = "Estradiol gel", kind = TreatmentKind.TREATMENT,
            schedule = DoseSchedule(slots = listOf(DoseSlot(weekdays = (1..7).toSet(), hour = 8, minute = 0))),
        ),
    )

    /** Two phones with the same medicine (as sync gives them). */
    private suspend fun twoPhones(): List<Pair<MainDatabase, MedicationEntity>> {
        val first = database()
        val med = gel(first)
        val second = database().also { it.medications().upsert(med) }
        return listOf(first to med, second to med)
    }

    private fun slotOf(med: MedicationEntity) = med.schedule(phone.zone).sortedSlots.first().id

    /** Fails on builds up to versionCode 6: each phone drew its own random id, so sync would keep two doses. */
    @Test fun twoPhonesLoggingTheSameDoseGiveItTheSameId() = runBlocking {
        val phones = twoPhones()
        val slot = slotOf(phones[0].second)
        phones.forEach { (db, med) -> medications(db).setTaken(med, today, slot, taken = true) }
        val expected = listOf(NaturalKeys.medicationLogId(phones[0].second.id, today, slot))
        phones.forEach { (db, _) -> assertEquals(expected, db.backup().snapshot().medicationLogs.map { it.id }) }
    }

    /** Fails on builds up to versionCode 6, as above. */
    @Test fun twoPhonesLoggingTheSameActivityGiveItTheSameId() = runBlocking {
        val phones = twoPhones()
        phones.forEach { (db, _) ->
            activities(db).setAmount("water", today, 3.0)
            activities(db).saveManualSleep(today, 7.5)
            activities(db).setEating("eat.protein", today, true)
        }
        val expected = listOf("water", "sleep", "eat.protein").map { NaturalKeys.activityLogId(it, today) }.toSet()
        phones.forEach { (db, _) -> assertEquals(expected, db.backup().snapshot().activityLogs.map { it.id }.toSet()) }
    }

    /** Fails on builds up to versionCode 6, as above. */
    @Test fun twoPhonesLoggingTheSamePeriodDayGiveItTheSameId() = runBlocking {
        val phones = twoPhones()
        phones.forEach { (db, _) ->
            cycle(db).togglePeriodDay(today)
            cycle(db).setFlow(FlowLevel.HEAVY, today.minusDays(1))
        }
        val expected = listOf(today, today.minusDays(1)).map { NaturalKeys.cycleEntryId("periodStart", it) }.toSet()
        phones.forEach { (db, _) -> assertEquals(expected, db.backup().snapshot().cycleEntries.map { it.id }.toSet()) }
    }

    // One record per key on one phone

    /** Fails on builds up to versionCode 6: ticking again after unticking added a second record beside the removed one. */
    @Test fun tickingADoseAgainBringsBackTheSameRecord() = runBlocking {
        val (db, med) = twoPhones()[0]
        val repo = medications(db)
        repo.setTaken(med, today, null, taken = true)
        repo.setTaken(med, today, null, taken = false)
        repo.setTaken(med, today, null, taken = true)
        val logs = db.backup().snapshot().medicationLogs
        assertEquals(1, logs.size)
        assertNull(logs.single().deletedAt)
        assertTrue(repo.isTaken(med, today, null))
        assertEquals("pendingUpload", logs.single().syncStatusRaw)
    }

    /** The same for her sleep (cleared, then entered again) and a period day (unmarked, then marked). */
    @Test fun clearingThenEnteringAgainKeepsOneRecord() = runBlocking {
        val (db, _) = twoPhones()[0]
        activities(db).saveManualSleep(today, 7.0)
        activities(db).saveManualSleep(today, null)
        activities(db).saveManualSleep(today, 6.0)
        repeat(3) { cycle(db).togglePeriodDay(today) }

        val sleep = db.backup().snapshot().activityLogs
        assertEquals(1, sleep.size)
        assertEquals(6.0, sleep.single().amount, 0.0)
        assertNull(sleep.single().deletedAt)
        assertEquals(1, db.backup().snapshot().cycleEntries.size)
        assertTrue(cycle(db).isPeriodDay(today))
    }

    // A database from an earlier build

    private val earlier = Instant.parse("2026-10-04T20:00:00Z")
    private val later = Instant.parse("2026-10-04T21:00:00Z")
    private fun randomId() = UUID.randomUUID().toString().uppercase()
    private fun start(day: LocalDate) = day.atStartOfDay(phone.zone).toInstant()

    /** Duplicates as builds up to versionCode 6 could leave them (random ids, today's day). */
    private suspend fun olderDatabase(): Triple<MainDatabase, MedicationEntity, String> {
        val (db, med) = twoPhones()[0]
        val slot = slotOf(med)
        fun dose(day: LocalDate, updated: Instant, deleted: Instant? = null, medicationId: String? = med.id) = MedicationLogEntity(
            id = randomId(), date = start(day), day = "", slot = slot.takeIf { medicationId != null }, taken = true, medicationID = medicationId,
            ownerID = "o", createdAt = updated, updatedAt = updated, deletedAt = deleted,
        )
        listOf(
            dose(today, earlier), dose(today, later), // today's dose twice, as two phones (or auto-log on both) would write it
            dose(today.minusDays(1), later, deleted = later), dose(today.minusDays(1), earlier), // unticked on one phone only
            dose(today.minusDays(2), earlier, deleted = earlier), dose(today.minusDays(2), later, deleted = later), // unticked on both
            dose(today, earlier, medicationId = null), // a dose whose medicine isn't there (from a backup): no key
        ).forEach { db.medications().upsertLog(it) }
        listOf(6.0 to earlier, 2.0 to later).forEach { (amount, updated) ->
            db.activityLogs().upsert(ActivityLogEntity(randomId(), start(today), "", "water", amount, "manual", "o", updated, updated))
        }
        listOf(FlowLevel.LIGHT to earlier, FlowLevel.HEAVY to later).forEach { (level, updated) ->
            db.cycle().upsert(
                CycleEntryEntity(
                    id = randomId(), date = start(today), day = "", typeRaw = "periodStart", flowLevelRaw = level.raw, sourceRaw = "manual",
                    ownerID = "o", createdAt = updated, updatedAt = updated,
                ),
            )
        }
        return Triple(db, med, slot)
    }

    private suspend fun giveRecordsTheirIds(db: MainDatabase) {
        medications(db).giveRecordsTheirIds()
        activities(db).giveRecordsTheirIds()
        cycle(db).giveRecordsTheirIds()
    }

    /**
     * The rule: a live record beats a removed one (the screens show the live one); otherwise the one
     * changed last is kept. The kept record takes the key's id; the others go.
     */
    @Test fun anOlderDatabasesDuplicatesBecomeOneRecordEach() = runBlocking {
        val (db, med, slot) = olderDatabase()
        giveRecordsTheirIds(db)

        val logs = db.backup().snapshot().medicationLogs
        fun doses(day: LocalDate) = logs.filter { it.medicationID != null && it.date == start(day) }
        (0L..2L).forEach { offset ->
            val day = today.minusDays(offset)
            assertEquals("day -$offset", 1, doses(day).size)
            assertEquals("day -$offset", NaturalKeys.medicationLogId(med.id, day, slot), doses(day).single().id)
        }
        assertEquals("the one changed last wasn't kept", later, doses(today).single().updatedAt)
        assertNull("the live dose lost to a removed one", doses(today.minusDays(1)).single().deletedAt)
        assertEquals(later, doses(today.minusDays(2)).single().updatedAt)
        assertNotNull(doses(today.minusDays(2)).single().deletedAt)
        assertEquals("the dose with no medicine was lost", 1, logs.count { it.medicationID == null })
        assertFalse(NameBasedUuid.isNameBased(logs.single { it.medicationID == null }.id))

        val water = db.backup().snapshot().activityLogs
        assertEquals(listOf(2.0), water.map { it.amount })
        assertEquals(NaturalKeys.activityLogId("water", today), water.single().id)
        val entries = db.backup().snapshot().cycleEntries
        assertEquals(listOf(FlowLevel.HEAVY.raw), entries.map { it.flowLevelRaw })
        assertEquals(NaturalKeys.cycleEntryId("periodStart", today), entries.single().id)
    }

    /** What she sees is unchanged: the doses read taken as before, so today's reminder is skipped and auto-log logs nothing more. */
    @Test fun aMergedDoseStillReadsTakenForRemindersAndAutoLog() = runBlocking {
        val (db, med, slot) = olderDatabase()
        db.medications().upsert(med.copy(autoLogDoses = true))
        val repo = medications(db)
        val before = (0L..2L).map { repo.isTaken(med, today.minusDays(it), slot) }

        giveRecordsTheirIds(db)

        assertEquals(before, (0L..2L).map { repo.isTaken(med, today.minusDays(it), slot) })
        assertEquals(listOf(true, true, false), before)
        assertEquals(listOf(slot), repo.loggedSlots(med, today))
        phone.now = start(today).plusSeconds(10 * 3600)
        assertTrue(repo.autoLogTodaysDueDoses().isEmpty())
    }

    @Test fun runningAgainChangesNothing() = runBlocking {
        val (db, _, _) = olderDatabase()
        giveRecordsTheirIds(db)
        val once = db.backup().snapshot()
        giveRecordsTheirIds(db)
        assertEquals(once, db.backup().snapshot())
    }

    /** A record already on its key's id keeps it, even read in another time zone: ids never change once made. */
    @Test fun aRecordOnItsIdKeepsItInAnotherTimeZone() = runBlocking {
        val (db, med) = twoPhones()[0]
        val id = NaturalKeys.medicationLogId(med.id, today, null)
        db.medications().upsertLog(MedicationLogEntity(id, start(today), today.toString(), null, true, med.id, "o", phone.now, phone.now))
        phone.zone = ZoneId.of("Australia/Perth")

        giveRecordsTheirIds(db)
        assertEquals(listOf(id), db.backup().snapshot().medicationLogs.map { it.id })
    }

    // Restore

    private suspend fun assertRestoreKeepsOneRecordPerKey(relativePath: String) {
        val db = database()
        val health = HealthDatabase.inMemory(RuntimeEnvironment.getApplication())
        try {
            val service = BackupService(db, health, phone) { "today" }
            val backup: KeelBackup = service.decode(File(root, relativePath).readBytes())
            service.restore(backup)

            val r = db.backup().snapshot()
            fun day(at: Instant) = at.atZone(phone.zone).toLocalDate()
            val doseKeys = r.medicationLogs.filter { it.medicationID != null }.map { "${it.medicationID} ${day(it.date)} ${it.slot}" }
            assertEquals("$relativePath: two doses share a key", doseKeys.size, doseKeys.toSet().size)
            assertTrue(r.medicationLogs.filter { it.medicationID != null }.all { NameBasedUuid.isNameBased(it.id) })
            val activityKeys = r.activityLogs.map { "${it.activityID} ${day(it.date)}" }
            assertEquals("$relativePath: two activities share a key", activityKeys.size, activityKeys.toSet().size)
            assertTrue(r.activityLogs.all { NameBasedUuid.isNameBased(it.id) })
            assertTrue(r.cycleEntries.all { NameBasedUuid.isNameBased(it.id) })
            assertEquals(relativePath, backup.medicationLogs.size - 1, r.medicationLogs.size)
            assertEquals(relativePath, backup.activityLogs.size - 1, r.activityLogs.size)
        } finally {
            health.close()
        }
    }

    /** Exports from shipped builds hold the golden's duplicates (one dose twice, water twice on a day). */
    @Test fun restoringAnEarlierExportKeepsOneRecordPerKey() = runBlocking {
        assertRestoreKeepsOneRecordPerKey("fixtures/upgrade/android/6/export.keelbackup")
        assertRestoreKeepsOneRecordPerKey("fixtures/upgrade/ios/61/export.keelbackup")
    }
}
