# Keel for Android

Native Kotlin + Jetpack Compose port of the iOS app, with feature parity and Health
Connect in place of Apple Health. **Read first, every session:** the repo-root
`CLAUDE.md`, `DESIGN_PRINCIPLES.md`, and the port plan `docs/android-port-plan.md`
(milestones M0 to M8, decisions D1 to D26). The iOS app is the reference
implementation: port behaviour, copy and tests from the iOS file the plan cites.

## Binding rules (same as iOS)

- **Copy:** Australian/New Zealand spelling, "hot flushes", no em or en dashes, nothing
  from the wince list. Every user-facing string is the iOS wording verbatim; an Android
  wording (for example "Health Connect" for "Apple Health") goes in
  `core/copy/src/test/resources/platform-substitutions.json` with `approvedByOwner: false`
  until Mischa signs it off. `CopyParityTest` and `CopyLintTest` enforce this.
- **Medical boundary:** support and inform, never diagnose or prescribe.
- **Colours** only from `LocalKeelTheme.current` (never `Color(0x...)` outside the design
  system palette files; `ThemeColourTests` scans for it). Amber for errors, never red.
- **No fake data.** Honest empty states. Any stand-in is tagged `// FAKE: <what> — remove
  before <condition>`; `src/debug` seeds and probes are exempt.
- **Before any permission prompt** (notifications, microphone, Health Connect) the screen
  has only "Continue": no Skip or Not now (App Review 5.1.1(iv), applied here too).
- **Every logic change ships with JUnit tests** in the same change. Port the matching
  XCTest and keep its name with a `Port of KeelTests/<File>.swift` comment.
- **Verify on an emulator** with screenshots before saying something works, and say
  plainly what was not verified (real-device-only: notification delivery in Doze,
  biometrics, on-device speech, Health Connect with real sources, Play install).
- **Bump `versionCode`** in `app/build.gradle.kts` before any build meant for a device or
  Play, and commit it.
- Commit or push only when asked.

## Toolchain (no Homebrew; all in user folders)

```sh
export JAVA_HOME=$(ls -d ~/Library/Developer/KeelAndroid/jdk-17*)/Contents/Home
export ANDROID_HOME=~/Library/Android/sdk
```

- JDK 17 (Temurin), Gradle via `./gradlew` (9.8.2), AGP 9.4.1 (built-in Kotlin 2.4.21).
- compileSdk 37 (Compose BOM 2026.09.00 requires it), targetSdk 36, minSdk 28.
- Emulators: `keel_api36` (Pixel 8, Play) and `keel_api28` (Pixel 3, Play). Start with
  `$ANDROID_HOME/emulator/emulator -avd keel_api36 -gpu host -no-snapshot-save -no-audio &`.
  **Always `-gpu host`:** without it the API 36 image can fall back to SwiftShader (software
  rendering; check `adb shell dumpsys SurfaceFlinger | grep GLES`), which made Home take 10 s
  to open with its emoji vectors (0.6 s on a GPU). Don't time anything on SwiftShader, or
  right after boot, or while the Mac is heavily loaded (`uptime`).

## Commands (run from `android/`)

```sh
./gradlew check                 # all unit tests (AGP makes them for debug only) and Android Lint
./gradlew testDebugUnitTest     # unit tests only
./gradlew assembleDebug         # app/build/outputs/apk/debug/app-debug.apk
./gradlew :app:assembleRelease  # R8 + resource shrinking; debug-signed unless the upload key is set up
./gradlew :app:bundleRelease    # the Play bundle; needs the upload key (docs/android-play-release.md)
./gradlew :feature:gpsummary:connectedDebugAndroidTest  # the PDF renderer, on every running emulator
./gradlew :core:data:connectedDebugAndroidTest           # the Keystore PIN store, on every running emulator
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb exec-out screencap -p > shot.png
```

## Modules

- `core/domain` (JVM): pure rules and value types (`Pathway`, `RootRouting`, `KeelClock`,
  `SyncStatus`), ported with their tests.
