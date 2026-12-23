# Keel feature inventory

> Supabase migration plan P1h (docs/supabase-migration-plan.md §12.1). Written 21 Dec 2026 from
> `main` (iOS build 61, Android versionCode 6). One row per feature, with an ID that tests,
> scenarios (S1 to S21) and the manual checklists refer to. A feature changes here in the same
> commit as its tests.

## Baseline (21 Dec 2026)

| | Tests | Result | How |
|---|---|---|---|
| iOS, before P1h (`ca7de3e`) | 419 | 418 pass, 1 intermittent failure (below) | `xcodebuild test ... -scheme Keel`, iPhone 18 Pro simulator, iOS 27.2 |
| iOS, with P1h | 433 | all pass | the same |
| Android, before P1h | 817 | all pass | `./gradlew check` (unit tests, debug variant, plus Lint) |
| Android, with P1h | 827 | all pass | the same |
| iOS, with P1f | 437 | all pass | the same |
| Android, with P1f | 829 | all pass | the same |
| iOS, with P1b | 452 | all pass | the same |
| Android, with P1b | 844 | all pass | the same |
| iOS, with P1c | 465 | all pass | the same |
| Android, with P1c | 856 | all pass | the same |
| iOS, with P1d | 481 | all pass | the same |
| Android, with P1d | 869 | all pass | the same |
| iOS, with P1e | 494 | all pass | the same |
| Android, with P1e | 877 | all pass | the same |
| iOS, with P1g | 505 | all pass | the same |
| Android, with P1g | 888 | all pass | the same |

The intermittent iOS failure was `StoreOpeningTests.testMainStoreThatWontOpenIsNeverDeleted` (17
of 60 runs). The test released its container and damaged the store before the container had
finished closing, and closing folds the write-ahead log into the store. So the files changed with
no open involved. A diagnostic over 40 runs showed the failed open itself changes nothing, and the
entry came back every time once the header was repaired. Fixed in the test (it waits for the
close); 480 of 480 runs passed after.

Found by P1h and fixed:
- **iOS backups dropped three medicine settings** (Android port decision D1, deferred in October):
  whether it's tracked on Home, auto-logged, and the date she stopped it. A restore reset them.
  iOS now writes and reads them, as Android always has; older archives restore with the defaults.

Found by P1h and changed in P1e (22 Dec 2026, with the owner's agreement):
- **Restoring in another time zone moved some days.** Restore set some records to the start of
  their day in the phone's zone, so on a phone in a zone behind the one the backup was made in
  they moved to the day before: activities and Health readings on iOS, Health readings only on
  Android; doses and period days kept their Sydney time and showed on the day before. Now every
  dose, activity and period day keeps the day the backup gives it, and an archive from 1.0.x
  (which has no days) keeps the day each was logged, worked out from its date. Health readings
  still move: they're this phone's imports, not day-keyed records. Tests: iOS
  `SharedFixtureTests.testRestoringInAnotherTimeZoneKeepsEveryEntryOnItsDay` and
  `testAnArchiveWithoutDaysKeepsEachEntryOnTheDayItWasLogged`, Android `GoldenBackupTests`
  (the same two).
- **Changing time zone while using Keel moved or hid days.** After flying west a dose and a
  period day read as the day before on both platforms, and auto-log logged that day's dose again;
  an eating answer moved too on iOS; her sleep entry, looked up at the exact start of the day,
  showed on no day after a flight either way (iOS too: the check-in reads it that way). Now each
  keeps the day she logged it for, and the app moves its date to the start of that day at launch,
  when she comes back to it, and when the time zone changes. Tests: `TimeZoneChangeTests` and
  `DayFixtureTests` on both (`fixtures/sync/days.json`).

## The golden backup

`fixtures/sync/golden.keelbackup`, written by `android/tools/ios-backup/run.sh golden` (Swift's
own encoder and the iOS backup structs). It holds every record type the backup carries, in the
shape today's apps write (checked against the code on 21 Dec 2026; the generator lists what was
checked):
- several check-ins on one day;
- notes with quotes, a line break and emoji;
- days either side of Sydney's daylight saving change and either side of midnight;
- a check-in from 2025, one added days later for a past day, one already synced, and tombstones
  (deleted rows) of each kind;
