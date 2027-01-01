#!/bin/zsh
# Existing customers' entries across the server, both ways (docs/supabase-migration-plan.md P4, L6).
#
#   iPhone to Android: the simulator restores the golden backup (fixtures/sync/golden.keelbackup),
#   signs in to a fresh test account and backs up; a fresh emulator signs in to it and pulls. Both
#   export, and each export is compared with the golden (tools/sync-e2e/compare.py).
#   Android to iPhone: the same the other way round, on a second account.
#
#   tools/sync-e2e/run.sh <simulator-udid> [--tamper]
#
# --tamper changes one check-in in the last export before comparing, to show the comparison catches
# it (the run then fails, as it should). Uses the debug builds' P4 routes (-uitRestore, -uitSignIn,
# -uitExportTo; uitRestore, uitSignInEmail, uitExportTo) and deletes Keel from the simulator and the
# emulator first, so each run starts fresh. Like tools/sync/dev_integration.sh: test accounts made
# already confirmed, dev's kill switch turned on for the run and put back, accounts deleted after,
# even if a step fails. Needs supabase/tests/node set up and the dev password in ~/.keel (never
# printed), JAVA_HOME and ANDROID_HOME as android/CLAUDE.md sets them, and one emulator running.
set -eu
setopt pipefail
here=${0:A:h}; repo=${here:h:h}
node_dir=$repo/supabase/tests/node
sim=${1:?simulator udid}
tamper=${2:-}
bundle=com.therecalibrationyears
package=com.therecalibrationyears.keel
adb=${ANDROID_HOME:?set ANDROID_HOME}/platform-tools/adb
work=$(mktemp -d "${TMPDIR:-/tmp}/keel-sync-e2e.XXXXXX")
accounts=$work/accounts.json
golden=$repo/fixtures/sync/golden.keelbackup
was=$(cd $node_dir && node accounts.mjs sync show)
# Both phones run on Sydney time, the golden's, so its dates compare exactly (the emulator's zone is
# put back after; the simulator's app gets TZ for each launch).
zone_was=$($adb shell getprop persist.sys.timezone | tr -d '\r')
$adb shell cmd alarm set-timezone Australia/Sydney
export SIMCTL_CHILD_TZ=Australia/Sydney

cleanup() {
  local code=$?
  set +e
  [ -n "$zone_was" ] && $adb shell cmd alarm set-timezone $zone_was
  cd $node_dir
  case "$was" in *sync_enabled=false*) node accounts.mjs sync off || code=1 ;; esac
  if [ -f $accounts ]; then node accounts.mjs drop $accounts || { echo "test accounts left in $accounts: run 'node accounts.mjs drop' on it" >&2; code=1; }; fi
  xcrun simctl terminate $sim $bundle >/dev/null 2>&1
  exit $code
}
trap cleanup EXIT
trap 'exit 130' INT TERM

account() { python3 -c "import json,sys; print(json.load(open('$accounts'))[$1]['$2'])"; }

echo "== building"
(cd $repo && xcodebuild build -project Keel.xcodeproj -scheme Keel -destination "id=$sim" -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO -quiet 2>&1 | grep -E "error:" | grep -v "produced no further output" || true)
app=$repo/build/Build/Products/Debug-iphonesimulator/Keel.app
[ -d $app ] || { echo "no iOS build at $app" >&2; exit 1; }
(cd $repo/android && ./gradlew :app:assembleDebug -q)
apk=$repo/android/app/build/outputs/apk/debug/app-debug.apk

(cd $node_dir && node accounts.mjs make 2 $accounts && node accounts.mjs sync on)