- `core/data` (Android library): Room `MainDatabase` (profile, check-ins, symptoms, medicines,
  activity, cycle), `HealthDatabase` (imported readings, kept apart), the backup format and
  service (`backup/`, the iOS `.keelbackup` JSON),
  repositories (`UserRepository`), `SettingsStore` and `LocalIdentity` on one DataStore
  file, `DeviceContext`. Same keys, raw values and rules as iOS.
- `core/copy` (JVM): the copy tests, which read the iOS Swift sources and all shipping
  Kotlin directly (no snapshot to go stale). Copy lives where iOS keeps it: inline in the
  screen, or in a copy object where iOS has one (`GPSummaryCopy` etc.).
- `core/designsystem` (Android library): `KeelTheme` tokens + `ThemeCatalog`, OKLab
  colour mix, fonts (copied at build time from `Keel/Resources/Fonts`), metrics, the
  components, `KeelMark`, and the Twemoji vectors.
- `feature/onboarding`: the six onboarding screens behind an `OnboardingActions`
  interface (the module never touches storage).
- `feature/home`: Home (`HomeScreen`) and its pure rules (`HomeModel`, unit-tested), fed a
  `HomeData` snapshot by the app; actions go back through `HomeActions`.
- `feature/checkin`: the mood slide (`EntrySheetContent`), the entry screen (`CheckInScreen`),
  the "more" picker (`SymptomPickerSheet`) and voice button, behind `CheckInActions`.
- `feature/medications`: Medications screen, catalog picker and details form, with their
  pure rules (`TreatmentForm`, `TreatmentPicker`), behind `MedicationsActions`.
- `feature/cycle`: the Cycle screen (timeline, history, phase, insight, month grid, log sheet)
  and its pure rules (`CycleModel`), behind `CycleActions`.
- `feature/insights`: Looking back and Your notes (`LookingBackScreen`, `AllNotesScreen`,
  behind `LookingBackActions`) and Activities (`ActivitiesScreen` and its pure
  `ActivitiesModel`, behind `ActivitiesActions`; reached by debug route until More in M6);
  and Stats (`StatsScreen`, `StatsModel`).
- `feature/gpsummary`: the GP Visit Summary flow (`GPSummaryScreen`, its saved state and rules in
  `GPSummaryDraft`), the PDF (`GPSummaryPdfRenderer`, checked on a device by
  `connectedDebugAndroidTest`), and the preview and share (`GPSummaryFiles`, a `FileProvider`
  over `cache/gp-summary/`). Reads her records through `GPSummaryActions`; the service that
  builds the document is `core/data` `GPSummaryService`.
- `feature/settings`: More (`MoreScreen`, with the mail draft and share), Settings
  (`SettingsScreen`, with "Delete all my data"), Themes, Colour mode and Mood icons
  (`AppearanceScreens.kt`), Profile, About, Connect and Get support (`InfoScreens.kt`), Your
  privacy (`YourPrivacyScreen` showing `PrivacySummary.android`: the owner's iOS text where it is true on Android, each change awaiting sign-off in `platform-substitutions.json`), Reminders, and `rememberNotificationAccess`, the notification
  permission gate shared with Home's "Gentle reminders" and the push switch.
- `core/sync` (Android library; Supabase plan P3b): the sync seam's backend-neutral half, ported
  from iOS `Keel/Persistence/Sync`: the server's tables (`SyncTables`), the wire (`SyncWire`,
  `SyncTime`), `SyncMode`, the `SyncProvider` interface, `HealthUploadQueue`. The fake server and
  provider are in its `src/debug`. The engine, applier and `OwnershipMigration` are core/data
  `data/sync/` (only core/data writes her records), over `SyncDao`.
- `core/supabase` (Android library; P3c): supabase-kt 3.9.0 and Ktor 3.6.0, the only module that
  sees the SDK: `SupabaseSyncProvider` and `SupabaseAccountProvider`. Its manifest brings `INTERNET`,
  so only builds that depend on it get the permission: debug builds (`debugImplementation`; they back
  up to the dev project), internal builds at P5, never release. `tools/sync/dev_integration.sh
  android` runs its scenarios against the dev project; `SupabaseProviderOfflineTests` runs the real
  SDK against a local server in the normal suite. Wait for the SDK to start (`ready()`) before
  touching the session: its start-up can overwrite a session stored the moment the client is made.