- built-in symptoms (default chip, not a chip, the sensitive group, and one she moved to another
  group and one she hid, both waiting to upload) and custom ones (active, archived, deleted);
- links to archived symptoms, a link removed from a live entry, and a deleted check-in's link
  tombstoned with it;
- every cycle entry type and flow level;
- medicines with two daily doses, two days a week, a cycle with a pause, and as directed, with
  the schedule columns both apps fill (the days, the dose list, the first dose time); tracked
  and untracked, auto-logged, off-label, compounded, stopped, and one deleted with its doses
  left live;
- doses by slot, and one unticked (a tombstone, as both apps write it);
- activities, including an eating yes and an explicit no, and the check-in's sleep;
- Health readings;
- the profile with every field.

Doses, activities and period days are on their key's ids, one record per key, and the profile is
on the id every phone gives it, as 1.1.0 writes them (P1c, P1d). The duplicates earlier builds
could write (the same dose twice, two rows for one activity on one day) are in the upgrade
fixtures, which were made from the golden before P1c.

Both suites restore it and export it unchanged (iOS `SharedFixtureTests`, Android
`GoldenBackupTests`, both in Sydney time), and check the counts the server's verify step will use.
The profile's phone fields (its `healthKitAuthorized` and the phone's language, time zone, app and
OS version and model) describe the phone that made the export, so the comparison leaves them out
and a separate test checks an export carries this phone's (P1d). The backup doesn't carry what it
leaves out on purpose: device state (onboarding, the Health connection), settings, the app lock,
imported activity and flow (re-imported from Apple Health or Health Connect), and reminders
(scheduled from medicines).

## Upgrade fixtures

`fixtures/upgrade/ios/` (builds 53 to 61) and `fixtures/upgrade/android/` (versionCodes 2 to 6):
each shipped build's store files with the golden restored by that build, and its own export
(`tools/upgrade-fixtures/`, with a README on adding the next build). iOS `UpgradeFixtureTests` and
Android `UpgradeFixtureTests` open each with today's code and find nothing that build held is
lost. They're the L3 layer P1f and every later schema change runs against.

## Automated tests by feature

Every feature from F01 to F21 has automated tests on both platforms. F22 is new and gets its tests
as it's built (P3).

