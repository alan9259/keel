# Upgrade fixtures

Store files from every shipped build, with the golden backup (`fixtures/sync/golden.keelbackup`)
restored into them by that build. The upgrade tests open each one with today's code and check
nothing that build held is lost (docs/supabase-migration-plan.md §12.2, layer L3):

- iOS: `KeelTests/UpgradeFixtureTests.swift` reads `fixtures/upgrade/ios/<build>/`.
- Android: core/data `UpgradeFixtureTests` reads `fixtures/upgrade/android/<versionCode>/`.

Each folder holds the store files exactly as the app left them when it was stopped (a killed app
leaves its newest records in the `-wal` file, so those are kept), and `export.keelbackup`, the
export that build made of them.

## How a fixture is made

The script checks the build's commit out in a scratch worktree and adds a hook to its debug
harness there (never committed). Then it:
1. installs the build fresh and launches it to restore the golden, the way she would;
2. launches it again, so that build's own launch work runs on her data, and exports;
3. stops the app as a phone would and copies the store files out.

Both launches run in Sydney time, the golden's time zone.

## Adding a build after it ships

Run the script for the commit that set the build number, then add the number to the list in the
test (it fails if a listed fixture is missing).

```sh
# iOS: a booted simulator (any recent iPhone)
KEEL_FIXTURE_SIM=<simulator UDID> tools/upgrade-fixtures/make_ios.sh 62 <commit>

# Android: a running emulator set to Sydney time; set it back afterwards
export JAVA_HOME=$(ls -d ~/Library/Developer/KeelAndroid/jdk-17*)/Contents/Home ANDROID_HOME=~/Library/Android/sdk
$ANDROID_HOME/platform-tools/adb shell cmd alarm set-timezone Australia/Sydney
tools/upgrade-fixtures/make_android.sh 7 <commit>
$ANDROID_HOME/platform-tools/adb shell cmd alarm set-timezone Australia/Brisbane   # or wherever it was
```

`KEEL_FIXTURE_WORK` sets the scratch folder (default `$TMPDIR/keel-upgrade-fixtures`);
`KEEL_FIXTURE_KEEP=1` keeps the worktree afterwards.

## The builds (21 and 22 Dec 2026)

Builds before 50 belonged to the old developer account's app ID, so they can't update into this
app. Builds 50 to 52 kept the onboarded flag in the Keychain; `patch_ios.py` calls whichever
`markOnboarded` the build has.

| Platform | Build | Commit |
|---|---|---|
| iOS | 50, 51, 52 (the older store shape) | `12cfbef`, `fc8a0d7`, `8888809` |
| iOS | 53, 54, 55, 56, 57, 59, 60, 61 (there was no 58) | `72173df`, `0d67b6f`, `d8b5ec7`, `98f9f26`, `c8ac1b1`, `b79dfd5`, `94f85a8`, `125b43d` |
| iOS | 62 (1.1.0, schema V2; added 31 Dec 2026 for P3a's V3, on an iOS 27.2 simulator like the others) | `d335aed` |
| Android | versionCode 2, 3, 4, 5, 6 | `f6210c7`, `556dd4b`, `0950475`, `c9b2bfd`, `2771810` |
| Android | versionCode 7, 8 (1.1.0, Room version 2; added 31 Dec 2026 for P3b's version 3) | `d335aed`, `8460ea9` |

Each is the commit that set that build number. Every one built with today's tools (Xcode 27.2,
the Android toolchain in android/CLAUDE.md).

What each build did to the golden, besides restoring it:
- **All:** dropped the stored insight (insights are worked out again at launch) and gave the
  profile a new `updatedAt` (marking her onboarded).
- **iOS:** left out the three medicine settings its backup didn't carry yet, and marked every
  record synced (finding R14: the placeholder sync marks rows synced without sending anything).
- **iOS 50 to 52:** also lacked fields the golden has (alcohol, her background, the medicine
  settings), so those never reached their stores, and wrote a daily reflection at launch (today's
  app deletes those; the upgrade test lets them go).
- **Android:** kept everything else; records stay pending (there's no sync engine).