- `core/platform`: device services: `HealthConnectSource` (the read-only Health Connect reader
  behind the domain's `HealthDataSource`; `HealthConnectReads` is the permission list the
  manifest must match), `HealthConnectPermissions` (Health Connect's permission screen and
  pages, opened from the activity on screen), `SpeechRecognitionService` (on-device only),
  `AlarmReminderScheduler` (alarms plus a device-only registry of armed ids, since Android
  can't list pending alarms), `ExactAlarms`, `ReminderChannels`, the reminder status icon.
- `app`: `AppLaunch` (opens her databases first, as iOS `AppLaunch`; `KeelApplication.containerOrNull`
  is null while they won't open and `MainActivity` shows `StoreRecoveryScreen`), `AppContainer`
  (manual DI, built once the databases are open), `KeelAppController`
  (port of iOS `AppEnvironment`, same method names; its Health Connect part is `KeelHealth`:
  connect, the launch offer, the sync), `HealthPermissionsRationaleActivity` (what Health
  Connect opens for Keel's privacy policy), `KeelRoot` (onboarding vs app),
  `MainActivity` (splash held until her saved state loads), `src/debug` harness and gallery,
  `src/release` no-op harness. `KeelReminders` lays out and answers reminders (port of the
  iOS reminder methods); the receivers (`ReminderReceivers.kt`) post them, handle "Mark taken"
  / "Always mark taken", and re-arm after a reboot, clock or zone change, or an update.
- Later: more `feature/*` modules (see the plan, §1.1).

## Debug harness (`app/src/debug`, never in release)

Intent extras, the counterpart of the iOS `-uit*` launch arguments:

```sh
adb shell am start -n com.therecalibrationyears.keel/.MainActivity \
  --es uitScreen gallery --es uitTheme slate --ez uitDark true --ez uitScrollToBottom true
```

`uitTheme`: earthy, slate, forest, dusk, midnight. `uitDark`: true/false (omit for the
system setting). `uitScreen gallery` shows every design-system component.
`--ez uitOnboarded true` skips onboarding; `--ez uitForceOnboarding true` shows it even
when onboarded; `--es uitOnboardStep pathway` starts at a step (welcome, right_place,
create_account, pathway, health, ready). For a truly fresh start:
`adb shell pm clear com.therecalibrationyears.keel`.

## Things that are easy to get wrong

- **Copy parity:** a literal that looks like copy (has a space or starts with a capital
  word) must match an iOS string exactly; keep iOS's splits (don't join two iOS strings
  into one) and don't write copy as a raw `"""` string. A literal that isn't user-facing
  (a log tag, an exception message) goes on a line marked `// not-copy: <reason>`.
- **Emoji:** Android 9 to 12 draw the Twemoji colour font blank, so emoji come from
  generated vector drawables. After changing a mood pack on iOS, re-run
  `python3 tools/twemoji_to_vectors.py` (needs `pip install fonttools`);
  `TwemojiVectorsTest` fails until you do.
- **System bars** follow Keel's colour mode, not the system's (`SystemBarsFollowKeel` in
  `MainActivity`); edge-to-edge is always on, so screens pad with `WindowInsets.safeDrawing`
  (`KeelScreen` does this).
- **Robolectric** tests use `@Config(sdk = [34])`: SDK 35+ sandboxes need Java 21. Compose UI
  tests also need a phone-sized screen (`qualifiers = "w412dp-h915dp-xxhdpi"`); the default
  320x470dp screen leaves buttons off-screen and clicks silently miss.
- **Room** schema JSON lives in `core/data/schemas` and is committed. Version 1 has shipped (Play
  internal testing), so every entity change now bumps the version and adds a `Migration` to that
  database's `MIGRATIONS` list, never a destructive reset (plan D6, P1f). `SchemaVersionTests`
  checks every version has its schema and step; an entity change at the same version fails
  `UpgradeFixtureTests` (Room refuses the shipped databases), and so does a wrong step (Room checks
  the migrated tables). Version 2 (1.1.0, `symptom_choice`, P1b) stays open while P1 is built: until
  a build carrying it goes to Play, P1's later slices change it in place (re-export its JSON and fix
  `MIGRATION_1_2`); after that, the next change is version 3. Take a migration's SQL from Room's
  exported `createSql`.
- **Built-in symptoms** have the same id on every phone, Android or iOS (`SymptomCatalog.builtInId`,
  plan P1b), checked against `fixtures/sync/builtin-symptom-ids.json`. Changing a built-in's wording
  changes its id: add the old name to `SymptomCatalog.renamed` and run
  `python3 tools/symptom-ids/make_ids.py` (from the repo root). Her moves and removals of built-ins
  are `SymptomChoiceEntity` rows; the built-in's row only shows them.
- **Per-day records** (a dose, an activity entry, a period day) have an id made from their key
  (`NaturalKeys`, plan P1c): medicine, day and slot; activity and day; type and day, the day as the
  phone reads it. Write them through their repository, which brings back a removed record with that
  id rather than adding one (a second row with the same id would break sync). Records from earlier
  builds get their id at launch and on restore (`NaturalKeyMerge`); a name-based id is never changed.
- **Her profile vs this phone** (plan P1d). The profile is hers and syncs, always on
  `NaturalKeys.PROFILE_ID` (one per account). Whether she finished onboarding here and whether she
  connected Health Connect here are this phone's: `DeviceStateEntity` (`device_state`, one row, no
  owner, never synced, kept by a restore, cleared by "Delete all my data"). Read and write both
  through `UserRepository` (`onboardingCompletedAt()`, `healthConnected()`), never on the profile.
  The phone's details (model, OS, app version) aren't stored: a backup writes the current ones.
