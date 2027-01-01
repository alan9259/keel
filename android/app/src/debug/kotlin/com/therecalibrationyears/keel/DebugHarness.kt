package com.therecalibrationyears.keel

import android.content.Intent
import com.therecalibrationyears.keel.gpsummary.GPSummaryStep
import com.therecalibrationyears.keel.domain.ActivityPeriod
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.StoreOpening
import java.time.LocalDate
import androidx.compose.runtime.Composable
import com.therecalibrationyears.keel.designsystem.ColourMode
import com.therecalibrationyears.keel.onboarding.OnboardingStep

/**
 * Debug-only launch hooks, the Android counterpart of the iOS `-uit*` launch arguments
 * (Keel/App/DebugHarness.swift). Drive them with intent extras, for example:
 *
 *   adb shell am start -n com.therecalibrationyears.keel/.MainActivity \
 *     --es uitScreen gallery --es uitTheme slate --ez uitDark true --ez uitScrollToBottom true
 *
 *   uitOnboarded true        skip onboarding, land in the app (iOS -uitOnboarded)
 *   uitForceOnboarding true  show onboarding even when already onboarded (iOS -uitForceOnboarding)
 *   uitOnboardStep <step>    start onboarding at welcome, right_place, create_account,
 *                            pathway, health or ready (iOS -uitOnboardPathway etc.)
 *   uitRoute <route>         push cycle, medications, patterns, more, gp_summary or reminders
 *   uitReset true            soft-delete check-ins and remove medicines first
 *   uitSeedCheckIn / uitSeedMed / uitSeedEnergyMix / uitSeedWeek true   sample records
 *   uitReminderExplainer true  queue the "Gentle reminders" explanation (iOS -uitReminderExplainer)
 *   uitRemindSoon true       a medicine due in 2 minutes and the check-in in 3, to watch them fire
 *   uitGPStep <step>         the GP Visit Summary opens at review, details or preview (iOS -uitGPReview etc.)
 *   uitGPSummary true        seed a 12-week picture and write its GP summary PDF to files/keel-gp-summary.pdf,
 *                            logging KEEL_GPSUMMARY lines (iOS -uitGPSummary)
 *   uitHealthOffer true      Home offers "Connect to Health Connect?" (iOS -uitHealthOffer)
 *   uitHealthSeed true       write a known week into Health Connect (DebugHealth lists the values)
 *   uitHealthProbe true      log what Keel reads from Health Connect as KEEL_HEALTH lines
 *   uitSyncProbe true        sign in to the fake sync server, one pass, log counts as KEEL_SYNCPROBE
 *                            (uitSyncProbeRestore <path> restores that backup first)
 *   P4's script, run in this order after the seeds, each logging a KEEL_ line (iOS the same):
 *   uitRestore <path>        restore a backup file, as the restore screen does (KEEL_RESTORE)
 *   uitSignInEmail <email> uitSignInPassword <password>
 *                            sign in to a dev test account, one pass, log KEEL_SIGNIN (iOS -uitSignIn)
 *   uitSyncNow true          one pass on a phone already signed in (KEEL_SYNCNOW)
 *   uitExportTo <path>       write this phone's backup to the path, relative to files/ (e.g. export.keelbackup) (KEEL_EXPORT)
 *   uitBackupConnecting true Back up and sync opens at its sign-in form (iOS -uitBackupConnecting)
 *   uitReviewPrompt true     someone due a review ask saves a new "Good" entry; logs KEEL_REVIEW
 *                            (iOS -uitReviewPrompt; add uitReviewAskedThisVersion for the "already asked" case)
 *   uitStoreRecovery <why>   preview "Keel can't open your entries" (low_storage or could_not_open)
 *                            without touching her databases; Try again or Start fresh leaves it
 *   uitDevPing true          ask the Supabase dev project over HTTPS, logging KEEL_DEVPING lines
 *                            (iOS -uitDevPing; plan P0 tooling spike)
 *
 * Never compiled into release builds (see src/release).
 */
