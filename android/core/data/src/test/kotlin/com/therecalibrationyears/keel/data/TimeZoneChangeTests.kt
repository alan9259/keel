package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.domain.DoseSchedule
import com.therecalibrationyears.keel.domain.DoseSlot
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.SyncStatus
import com.therecalibrationyears.keel.domain.TreatmentDraft
import com.therecalibrationyears.keel.domain.TreatmentKind
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/TimeZoneChangeTests.swift: when her phone's time zone changes while she uses
 * Keel (plan P1e, R6). A dose, a period day and an activity keep the day she logged them for. Their
 * dates are where those days start on the phone, so once the app has moved them
 * ([com.therecalibrationyears.keel.data.db.EntryDaysDao]: at launch, when she comes back to Keel,
 * and when the time zone changes, Keel open or not), each reads on its day again.
 *
 * Found in P1h (21 Dec 2026), changed in P1e with the owner's agreement: until then, after flying
 * west (Sydney to Perth) a dose and a period day read as the day before, auto-log logged that
 * day's dose again, and an activity (her sleep entry, an eating answer), looked up at the exact
 * start of the day, showed on no day after a flight either way.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class TimeZoneChangeTests {
    /** A phone she carries across time zones. */
    private class Phone(var zone: ZoneId, var now: Instant) : KeelClock {
        override fun now(): Instant = now
        override fun zone(): ZoneId = zone
    }

    private val db: MainDatabase = inMemoryDatabase()
    private val sydney = ZoneId.of("Australia/Sydney")
    private val perth = ZoneId.of("Australia/Perth")
    private val monday = LocalDate.of(2026, 10, 5)
    private val sunday = monday.minusDays(1)

    /** 10 am on Monday 5 Oct 2026 in Sydney (daylight saving, +11). */
    private val phone = Phone(sydney, Instant.parse("2026-10-04T23:00:00Z"))

    @After fun tearDown() = db.close()

    /** To 10 am on Monday in Perth (+8), where the app moves her entries, as on the time zone change. */
    private suspend fun flyToPerth() {
        phone.zone = perth
        phone.now = Instant.parse("2026-10-05T02:00:00Z")
        db.entryDays().keepOnTheirDays(perth)
    }

    private val medications = MedicationRepository(db.medications(), { "o" }, phone)

    private suspend fun medicine(autoLog: Boolean = false) = medications.add(
        TreatmentDraft(
            name = "Estradiol gel", kind = TreatmentKind.TREATMENT, autoLogDoses = autoLog,
            schedule = DoseSchedule(slots = listOf(DoseSlot(weekdays = (1..7).toSet(), hour = null))),
        ),
    )

    @Test fun aDoseStaysOnItsDayAfterFlyingWest() = runBlocking {
        val med = medicine()
        medications.setTaken(med, monday, null, taken = true)

        // Until the app moves it, its Sydney midnight is Sunday evening in Perth.
        phone.zone = perth
        assertTrue(medications.isTaken(med, sunday, null))

        flyToPerth()
        assertTrue(medications.isTaken(med, monday, null))
        assertFalse(medications.isTaken(med, sunday, null))
    }

    /** Regression: the Monday dose auto-logged in Sydney read as Sunday's in Perth, so Monday's was logged again. */
    @Test fun autoLogDoesntLogTheDayAgainAfterFlyingWest() = runBlocking {
        medicine(autoLog = true)
        assertEquals(1, medications.autoLogTodaysDueDoses().size)

        flyToPerth()
        assertEquals(0, medications.autoLogTodaysDueDoses().size)
        assertEquals(listOf(monday.toString()), db.backup().snapshot().medicationLogs.filter { it.deletedAt == null }.map { it.day })
    }

    @Test fun aPeriodDayStaysOnItsDayAfterFlyingWest() = runBlocking {
        val cycle = CycleRepository(db.cycle(), { "o" }, phone)
        cycle.togglePeriodDay(monday)

        flyToPerth()
        assertTrue(cycle.isPeriodDay(monday))
        assertFalse(cycle.isPeriodDay(sunday))
    }

    /** Regression: her sleep entry, looked up at the exact start of the day, showed on no day after a flight. */
    @Test fun herSleepEntryStaysOnItsNightAfterFlyingWestAndSavingAgainUpdatesIt() = runBlocking {
        val activity = ActivityRepository(db.activityLogs(), phone) { "o" }
        activity.saveManualSleep(monday, 7.5)

        flyToPerth()
        assertEquals(7.5, activity.manualSleep(monday)!!, 0.0)
        assertNull(activity.manualSleep(sunday))
        activity.saveManualSleep(monday, 6.0)
        assertEquals(listOf(6.0), db.backup().snapshot().activityLogs.map { it.amount })
    }

    /** Flying east, everything stays on its day too, the sleep entry included. */
    @Test fun everythingStaysOnItsDayAfterFlyingEast() = runBlocking {
        phone.zone = perth
        phone.now = Instant.parse("2026-10-05T02:00:00Z")
        val cycle = CycleRepository(db.cycle(), { "o" }, phone)
        val activity = ActivityRepository(db.activityLogs(), phone) { "o" }
        val med = medicine()
        medications.setTaken(med, monday, null, taken = true)
        cycle.togglePeriodDay(monday)
        activity.saveManualSleep(monday, 7.5)

        phone.zone = sydney
        phone.now = Instant.parse("2026-10-05T07:00:00Z") // 6 pm on Monday in Sydney
        db.entryDays().keepOnTheirDays(sydney)
        assertTrue(medications.isTaken(med, monday, null))
        assertTrue(cycle.isPeriodDay(monday))
        assertEquals(7.5, activity.manualSleep(monday)!!, 0.0)
    }

    /** Moving them changes no record's `updatedAt` or sync status (her entry is unchanged), and running it again changes nothing. */
    @Test fun movingEntriesIsntAnEditAndRunningAgainChangesNothing() = runBlocking {
        val med = medicine()
        medications.setTaken(med, monday, null, taken = true)
        val dose = db.backup().snapshot().medicationLogs.single()
        db.medications().upsertLog(dose.copy(syncStatusRaw = SyncStatus.SYNCED.raw))

        flyToPerth()
        val moved = db.backup().snapshot().medicationLogs.single()
        assertEquals(dose.updatedAt, moved.updatedAt)
        assertEquals(SyncStatus.SYNCED.raw, moved.syncStatusRaw)
        assertFalse(db.entryDays().keepOnTheirDays(perth))
    }
}