- **Only core/data writes her records** (plan P1g, R10). Screens and the app layer call
  repositories; nothing outside core/data reaches a DAO or runs SQL (`AppContainer` only builds the
  repositories). `WritePathGuardTests` fails otherwise. Every write marks the row pending with a
  newer `updatedAt`, and a removal is a tombstone (`WritePathTests`), never a delete.
- **Which day an entry is on** (plan P1e). A dose, an activity and a period day each carry `day`
  (yyyy-MM-dd), the date she logged it for, which never changes; write it with every new row (it
  has no Kotlin default on purpose). `date` is where that day starts on this phone:
  `EntryDaysDao.keepOnTheirDays` moves it after a time zone change (launch, `onForeground`,
  `RescheduleReceiver`), so screens keep reading by `date`. Ids come from `day`. A check-in is a
  moment: it shows on the day it falls on where the phone is. `fixtures/sync/days.json` is the
  shared check.
- **Databases never get deleted to get past a failed open** (P1a, 20 Dec 2026). AndroidX deletes a
  file SQLite calls corrupt and Room starts empty (reproduced: a damaged header on keel-main.db
  opened Keel at onboarding with everything gone). Both databases go through
  `KeepCorruptFilesOpenHelperFactory`, and `StoreOpener` opens them at launch: a health database that
  won't open is rebuilt (the next Health Connect sync refills it); her records that won't open show
  "Keel can't open your entries" (Try again, Email support, Start fresh, which moves the files to
  `databases/Set aside/<date>`). Anything that runs without the main screen (receivers, workers)
  uses `containerOrNull` and does nothing while it's null. To try it on an emulator (debug build):
  `am force-stop`, then `run-as <package> sh -c 'dd if=/dev/urandom of=databases/keel-main.db bs=100
  count=1 conv=notrunc'`, and launch. If the `-wal` file holds a newer copy of the first page, SQLite
  reads that and the damage doesn't show; remove `-wal` and `-shm` first to be sure (test data only).
  After a failed open SQLite folds the `-wal` into the file and removes it: the files change, no
  record is lost (`StoreOpenerTests`). `--es uitStoreRecovery low_storage` (or `could_not_open`)
  previews the screen without touching the databases.