object DebugHarness {
    var themeId: String? = null
        private set
    var colourMode: ColourMode? = null
        private set
    var screen: String? = null
        private set
    var scrollToBottom: Boolean = false
        private set
    var forcedOnboarded: Boolean = false
        private set
    var forceOnboarding: Boolean = false
        private set
    var onboardingStartStep: OnboardingStep? = null
        private set
    var initialRoute: MainRoute? = null
        private set
    private var seeds: List<String> = emptyList()
    /** `--es uitActivitiesPeriod week` (or month): Activities opens on that view. */
    var activitiesPeriod: ActivityPeriod? = null
        private set

    /** `--es uitGPStep review` (or details, preview): the GP Visit Summary opens at that step. */
    var gpInitialStep: GPSummaryStep? = null
        private set

    /** `--ez uitHealthOffer true`: Home offers "Connect to Health Connect?" whatever the state (iOS -uitHealthOffer). */
    var forceHealthOffer: Boolean = false
        private set

    /** `--ez uitCycleSheet true`: the Cycle screen opens the log sheet for two days ago. */
    private var cycleSheet = false
    private var reviewAskedThisVersion = false

    /** A preview of the recovery screen with this wording (her databases are left alone). */
    fun storeRecovery(intent: Intent): StoreOpening.Reason? = intent.getStringExtra("uitStoreRecovery")?.let { raw ->
        StoreOpening.Reason.entries.firstOrNull { it.name.equals(raw, ignoreCase = true) }
    }

    fun cycleSheetDay(clock: KeelClock): LocalDate? =
        if (cycleSheet) clock.now().atZone(clock.zone()).toLocalDate().minusDays(2) else null

    /**
     * Reads the launch's extras. [firstCreation] is false when Android recreates the activity (a
     * rotation, a colour mode change): the look carries over, but nothing that acts (seeds, restore,
     * sign-in, export) runs a second time.
     */
    fun apply(intent: Intent, firstCreation: Boolean = true) {
        themeId = intent.getStringExtra("uitTheme")
        colourMode = when {
            intent.hasExtra("uitDark") -> if (intent.getBooleanExtra("uitDark", false)) ColourMode.DARK else ColourMode.LIGHT
            else -> null
        }
        screen = intent.getStringExtra("uitScreen")
        scrollToBottom = intent.getBooleanExtra("uitScrollToBottom", false)
        forcedOnboarded = intent.getBooleanExtra("uitOnboarded", false)
        forceOnboarding = intent.getBooleanExtra("uitForceOnboarding", false)
        onboardingStartStep = intent.getStringExtra("uitOnboardStep")?.let { raw ->
            OnboardingStep.entries.firstOrNull { it.name.equals(raw, ignoreCase = true) }
        }
        initialRoute = MainRoute.fromDebugName(intent.getStringExtra("uitRoute"))
        cycleSheet = intent.getBooleanExtra("uitCycleSheet", false)
        forceHealthOffer = intent.getBooleanExtra("uitHealthOffer", false)
        reviewAskedThisVersion = intent.getBooleanExtra("uitReviewAskedThisVersion", false)
        gpInitialStep = intent.getStringExtra("uitGPStep")?.let { raw -> GPSummaryStep.entries.firstOrNull { it.name.equals(raw, ignoreCase = true) } }
        activitiesPeriod = intent.getStringExtra("uitActivitiesPeriod")?.let { raw -> ActivityPeriod.entries.firstOrNull { it.name.equals(raw, ignoreCase = true) } }
        if (!firstCreation) return
        seeds = listOf("uitReset", "uitSeedMed", "uitSeedCheckIn", "uitSeedEnergyMix", "uitSeedWeek", "uitReminderExplainer", "uitExactTimingAgain", "uitRemindSoon", "uitRemindSoonAutoLog", "uitTopUpNow", "uitSeedCycle", "uitGPSummary", "uitHealthSeed", "uitHealthProbe", "uitReviewPrompt", "uitDevPing", "uitSyncProbe")
            .filter { intent.getBooleanExtra(it, false) }
        syncProbeRestore = intent.getStringExtra("uitSyncProbeRestore")
        signIn = intent.getStringExtra("uitSignInEmail")?.let { it to intent.getStringExtra("uitSignInPassword").orEmpty() }
        restore = intent.getStringExtra("uitRestore")
        syncNow = intent.getBooleanExtra("uitSyncNow", false)
        exportTo = intent.getStringExtra("uitExportTo")
        backupConnecting = intent.getBooleanExtra("uitBackupConnecting", false)
    }

