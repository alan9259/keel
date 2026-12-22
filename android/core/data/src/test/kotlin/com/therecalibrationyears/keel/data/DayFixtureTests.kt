package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.ActivityLogEntity
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.domain.DayAmount
import com.therecalibrationyears.keel.domain.DoseSchedule
import com.therecalibrationyears.keel.domain.DoseSlot
import com.therecalibrationyears.keel.domain.EntryDays
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.Mood
import com.therecalibrationyears.keel.domain.NaturalKeys
import com.therecalibrationyears.keel.domain.TreatmentDraft
import com.therecalibrationyears.keel.domain.TreatmentKind
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/DayFixtureTests.swift: which day each entry is on, across time zones (plan
 * P1e, finding R6). `fixtures/sync/days.json` (written by Python's zoneinfo) lists moments in seven
 * zones and the day each is on; the iOS suite checks the same file.
 *
 * A dose, an activity and a period day keep the day she logged them for, on every phone and in
 * every zone, their dates at the start of that day where the phone is. A check-in is a moment: it
 * shows on the day it falls on where the phone is.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class DayFixtureTests {
    private class Case(json: JsonObject) {
        val name = json.getValue("name").jsonPrimitive.content
        val instant: Instant = Instant.parse(json.getValue("instant").jsonPrimitive.content)
        val zone: ZoneId = ZoneId.of(json.getValue("zone").jsonPrimitive.content)
        val day: LocalDate = LocalDate.parse(json.getValue("day").jsonPrimitive.content)
        val startOfDay = json.getValue("startOfDay").jsonObject.mapValues { Instant.parse(it.value.jsonPrimitive.content) }
        val checkInDay = json.getValue("checkInDay").jsonObject.mapValues { LocalDate.parse(it.value.jsonPrimitive.content) }
    }

    /** A phone she carries across time zones. */
    private class Phone(var zone: ZoneId, var now: Instant) : KeelClock {
        override fun now(): Instant = now
        override fun zone(): ZoneId = zone
    }

    private val root = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "fixtures").isDirectory }
    private val fixture = Json.parseToJsonElement(File(root, "fixtures/sync/days.json").readText()).jsonObject
    private val zones = fixture.getValue("zones").jsonArray.map { ZoneId.of(it.jsonPrimitive.content) }
    private val cases = fixture.getValue("cases").jsonArray.map { Case(it.jsonObject) }.also { assertEquals(21, it.size) }
    private val earlierBuilds = fixture.getValue("earlierBuilds").jsonArray.map { it.jsonObject }

    /** The day function and where each day starts, in every zone. */
    @Test fun everyMomentIsOnItsDayAndEveryDayStartsWhereTheFixtureSays() {
        for (c in cases) {
            assertEquals(c.name, c.day, c.instant.atZone(c.zone).toLocalDate())
            for (zone in zones) {
                assertEquals("${c.name}, in $zone", c.startOfDay.getValue(zone.id), EntryDays.start(c.day, zone))
                assertEquals("${c.name}, in $zone", c.checkInDay.getValue(zone.id), c.instant.atZone(zone).toLocalDate())
            }
        }
    }

    /**
     * Each kind of entry, logged through the app's own code at the case's moment, is on the case's
     * day with its key's id; then on a phone in each zone it's still there, and not on the days
     * either side.
     */
    @Test fun everyEntryStaysOnItsDayInEveryZone() = runBlocking {
        for (c in cases) {
            val db: MainDatabase = inMemoryDatabase()
            try {
                val phone = Phone(c.zone, c.instant)
                val medications = MedicationRepository(db.medications(), { "o" }, phone)
                val cycle = CycleRepository(db.cycle(), { "o" }, phone)
                val activity = ActivityRepository(db.activityLogs(), phone) { "o" }
                val med = medications.add(
                    TreatmentDraft(name = "Estradiol gel", kind = TreatmentKind.TREATMENT, schedule = DoseSchedule(slots = listOf(DoseSlot(weekdays = (1..7).toSet(), hour = null)))),
                )
                val today = phone.now.atZone(phone.zone).toLocalDate() // as the screens take it
                medications.setTaken(med, today, null, taken = true)
                medications.setTaken(med, today, "morning", taken = true)
                cycle.togglePeriodDay(today)
                activity.setAmount("water", today, 5.0)
                activity.saveManualSleep(today, 7.5)
                activity.setEating("eat.protein", today, true)

                val stored = db.backup().snapshot()
                assertEquals(c.name, setOf(NaturalKeys.medicationLogId(med.id, c.day, null), NaturalKeys.medicationLogId(med.id, c.day, "morning")), stored.medicationLogs.map { it.id }.toSet())
                assertEquals(c.name, listOf("water", "sleep", "eat.protein").map { NaturalKeys.activityLogId(it, c.day) }.toSet(), stored.activityLogs.map { it.id }.toSet())
                assertEquals(c.name, listOf(NaturalKeys.cycleEntryId("periodStart", c.day)), stored.cycleEntries.map { it.id })

                for (zone in listOf(c.zone) + zones) {
                    val label = "${c.name}, then in $zone"
                    phone.zone = zone
                    db.entryDays().keepOnTheirDays(zone)
                    val now = db.backup().snapshot()
                    val placed = now.medicationLogs.map { it.day to it.date } + now.activityLogs.map { it.day to it.date } + now.cycleEntries.map { it.day to it.date }
                    assertEquals(label, List(6) { c.day.toString() to c.startOfDay.getValue(zone.id) }, placed)

                    assertTrue(label, medications.isTaken(med, c.day, null))
                    assertTrue(label, medications.isTaken(med, c.day, "morning"))
                    assertTrue(label, cycle.isPeriodDay(c.day))
                    assertEquals(label, 7.5, activity.manualSleep(c.day)!!, 0.0)
                    assertEquals(
                        label, setOf(DayAmount("water", c.day, 5.0), DayAmount("sleep", c.day, 7.5), DayAmount("eat.protein", c.day, 1.0)),
                        activity.observeAll().first().toSet(),
                    )
                    for (other in listOf(c.day.minusDays(1), c.day.plusDays(1))) {
                        assertFalse(label, medications.isTaken(med, other, null))
                        assertFalse(label, cycle.isPeriodDay(other))
                        assertNull(label, activity.manualSleep(other))
                    }
                }
            } finally {
                db.close()
            }
        }
    }

    /**
     * A record an earlier build wrote has no day, only its date: the start of its day where it was
     * logged. Today's build works the day out from that, wherever it first opens it, so a Sydney
     * dose from versionCode 6 is still that day's when the update first opens in Perth.
     */
    @Test fun aRecordFromAnEarlierBuildIsOnTheDayItWasLoggedWhereverItsFirstOpened() = runBlocking {
        for (c in cases) {
            val written = c.startOfDay.getValue(c.zone.id)
            for (zone in zones) assertEquals("${c.name}, opened in $zone", c.day, EntryDays.dayOfEarlierRecord(written, zone))
        }
        for (e in earlierBuilds) {
            fun text(name: String) = e.getValue(name).jsonPrimitive.content
            assertEquals(text("name"), LocalDate.parse(text("day")), EntryDays.dayOfEarlierRecord(Instant.parse(text("date")), ZoneId.of(text("zone"))))
        }
        // And through the launch step, rows as an earlier build left them (no day).
        for (zone in zones) {
            val db = inMemoryDatabase()
            try {
                val t = Instant.EPOCH
                cases.forEachIndexed { i, c ->
                    db.activityLogs().upsert(ActivityLogEntity("A$i", c.startOfDay.getValue(c.zone.id), "", "water", 1.0, "manual", "o", t, t))
                }
                assertTrue(db.entryDays().keepOnTheirDays(zone))
                val rows = db.backup().snapshot().activityLogs.associateBy { it.id }
                cases.forEachIndexed { i, c ->
                    assertEquals("${c.name}, opened in $zone", c.day.toString() to c.startOfDay.getValue(zone.id), rows.getValue("A$i").let { it.day to it.date })
                }
            } finally {
                db.close()
            }
        }
    }

    /** A check-in keeps its moment and shows on the day that moment falls on where the phone is. */
    @Test fun aCheckInShowsOnTheDayItFallsOnWhereThePhoneIs() = runBlocking {
        for (c in cases) {
            val db = inMemoryDatabase()
            try {
                val phone = Phone(c.zone, c.instant)
                val checkIn = CheckInRepository(db.checkIns(), { "o" }, phone).create(Mood.OKAY, 60, null, emptyList(), c.instant)
                for (zone in zones) {
                    phone.zone = zone
                    assertEquals(c.name, c.instant, checkIn.date)
                    assertEquals("${c.name}, in $zone", c.checkInDay.getValue(zone.id), checkIn.date.atZone(phone.zone()).toLocalDate())
                }
            } finally {
                db.close()
            }
        }
    }
}