- **Emulator typing:** Gboard on the API 36 image treats `adb` taps as a stylus and opens a
  "Try out your stylus" sheet that swallows typed text. Turn it off once per emulator:
  `adb shell settings put secure stylus_handwriting_enabled 0`.
- **Stand-ins:** `grep -rn "// FAKE:" android/` lists them (currently: the title-only Your
  privacy screen in `MainShell.kt`, until the owner's Android wording, and the Play link in
  `ShareInvite`).
- **Backup format:** iOS reads it with Swift's `JSONDecoder` (`.iso8601`, no fractions, every
  top-level key required). After changing `BackupCodec`, re-run the Android tests (the committed
  `fixtures/backup/v1-android-export.keelbackup` must be refreshed from
  `core/data/build/backup/`) and check iOS can still read it:
  `tools/ios-backup/run.sh read ../fixtures/backup/v1-android-export.keelbackup`. If the iOS
  `KeelBackup.swift` changes, `tools/ios-backup/run.sh fixture` rewrites the iPhone sample and
  `run.sh golden` the golden backup (`fixtures/sync/golden.keelbackup`, Supabase plan P1h), which
  both suites restore and export unchanged (`GoldenBackupTests`, iOS `SharedFixtureTests`).
- **Upgrade fixtures:** after a versionCode ships, add its databases with
  `tools/upgrade-fixtures/make_android.sh` (README there; the emulator must be on Sydney time while
  it runs) and add the number to `UpgradeFixtureTests`. Every schema change must open them all.
- **App lock on an emulator:** with the lock on, Android 9 to 12 mark Keel's window secure, so
  `screencap` comes back empty and `uiautomator dump` is the way to read the screen. Android's
  biometric and screen-lock prompts are blank in screenshots on every version. To try biometrics:
  `adb shell locksettings set-pin 1111`, start fingerprint enrolment
  (`adb shell am start -a android.settings.FINGERPRINT_ENROLL`, enter 1111), then
  `adb -e emu finger touch 1` (and `emu finger remove 1`) until it's added; the same touch
  answers Keel's prompt. Undo with `adb shell locksettings clear --old 1111`. A debug launch with
  `uitOnboarded` still shows the lock if it's on.
- **Compose tests and the clock:** a `waitUntil` whose condition reads only app state (not the
  UI) never advances the test clock, so a `delay` in the screen never ends; call
  `compose.waitForIdle()` first (see `AppLockScreensTests.type`).
- **Files on an emulator:** `adb push` into `/sdcard/Download/` doesn't index the file; the
  picker shows it under its side menu's Downloads (or run
  `adb shell content call --method scan_volume --uri content://media --arg external_primary`).
- **Sync (Supabase plans P3b, P3c).** Local-only until she chooses Back up and sync (Settings, in
  debug builds only), and release builds have no backend at all: `AppContainer` builds `SyncEngine`
  with `DebugSync.providerFactory()` (debug: the dev project, and the fake for the probe's account;
  release: null) and the controller's account provider from `DebugSync.accountFactory()`. Deleting
  the account sends a ticket kept on `device_state` until the outcome is known; only
  `deletion-status` settles a lost reply (never a dead session). `--es uitRoute backup_sync`,
  `--ez uitBackupConnecting true` and `--es uitSignInEmail … --es uitSignInPassword …` (a dev test
  account from `supabase/tests/node/accounts.mjs`) drive it; P4's script adds `--es uitRestore <path>`
  (before signing in), `--ez uitSyncNow true` and `--es uitExportTo <path>` (after; relative to
  `files/`), each logging a `KEEL_` line. New rows take the container's
  `owner` (her account while she syncs), never `identity.ownerId` (`WritePathGuardTests`).
  `device_state` is written field by field (`DeviceStateDao`'s updates): the engine and onboarding
  write it at the same time. Ids on the wire are upper case on the phone, lower case on the server.
  `SyncWorker` runs passes (WorkManager). `--ez uitSyncProbe true [--es uitSyncProbeRestore <path>]`
  signs a debug build in to the fake, runs one pass and logs `KEEL_SYNCPROBE` counts, then stops
  syncing. `./gradlew :app:testDebugUnitTest -Pkeel.syncFake=true` runs the app's tests again with
  every launch signed in to the fake (plan §13.1, L1 twice).
- **"Delete all my data"** (`KeelAppController.eraseAllData`) wipes every table with
  `clearAllTables` (both databases), so a new table is covered automatically; anything Keel keeps outside the
  database (a DataStore key, a file, an alarm, a Keystore key, databases set aside by Start fresh)
  must be added to it by hand, with a line in `deletesEverythingAndResetsTheRest`. To try it on an emulator, launch without
  `uitOnboarded` (that flag keeps the app past onboarding even with no profile).
- **Drag and drop from a bottom sheet:** start it (`View.startDragAndDrop`) with the view from
  *inside* the sheet's content (the sheet is its own window; the activity's view fails with
  "from window is not being touched"), and from the chip's own long press (Compose's default
  drag start never sees a touch the chip's tap handling has claimed). See `SymptomDrag.kt`.