| ID | Feature | iOS (`KeelTests`) | Android | Thin spots |
|---|---|---|---|---|
| F01 | Onboarding | OnboardingStateTests, RootRoutingTests, PrePermissionScreenTests, DeviceStateTests, UpgradeFixtureTests (every build opens onboarded) | feature/onboarding OnboardingFlowTests; core/domain RootRoutingTests, PathwayTests; core/data UserRepositoryTests, DeviceStateTests, UpgradeFixtureTests | |
| F02 | Home | MedicationHomeLogTests, StatsDayCountsTests, ActivityAggregationTests | feature/home HomeModelTests, HomeScreenTests; core/data HomeDataTests; core/domain GreetingTests, EnergySummaryTests | iOS: Home's rules live in its views, so the last-7-days strips have no test |
| F03 | Check-in | CheckInRepositoryTests, AlcoholTests, EatingLogTests, SpeechOnDeviceTests | feature/checkin CheckInModelTests, CheckInScreenTests; core/data CheckInDataTests, AlcoholSummaryTests; core/domain CheckInRulesTests, MoodTests, EnergyLevelTests; core/platform SpeechOnDeviceTests | |
| F04 | Symptoms | SymptomRepositoryTests, QuickChipRankingTests, SymptomTallyTests, BuiltInSymptomIDTests, SymptomChoiceTests | core/domain SymptomCatalogTests, QuickChipRankingTests, SymptomTallyTests; core/data CheckInDataTests, BuiltInSymptomIdTests, SymptomChoiceTests | Built-in ids shared by every phone and her chip choices as their own record: done in P1b |
| F05 | Past entries | CheckInRepositoryTests (update, delete leaves tombstones) | core/data CheckInDataTests | |
| F06 | Medicines and treatments | MedicationRepositoryTests, MedicationScheduleTests, DoseScheduleTests, DoseScheduleSummaryTests, DoseUnitTests, TreatmentCatalogTests, MedicationNameCleanupTests, NaturalKeyTests | core/data MedicationRepositoryTests, TreatmentCatalogTests; core/domain MedicationRepositoryRulesTests, MedicationScheduleTests, DoseScheduleTests, DoseScheduleSummaryTests, DoseUnitTests, MedicationNameCleanupTests; feature/medications TreatmentFormTests, TreatmentPickerTests, MedicationsScreenTests; core/data NaturalKeyTests | Duplicate doses across devices: P1c |
| F07 | Reminders | MedReminderPlanTests, ReminderWordingTests, ReminderExplainerTests, ReminderHourLabelTests, NotificationGateTests | core/domain MedReminderPlanTests, ReminderRulesTests, ReminderWordingTests, NotificationGateTests; app KeelRemindersTests, ReminderPosterTests, ReminderTopUpTests; core/platform ReminderSchedulerTests; core/data ReminderSettingsTests; feature/settings RemindersScreenTests, ExactTimingTests | Delivery and taps: real devices only |
| F08 | Cycle | CycleRepositoryTests, CycleRepositoryFlowTests, CycleStatsTests, CycleTimelineTests, AppleHealthPeriodsTests, NaturalKeyTests | core/data CycleRepositoryTests, HealthConnectPeriodsTests; core/domain CycleStatsTests, CycleTimelineTests, HealthFlowTests, CalendarGridTests; feature/cycle CycleModelTests, CycleScreenTests; core/data NaturalKeyTests | |
| F09 | Activities | ActivityAggregationTests, EatingLogTests, NaturalKeyTests | core/domain ActivityAggregationTests, EatingStateTests, MergedActivityTests; core/data EatingLogTests; feature/insights ActivitiesModelTests, ActivitiesScreenTests; core/data NaturalKeyTests | iOS: editing an amount isn't tested and skips the sync bookkeeping (R10, P1g) |
| F10 | Patterns, insights, stats, Looking back, Reports | PatternEngineTests, LookingBackTests, StatsDayCountsTests, VitalTrendTests, VitalLineChartTests | core/domain PatternEngineTests, LookingBackTests, VitalTrendTests, StatsDayCountsTests; core/data InsightRepositoryTests; feature/insights StatsModelTests, StatsScreenTests, LookingBackScreenTests; core/designsystem VitalLineChartTests | iOS: Reports has no test |
| F11 | GP Visit Summary | GPSummaryTests, GPSummaryServiceTests, GPSummaryPDFRendererTests | core/domain GPSummaryTests, GPPeriodTests, GPAlcoholLineTests; core/data GPSummaryServiceTests; feature/gpsummary GPSummaryDraftTests, GPSummaryMetadataTests, GPSummaryScreenTests (+ the PDF renderer on an emulator, `connectedDebugAndroidTest`) | |
| F12 | Apple Health / Health Connect | HealthAccessOfferTests, HealthImportPurgeTests, HealthKitImportIntegrationTests, HealthSleepMergeTests, HealthSleepSourceTests, HealthSyncBehaviourTests, HealthSyncCatalogTests, HealthSyncGatingTests | app HealthAccessOfferTests, HealthConnectFlowTests, HealthSyncBehaviourTests; core/data HealthImportTests, HealthImportPurgeTests; core/domain HealthSleepMergeTests, HealthSleepSessionTests, HealthSyncCatalogTests, HealthSyncRulesTests; core/platform HealthConnectManifestTests, HealthConnectMappingTests, HealthConnectPermissionsTests, HealthConnectSourceTests | Real sources: real devices only |
| F13 | Profile and My background | ProfileTests, HysterectomyTests, DeviceStateTests (one profile per account) | core/data UserRepositoryTests, HysterectomyTests, HysterectomyBackupTests, DeviceStateTests; core/domain ProfileFormTests, HysterectomyTests | |
| F14 | Appearance | ThemeColourTests | core/designsystem ThemeColourTests, ThemeContrastTests, TwemojiVectorsTest; core/domain MoodTests; feature/settings SettingsScreensTests | iOS: mood icons and colour mode have no test |
| F15 | App lock | AppLockServiceTests, PINHasherTests, KeychainCleanupTests | core/data AppLockServiceTests; core/domain AppLockRulesTests, PINHasherTests; feature/settings AppLockScreensTests (+ the Keystore PIN store on an emulator) | Biometrics: real devices only |
| F16 | Backup and restore | BackupRoundTripTests, BackupSafetyTests, SharedFixtureTests, UpgradeFixtureTests | core/data BackupRoundTripTests, BackupFormatTests, IosBackupFixtureTests, GoldenBackupTests, UpgradeFixtureTests; feature/settings BackupRestoreScreenTests, RestoreWordingTests | |
| F17 | Delete all my data | EraseAllDataTests, OnboardingStateTests (back to onboarding) | app KeelAppControllerTests (`deletesEverythingAndResetsTheRest`); feature/settings SettingsScreensTests (`deletingEverythingNeedsTheWordTyped`) | iOS leaves the "Set aside" folder (open follow-up) |
| F18 | Your privacy, About, Support and crisis, feedback, share | PrivacySummaryTests, CrisisResourcesTests, FeedbackMailTests, ShareInviteTests, ShareCleanupTests, SubmissionPackATests | core/domain PrivacySummaryTests, AboutCopyTests, CrisisResourcesTests, FeedbackMailTests, ShareInviteTests; feature/settings InfoScreensTests; core/copy CopyParityTest, CopyLintTest | |
| F19 | Review prompt | ReviewPromptTests | core/domain ReviewPromptTest | The store's card: store installs only |
| F20 | Store recovery screen (P1a) | StoreOpeningTests | core/domain StoreOpeningTests; core/data StoreOpenerTests; app AppLaunchTests; feature/settings StoreRecoveryScreenTests | iOS: no debug preview of the screen |
| F21 | Permission explainers | PrePermissionScreenTests, HealthAccessOfferTests, NotificationGateTests, ReminderExplainerTests | core/domain NotificationGateTests; app HealthAccessOfferTests; feature/onboarding OnboardingFlowTests; feature/settings ExactTimingTests | |
| F22 | Back up and sync, accounts (new) | (P3a, P3c) | (P3b, P3c) | Not built |

