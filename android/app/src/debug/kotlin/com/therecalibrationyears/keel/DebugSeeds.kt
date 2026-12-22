package com.therecalibrationyears.keel

import com.therecalibrationyears.keel.data.db.ActivityLogEntity
import com.therecalibrationyears.keel.data.db.CheckInEntity
import com.therecalibrationyears.keel.data.db.CheckInSymptomEntity
import com.therecalibrationyears.keel.data.db.CycleEntryEntity
import com.therecalibrationyears.keel.data.db.MedicationEntity
import com.therecalibrationyears.keel.data.db.SymptomEntity
import com.therecalibrationyears.keel.domain.CycleEntryType
import com.therecalibrationyears.keel.domain.FlowLevel
import com.therecalibrationyears.keel.domain.Mood
import com.therecalibrationyears.keel.domain.DoseSchedule
import com.therecalibrationyears.keel.domain.DoseSlot
import com.therecalibrationyears.keel.domain.DoseUnit
import com.therecalibrationyears.keel.domain.TreatmentDraft
import com.therecalibrationyears.keel.domain.TreatmentKind
import java.time.Duration
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.flow.first
import android.util.Log
import com.therecalibrationyears.keel.domain.GPPeriod
import com.therecalibrationyears.keel.domain.GPSummaryInputs
import com.therecalibrationyears.keel.gpsummary.GPSummaryFonts
import com.therecalibrationyears.keel.gpsummary.GPSummaryPdfRenderer
import java.io.File

/**
 * Debug-only sample records for screenshots, mirroring the iOS harness seeds
 * (`-uitReset`, `-uitSeedCheckIn`, `-uitSeedMed`, `-uitSeedEnergyMix`, `-uitSeedWeek`), so the two apps can
 * be compared side by side from the same records. Exempt from the
 * no-fake-data rule because it never ships (src/debug).
 */
internal class DebugSeeds(private val container: AppContainer) {
    private val db = container.database
    private val clock = container.clock
    private fun id() = UUID.randomUUID().toString().uppercase()

    suspend fun reset() {
        val now = clock.now()
        db.checkIns().observeLive().first().forEach { db.checkIns().upsert(it.copy(deletedAt = now, updatedAt = now)) }
        // Removed from her list (iOS archives them), so nothing lingers under "No longer taking".
        db.medications().live().forEach { db.medications().upsert(it.copy(isActive = false, deletedAt = now, updatedAt = now)) }
        db.cycle().observeLive().first().forEach { db.cycle().upsert(it.copy(deletedAt = now, updatedAt = now)) }
    }

    /**
     * Regular-ish recent cycles (28, 29, 27 days) and a current period with varying flow
     * (iOS -uitSeedCycle), so the timeline shows a cycle in progress and an estimate.
     */
    suspend fun cycle() {
        val owner = container.identity.continueLocally()
        val now = clock.now()
        val today = now.atZone(clock.zone()).toLocalDate()
        fun entry(offset: Long, level: FlowLevel) = CycleEntryEntity(
            id(), today.plusDays(offset).atStartOfDay(clock.zone()).toInstant(), today.plusDays(offset).toString(), CycleEntryType.PERIOD_START.raw, level.raw,
            ownerID = owner, createdAt = now, updatedAt = now,
        )
        listOf(-84L, -56L, -27L).forEach { db.cycle().upsert(entry(it, FlowLevel.MEDIUM)) }
        listOf(FlowLevel.HEAVY, FlowLevel.MEDIUM, FlowLevel.LIGHT, FlowLevel.SPOTTING)
            .forEachIndexed { i, level -> db.cycle().upsert(entry(-3L + i, level)) }
    }