# The iPhone: a fresh install, launched with the given arguments until it logs KEEL_EXPORT.
ios_fresh() {
  xcrun simctl uninstall $sim $bundle >/dev/null 2>&1 || true
  xcrun simctl install $sim $app
  ios_data=$(xcrun simctl get_app_container $sim $bundle data)
}
ios_run() {
  local log=$work/ios-$1.log; shift
  xcrun simctl launch --terminate-running-process --console-pty $sim $bundle -uitOnboarded "$@" > $log 2>&1 &
  local launched=$!
  for i in {1..90}; do grep -q "KEEL_EXPORT" $log && break; sleep 2; done
  xcrun simctl terminate $sim $bundle >/dev/null 2>&1 || true
  kill $launched 2>/dev/null || true
  grep -E "KEEL_(RESTORE|SIGNIN|EXPORT)" $log | sed "s|$ios_data|<container>|"
  grep -q "KEEL_EXPORT wrote" $log || { echo "the iPhone didn't export" >&2; return 1; }
}

# Android: a fresh install, launched with the given extras until it logs KEEL_EXPORT.
android_fresh() {
  $adb uninstall $package >/dev/null 2>&1 || true
  $adb install -r $apk >/dev/null
  $adb shell settings put secure stylus_handwriting_enabled 0
}
android_run() {
  $adb logcat -c
  $adb shell am start -S -n $package/.MainActivity --ez uitOnboarded true "$@" >/dev/null
  for i in {1..90}; do $adb logcat -d -s KEEL_EXPORT | grep -q "wrote\|failed" && break; sleep 2; done
  $adb logcat -d -s KEEL_RESTORE KEEL_SIGNIN KEEL_EXPORT | grep -v "^---"
  $adb logcat -d -s KEEL_EXPORT | grep -q "wrote" || { echo "Android didn't export" >&2; return 1; }
}
android_file() { $adb exec-out run-as $package cat files/$1 > $2; }

compare() {
  local label=$1 file=$2; shift 2
  echo "-- $label against the golden"
  python3 $here/compare.py $golden $file "$@"
}

failed=0

echo "== iPhone to Android"
ios_fresh
cp $golden $ios_data/tmp/golden.keelbackup
ios_run a -uitRestore $ios_data/tmp/golden.keelbackup -uitSignIn "$(account 0 email)" "$(account 0 password)" \
  -uitExportTo $ios_data/tmp/export.keelbackup
cp $ios_data/tmp/export.keelbackup $work/a-iphone.keelbackup
android_fresh
android_run --es uitSignInEmail "$(account 0 email)" --es uitSignInPassword "$(account 0 password)" --es uitExportTo export.keelbackup
android_file export.keelbackup $work/a-android.keelbackup
compare "the iPhone that restored it" $work/a-iphone.keelbackup || failed=1
compare "the Android phone that pulled it" $work/a-android.keelbackup --pulled || failed=1

echo "== Android to iPhone"
android_fresh
$adb exec-in run-as $package sh -c 'mkdir -p files && cat > files/golden.keelbackup' < $golden
android_run --es uitRestore /data/user/0/$package/files/golden.keelbackup \
  --es uitSignInEmail "$(account 1 email)" --es uitSignInPassword "$(account 1 password)" --es uitExportTo export.keelbackup
android_file export.keelbackup $work/b-android.keelbackup
ios_fresh
ios_run b -uitSignIn "$(account 1 email)" "$(account 1 password)" -uitExportTo $ios_data/tmp/export.keelbackup
cp $ios_data/tmp/export.keelbackup $work/b-iphone.keelbackup
if [ "$tamper" = --tamper ]; then
  echo "(--tamper: one check-in's note changed in the iPhone's export)"
  python3 - $work/b-iphone.keelbackup <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
data["checkIns"][0]["notes"] = "changed by hand"
json.dump(data, open(path, "w"))
PY
fi
compare "the Android phone that restored it" $work/b-android.keelbackup || failed=1
compare "the iPhone that pulled it" $work/b-iphone.keelbackup --pulled || failed=1

echo "exports kept in $work"
[ $failed -eq 0 ] && echo "PASS: both ways" || { echo "FAIL" >&2; exit 1; }