Android's per-test mapping to iOS is `android/docs/test-parity.md`.

## Probes and manual steps

Probes are debug-only: iOS launch arguments (`-uit...`, `Keel/App/DebugHarness.swift`) and
Android intent extras (`--ez`/`--es uit...`, `android/app/src/debug`). Manual steps are what a
person checks on a phone, in local-only mode, in the order she'd meet them.

| ID | iOS probe | Android probe | Manual steps |
|---|---|---|---|
| F01 | `-uitForceOnboarding`, `-uitOnboardRightPlace` / `Create` / `Pathway` / `Health` / `Ready` | `uitForceOnboarding`, `uitOnboardStep` | Fresh install: each step, Back, finish; relaunch stays past onboarding |
| F02 | `-uitSeedMed -uitSeedWeek -uitSeedCheckIn` | `uitSeedMed uitSeedWeek uitSeedCheckIn` | Today card, last 7 days of energy and sleep, tick a medicine |
| F03 | `-uitShowCheckIn`, `-uitEntryHandoff`, `-uitSymptomPicker`, `-uitSymptomComposer` | `uitSeedCheckIn` | Mood, energy, symptoms with severity, notes by voice and typing, alcohol, sleep, eating; save |
| F04 | `-uitSeedSymptoms`, `-uitManySymptoms`, `-uitSensitiveSymptoms`, `-uitEditSymptoms`, `-uitPrintQuickChips`, `-uitPrintSymptoms` | (by hand) | Add and rename a custom symptom; move a chip to another group and hide one; the sensitive group stays hidden until chosen |
| F05 | `-uitPastEntry`, `-uitEditCheckIn`, `-uitMultiEntry`, `-uitYesterday` | (by hand) | Two entries on one day, one on a past date; edit one; delete one |
| F06 | `-uitRouteMeds`, `-uitAddTreatment`, `-uitTreatmentDetail`, `-uitSupplements`, `-uitSeedSchedules`, `-uitSeedPumpMed`, `-uitSeedAutoLogMed`, `-uitPrintRecords` | `uitSeedMed`, `uitRoute` | Pick from the catalog, set a schedule of each kind, auto-log, mark taken, stop, delete |
| F07 | `-uitReminderExplainer`, `-uitMedReminderProbe`, `-uitReminderDump`, `-uitAllReminders`, `-uitRouteReminders` | `uitReminderExplainer`, `uitRemindSoon`, `uitRemindSoonAutoLog`, `uitExactTimingAgain`, `uitTopUpNow` | A reminder arrives; Mark taken; Always mark taken; lifestyle reminders on and off |
| F08 | `-uitRouteCycle`, `-uitSeedCycle`, `-uitCycleSheet`, `-uitCycleSchedule`, `-uitSeedImportedFlow` | `uitSeedCycle`, `uitCycleSheet` | Log a period and its flow, see the timeline and history, the estimate only once it's earned |
| F09 | `-uitRouteActivities`, `-uitActivitiesWeek`, `-uitActivitiesMonth`, `-uitSeedEating`, `-uitWritePathProbe` (P1g: each row's sync status after an edit and a clear) | `uitActivitiesPeriod`, `uitRoute activities` | Change an amount; answer and clear an eating question |
| F10 | `-uitRoutePatterns`, `-uitInsights`, `-uitRouteReports`, `-uitSeedVitals`, `-uitSeedEnergyMix` | `uitSeedEnergyMix`, `uitRoute stats` / `notes` | Patterns, Looking back, stats and Reports read her real entries |
| F11 | `-uitGPSummary`, `-uitGPReview`, `-uitGPDetails`, `-uitGPPreview` | `uitGPSummary`, `uitGPStep`, `uitRoute gp_summary` | Period, review, details, preview, share the PDF |
| F12 | `-uitHealthConnected`, `-uitHealthImport`, `-uitHealthIngest`, `-uitHealthOffer`, `-uitRouteHealth` | `uitHealthSeed`, `uitHealthProbe`, `uitHealthOffer`, `uitRoute health` | Connect, the 365-day import, the item switches, disconnect keeps what was imported |
| F13 | `-uitRouteProfile`, `-uitSeedProfile`, `-uitRouteBackground`, `-uitSeedBackground`, `-uitPrintProfile` | `uitRoute profile` | Edit name, age, mobile, email and background |
| F14 | `-uitRouteThemes`, `-uitRouteColour`, `-uitRouteMoodIcons`, `-uitThemeSlate`, `-uitDark` | `uitTheme`, `uitDark`, `uitRoute themes` / `colour_mode` / `mood_icons` | Each theme, light and dark, each mood icon set |
| F15 | `-uitRouteAppLock`, `-uitAppLockDemo`, `-uitLocked` | `uitRoute app_lock` | Set a PIN, lock, unlock with PIN and biometrics, turn off |
| F16 | `-uitRouteBackup`, `-uitBackupRoundtrip`, `-uitBackupConfirm`, `-uitBackupDone` | `uitRoute backup` | Export, restore the file on the same phone and on the other platform |
| F17 | `-uitRouteSettings` | `uitRoute settings` | Delete all my data: confirm, back to onboarding, nothing left |
| F18 | `-uitRoutePrivacy`, `-uitRouteAbout`, `-uitRouteSupport`, `-uitRouteConnect`, `-uitSupportRegion` | `uitRoute privacy` / `about` / `support` / `connect` | Read each; send feedback; share the invite |
| F19 | `-uitReviewPrompt`, `-uitReviewAskedThisVersion` | `uitReviewPrompt`, `uitReviewAskedThisVersion` | (The card shows only for store installs) |
| F20 | (none) | `uitStoreRecovery` | Damage the store on a debug build (android/CLAUDE.md), Try again, repair, Start fresh |
| F21 | `-uitOnboardHealth`, `-uitReminderExplainer`, `-uitHealthOffer` | `uitOnboardStep health`, `uitReminderExplainer`, `uitHealthOffer` | Each explainer has only Continue before the system prompt |
| F22 | (P3c) | (P3c) | (P3c) |
