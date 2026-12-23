package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.db.RecordSnapshot
import com.therecalibrationyears.keel.domain.DoseSchedule
import com.therecalibrationyears.keel.domain.DoseSlot
import com.therecalibrationyears.keel.domain.FlowLevel
import com.therecalibrationyears.keel.domain.Hysterectomy
import com.therecalibrationyears.keel.domain.Mood
import com.therecalibrationyears.keel.domain.Pathway
import com.therecalibrationyears.keel.domain.SymptomCategory
import com.therecalibrationyears.keel.domain.SyncStatus
import com.therecalibrationyears.keel.domain.TreatmentDraft
import com.therecalibrationyears.keel.domain.TreatmentKind
import java.time.Instant
import java.time.LocalDate
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/WritePathTests.swift (plan P1g, finding R10): for each record that syncs (§3),
 * every repository write leaves the row pending upload with a newer `updatedAt`, and every delete
 * leaves a tombstone, so her other phones hear about it. Each step starts from rows as they'd be
 * after an upload: synced, last changed at [uploaded].
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class WritePathTests {
    @get:Rule val temp = TemporaryFolder()

    private val uploaded = Instant.parse("2026-01-01T00:00:00Z")
    private val clock = TestClock(uploaded.plusSeconds(3600)) // a new record is newer too
    private val db: MainDatabase = inMemoryDatabase()
    private val today: LocalDate = LocalDate.of(2026, 1, 1)

    @After fun tearDown() = db.close()

    private val users = userRepository(db, clock, "o")
    private val checkIns = CheckInRepository(db.checkIns(), { "o" }, clock)
    private val symptoms by lazy { SymptomRepository(db.symptoms(), db.checkIns(), SettingsStore(tempDataStore(temp.newFolder())), { "o" }, clock) }
    private val cycle = CycleRepository(db.cycle(), { "o" }, clock)
    private val medications = MedicationRepository(db.medications(), { "o" }, clock)
    private val activities = ActivityRepository(db.activityLogs(), clock) { "o" }

    /** Every row as if uploaded at [uploaded], then the clock moves on, so a write is newer. */
    private suspend fun settle() {
        clock.instant = uploaded
        val r = db.backup().snapshot()
        val synced = SyncStatus.SYNCED.raw
        db.backup().replaceAll(
            RecordSnapshot(
                profiles = r.profiles.map { it.copy(updatedAt = uploaded, syncStatusRaw = synced) },
                symptoms = r.symptoms.map { it.copy(updatedAt = uploaded, syncStatusRaw = synced) },
                checkIns = r.checkIns.map { it.copy(updatedAt = uploaded, syncStatusRaw = synced) },
                checkInSymptoms = r.checkInSymptoms.map { it.copy(updatedAt = uploaded, syncStatusRaw = synced) },
                cycleEntries = r.cycleEntries.map { it.copy(updatedAt = uploaded, syncStatusRaw = synced) },
                medications = r.medications.map { it.copy(updatedAt = uploaded, syncStatusRaw = synced) },
                medicationLogs = r.medicationLogs.map { it.copy(updatedAt = uploaded, syncStatusRaw = synced) },
                insights = r.insights,
                activityLogs = r.activityLogs.map { it.copy(updatedAt = uploaded, syncStatusRaw = synced) },
            ),
            db.symptoms().choices().map { it.copy(updatedAt = uploaded, syncStatusRaw = synced) },
        )
        clock.advanceSeconds(3600)
    }

    /** Pending upload with a newer `updatedAt`. */
    private fun assertMarked(message: String, updatedAt: Instant?, status: String?) {
        assertEquals(message, SyncStatus.PENDING_UPLOAD.raw, status)
        assertTrue("$message: updatedAt $updatedAt isn't newer", updatedAt != null && updatedAt > uploaded)
    }

    private suspend fun snapshot() = db.backup().snapshot()

    // R10, the two writes that missed the sync

    /** The Activities screen's amount edit (iOS's regression; Android always marked it). */
    @Test fun editingAnAmountOnActivitiesMarksItForUpload() = runBlocking {
        activities.setAmount("water", today, 3.0)
        settle()
        activities.setAmount("water", today, 4.0)
        val water = snapshot().activityLogs.single()
        assertEquals(4.0, water.amount, 0.0)
        assertMarked("the edited amount", water.updatedAt, water.syncStatusRaw)
    }

    /** Regression: clearing an eating answer deleted the row, so her other phones would never have heard. */
    @Test fun clearingAnEatingAnswerLeavesATombstone() = runBlocking {
        activities.setEating("eat.protein", today, true)
        settle()
        activities.setEating("eat.protein", today, null)
        val cleared = snapshot().activityLogs.single()
        assertNotNull("a tombstone", cleared.deletedAt)
        assertMarked("the cleared answer", cleared.updatedAt, cleared.syncStatusRaw)
        assertTrue("reads as not answered", activities.observeAll().first().isEmpty())

        activities.setEating("eat.protein", today, false) // answering again brings the same record back
        val again = snapshot().activityLogs.single()
        assertEquals(cleared.id, again.id)
        assertNull(again.deletedAt)
        assertEquals(0.0, again.amount, 0.0)
    }

    // L2, every repository write, record by record

    @Test fun herProfile() = runBlocking {
        users.upsertProfile("Mischa", null, null)
        val writes: List<Pair<String, suspend () -> Unit>> = listOf(
            "upsertProfile" to { users.upsertProfile("Mischa", "m@example.com", null) },
            "updateBasicInfo" to { users.updateBasicInfo("Mischa", "R", 1977, null, null) },
            "setPathway" to { users.setPathway(Pathway.MEDICAL) },
            "setPeriodsNotApplicableReason" to { users.setPeriodsNotApplicableReason("menopause") },
            "setHysterectomy" to { users.setHysterectomy(Hysterectomy.YES_OVARIES_KEPT, 2015) },
        )
        for ((name, write) in writes) {
            settle()
            write()
            val profile = users.currentProfile()
            assertMarked(name, profile?.updatedAt, profile?.syncStatusRaw)
        }
    }

    @Test fun checkInsAndTheirSymptoms() = runBlocking {
        val flushes = symptoms.findOrCreateCustom("Flushes at work", SymptomCategory.BODY.raw)
        val aches = symptoms.findOrCreateCustom("Knee ache", SymptomCategory.ACHES.raw)
        val entry = checkIns.create(Mood.OKAY, 50, null, listOf(SymptomPick(flushes.id, 2), SymptomPick(aches.id, 1)), clock.now())
        assertMarked("create", entry.updatedAt, entry.syncStatusRaw)
        suspend fun link(symptomId: String) = snapshot().checkInSymptoms.single { it.symptomID == symptomId }
        suspend fun entry() = snapshot().checkIns.single()

        settle()
        checkIns.update(entry.id, Mood.GOOD, 70, "better", listOf(SymptomPick(flushes.id, 3)))
        assertMarked("update", entry().updatedAt, entry().syncStatusRaw)
        link(flushes.id).let { assertMarked("update: a severity changed", it.updatedAt, it.syncStatusRaw) }
        link(aches.id).let { assertNotNull("update: a symptom taken off", it.deletedAt); assertMarked("update: a symptom taken off", it.updatedAt, it.syncStatusRaw) }

        settle()
        checkIns.setAlcohol(entry.id, 2)
        assertMarked("setAlcohol", entry().updatedAt, entry().syncStatusRaw)

        settle()
        checkIns.delete(entry.id)
        entry().let { assertNotNull("delete", it.deletedAt); assertMarked("delete", it.updatedAt, it.syncStatusRaw) }
        link(flushes.id).let { assertNotNull("delete: its links", it.deletedAt); assertMarked("delete: its links", it.updatedAt, it.syncStatusRaw) }
    }

    @Test fun herSymptomsAndChipChoices() = runBlocking {
        symptoms.syncBuiltIns()
        val mine = symptoms.findOrCreateCustom("Restless arms", SymptomCategory.BODY.raw)
        assertMarked("findOrCreateCustom", mine.updatedAt, mine.syncStatusRaw)
        suspend fun mine() = snapshot().symptoms.single { it.id == mine.id }
        val writes: List<Pair<String, suspend () -> Unit>> = listOf(
            "move" to { symptoms.move(mine(), SymptomCategory.SLEEP.raw) },
            "rename" to { symptoms.rename(mine(), "Restless arms at night") },
            "archive" to { symptoms.archive(mine()) },
        )
        for ((name, write) in writes) {
            settle()
            write()
            assertMarked(name, mine().updatedAt, mine().syncStatusRaw)
        }
        // A built-in is reference data: her choice about it is its own record (P1b).
        val builtIn = snapshot().symptoms.first { !it.isCustom }
        symptoms.move(builtIn, SymptomCategory.ACHES.raw)
        settle()
        symptoms.archive(snapshot().symptoms.single { it.id == builtIn.id })
        db.symptoms().choices().single { it.id == builtIn.id }.let { assertMarked("archive a built-in: her choice", it.updatedAt, it.syncStatusRaw) }
        // A built-in's name is its catalog key: renaming one changes nothing.
        symptoms.rename(snapshot().symptoms.single { it.id == builtIn.id }, "Something else")
        assertEquals(builtIn.name, snapshot().symptoms.single { it.id == builtIn.id }.name)
    }

    @Test fun periodDays() = runBlocking {
        suspend fun entry() = snapshot().cycleEntries.single()
        cycle.setFlow(FlowLevel.LIGHT, today)
        settle()
        cycle.setFlow(FlowLevel.HEAVY, today)
        entry().let { assertMarked("setFlow, another level", it.updatedAt, it.syncStatusRaw) }
        settle()
        cycle.setFlow(null, today)
        entry().let { assertNotNull("setFlow(null)", it.deletedAt); assertMarked("setFlow(null)", it.updatedAt, it.syncStatusRaw) }
        settle()
        cycle.togglePeriodDay(today)
        entry().let { assertNull("back on, the same record", it.deletedAt); assertMarked("togglePeriodDay on", it.updatedAt, it.syncStatusRaw) }
        settle()
        cycle.togglePeriodDay(today)
        entry().let { assertNotNull("togglePeriodDay off", it.deletedAt); assertMarked("togglePeriodDay off", it.updatedAt, it.syncStatusRaw) }
    }

    @Test fun medicinesAndDoses() = runBlocking {
        val draft = TreatmentDraft(name = "Estradiol gel", kind = TreatmentKind.TREATMENT, schedule = DoseSchedule(slots = listOf(DoseSlot(weekdays = (1..7).toSet(), hour = null))))
        val med = medications.add(draft)
        assertMarked("add", med.updatedAt, med.syncStatusRaw)
        suspend fun med() = snapshot().medications.single()
        val writes: List<Pair<String, suspend () -> Unit>> = listOf(
            "update" to { medications.update(med.id, draft.copy(note = "with breakfast")) },
            "setTracked" to { medications.setTracked(med.id, false) },
            "setAutoLog" to { medications.setAutoLog(med.id, true) },
        )
        for ((name, write) in writes) {
            settle()
            write()
            assertMarked(name, med().updatedAt, med().syncStatusRaw)
        }

        suspend fun dose() = snapshot().medicationLogs.single()
        medications.setTaken(med(), today, null, taken = true)
        settle()
        medications.setTaken(med(), today, null, taken = false)
        dose().let { assertNotNull("setTaken(false)", it.deletedAt); assertMarked("setTaken(false)", it.updatedAt, it.syncStatusRaw) }
        settle()
        medications.setTaken(med(), today, null, taken = true)
        dose().let { assertNull("again, the same record", it.deletedAt); assertMarked("setTaken(true) again", it.updatedAt, it.syncStatusRaw) }
        settle()
        medications.clearTaken(med(), today)
        dose().let { assertNotNull("clearTaken", it.deletedAt); assertMarked("clearTaken", it.updatedAt, it.syncStatusRaw) }

        settle()
        medications.archive(med.id)
        med().let { assertNotNull("archive", it.deletedAt); assertMarked("archive", it.updatedAt, it.syncStatusRaw) }
    }

    @Test fun activities() = runBlocking {
        suspend fun sleep() = snapshot().activityLogs.single { it.activityID == "sleep" }
        activities.saveManualSleep(today, 7.0)
        settle()
        activities.saveManualSleep(today, 6.5)
        sleep().let { assertMarked("saveManualSleep, another amount", it.updatedAt, it.syncStatusRaw) }
        settle()
        activities.saveManualSleep(today, null)
        sleep().let { assertNotNull("saveManualSleep(null)", it.deletedAt); assertMarked("saveManualSleep(null)", it.updatedAt, it.syncStatusRaw) }
        settle()
        activities.setAmount("sleep", today, 5.0)
        sleep().let { assertNull("setAmount brings it back, the same record", it.deletedAt); assertMarked("setAmount", it.updatedAt, it.syncStatusRaw) }

        activities.setEating("eat.veg", today, true)
        settle()
        activities.setEating("eat.veg", today, false)
        snapshot().activityLogs.single { it.activityID == "eat.veg" }.let { assertMarked("setEating, another answer", it.updatedAt, it.syncStatusRaw) }
    }
}