- **Robolectric** never goes idle with a dialog over an open `ModalBottomSheet`; test that
  combination on the emulator instead.
- **uiautomator on API 28** can return a stale tree for Compose overlays after scrolling; drive
  those screens by coordinates from screenshots, or test on API 36.
- **Health Connect on an emulator** (API 34+; Android 9 to 13 report "update required"):
  grant with `adb shell pm grant com.therecalibrationyears.keel android.permission.health.READ_STEPS`
  (and the other reads, plus the debug-only `WRITE_*`), then `--ez uitHealthSeed true` writes a
  known week and `--ez uitHealthProbe true` logs what Keel reads (`adb logcat -s KEEL_HEALTH`;
  `DebugHealth.kt` lists the expected values). On a fresh emulator, open Health Connect once
  (finish its "Get started" and visit Manage data, Data sources and priority): until then Keel
  isn't on its source list and daily totals (steps, exercise, energy, flights, distance) read
  empty while averages and records read fine.
- **Health Connect revokes late:** Disconnect and "Delete all my data" revoke Keel's access
  through Android's revoke-on-kill, so `dumpsys package` still shows the grants until Keel's
  process has ended (seconds after `am force-stop`). A reconnect in that same session is undone
  when it ends. Health Connect's per-app page (`ACTION_MANAGE_HEALTH_PERMISSIONS`) is for the
  system only: Android refuses it to apps, so "Manage access" opens Health Connect's home.
- **Health Connect's dialog** on an emulator: revoke Keel's reads first
  (`adb shell pm revoke com.therecalibrationyears.keel android.permission.health.READ_STEPS`
  etc., or `pm clear`), then Continue on the onboarding step (`--es uitOnboardStep health`),
  the offer (`--ez uitHealthOffer true`) or the Health Connect screen.
- **Debug seeds:** `--ez uitSeedMed true --ez uitSeedWeek true --ez uitSeedCheckIn true`
  (and `uitReset`, `uitSeedEnergyMix`) fill Home for screenshots; `uitSeedCycle` seeds cycles
  and a current period, `uitCycleSheet` opens the Cycle log sheet, `--es uitActivitiesPeriod
  week` opens Activities on a week (or month); `--es uitRoute` also takes `activities`,
  `stats`, `notes`, `more`, `settings`, `themes`, `colour_mode`, `mood_icons`, `app_lock`,
  `backup`, `support`, `connect`, `about`, `privacy`, `profile` and `health`. They live in `app/src/debug` and never ship.
- **GP summary on an emulator:** `--es uitRoute gp_summary` opens the flow, `--es uitGPStep
  review` (or details, preview) at a step; `--ez uitGPSummary true` seeds the same 12-week
  picture as the iOS `-uitGPSummary` probe (replacing her records) and writes the PDF to
  `files/keel-gp-summary.pdf` (`adb exec-out run-as <package> cat files/keel-gp-summary.pdf`).
  Run the iOS probe on the simulator with the same seed to compare the two PDFs' text.