    /** One representative check-in (iOS -uitSeedCheckIn). */
    suspend fun checkIn() {
        val owner = container.identity.continueLocally()
        val now = clock.now()
        val c = CheckInEntity(id(), now, Mood.OKAY.raw, 62, "Slept poorly, a bit foggy today.", ownerID = owner, createdAt = now, updatedAt = now)
        db.checkIns().upsert(c)
        listOf("Brain fog" to 2, "Hot flushes" to 3, "Anxious" to 1).forEach { (name, severity) ->
            val symptom = symptom(name)
            db.checkIns().upsertLink(CheckInSymptomEntity(id(), c.id, symptom.id, severity, ownerID = owner, createdAt = now, updatedAt = now))
        }
    }

    /**
     * Someone due a review ask (iOS -uitReviewPrompt): onboarded 20 days ago, check-ins on six
     * earlier days, then a new "Good" entry saved through the app's own save. With
     * `askedThisVersion`, Keel already asked in this version (200 days ago), so it mustn't
     * ask again. Run on a fresh install (`pm clear`). Logged as KEEL_REVIEW.
     */
    suspend fun reviewPrompt(askedThisVersion: Boolean) {
        // Twenty days in, she answered the Health Connect offer long ago (add uitHealthOffer to show it anyway).
        container.settings.setHealthConnectOfferDeclined(true)
        val owner = container.identity.continueLocally()
        val now = clock.now()
        container.users.markOnboardingCompleted(at = now.minus(Duration.ofDays(20)))
        (1L..6L).map { now.minus(Duration.ofDays(it)) }.forEach { at ->
            db.checkIns().upsert(CheckInEntity(id(), at, Mood.OKAY.raw, 50, null, ownerID = owner, createdAt = at, updatedAt = at))
        }
        val controller = container.controller
        if (askedThisVersion) container.settings.setReviewAsked(now.minus(Duration.ofDays(200)), controller.appInfo.shortVersion)
        val today = now.atZone(clock.zone()).toLocalDate()
        controller.saveCheckIn(
            com.therecalibrationyears.keel.checkin.CheckInRequest(Mood.GOOD, today),
            com.therecalibrationyears.keel.checkin.CheckInDraft(),
        )
        Log.i("KEEL_REVIEW", "decided ask=${controller.reviewAskPending.value} askedThisVersion=$askedThisVersion version=${controller.appInfo.shortVersion}") // not-copy: log
    }

    /** Two supplements, each due at 8:00 every day (iOS -uitSeedMed). */
    suspend fun medications() {
        container.identity.continueLocally()
        listOf(Triple("Magnesium", 400.0, DoseUnit.MG), Triple("Vitamin D", 2000.0, DoseUnit.IU)).forEach { (name, amount, unit) ->
            container.medications.add(
                TreatmentDraft(name, TreatmentKind.SUPPLEMENT, doseAmount = amount, doseUnit = unit,
                    schedule = DoseSchedule(slots = listOf(DoseSlot(hour = 8, minute = 0)))),
            )
        }
    }

    /** Drained, Drained, Charged at 9:00 on three days (iOS -uitSeedEnergyMix: the Home Energy label check). */
    suspend fun energyMix() {
        val owner = container.identity.continueLocally()
        val today = clock.now().atZone(clock.zone()).toLocalDate()
        listOf(-2L to 20, -1L to 20, 0L to 100).forEach { (offset, energy) ->
            val at = today.plusDays(offset).atTime(9, 0).atZone(clock.zone()).toInstant()
            db.checkIns().upsert(CheckInEntity(id(), at, Mood.OKAY.raw, energy, ownerID = owner, createdAt = at, updatedAt = at))
        }
    }

