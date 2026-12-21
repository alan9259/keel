#!/bin/zsh
# Store files from a shipped iOS build with the golden backup restored into them, for the
# upgrade tests (docs/supabase-migration-plan.md L3, P1h).
#   KEEL_FIXTURE_SIM=<booted simulator UDID> ./make_ios.sh <build> <commit>
# Checks the commit out in a scratch worktree, adds the fixture hook (patch_ios.py), builds it,
# installs it fresh, then:
#   1. launches with the golden to restore (and marks her onboarded);
#   2. launches again, so that build's own launch work runs on her data, and exports;
#   3. stops the app as a phone would, and copies the store files as it left them.
# Both launches run in Sydney time, the golden's time zone. Writes fixtures/upgrade/ios/<build>/.
set -e
here=${0:A:h}; repo=${here:h:h}
sim=${KEEL_FIXTURE_SIM:?set KEEL_FIXTURE_SIM to a booted simulator UDID}
build=$1; commit=$2
work=${KEEL_FIXTURE_WORK:-${TMPDIR:-/tmp}/keel-upgrade-fixtures}
src=$work/ios-$build
mkdir -p $work
[ -d $src ] || git -C $repo worktree add --detach -q $src $commit
git -C $src checkout -q -- .
python3 $here/patch_ios.py $src
xcodebuild build -project $src/Keel.xcodeproj -scheme Keel -configuration Debug -destination "id=$sim" \
  -derivedDataPath $work/dd-ios-$build CODE_SIGNING_ALLOWED=NO -quiet 2>&1 | grep -E "error:" | grep -v "produced no further output" || true
app=$work/dd-ios-$build/Build/Products/Debug-iphonesimulator/Keel.app
bid=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" $app/Info.plist)
xcrun simctl uninstall $sim $bid 2>/dev/null || true
xcrun simctl install $sim $app

golden=$work/golden-$build.keelbackup; export_file=$work/export-$build.keelbackup
cp $repo/fixtures/sync/golden.keelbackup $golden; rm -f $golden.restored $export_file
waitfor() { for i in {1..60}; do [ -s $1 ] && return 0; sleep 1; done; echo "make_ios.sh: no $1"; exit 1; }

SIMCTL_CHILD_TZ=Australia/Sydney SIMCTL_CHILD_KEEL_FIXTURE_RESTORE=$golden \
  xcrun simctl launch --terminate-running-process $sim $bid -uitOnboarded >/dev/null
waitfor $golden.restored; sleep 3; xcrun simctl terminate $sim $bid
SIMCTL_CHILD_TZ=Australia/Sydney SIMCTL_CHILD_KEEL_FIXTURE_EXPORT=$export_file \
  xcrun simctl launch --terminate-running-process $sim $bid -uitOnboarded >/dev/null
waitfor $export_file; sleep 2; xcrun simctl terminate $sim $bid

out=$repo/fixtures/upgrade/ios/$build
rm -rf $out; mkdir -p $out
container=$(xcrun simctl get_app_container $sim $bid data)
cp "$container/Library/Application Support/"{default,health}.store* $out/
cp $export_file $out/export.keelbackup
[ -n "$KEEL_FIXTURE_KEEP" ] || git -C $repo worktree remove --force $src
echo "ios $build ($commit): $(ls $out | tr '\n' ' ')"
