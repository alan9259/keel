import Foundation
import SwiftData
import SwiftUI
import UIKit

/// A main-actor snapshot of one medicine's reminder inputs, taken up front so the
/// async scheduling Task never touches SwiftData models across the actor hop.
struct MedReminderPlan: Sendable, Equatable {
    let id: UUID
    let name: String
    let schedule: DoseSchedule
    let autoLog: Bool
    let wholeDayLogged: Bool
    let loggedSlots: Set<String>
    let untickedSlots: Set<String>
}

/// Composition root. Owns the container, services, and repositories, and injects
/// the current `ownerID` (from `AuthService`) into every repository so all
/// writes are stamped for row ownership. Views read collaborators from here via
/// `@Environment`, never constructing CloudKit/Supabase types themselves.
@MainActor
@Observable
final class AppEnvironment {
    let container: ModelContainer
    var context: ModelContext { container.mainContext }

    let settings: SettingsStore
    let auth: AuthService
    /// The owner new rows get: her account while she syncs (plan §5), otherwise this phone's id.
    /// Every write outside the repositories passes this, never `auth.ownerID`, or a row added while
    /// she syncs would never upload (`WritePathGuardTests`).
    let ownerID: OwnerIDProvider
    /// Her account on the backend (plan P3c): made the first time she chooses Back up and sync, never
    /// in local-only mode. Nil in builds with no backend: every release build until P5 (and so no
    /// Back up and sync in Settings). Debug builds use the dev project.
    @ObservationIgnored private let makeAccount: (() -> AccountProvider)?
    @ObservationIgnored private var builtAccount: AccountProvider?
    let sync: SyncEngine
    let health: HealthDataSource
    let healthIngestor: HealthIngestor
    let notifications: NotificationService
    /// Delegate for medication-reminder taps (mark taken / always mark taken).
    private let notificationCoordinator = NotificationCoordinator()
    let speech: SpeechRecognitionService
    /// Biometric app lock (Face ID / Touch ID, device passcode fallback).
    let lock: AppLockService
    let treatments: TreatmentCatalogService
    /// She has finished onboarding on this phone. Mirrors `DeviceState.onboardingCompletedAt`
    /// (the source of truth, in the database) so routing can observe it.
    private(set) var hasCompletedOnboarding = false
    /// She tapped the daily check-in reminder: `MainView` opens a new check-in for today
    /// once it is showing, and clears this.
    var checkInRequestedFromReminder = false

    let users: UserRepository
    let symptoms: SymptomRepository
    let checkIns: CheckInRepository
    let cycle: CycleRepository
    let medications: MedicationRepository
    let insights: InsightRepository

    /// Builds the GP Visit Summary from her records for the chosen period.
    var gpSummary: GPSummaryService {
        GPSummaryService(context: context, checkIns: checkIns, medications: medications,
                         cycle: cycle, users: users)
    }