    /** Seven days of Okay entries at this time of day, with sleep (iOS -uitSeedWeek). */
    suspend fun week() {
        val owner = container.identity.continueLocally()
        val zone = clock.zone()
        val now = clock.now()
        val energies = listOf(45, 60, 52, 74, 58, 80, 66)
        val sleeps = listOf(6.0, 7.5, 5.5, 8.0, 6.5, 7.0, 8.5)
        (0..6).forEach { i ->
            val at = now.atZone(zone).minusDays(6L - i).toInstant()
            db.checkIns().upsert(CheckInEntity(id(), at, Mood.OKAY.raw, energies[i], ownerID = owner, createdAt = at, updatedAt = at))
            val midnight = at.atZone(zone).toLocalDate().atStartOfDay(zone).toInstant()
            // Seeding again on a later day replaces that night rather than adding a second row.
            val existing = db.activityLogs().liveOn("sleep", midnight)
            val night = at.atZone(zone).toLocalDate().toString()
            db.activityLogs().upsert(ActivityLogEntity(existing?.id ?: id(), midnight, night, "sleep", sleeps[i], ownerID = owner, createdAt = midnight, updatedAt = midnight))
        }
    }

    private suspend fun symptom(name: String): SymptomEntity =
        db.symptoms().allLive().firstOrNull { it.name == name }
            ?: clock.now().let { now ->
                SymptomEntity(id(), name, "body", ownerID = "", createdAt = now, updatedAt = now).also { db.symptoms().upsert(it) }
            }

    /**
     * The iOS `-uitGPSummary` probe: a realistic 12-week picture (same seed as iOS, so the two
     * PDFs can be compared), rendered through the real service and renderer to
     * files/keel-gp-summary.pdf, then logged: path, size, overflow, and the metadata left in.
     * Pull it with `adb shell run-as <package> cat files/keel-gp-summary.pdf > gp.pdf`.
     */
    suspend fun gpSummaryProbe() {
        reset()
        val owner = container.identity.continueLocally()
        val zone = clock.zone()
        val now = clock.now()
        val today = now.atZone(zone).toLocalDate()
        val names = listOf("Trouble sleeping", "Hot flushes", "Anxious", "Brain fog", "Joint pain", "Night sweats", "Irritable", "Low mood")
        val picks = names.map { symptom(it) }
        val moods = listOf(Mood.OKAY, Mood.GOOD, Mood.LOW, Mood.DIFFICULT)
        for (i in 0 until 84 step 2) {
            val day = today.minusDays(i.toLong()).atStartOfDay(zone).toInstant()
            val alcohol = if (i % 6 == 0) (i / 6) % 3 else null // some days, zero included
            val c = CheckInEntity(id(), day, moods[i / 2 % 4].raw, 20 + (i % 5) * 20, alcoholCount = alcohol, ownerID = owner, createdAt = day, updatedAt = day)
            db.checkIns().upsert(c)
            picks.take((i / 2 % 5) + 1).forEach { sym ->
                db.checkIns().upsertLink(CheckInSymptomEntity(id(), c.id, sym.id, severity = (i % 3) + 1, ownerID = owner, createdAt = day, updatedAt = day))
            }
        }
        // Cycle: two period runs and a standalone spotting day.
        fun cycleDay(daysAgo: Long, level: FlowLevel) = CycleEntryEntity(
            id(), today.minusDays(daysAgo).atStartOfDay(zone).toInstant(), today.minusDays(daysAgo).toString(), CycleEntryType.PERIOD_START.raw, level.raw,
            ownerID = owner, createdAt = now, updatedAt = now,
        )
        listOf(70L, 69L, 68L, 42L, 41L, 40L).forEach { db.cycle().upsert(cycleDay(it, FlowLevel.UNSPECIFIED)) }
        db.cycle().upsert(cycleDay(20, FlowLevel.SPOTTING))
        // Treatment, including a stopped MHT (shows "Stopped [date]") and a stopped supplement
        // (a "stopped X" change but no supplement row).
        fun med(name: String, dose: String, timing: String, kind: String, group: String? = null, active: Boolean = true,
                started: Instant? = null, changed: Instant? = null, stopped: Instant? = null) = MedicationEntity(
            id(), name, dosage = dose, timing = timing, kindRaw = kind, catalogGroupID = group, isActive = active,
            date = started, doseChangedAt = changed, stoppedAt = stopped, ownerID = owner, createdAt = now, updatedAt = now,
        )
        val days = { n: Long -> now.minus(Duration.ofDays(n)) }
        listOf(
            med("Oestrogel", "2 pumps", "Morning", "treatment", "oestrogen", started = days(200), changed = days(14)),
            med("Magnesium glycinate", "400mg", "Night", "supplement"),
            med("Sertraline", "50mg", "Morning", "treatment"),
            med("Estradot patch", "50mcg", "", "treatment", "oestrogen", active = false, stopped = days(21)),
            med("Evening primrose oil", "1000mg", "", "supplement", active = false, stopped = days(30)),
        ).forEach { db.medications().upsert(it) }
        container.users.updateBasicInfo(firstName = "Mischa", lastName = null, birthYear = 1977, mobile = null, email = null)

        val inputs = GPSummaryInputs(
            period = GPPeriod.TwelveWeeks, includeName = true, includeAge = true,
            priorities = listOf("Get on top of the night sweats", "Talk through mood dips", "Sleep"),
            impactAreas = listOf("Sleep", "Work or concentration", "Emotional wellbeing"), impactOverall = "Significant",
            questions = listOf("Should I adjust my MHT dose?", "Is a blood test worth doing?"),
        )
        val document = container.controller.gpSummaryActions.document(inputs)
        val renderer = GPSummaryPdfRenderer(document, GPSummaryFonts.load(container.appContext))
        val bytes = renderer.render()
        val file = File(container.appContext.filesDir, "keel-gp-summary.pdf").apply { writeBytes(bytes) }
        val text = String(bytes, Charsets.ISO_8859_1)
        fun value(key: String) = Regex("$key\\s*(\\([^)]*\\)|<[^>]*>)").find(text)?.groupValues?.get(1) ?: "absent"
        Log.i("KeelDebug", "KEEL_GPSUMMARY path=${file.path} bytes=${bytes.size} pageOneOverflow=${renderer.pageOneOverflowed} pageTwoOverflow=${renderer.pageTwoOverflowed}")
        Log.i("KeelDebug", "KEEL_GPSUMMARY producer='${value("/Producer")}' creator='${value("/Creator")}' author='${value("/Author")}' title='${value("/Title")}' created='${value("/CreationDate")}'")
        Log.i("KeelDebug", "KEEL_GPSUMMARY alcoholLine='${document.alcoholLine}' includeAlcohol=${document.includeAlcohol} name='${document.name}' age=${document.age}")
    }

