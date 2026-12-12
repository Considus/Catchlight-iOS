#!/usr/bin/env bash
# Runs one iOS simulator leg of the CI test job. ci.yml calls this; it needs EVENT, DESTINATION
# and FULL_UI in the environment, and TEST_RUNNER_CI for the tests themselves.
#
# Every test that ran before still runs, in one test run on one simulator. Only the order
# changed, to cut the wall time of a leg (about 26.5 minutes on the 2026-12-12 merge-queue run):
#
#   1. The simulator is booted and seeded in the background while the app builds. Before, the
#      boot (about 3 minutes) ran first and the build (about 7 minutes) waited behind it.
#   2. `build-for-testing` then `test-without-building`: the same compile, run in two parts so
#      the simulator can be prepared while the first part runs.
#
# (A second simulator for the one slow StoreKit test was tried and made the leg slower: the two
# runs fought for the runner's cores. It is not used.)
#
# The check names come from the ci.yml matrix and are unchanged.

set -uo pipefail

: "${EVENT:?}" "${DESTINATION:?}" "${FULL_UI:=false}"

PROJECT=Catchlight.xcodeproj
SCHEME=Catchlight

# The core flows: create, edit, shape, Obie, search and settings (CoreFlows), the
# tap-count anchors (TwoTapRegression), a sweep of every screen's touch targets
# (TouchTarget: onboarding, unlock, Dailies, editor, Settings, paywall, conflict),
# the paywall and the read-only lapsed state, and the locked-capture path.
# To add a class to the PR set, add it here.
UI_SMOKE=(CoreFlowsUITests TwoTapRegressionTests TouchTargetUITests PaywallUITests LapsedReadOnlyUITests LockedCaptureUITests)

SCOPE=()
if [ "$EVENT" = "pull_request" ] || [ "$EVENT" = "merge_group" ]; then
  if [ "$FULL_UI" != "true" ]; then
    SCOPE=(-only-testing:CatchlightTests)
    for CLASS in "${UI_SMOKE[@]}"; do SCOPE+=("-only-testing:CatchlightUITests/$CLASS"); done
  fi
fi
echo "event=$EVENT destination=$DESTINATION scope=${SCOPE[*]:-all tests}"

WORK=$(mktemp -d)
PREP_LOG="$WORK/prepare.log"

# Prints the udid of the simulator the destination names.
find_simulator() {
  DESTINATION="$DESTINATION" python3 - <<'PY'
import json, os, re, subprocess, sys
dest = dict(part.split("=", 1) for part in os.environ["DESTINATION"].split(","))
name, wanted = dest["name"], dest["OS"]
listing = subprocess.run(["xcrun", "simctl", "list", "devices", "available", "-j"],
                         capture_output=True, text=True, check=True).stdout
found = []
for runtime, devices in json.loads(listing)["devices"].items():
    match = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not match:
        continue
    version = (int(match.group(1)), int(match.group(2)))
    found += [(version, d["udid"]) for d in devices if d["name"] == name]
if wanted != "latest":
    want = tuple(int(x) for x in wanted.split("."))
    found = [f for f in found if f[0] == want]
if not found:
    sys.exit(f"no available {name} simulator for OS={wanted}")
print(max(found)[1])
PY
}

# On a fresh simulator iOS shows a one-time "slide to type" introduction over the keyboard and
# the editor toolbar. The UI tests dismiss it (`dismissKeyboardIntroductionIfPresent`), but that
# waits 3 s, and on a slow runner the introduction arrives later and covers the toolbar
# mid-test (measured 2026-10-09). Writing the preference iOS checks means it is never shown at
# all; the dismiss helper stays as the backstop.
prepare_simulator() {
  set -e
  # A listing for the log only: head may close the pipe early, which is not a failure.
  xcrun simctl list devices available | grep -E "iPhone|iOS" | head -30 || true
  udid=$(find_simulator)
  echo "simulator $udid"
  state=$(xcrun simctl list devices -j | python3 -c "import json,sys; print(next(d['state'] for ds in json.load(sys.stdin)['devices'].values() for d in ds if d['udid'] == sys.argv[1]))" "$udid")
  if [ "$state" != "Booted" ]; then xcrun simctl boot "$udid"; fi
  xcrun simctl bootstatus "$udid" -b | tail -1
  xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true
  echo "seeded $udid: DidShowContinuousPathIntroduction = $(xcrun simctl spawn "$udid" defaults read com.apple.keyboard.preferences DidShowContinuousPathIntroduction)"
  echo "$udid" > "$WORK/udid"
}

(prepare_simulator) > "$PREP_LOG" 2>&1 &
PREP_PID=$!

echo "::group::xcodebuild build-for-testing"
xcodebuild build-for-testing \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -destination "$DESTINATION"
BUILD_STATUS=$?
echo "::endgroup::"

wait "$PREP_PID"
PREP_STATUS=$?
echo "::group::simulator setup (ran while the app built)"
cat "$PREP_LOG"
echo "::endgroup::"

if [ "$BUILD_STATUS" -ne 0 ]; then echo "::error::build-for-testing failed"; exit "$BUILD_STATUS"; fi
if [ "$PREP_STATUS" -ne 0 ]; then echo "::error::simulator setup failed"; exit "$PREP_STATUS"; fi

UDID=$(cat "$WORK/udid")

xcodebuild test-without-building \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -destination "id=$UDID" \
  ${SCOPE[@]+"${SCOPE[@]}"}