- **Drawing text into a PDF:** never `Layout.draw` (Android 9's PDF canvas reports a broken clip
  and `Layout.draw` skips every line outside it: rules and grids, no text); draw each line with
  `drawText` (`GPSummaryPdfRenderer.drawLayout`). Use linear, subpixel text (canvas units are
  points) and no ligatures (Android's PDF writer gives a ligature glyph no text).
- **Copy for new wording:** a user-facing string with no iOS original (e.g. a TalkBack label
  iOS lacks) goes in `core/copy/src/test/resources/android-additions.json` for owner sign-off.
- **`MainActivity` is `singleTop`** (so a reminder tap reaches the open screen). A debug
  `am start` to a running app goes to `onNewIntent` and skips the harness: use `am start -S`.
- **Reminders on an emulator:** `--ez uitReminderExplainer true` queues "Gentle reminders";
  `--ez uitRemindSoon true` adds a medicine due in 2 minutes and the check-in in 3. Check
  armed alarms with `adb shell dumpsys alarm | grep -A2 "com.therecalibrationyears.keel}"`,
  posted ones with `dumpsys notification --noredact`. Doze: `dumpsys battery unplug` +
  `dumpsys deviceidle force-idle` (undo with `unforce` and `battery reset`). After `adb reboot`
  the boot broadcast can take a minute or more to reach `RescheduleReceiver`.
- **Exact alarms:** Android 14+ starts new installs with them off (12 and 13 grant them), and
  then Android may deliver a reminder up to an hour late (`window=+1h` in `dumpsys alarm`;
  `window=0` is exact). Keel offers them (plan D25): "Reminders on time" once after she saves a
  medicine with reminders, and a note on the Reminders screen. To show the offer again:
  `--ez uitExactTimingAgain true`. To turn them off on an emulator:
  `adb shell appops set --uid com.therecalibrationyears.keel SCHEDULE_EXACT_ALARM default`
  (per uid, as Android's switch sets it; this also stops Keel and drops its alarms, as a real
  revoke does).
- **Review ask** (`ReviewPrompt`, same rule as iOS): Google Play's In-App Review card, a second
  after a new entry closes, once she's had Keel 14 days and checked in on 3 days, never after a
  low or difficult day, once per version and 120 days apart. Play shows the card only for an
  install from Play (internal testing track included), so an emulator or sideloaded build never
  shows it, whatever Keel decides. Check the decision with `pm clear`, then
  `--ez uitOnboarded true --ez uitReviewPrompt true` (add `--ez uitReviewAskedThisVersion true`
  for the "already asked" case) and `adb logcat -s KEEL_REVIEW`.
- **Dates on screen** use `HomeFormats`-style skeletons (`DateFormat.getBestDateTimePattern`)
  so they follow her locale like iOS `.dateTime` formats; one-decimal numbers use
  `formatOneDecimal` (iOS `%.1f` rounds ties to even).
- **Launch work isn't her opening Keel.** `KeelApplication.onCreate` (so `bootstrap`) runs
  whenever Android starts the process, often in the background: to show a reminder, after a
  reboot, for the daily top-up job. Anything that should happen only when she opens Keel (logging
  auto-logged doses, D22; the Health Connect sync) belongs in `onForeground`, which runs on every
  start including the first, after the launch work. Background paths (`rearmReminders`, the
  `ReminderTopUpWorker` daily job, D11) re-arm reminders and log nothing. To check on an
  emulator: `--ez uitRemindSoonAutoLog true` (an auto-logged medicine due in 2 minutes), Home,
  `adb shell am kill com.therecalibrationyears.keel`, wait for the reminder, and read
  `medication_log` (`run-as ... cat databases/keel-main.db*`); reopen Keel with a plain launcher
  intent (`am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -f
  0x10008000 -n ...`), since bringing the old task back replays its debug extras.
  `--ez uitTopUpNow true` runs the top-up once (WorkManager won't run the daily job early).
- **Looking as iOS does, not as its code reads:** SwiftUI draws a disabled control in the plain
  button style at half the opacity the code gives it, so where iOS has `.buttonStyle(.plain)` and
  `.disabled(...)`, multiply by `DisabledPlainAlpha` (default-style and `KeelPrimaryButton`
  controls get no extra dimming). An `.italic()` on Poppins draws upright on iOS (no italic face is
  bundled), so Poppins is never slanted here; Literata is. Where iOS lays a control out smaller
  than its tap area (the header's back and Home take 32pt of the row, `headerHitTarget()`), lay
  it out at the iOS size and let the 48dp target spill past it, or text beside it wraps sooner
  than on iPhone (a 393dp phone gave "Medications and supplements" three lines, iPhone two).
- **Comparing with iOS side by side:** build the iOS app for the Simulator (Debug, so its
  `DebugHarness` `-uit*` launch arguments work), set the emulator's app locale to the Simulator's
  (`adb shell cmd locale set-app-locales com.therecalibrationyears.keel --locales en-NZ`; `pm clear`
  resets it), seed both the same way (`-uitSeedMed -uitSeedWeek -uitSeedCheckIn` and the matching
  `--ez` extras), and launch both at the same screen (`-uitRouteX` and `--es uitRoute x`). Measure
  colours from the screenshots rather than judging by eye.
- **Health Connect reads that fail** read as empty, except periods: an empty period read removes
  imported days she deleted, so a failed one (from the background, the rate limit) reconciles
  nothing (`HealthConnectSource`, `HealthConnectSourceTests`).
- **Accessibility (M8):** `python3 tools/a11y_audit.py <serial> <outdir> [screen ...]` walks
  screens and lists actionable nodes TalkBack can't name or that are under 48 dp. TalkBack itself
  can't be driven over adb (injected taps and keys skip its touch exploration), so check labels
  in the tree (the audit, or Compose tests on `contentDescription`). Touch targets: at least
  `MinTouchTarget` (48 dp); pills take `minimumInteractiveComponentSize()` (their `FlowRow` then
  needs no vertical gap); a grid of touching days uses `InsetTouchTarget` (48 dp target around
  the smaller iOS shape). Repeating animations check `rememberReduceMotion()` ("Remove
  animations"); one-off animations already follow the system's animation scale.
- **Layers in the same window** (the check-in over Home, `KeelScreen`'s floating header): Compose
  hands a tap to whatever under the finger handles taps, so a layer's empty parts pass taps
  through to the screen beneath. Give the layer `Modifier.blocksTouchesBelow()`, and hide the
  screen beneath from TalkBack while it's up (`clearAndSetSemantics {}`, as `MainShell` does).
- **Large text and large screens:** `adb shell settings put system font_scale 2.0` (reset with
  1.0) for 200% text. A tablet on the phone emulator: `wm size 1600x2560; wm density 320;
  settings put system accelerometer_rotation 0; settings put system user_rotation 1` (undo with
  `wm size reset`, `wm density reset`, `user_rotation 0`). Android 16 ignores the portrait lock
  on large screens; `PhoneWidth` (`KeelRoot.kt`) keeps a phone-width column there.
- **A starved emulator** (the Mac's load average above ~15, or the emulator swapping) can take
  5 s a frame, show "Keel isn't responding", and turn a slow `input swipe` into a tap. Compare
  with the system Settings app (`am start -W -a android.settings.SETTINGS`) before suspecting
  Keel, and wait for screens by their text (not fixed sleeps).
- Tests that read files outside their module (iOS sources, `brand/`) declare them as Gradle
  inputs so a change there re-runs them.
- The `applicationId` `com.therecalibrationyears.keel` is permanent once uploaded to Play;
  confirm with the owner before the first upload.
- **Signing:** the Play upload key and its passwords live outside the repo
  (`~/.keel/upload.properties`, or `KEEL_UPLOAD_PROPERTIES`); never create or commit one for the
  owner. Without it `assembleRelease` is debug-signed (fine for emulators) and `bundleRelease`
  stops. Release steps, Play's forms and the real-phone checklist: `docs/android-play-release.md`.
- **The release build has no `INTERNET` permission.** Adding one (or any library that brings
  it) changes the Data safety answers; tell the owner.