    /** A medicine due in 2 minutes and the daily check-in in 3, each laid out as she'd set them. */
    /** [remindSoon], with the medicine set to log its doses automatically (D22: only while Keel is open). */
    suspend fun remindSoonAutoLog() {
        remindSoon()
        val dao = container.database.medications()
        dao.active().filter { it.name == "Magnesium" }.forEach { dao.upsert(it.copy(autoLogDoses = true)) }
        container.controller.reminders.refreshMedicationReminders()
    }

    suspend fun remindSoon() {
        val now = clock.now().atZone(clock.zone())
        val dose = now.plusMinutes(2)
        container.controller.medicationsActions.add(
            com.therecalibrationyears.keel.domain.TreatmentDraft(
                name = "Magnesium", kind = com.therecalibrationyears.keel.domain.TreatmentKind.SUPPLEMENT,
                schedule = com.therecalibrationyears.keel.domain.DoseSchedule(
                    slots = listOf(com.therecalibrationyears.keel.domain.DoseSlot(hour = dose.hour, minute = dose.minute)),
                ),
            ),
        )
        val checkIn = now.plusMinutes(3)
        val config = container.settings.reminderConfig.first()
        container.settings.setReminderConfig(config.copy(checkInHour = checkIn.hour, checkInMinute = checkIn.minute))
        container.controller.reminders.rescheduleLifestyleReminder(com.therecalibrationyears.keel.domain.ReminderKinds.DAILY_CHECK_IN)
    }
}
