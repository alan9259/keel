#!/bin/zsh
# The apps' sync scenarios through the real Supabase provider against the dev project
# (docs/supabase-migration-plan.md P3c, gate). Makes test accounts already confirmed (one per test),
# turns sync on in dev's app_config for the run, runs the tests, then puts the kill switch back as it
# was and deletes the accounts (their rows go with them), even if the tests fail.
#
#   tools/sync/dev_integration.sh ios [simulator-udid]
#   tools/sync/dev_integration.sh android
#
# Needs supabase/tests/node set up (npm ci) and the dev database password in ~/.keel (see
# supabase/README.md); nothing here prints it.
set -eu
setopt pipefail
here=${0:A:h}; repo=${here:h:h}
node_dir=$repo/supabase/tests/node
platform=${1:?ios or android}
accounts=${TMPDIR:-/tmp}/keel-dev-accounts-$$.json
was=$(cd $node_dir && node accounts.mjs sync show)
# Every step runs even if one fails, and a failed step fails the run.
cleanup() {
  local code=$?
  set +e
  cd $node_dir
  case "$was" in *sync_enabled=false*) node accounts.mjs sync off || code=1 ;; esac
  if [ -f $accounts ]; then node accounts.mjs drop $accounts || { echo "test accounts left in $accounts: run 'node accounts.mjs drop' on it" >&2; code=1; }; fi
  exit $code
}
trap cleanup EXIT
trap 'exit 130' INT TERM
(cd $node_dir && node accounts.mjs make 40 $accounts && node accounts.mjs sync on)

case $platform in
  ios)
    sim=${2:-A28DD19A-A762-4F5F-B434-02BFC50C95DB}
    cd $repo
    TEST_RUNNER_KEEL_DEV_ACCOUNTS=$accounts xcodebuild test -project Keel.xcodeproj -scheme Keel \
      -destination "id=$sim" -derivedDataPath build CODE_SIGNING_ALLOWED=NO \
      -only-testing:KeelTests/SupabaseScenarioTests 2>&1 | grep -E "error:|Test Case .*(passed|failed|skipped)|Executed .* tests|\*\* TEST"
    ;;
  android)
    cd $repo/android
    gradle_ok=0
    ./gradlew :core:supabase:testDebugUnitTest -Pkeel.devAccounts=$accounts --rerun -q || gradle_ok=1
    python3 - <<'PY'
import glob, xml.etree.ElementTree as ET
for f in glob.glob('core/supabase/build/test-results/testDebugUnitTest/*.xml'):
    r = ET.parse(f).getroot()
    print(f"{r.get('name').split('.')[-1]}: {r.get('tests')} tests, {r.get('failures')} failures, {r.get('errors')} errors, {r.get('skipped')} skipped")
    for tc in r.findall('testcase'):
        for fl in list(tc.findall('failure')) + list(tc.findall('error')):
            print(f"  FAILED {tc.get('name')}: {fl.get('message', '')[:300]}")
PY
    exit $gradle_ok
    ;;
  *) echo "ios or android" >&2; exit 2 ;;
esac
