package com.therecalibrationyears.keel.domain

import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset

/**
 * Which day a dose, an activity or a period day is on (iOS `EntryDays`; plan P1e, finding R6).
 * Each keeps the day she logged it for, its `day` (yyyy-MM-dd), on every phone and in every time
 * zone: a Monday dose logged in Sydney is still Monday's after a flight to Perth, a restore in Los
 * Angeles, or a sync to a phone in London. Its id comes from that day too (P1c).
 *
 * Its `date` is where that day starts on this phone, which is how every screen finds it. When the
 * phone's time zone changes, each `date` moves to the start of its day in the new zone, so nothing
 * moves to another day and nothing is logged twice. A check-in is a moment, not a day: it shows on
 * the day it falls on where the phone is.
 *
 * `fixtures/sync/days.json` lists moments in seven zones and the day each is on; both suites check
 * both apps against it.
 */
object EntryDays {
    /** Where [day] starts in [zone]: midnight, or the first moment after it where the clocks go forward at midnight. */
    fun start(day: LocalDate, zone: ZoneId): Instant = day.atStartOfDay(zone).toInstant()

    /**
     * A record's day: its own, or for one an earlier build wrote (none yet, or not a date), the
     * day it was logged for ([dayOfEarlierRecord]).
     */
    fun dayOf(day: String, date: Instant, zone: ZoneId): LocalDate =
        day.takeIf { it.isNotEmpty() }?.let { runCatching { LocalDate.parse(it) }.getOrNull() } ?: dayOfEarlierRecord(date, zone)

    /**
     * The day a record an earlier build wrote (with no day of its own) is for. Every build stored
     * it as the start of the day in the zone the phone was in then, so: the day it starts in
     * [zone], if it starts one there; otherwise the day it starts at the one UTC offset from -10:00
     * to +13:45 where it's midnight (Hawaii to New Zealand's daylight saving, Tonga and Samoa:
     * only a few small Pacific islands are outside it). So a dose logged in Sydney on 1.0.x is
     * still that day's when the update first opens in Perth, or its backup is restored there. A
     * date that's no offset's midnight takes the day it falls on in [zone].
     */
    fun dayOfEarlierRecord(date: Instant, zone: ZoneId): LocalDate {
        val here = date.atZone(zone).toLocalDate()
        if (start(here, zone) == date || date.nano != 0) return here
        var offset = Math.floorMod(DAY - Math.floorMod(date.epochSecond, DAY), DAY)
        if (offset > LATEST) offset -= DAY // past +13:45: the other side
        if (offset < EARLIEST || offset % QUARTER_HOUR != 0L) return here // before -10:00, or not a zone's
        return LocalDateTime.ofEpochSecond(date.epochSecond + offset, 0, ZoneOffset.UTC).toLocalDate()
    }

    private const val DAY = 86_400L
    private const val EARLIEST = -36_000L // -10:00
    private const val LATEST = 49_500L // +13:45
    private const val QUARTER_HOUR = 900L

    /** Where a record belongs in [zone]: its day and that day's start, or null when it's there already. */
    fun placed(day: String, date: Instant, zone: ZoneId): Pair<String, Instant>? {
        val kept = dayOf(day, date, zone)
        val start = start(kept, zone)
        return if (kept.toString() == day && start == date) null else kept.toString() to start
    }
}