    /** `uitSignInEmail` and `uitSignInPassword`: a dev test account to sign in to. */
    private var signIn: Pair<String, String>? = null
    /** P4's script: a backup to restore, a pass to run, and where to write this phone's backup. */
    private var restore: String? = null
    private var syncNow = false
    private var exportTo: String? = null
    /** `uitBackupConnecting`: Back up and sync opens at its form. */
    private var backupConnecting = false

    /** `uitSyncProbeRestore`: a backup the sync probe restores first. */
    private var syncProbeRestore: String? = null

    /** Writes the requested sample records (in this order: reset, medicines, then entries). */
    suspend fun seed(container: AppContainer) {
        val s = DebugSeeds(container)
        // Taken and cleared first: if the activity is recreated part way, nothing runs twice.
        val seeds = this.seeds.also { this.seeds = emptyList() }
        val restore = this.restore.also { this.restore = null }
        val signIn = this.signIn.also { this.signIn = null }
        val syncNow = this.syncNow.also { this.syncNow = false }
        val exportTo = this.exportTo.also { this.exportTo = null }
        val backupConnecting = this.backupConnecting.also { this.backupConnecting = false }
        seeds.forEach {
            when (it) {
                "uitReset" -> s.reset()
                "uitSeedMed" -> s.medications()
                "uitSeedCheckIn" -> s.checkIn()
                "uitSeedEnergyMix" -> s.energyMix()
                "uitSeedWeek" -> s.week()
                "uitReminderExplainer" -> container.settings.setNotificationExplainerPending(true)
                "uitExactTimingAgain" -> container.settings.setExactTimingOffered(false) // "Reminders on time" can show again
                "uitRemindSoon" -> s.remindSoon()
                "uitRemindSoonAutoLog" -> s.remindSoonAutoLog()
                // The daily reminder top-up, once, now (WorkManager won't run the daily job early).
                "uitTopUpNow" -> androidx.work.WorkManager.getInstance(container.appContext)
                    .enqueue(androidx.work.OneTimeWorkRequestBuilder<ReminderTopUpWorker>().build())
                "uitSeedCycle" -> s.cycle()
                "uitGPSummary" -> s.gpSummaryProbe()
                "uitHealthSeed" -> DebugHealth(container).seed()
                "uitHealthProbe" -> DebugHealth(container).probe()
                "uitReviewPrompt" -> s.reviewPrompt(reviewAskedThisVersion)
                "uitDevPing" -> DebugDevPing.ping()
                "uitSyncProbe" -> DebugSync.probe(container, syncProbeRestore)
            }
        }
        if (backupConnecting && container.sync.mode() == com.therecalibrationyears.keel.sync.SyncMode.LOCAL_ONLY) container.sync.chooseToSync()
        restore?.let { DebugSync.restore(container, it) }
        signIn?.let { (email, password) -> DebugSync.signIn(container, email, password) }
        if (syncNow) DebugSync.syncNow(container)
        exportTo?.let { DebugSync.export(container, it) }

    }

    /** The main screen handed the review ask to Play (`uitReviewPrompt`). */
    fun reviewAsked(started: Boolean) {
        android.util.Log.i("KEEL_REVIEW", "requested playFlowStarted=$started") // not-copy: log
    }

    /** Something else was on screen, so the main screen didn't ask. */
    fun reviewSkipped() {
        android.util.Log.i("KEEL_REVIEW", "skipped: something else on screen") // not-copy: log
    }

    /** Draws a debug screen if one was requested; returns whether it did. */
    @Composable
    fun content(): Boolean = when (screen) {
        "gallery" -> { ComponentGallery(scrollToBottom); true }
        else -> false
    }
}