    /// `syncProvider` builds the sync backend for her account once she's signed in (tests and the
    /// simulator probe pass a fake). Nil, as in every build until P3c, means local-only: nothing
    /// that could reach a server is ever built (plan §11, S17). `health` is injectable for tests;
    /// the app always uses the real `HealthKitService`.
    init(container: ModelContainer, syncProvider: ((String) -> SyncProvider)? = nil, health: HealthDataSource? = nil) {
        self.container = container
        let context = container.mainContext

        self.settings = SettingsStore()
        // Before anything reads the Keychain: clear what a deleted install left there.
        Self.clearKeychainLeftByAnEarlierInstall(context: context)
        let auth = AuthService()
        self.auth = auth
        #if DEBUG
        // Tests and the probe pass the fake; otherwise a debug build backs up to the dev project.
        let dev = DevBackend()
        let given = syncProvider ?? DebugSync.providerFromEnvironment()
        let sync = SyncEngine(context: context, makeProvider: given ?? { dev.syncProvider(account: $0) })
        makeAccount = given == nil ? { dev.accountProvider() } : nil
        #else
        let sync = SyncEngine(context: context, makeProvider: syncProvider)
        makeAccount = nil
        #endif
        self.sync = sync
        // While she syncs, what she adds belongs to her account (plan §5); otherwise this phone's id.
        let ownerID: OwnerIDProvider = { [weak auth, weak sync] in sync?.accountID ?? auth?.ownerID ?? "" }
        self.ownerID = ownerID

        self.users = UserRepository(context: context, ownerID: ownerID)
        self.symptoms = SymptomRepository(context: context, ownerID: ownerID)
        self.checkIns = CheckInRepository(context: context, ownerID: ownerID)
        self.cycle = CycleRepository(context: context, ownerID: ownerID)
        self.medications = MedicationRepository(context: context, ownerID: ownerID)
        self.insights = InsightRepository(context: context, ownerID: ownerID)

        self.health = health ?? HealthKitService()
        self.healthIngestor = HealthIngestor(context: context, ownerID: ownerID, symptoms: symptoms)
        self.notifications = NotificationService()
        self.speech = SpeechRecognitionService()
        #if DEBUG
        self.lock = DebugHarness.appLockDemo
            ? AppLockService(biometrics: DebugBiometricAuthenticator())
            : AppLockService()
        #else
        self.lock = AppLockService()
        #endif

        self.treatments = TreatmentCatalogService()

        // Medication reminder taps: register the "Mark taken" / "Always mark taken"
        // buttons and route them (and the plain tap) to the handlers below.
        notifications.registerCategories()
        notificationCoordinator.env = self
        // Her records changed on another phone: reschedule this phone's reminders (S6, S18) and
        // work out her insights again.
        sync.afterPull = { [weak self] outcome in
            guard let self else { return }
            if !outcome.endedMedicines.isEmpty {
                let ended = outcome.endedMedicines
                Task { for id in ended { await self.notifications.cancelMedicationReminders(medicationID: id) } }
            }
            if outcome.medicinesChanged { self.refreshMedicationReminders() }
            self.insights.refreshDerived()
        }
        notifications.setDelegate(notificationCoordinator)
        // Builds up to 61 kept this phone's onboarding date and Health connection on her
        // profile: move them to this phone's own record before anything reads them (plan R5).
        if (try? UserRepository.adoptDeviceState(in: context)) == true { try? context.save() }
        // Upgrading from a build that kept the flag in the Keychain (up to 52): her profile is
        // here, so she has onboarded; carry it over rather than send her through it again. An
        // empty database with the old flag is a reinstall, which onboards afresh.
        if auth.hadLegacyOnboardedFlag, let profile = users.currentProfile(),
           users.onboardingCompletedAt == nil {
            users.markOnboardingCompleted(at: profile.createdAt)
        }
        hasCompletedOnboarding = users.onboardingCompletedAt != nil
        #if DEBUG
        // Last: signing in writes this phone's record, which must already hold what an earlier
        // build kept on her profile (`adoptDeviceState` adopts only into an empty store).
        DebugSync.attachForTheSuite(sync)
        #endif
        // Her phone's time zone changed while Keel is open: keep every entry on its day (P1e).
        NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepEntriesOnTheirDays() }
        }
    }

    /// The time zone her entries' dates were last put in (`keepEntriesOnTheirDays`).
    private var entriesPlacedIn: TimeZone?

    /// Keeps every dose, activity and period day on the day she logged it for, where the phone is
    /// now (plan P1e, R6): their dates move to the start of their days in this time zone, so after
    /// a flight Monday's dose is still Monday's and auto-log doesn't log it again. At launch, when
    /// she comes back to the app, and when the time zone changes while it's open; nothing to do
    /// unless the zone changed since last time.
    func keepEntriesOnTheirDays() {
        NSTimeZone.resetSystemTimeZone()
        // The calendar's zone, which every screen reads days in (it follows the default zone).
        let zone = Calendar.current.timeZone
        guard zone.identifier != entriesPlacedIn?.identifier else { return }
        do {
            if try EntryDays.keepOnTheirDays(in: context) { try context.save() }
            entriesPlacedIn = zone   // only once they're placed, so a failed pass runs again
        } catch {}
    }

    /// She finished onboarding: record it for this phone in the database (so a reinstall,
    /// which deletes the database, onboards again) and update the mirror.
    func markOnboarded() {
        users.markOnboardingCompleted(at: .now)
        hasCompletedOnboarding = true
    }

    /// Seed reference data on launch.
    func bootstrap() {
        symptoms.syncBuiltIns()
        // Doses, activities and period days from earlier builds get their day (P1e), then their
        // key's id, and two for one key become one (P1c). Before anything reads them.
        keepEntriesOnTheirDays()
        if (try? NaturalKeys.giveRecordsTheirIDs(in: context)) == true { try? context.save() }
        // Apple Health imports from earlier builds get their day and key's id (P3a).
        if (try? HealthKeys.giveRowsTheirKeys(in: context)) == true { try? context.save() }
        // Backup exports and GP summary PDFs are copies of her data in the temp folder;
        // none is being shared at launch, so clear any left from last time.
        BackupService.removeExports()
        GPSummaryPDFRenderer.removeTemporaryFiles()
        // One-time cleanup: Keel no longer imports symptoms or menstrual flow from Apple
        // Health, so remove any previously-imported ones. Idempotent.
        healthIngestor.purgeDiscontinuedHealthImports()
        insights.refreshDerived()
        medications.migrateLegacySchedules()
        medications.stripExampleBrandsFromNames()
        // Lifestyle reminders first: they're few and always wanted, so they claim
        // notification slots before a stack of medication reminders can fill iOS's
        // 64-pending budget and starve them out.
        refreshLifestyleReminders()
        // Auto-log today's due doses BEFORE scheduling medication reminders, so the
        // scheduler sees them as logged and skips today's now-redundant nudge.
        autoLogTodaysDoses()
        refreshMedicationReminders()
        // syncHealthData self-gates on the connected flag and never requests HealthKit
        // authorization otherwise, so this can't trigger the permission prompt at launch.
        syncHealthData()
        // V1 has no generated text: delete what earlier builds stored.
        purgeGeneratedText()
    }

    /// Delete every stored daily reflection and companion chat message (written by
    /// earlier builds, partly by Apple Intelligence or Gemini). "Looking back" is now a
    /// fixed-wording monthly summary built live from her records, so nothing replaces
    /// them. Idempotent; a no-op once empty.
    func purgeGeneratedText() {
        if RecordEraser.removeGeneratedText(in: context) { try? context.save() }
    }

    /// She just finished onboarding. This is the moment to ask for notification
    /// permission (in context, on the way into the app) rather than on the welcome
    /// screen, and then lay down the reminders she has on by default. Bootstrap
    /// deliberately never asks, so this is the first prompt a new user sees.
    func completeOnboarding() {
        // Don't fire the iOS prompt the moment she lands on Home: Home first explains
        // reminders in one line, and only "Continue" leads to the system prompt.
        settings.notificationExplainerPending = true
    }

    /// Her answer to the one-line reminders explanation on Home. Continue asks iOS for
    /// permission and lays down her default reminders; Not now turns reminders off
    /// without ever showing the iOS prompt (she can turn them on later in Settings,
    /// which asks then).
    func answerNotificationExplainer(allow: Bool) {
        recordNotificationExplainerAnswer(allow: allow)
        guard allow else { return }
        Task {
            _ = await notifications.requestAuthorization()
            refreshLifestyleReminders()
            refreshMedicationReminders()
        }
    }

    /// The settings side of her answer, with no iOS prompt (split out so it's testable
    /// without the system asking inside the test host).
    func recordNotificationExplainerAnswer(allow: Bool) {
        settings.notificationExplainerPending = false
        if allow { settings.pushNotifications = true } else { setPushNotificationsEnabled(false) }
    }

    /// How far back to import on a sync. A year of history for the Activities and Cycle
    /// screens; dedup keeps repeat launches cheap on writes.
    private static let healthImportDays = 365

    /// Pull the Apple Health slice (sleep, activity, vitals, menstrual flow) into the
    /// local-only health store, so it shows alongside her own record ("less to log").
    /// Imports are kept apart from what she logs, so a manual entry is never overwritten.
    ///
    /// Requires the HealthKit capability on a signed build; a no-op otherwise
    /// (the authorization request fails on an unsigned build).
    /// Throttle: this runs on every foreground (`scenePhase .active`), and a full
    /// import (snapshot + merge) is heavy, so don't repeat it within a short
    /// window. Today's steps/sleep don't change fast enough to need more often, and
    /// this stops the app freezing each time it comes forward.
    private var lastHealthSyncAt: Date?
    /// Guards against two concurrent full imports (e.g. bootstrap + scenePhase both firing
    /// on launch before either has stamped the throttle).
    private var isSyncingHealth = false
    // nonisolated: a plain constant, used as the default in the nonisolated `shouldRunHealthSync`.
    nonisolated private static let healthSyncMinInterval: TimeInterval = 30 * 60

    /// Whether any Apple Health data has been imported to the local health store. Used to
    /// stop the post-connect retry once data arrives, and to show an honest "connected but
    /// no data yet" state.
    var hasImportedHealthData: Bool {
        // Same rule as the Apple Health screen's note: only live (not soft-deleted) rows count.
        let activity = (try? context.fetchCount(FetchDescriptor<HealthActivitySample>(predicate: #Predicate { $0.deletedAt == nil }))) ?? 0
        let vitals = (try? context.fetchCount(FetchDescriptor<HealthSample>(predicate: #Predicate { $0.deletedAt == nil }))) ?? 0
        let periods = (try? context.fetchCount(FetchDescriptor<HealthFlowSample>(predicate: #Predicate { $0.deletedAt == nil }))) ?? 0
        return activity + vitals + periods > 0
    }

    /// Whether she has connected Apple Health (the app's own record of the Connect tap;
    /// HealthKit never reveals read grants). Re-read at each step of a sync so a
    /// Disconnect mid-sync takes effect.
    private var isHealthConnected: Bool { users.healthKitAuthorized }

    /// A forced sync ("Sync now", switching an item back on, a connect retry) that
    /// arrived while another sync was running. It runs once that one finishes, so the
    /// request is never silently dropped.
    private var pendingForcedHealthSync = false

    /// True while a sync is reading or importing. Internal so tests can wait for it.
    var isHealthSyncInFlight: Bool { isSyncingHealth }

    /// "Delete all my data": remove everything Keel holds for her on this phone. Every
    /// record (both stores), pending and delivered reminders, the app lock and its PIN,
    /// her preferences and her local identity. Keel is local-only, so this is all of it:
    /// there is no server or iCloud copy. Built-in symptoms are reference data and are
    /// re-seeded for the next person who sets Keel up.
    func eraseAllData() {
        RecordEraser.eraseEverything(in: context)
        try? context.save()
        symptoms.syncBuiltIns()

        notifications.removeEverything()   // no reminder naming a deleted medicine fires
        lock.disable()                     // PIN removed from the Keychain, lock off
        resetHealthSyncState()
        settings.resetToDefaults()
        auth.signOut()
        // Everything else Keel kept in the Keychain too, including keys from earlier
        // builds (the old Sign in with Apple ID, the old onboarded flag).
        Keychain.removeAll()
        hasCompletedOnboarding = false     // this phone's record (which held it) is gone
        sync.forgetEverything()            // and with it the sync state the engine mirrors
    }

    /// Marks that this install has run, in UserDefaults (which, unlike the Keychain,
    /// is deleted with the app).
    private static let installSeenKey = "keel.installSeen"

    /// iOS keeps an app's Keychain items when the app is deleted, so a reinstall would
    /// inherit the earlier install's record ID, its old Sign in with Apple ID and its app
    /// lock PIN. A reinstall is a launch with no install marker AND no profile (deleting
    /// the app deleted both). An app update keeps its profile, so it's never cleared.
    /// Pure, so it's tested.
    nonisolated static func isReinstallWithLeftovers(installSeen: Bool, hasProfile: Bool) -> Bool {
        !installSeen && !hasProfile
    }

    private static func clearKeychainLeftByAnEarlierInstall(context: ModelContext) {
        let defaults = UserDefaults.standard
        let installSeen = defaults.bool(forKey: installSeenKey)
        let hasProfile = ((try? context.fetchCount(FetchDescriptor<UserProfile>())) ?? 0) > 0
        if isReinstallWithLeftovers(installSeen: installSeen, hasProfile: hasProfile) {
            Keychain.removeAll()
        }
        if !installSeen { defaults.set(true, forKey: installSeenKey) }
    }

    /// Close-account reset: forget the throttle stamp and her per-item choices so the
    /// next account starts from the defaults (every item on).
    func resetHealthSyncState() {
        lastHealthSyncAt = nil
        pendingForcedHealthSync = false
        settings.disabledHealthItemIDs = []
    }

    /// What to offer about Apple Health when she opens the app.
    enum HealthOffer: Equatable {
        case none
        /// Not connected, and iOS would show the permission sheet: "Connect Apple Health?"
        case connect
        /// Connected, but iOS would ask again (Keel reads something new, such as periods,
        /// or the phone was restored): "Update Apple Health access?"
        case reconnect
    }

    /// Only after onboarding (which has its own Connect step) and only when iOS would
    /// actually show the sheet. Each offer is made once: Connect until she answers it,
    /// Update until she answers it for the current set of types. Pure, so it's tested.
    nonisolated static func healthOffer(status: HealthRequestStatus, hasOnboarded: Bool, connected: Bool,
                                        connectAnswered: Bool, reconnectAnswered: Bool) -> HealthOffer {
        guard hasOnboarded, status == .shouldRequest else { return .none }
        if connected { return reconnectAnswered ? .none : .reconnect }
        return connectAnswered ? .none : .connect
    }

    /// The launch check. Connected stays connected: what she already shared keeps
    /// syncing (the background sync never raises the sheet), and the offer asks, in
    /// context, for the rest.
    func checkHealthAccessOnLaunch() async -> HealthOffer {
        #if DEBUG
        if DebugHarness.forceHealthOffer { return .connect }
        #endif
        guard hasCompletedOnboarding else { return .none }
        let status = await health.requestStatus()
        // Answered everything Keel reads: a future new type should get its own offer.
        if status == .unnecessary, settings.healthReconnectOfferAnswered {
            settings.healthReconnectOfferAnswered = false
        }
        return Self.healthOffer(status: status, hasOnboarded: true,
                                connected: users.healthKitAuthorized,
                                connectAnswered: settings.healthConnectOfferDeclined,
                                reconnectAnswered: settings.healthReconnectOfferAnswered)
    }

    /// She answered an offer, either way: it isn't made again on this install (Apple
    /// Health in More stays available). Recorded for Connect too, so an offer whose
    /// Connect can't complete (e.g. Health restricted on this phone) doesn't return
    /// every launch.
    func answerHealthOffer(_ offer: HealthOffer) {
        switch offer {
        case .connect: settings.healthConnectOfferDeclined = true
        case .reconnect: settings.healthReconnectOfferAnswered = true
        case .none: break
        }
    }

    /// Whether a background (foreground-triggered) sync is due. Gated on `connected`
    /// (so it never prompts before she connects); an explicit user action passes
    /// `force` to bypass the throttle window. Pure so it's unit-testable.
    nonisolated static func shouldRunHealthSync(now: Date, lastSyncedAt: Date?, force: Bool,
                                                connected: Bool,
                                                minInterval: TimeInterval = healthSyncMinInterval) -> Bool {
        // Never sync (and so never request authorization, which would prompt) until she
        // has explicitly connected Apple Health. This keeps the permission prompt on the
        // "Connect" tap and off app launch / foreground.
        guard connected else { return false }
        if force { return true }
        guard let last = lastSyncedAt else { return true }
        return now.timeIntervalSince(last) >= minInterval
    }

    /// Connect Apple Health from either the onboarding step or the Settings screen:
    /// request authorization, persist the result, and pull an initial sync. Returns
    /// whether we treat her as connected. Shared by both entry points so they can't
    /// drift (onboarding used to persist the raw result while Settings forced a value
    /// on the Simulator, so the two screens disagreed). On the unsigned Simulator
    /// HealthKit is inert, so we reflect intent there for the demo; on a signed
    /// device we honour the actual authorization result.
    @discardableResult
    func connectAppleHealth() async -> Bool {
        let granted = await health.requestAuthorization()
        #if targetEnvironment(simulator)
        let effective = true
        #else
        let effective = granted
        #endif
        users.setHealthKitAuthorized(effective)
        if effective {
            syncHealthData(force: true)
            // Read access can take a moment to propagate after the first grant, so the
            // first reads may come back empty. Retry on a short backoff, stopping as soon
            // as any data arrives, so the initial import isn't missed (otherwise nothing
            // imports until she forces a sync herself).
            Task {
                for delay in [3.0, 10.0, 30.0] {
                    try? await Task.sleep(for: .seconds(delay))
                    if hasImportedHealthData { return }
                    syncHealthData(force: true)
                }
            }
        }
        return effective
    }

    func syncHealthData(force: Bool = false) {
        // Only ever syncs for a user who has already connected: this is what keeps the
        // HealthKit prompt on the explicit "Connect" tap and off launch/foreground.
        guard Self.shouldRunHealthSync(now: .now, lastSyncedAt: lastHealthSyncAt, force: force,
                                       connected: isHealthConnected) else { return }
        guard !isSyncingHealth else {
            // Coalesce: one sync at a time. A forced request is queued, not dropped.
            if force { pendingForcedHealthSync = true }
            return
        }
        isSyncingHealth = true
        Task {
            defer {
                isSyncingHealth = false
                if pendingForcedHealthSync {
                    pendingForcedHealthSync = false
                    syncHealthData(force: true) // re-checks connected first
                }
            }
            // Never raise the permission sheet from a background sync. Only re-confirm
            // access when iOS says asking wouldn't show it; otherwise (a new read type
            // such as periods, a restored phone, or an unknown answer) just read what she
            // has already shared, and leave the asking to the launch offer, in context.
            let status = await health.requestStatus()
            if status == .unnecessary {
                // A failed auth (e.g. HealthKit not effective in the build) must not
                // consume the throttle, or a later retry would silently no-op for 30 min.
                guard await health.requestAuthorization() else { return }
            }
            var snapshot = await health.snapshot(lastDays: Self.healthImportDays)
            // Removing periods she deleted in Apple Health relies on an empty read meaning
            // "none". Until she has answered for every type, it may mean "not shared yet".
            if status != .unnecessary { snapshot.flowWindowStart = nil }
            // The year-long read can take a while. If she disconnected meanwhile, don't
            // import what it returned.
            guard isHealthConnected else { return }
            // Drop items she has switched off before importing (existing rows stay).
            let filtered = HealthSyncCatalog.filter(snapshot, disabled: settings.disabledHealthItemIDs)
            ingestHealthSnapshot(filtered)
            // Only consume the throttle window once HealthKit actually returned data. An
            // empty read (access not yet propagated, or nothing shared) stays eligible for
            // the next sync, so data isn't blocked for 30 min after a slow first grant.
            if !snapshot.isEmpty { lastHealthSyncAt = .now }
        }
    }

    /// Merge a snapshot into the store. Internal so it can be driven with synthetic
    /// data in tests (HealthKit itself needs a signed build to read anything).
    func ingestHealthSnapshot(_ snapshot: HealthSnapshot) {
        let summary = healthIngestor.ingest(snapshot)
        if summary.activity + summary.vitals + summary.symptomsLinked
            + summary.symptomsArchived + summary.flow > 0 { requestSync() }
    }

    /// Back-compat shim for the sleep-only ingestion probe.
    func ingestSleepSamples(_ sleepByDay: [Date: Double]) {
        ingestHealthSnapshot(HealthSnapshot(sleepByDay: sleepByDay))
    }

    /// Master notifications switch (Settings). Off clears every pending Keel
    /// notification; on re-lays the ones she's opted into.
    func setPushNotificationsEnabled(_ on: Bool) {
        settings.pushNotifications = on
        if on {
            refreshLifestyleReminders()
            refreshMedicationReminders()
        } else {
            notifications.cancelAll()
        }
    }

    /// Re-lay medication reminders. Cyclic schedules are laid out a few weeks at
    /// a time, because a repeating calendar trigger can't express a pause, so
    /// they need topping up whenever the app is opened.
    func refreshMedicationReminders() {
        #if DEBUG
        if DebugHarness.suppressReminders { return }
        #endif
        guard settings.pushNotifications else { return }
        // "Today" once, for the snapshot and the scheduling after it: a re-plan crossing midnight
        // mustn't use one day's logged and unticked doses for the next day's reminders (tenth review).
        let today = Date()
        let meds = medications.active()
        let horizon = NotificationService.cycleHorizon(activeMedications: meds.count)
        let plans = Self.reminderPlans(for: meds, medications: medications, today: today)
        let showName = settings.medicineNamesInReminders
        Task {
            for p in plans {
                await notifications.rescheduleMedication(
                    id: p.id, name: p.name, schedule: p.schedule, autoLog: p.autoLog,
                    showName: showName, cycleHorizon: horizon,
                    loggedTodayWholeDay: p.wholeDayLogged, loggedTodaySlots: p.loggedSlots,
                    untickedTodaySlots: p.untickedSlots, now: today)
            }
        }
    }

    /// Snapshots everything the scheduler needs on the main actor up front (which of today's
    /// doses are logged, and which she unticked), so the async scheduling Task never reads
    /// SwiftData models across the actor hop.
    static func reminderPlans(for meds: [Medication], medications: MedicationRepository, today: Date) -> [MedReminderPlan] {
        meds.map { med in
            let timedSlots = med.schedule.sortedSlots.filter(\.hasTime)
            let wholeDay = medications.isTaken(med, on: today, slot: nil)
            let loggedSlots = Set(timedSlots.map(\.id.uuidString)
                .filter { medications.isTaken(med, on: today, slot: $0) })
            let untickedSlots = Set(timedSlots.map(\.id.uuidString)
                .filter { medications.untickedToday(med, on: today, slot: $0) })
            return MedReminderPlan(id: med.id, name: med.name, schedule: med.schedule,
                                   autoLog: med.autoLogDoses, wholeDayLogged: wholeDay,
                                   loggedSlots: loggedSlots, untickedSlots: untickedSlots)
        }
    }

    /// Re-arm the lifestyle reminders she has enabled. Calendar triggers persist
    /// across launches, but not across a reinstall, so we top them up on open.
    /// Only touches ones already enabled, so nothing is scheduled she didn't ask for.
    func refreshLifestyleReminders() {
        #if DEBUG
        if DebugHarness.suppressReminders { return }
        #endif
        guard settings.pushNotifications else { return }
        let enabled = settings.enabledReminderIDs
        guard !enabled.isDisjoint(with: ["dailyCheckIn", "hydration", "movement", "winddown"]) else { return }
        let c = settings.reminderConfig
        Task {
            // Never ASK for permission here: this runs on every launch (bootstrap), and
            // asking would pop the prompt over the welcome screen. Only re-arm reminders
            // when she has already allowed notifications. The first ask happens when she
            // finishes onboarding (`completeOnboarding`), toggles the master switch, or
            // turns a reminder on.
            guard NotificationService.gate(for: await notifications.authorizationStatus()) == .proceed else { return }
            if enabled.contains("dailyCheckIn") { notifications.scheduleDailyCheckInReminder(hour: c.checkInHour, minute: c.checkInMinute) }
            for id in ["hydration", "movement", "winddown"] where enabled.contains(id) {
                rescheduleLifestyleReminder(id)
            }
        }
    }

    /// Reschedule one lifestyle reminder from the current config. Used on launch and by
    /// the Reminders screen when she edits a reminder's time.
    func rescheduleLifestyleReminder(_ id: String) {
        guard settings.pushNotifications else { return }
        let c = settings.reminderConfig
        switch id {
        case "hydration":
            notifications.scheduleHydration(startHour: c.hydrationStartHour, endHour: c.hydrationEndHour, everyHours: c.hydrationIntervalHours)
        case "movement":
            notifications.scheduleMovement(hour: c.movementHour, minute: c.movementMinute, weekdaysOnly: c.movementWeekdaysOnly)
        case "winddown":
            notifications.scheduleWindDown(hour: c.windDownHour, minute: c.windDownMinute)
        default: break
        }
    }

    // MARK: Medication reminder taps

    /// Mark a medicine's dose taken from a reminder tap / "Mark taken" button.
    func markMedicationTaken(medicationID: UUID, slot: String?, on day: Date) {
        guard let med = medications.active(id: medicationID) else { return }
        medications.setTaken(med, on: day, slot: slot, taken: true)
        // She's logged it, so don't nudge her again for this dose today.
        Task { await notifications.cancelMedicationReminders(medicationID: medicationID, on: day, slot: slot) }
        Haptics.success()
        requestSync()
    }

    /// "Always mark taken": turn on auto-logging for the medicine and log this dose.
    func enableMedicationAutoLog(medicationID: UUID, slot: String?, on day: Date) {
        guard let med = medications.active(id: medicationID) else { return }
        medications.setAutoLog(med, true)
        medications.setTaken(med, on: day, slot: slot, taken: true)
        // Auto-log is now on, so rebuild this medicine's reminders with the
        // informational wording (and skip today's just-logged dose).
        refreshMedicationReminders()
        Haptics.success()
        requestSync()
    }

    /// Log or un-log a medicine for a day from the home Medicines log (a whole-day
    /// tick). Cancels that day's remaining reminders when ticked; rebuilds them
    /// when un-ticked, so a still-upcoming dose can nudge her again.
    func toggleMedicationFromHome(_ med: Medication, on day: Date, currentlyTaken: Bool) {
        if currentlyTaken {
            medications.clearTaken(med, on: day)
            refreshMedicationReminders()
        } else {
            medications.setTaken(med, on: day, slot: nil, taken: true)
            let id = med.id
            Task { await notifications.cancelMedicationReminders(medicationID: id, on: day) }
        }
        Haptics.success()
        requestSync()
    }

    /// Fill in today's already-due doses for auto-log medicines. Called when the
    /// app opens (foreground) — the only time we can, since iOS won't run us at the
    /// dose time while closed. Today only; never past days, never the future.
    func autoLogTodaysDoses() {
        let logged = medications.autoLogTodaysDueDoses()
        guard !logged.isEmpty else { return }
        // Their reminders are now redundant; drop today's for each logged dose.
        let today = Date()
        Task {
            for dose in logged {
                await notifications.cancelMedicationReminders(medicationID: dose.medID, on: today, slot: dose.slot)
            }
        }
        requestSync()
    }

    /// Fire-and-forget sync (offline-friendly; failures are logged, not fatal). Does nothing in
    /// local-only mode.
    /// Whether this build can back up and sync (Settings shows it only then).
    var offersBackupAndSync: Bool { makeAccount != nil }

    /// Her account provider, made the first time it's needed (she chose Back up and sync).
    func account() -> AccountProvider? {
        if builtAccount == nil { builtAccount = makeAccount?() }
        return builtAccount
    }

    func requestSync() {
        guard sync.mode.isSignedIn else { return }
        Task { await sync.syncNow() }
    }

    // MARK: App Store review

    /// Whether the entry she just saved is the moment to ask for a review (`ReviewPrompt`).
    func shouldAskForReview(afterSaving mood: Mood, isNewEntry: Bool, now: Date = .now) -> Bool {
        ReviewPrompt.shouldAsk(.init(
            now: now,
            onboardedAt: users.onboardingCompletedAt,
            checkInDays: checkIns.trackingDayCount(startDate: now),
            savedMood: mood,
            isNewEntry: isNewEntry,
            lastAskedAt: settings.reviewAskedAt,
            lastAskedVersion: settings.reviewAskedVersion,
            appVersion: DeviceContext.shortVersion
        ))
    }

    /// Keel has handed the ask to iOS. Recorded whether or not iOS shows it: Keel can't tell.
    func recordReviewAsked(now: Date = .now) {
        settings.reviewAskedAt = now
        settings.reviewAskedVersion = DeviceContext.shortVersion
    }


    // iCloud backup was removed: personal health information must not be stored in
    // iCloud (App Store Guideline 5.1.3(ii)). Backups are on-device files only (see
    // BackupService / the Backup & Restore screen).
}
