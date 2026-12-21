#!/bin/zsh
# Database files from a shipped Android build with the golden backup restored into them, for the
# upgrade tests (docs/supabase-migration-plan.md L3, P1h).
#   ANDROID_SERIAL=<emulator> ./make_android.sh <versionCode> <commit>
# Needs JAVA_HOME and ANDROID_HOME as in android/CLAUDE.md, and the emulator's time zone set to
# Australia/Sydney (the golden's). Checks the commit out in a scratch worktree, adds the fixture
# hook (patch_android.py), builds the debug app, installs it fresh, then:
#   1. launches with the golden to restore it the way the Backup screen does;
#   2. launches again, so that build's own launch work runs on her data, and exports;
#   3. stops the app as a phone would, and copies the database files as it left them.
# Writes fixtures/upgrade/android/<versionCode>/.
set -e
here=${0:A:h}; repo=${here:h:h}
code=$1; commit=$2
pkg=com.therecalibrationyears.keel
adb() { ${ANDROID_HOME:?set ANDROID_HOME}/platform-tools/adb "$@"; }
work=${KEEL_FIXTURE_WORK:-${TMPDIR:-/tmp}/keel-upgrade-fixtures}
src=$work/android-$code
mkdir -p $work
[ -d $src ] || git -C $repo worktree add --detach -q $src $commit
git -C $src checkout -q -- .
python3 $here/patch_android.py $src
(cd $src/android && ./gradlew -q :app:assembleDebug 2>&1 | grep -v "^w:" | grep -iE "error|failed" || true)
apk=$src/android/app/build/outputs/apk/debug/app-debug.apk
adb uninstall $pkg >/dev/null 2>&1 || true
adb install $apk >/dev/null

adb push $repo/fixtures/sync/golden.keelbackup /data/local/tmp/keel-golden.keelbackup >/dev/null
adb shell run-as $pkg sh -c "'mkdir -p files && cp /data/local/tmp/keel-golden.keelbackup files/golden.keelbackup'"
exists() { adb shell run-as $pkg sh -c "'test -s files/$1 && echo yes'" | grep -q yes; }
waitfor() { for i in {1..90}; do exists $1 && return 0; sleep 1; done; echo "make_android.sh: no $1"; exit 1; }

adb shell am start -S -n $pkg/.MainActivity --ez uitOnboarded true --es uitFixtureRestore golden.keelbackup >/dev/null
waitfor golden.keelbackup.restored; sleep 3; adb shell am force-stop $pkg
adb shell am start -S -n $pkg/.MainActivity --ez uitOnboarded true --es uitFixtureExport export.keelbackup >/dev/null
waitfor export.keelbackup; sleep 2; adb shell am force-stop $pkg

out=$repo/fixtures/upgrade/android/$code
rm -rf $out; mkdir -p $out
for f in $(adb shell run-as $pkg ls databases | tr -d '\r' | grep -E '^keel-(main|health)\.db'); do
  adb exec-out run-as $pkg cat databases/$f > $out/$f
done
adb exec-out run-as $pkg cat files/export.keelbackup > $out/export.keelbackup
[ -n "$KEEL_FIXTURE_KEEP" ] || git -C $repo worktree remove --force $src
echo "android $code ($commit): $(ls $out | tr '\n' ' ')"
