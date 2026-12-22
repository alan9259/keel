package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.domain.DoseSchedule
import com.therecalibrationyears.keel.domain.DoseSlot
import com.therecalibrationyears.keel.domain.KeelClock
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
 * Port of KeelTests/TimeZoneChangeTests.swift: today's behaviour when her phone's time zone changes
 * while she uses Keel, written down for P1e (R6, days across time zones) and not changed here.
 * Found in P1h, 21 Dec 2026.
 *
 * A dose and a period day are stored as the start of the local day she logged them on, and read
 * back by the day they fall on in the phone's zone at the time: after flying west (Sydney to
 * Perth) each reads as the day before, and auto-log logs that day's dose again. Unlike iOS, an
 * activity (her sleep entry, an eating answer) is looked up at the exact start of the day, so after
 * a flight either way it shows on no day. Until P1c, logging the dose or saving the sleep again
 * added a second row; now each goes onto the same record (its id comes from its key), which moves
 * to the new zone's day.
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

    /** To 10 am on Monday in Perth (+8). */
    private fun flyToPerth() {
        phone.zone = perth
        phone.now = Instant.parse("2026-10-05T02:00:00Z")
    }

    private val medications = MedicationRepository(db.medications(), { "o" }, phone)

    private suspend fun medicine(autoLog: Boolean = false) = medications.add(
        TreatmentDraft(
            name = "Estradiol gel", kind = TreatmentKind.TREATMENT, autoLogDoses = autoLog,
            schedule = DoseSchedule(slots = listOf(DoseSlot(weekdays = (1..7).toSet(), hour = null))),
        ),
    )

    @Test fun aDoseReadsAsTheDayBeforeAfterFlyingWest() = runBlocking {
        val med = medicine()
        medications.setTaken(med, monday, null, taken = true)

        flyToPerth()
        assertFalse(medications.isTaken(med, monday, null))
        assertTrue(medications.isTaken(med, sunday, null))
    }

    /**
     * The Monday dose auto-logged in Sydney reads as Sunday's in Perth, so Monday's is logged again:
     * since P1c onto the same record (Monday's key), moved onto Perth's Monday.
     */
    @Test fun autoLogLogsTheDayAgainAfterFlyingWest() = runBlocking {
        val med = medicine(autoLog = true)
        assertEquals(1, medications.autoLogTodaysDueDoses().size)

        flyToPerth()
        assertEquals(1, medications.autoLogTodaysDueDoses().size)
        assertEquals(1, db.backup().snapshot().medicationLogs.count { it.deletedAt == null })
        assertTrue(medications.loggedSlots(med, monday).isNotEmpty())
    }

    @Test fun aPeriodDayReadsAsTheDayBeforeAfterFlyingWest() = runBlocking {
        val cycle = CycleRepository(db.cycle(), { "o" }, phone)
        cycle.togglePeriodDay(monday)

        flyToPerth()
        assertFalse(cycle.isPeriodDay(monday))
        assertTrue(cycle.isPeriodDay(sunday))
    }

    /** Since P1c, saving it again updates the one record (Monday's key), moved onto Perth's Monday. */
    @Test fun aSleepEntryShowsOnNoDayAfterFlyingWestAndSavingAgainUpdatesIt() = runBlocking {
        val activity = ActivityRepository(db.activityLogs(), phone) { "o" }
        activity.saveManualSleep(monday, 7.5)

        flyToPerth()
        assertNull(activity.manualSleep(monday))
        assertNull(activity.manualSleep(sunday))
        activity.saveManualSleep(monday, 6.0)
        assertEquals(1, db.backup().snapshot().activityLogs.count { it.activityID == "sleep" && it.deletedAt == null })
        assertEquals(6.0, activity.manualSleep(monday)!!, 0.0)
    }

    /** Flying east, doses and period days stay on their day; the sleep entry is still lost from view. */
    @Test fun flyingEastKeepsDosesAndPeriodDaysButNotTheSleepEntry() = runBlocking {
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
        assertTrue(medications.isTaken(med, monday, null))
        assertTrue(cycle.isPeriodDay(monday))
        assertNull(activity.manualSleep(monday))
    }
}
