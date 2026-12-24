#!/bin/zsh
# Records the four catchlight.app phone clips from the real app, in one Scene (Cobalt unless
# --scene), Daylight and Night: MP4s, WebP stills and a contact sheet per clip, with the app
# commit noted.
#
#   scripts/site-clips/record.sh [--draft] [--clip shaping-a-take|setting-a-reminder|sequence|reordering-a-list]
#                                [--appearance daylight|night] [--scene cobalt|graphite|onyx|jade|tanzanite]
#                                [--device NAME] [--out DIR] [--runs N]
#   --runs N records each clip N times (files end -run1, -run2, ...) when a clip varies run to run.
#   --scene names the files <clip>-<look>.<scene>.*; Cobalt keeps the plain <clip>-<look>.* names.
#   --device picks the simulator by name (default "Claude iPhone 17", or $CLIP_DEVICE).
#
# Needs xcodegen, ffmpeg (libx264) and cwebp. Uses the simulator "Claude iPhone 17" (created if
# missing, never deleted), which must already be booted: this script boots nothing, and shuts it
# down at the end. Debug build only: the demo Takes and the flows are compiled out of Release.
# See scripts/site-clips/README.md.
set -euo pipefail

ROOT="${0:A:h:h:h}"
SITE_CLIPS_DIR="${0:A:h}"
WORK="$HOME/CatchlightBuild/site-clips-work"
DEVICE_NAME="${CLIP_DEVICE:-Claude iPhone 17}"
DRAFT=0; ONLY_CLIP=""; ONLY_APPEARANCE=""; OUT=""; RUNS=1; SCENE=cobalt
while [[ $# -gt 0 ]]; do
  case "$1" in
    --draft) DRAFT=1 ;;
    --clip) ONLY_CLIP="$2"; shift ;;
    --appearance) ONLY_APPEARANCE="$2"; shift ;;
    --scene) SCENE="$2"; shift ;;
    --device) DEVICE_NAME="$2"; shift ;;
    --out) OUT="$2"; shift ;;
    --runs) RUNS="$2"; shift ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done
case "$SCENE" in
  cobalt|graphite|onyx|jade|tanzanite) ;;
  *) echo "unknown scene: $SCENE (one of: cobalt graphite onyx jade tanzanite)" >&2; exit 2 ;;
esac
# Cobalt keeps the names the site already uses; another Scene adds .<scene> before the extension.
SCENE_SUFFIX=""; [[ "$SCENE" != cobalt ]] && SCENE_SUFFIX=".$SCENE"
if [[ -z "$OUT" ]]; then
  OUT="$HOME/Library/Caches/considus/handover/$(date +%F)_site-clips"
  [[ $DRAFT == 1 ]] && OUT="$OUT-draft"
fi
mkdir -p "$OUT" "$WORK"
# One take at a time, whichever the simulator: takes share the work folder. The system drops the
# lock when this script exits, however it exits, so a killed take never blocks the next one.
zmodload zsh/system
: >> "$WORK/take.lock"
zsystem flock -t 0 "$WORK/take.lock" 2>/dev/null \
  || { echo "another take is already running: wait for it to finish" >&2; exit 1; }
if [[ $DRAFT == 0 && -n "$(git -C "$ROOT" status --porcelain -- Catchlight Tests project.yml scripts/site-clips)" ]]; then
  echo "refusing a final run with uncommitted changes: the note beside the files names the commit" >&2; exit 1
fi

for tool in xcodegen ffmpeg cwebp xcrun; do whence -p "$tool" >/dev/null || { echo "missing $tool" >&2; exit 1; }; done

# --- the simulator -----------------------------------------------------------------------
# This script never boots a simulator: whoever runs it does, so that a machine allowing one
# simulator at a time can make them wait their turn first.
UDID="$(xcrun simctl list devices booted | grep -F "    $DEVICE_NAME (" | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/' || true)"
if [[ -z "$UDID" ]]; then
  UDID="$(xcrun simctl list devices available | grep -F "    $DEVICE_NAME (" | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/' || true)"
  if [[ -z "$UDID" && "Claude iPhone 17" != "$DEVICE_NAME" ]]; then
    # Only the default simulator is created here: another name made as a plain iPhone 17 would be mislabelled.
    echo "no available simulator named $DEVICE_NAME" >&2; exit 1
  fi
  if [[ -z "$UDID" ]]; then
    RUNTIME="$(xcrun simctl list runtimes available | grep -E '^iOS' | tail -1 | sed -E 's/.* - //')"
    UDID="$(xcrun simctl create "$DEVICE_NAME" com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$RUNTIME")"
    echo "created $DEVICE_NAME $UDID"
  fi
  echo "$DEVICE_NAME is not booted. Boot it, then run this again: xcrun simctl boot $UDID" >&2; exit 1
fi
# RECORDED.txt marks a finished take, so one left by an earlier take in this folder is moved aside.
if [[ -f "$OUT/RECORDED.txt" ]]; then mv -f "$OUT/RECORDED.txt" "$OUT/RECORDED.previous.txt"; fi
# Read before the cd below: the note at the end names them.
DEVICE_LABEL="$(xcrun simctl list devices | grep -F "$UDID" | head -1 | sed -E -e 's/^ +//' -e 's/ \(.*//' || true)"
IOS_VERSION="$(xcrun simctl list runtimes | grep -E '^iOS' | tail -1 | sed -E 's/iOS ([0-9.]+).*/\1/' || true)"
RECORDER_PID=""
cleanup() {
  [[ -n "$RECORDER_PID" ]] && kill -INT "$RECORDER_PID" 2>/dev/null || true
  xcrun simctl status_bar "$UDID" clear 2>/dev/null || true
  xcrun simctl shutdown "$UDID" 2>/dev/null || true
}
trap cleanup EXIT
# Waits for a boot still under way. Without -b it boots nothing.
xcrun simctl bootstatus "$UDID" >/dev/null
# Never show the one-time "slide to type" introduction over the keyboard (CI does the same).
xcrun simctl spawn "$UDID" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true
xcrun simctl status_bar "$UDID" override --time 9:41 --batteryState charged --batteryLevel 100 \
  --cellularMode active --cellularBars 4 --wifiMode active --wifiBars 3 --operatorName ""

# --- build once --------------------------------------------------------------------------
cd "${0:A:h:h:h}"
xcodegen generate >/dev/null
DD="$WORK/DerivedData"
xcodebuild build-for-testing -scheme CatchlightSiteClips -derivedDataPath "$DD" \
  -destination "platform=iOS Simulator,id=$UDID" -quiet >"$WORK/build.log" 2>&1 \
  || { tail -30 "$WORK/build.log"; exit 1; }
XCTESTRUN="$(ls "$DD"/Build/Products/*.xctestrun | head -1)"

# --- record each clip --------------------------------------------------------------------
typeset -A TESTS=( shaping-a-take testClip1_shapingATake setting-a-reminder testClip2_settingAReminder sequence testClip3_sequence reordering-a-list testClip4_reorderingAShoppingList )
# The size ceiling for each clip, in bytes (agreed with the Webmaster).
typeset -A CEILING=( shaping-a-take 250000 setting-a-reminder 300000 sequence 200000 reordering-a-list 200000 )
CLIPS=(shaping-a-take setting-a-reminder sequence reordering-a-list)
if [[ -n "$ONLY_CLIP" ]]; then
  if [[ -z "${CEILING[$ONLY_CLIP]:-}" ]]; then
    echo "unknown clip: $ONLY_CLIP (one of: ${(k)CEILING})" >&2
    exit 2
  fi
  set -A CLIPS "$ONLY_CLIP"
fi
APPEARANCES=(daylight night)
if [[ -n "$ONLY_APPEARANCE" ]]; then
  set -A APPEARANCES "$ONLY_APPEARANCE"
fi

RESULTS="$WORK/results.jsonl"; : > "$RESULTS"
for clip in $CLIPS; do
  # Setting a reminder varies run to run with the app and XCUITest: a final run records it three times.
  clip_runs=$RUNS
  if [[ 0 == $DRAFT && 1 == $RUNS && setting-a-reminder == "$clip" ]]; then
    clip_runs=3
  fi
  for look in $APPEARANCES; do
   for run_n in $(seq 1 $clip_runs); do
    run="$WORK/$clip-$look-$SCENE"; rm -rf "$run"; mkdir -p "$run"
    suffix=""; [[ $clip_runs -gt 1 ]] && suffix="-run$run_n"
    echo "== $clip / $look / $SCENE"
    xcrun simctl terminate "$UDID" com.considus.catchlight 2>/dev/null || true
    (
      export TEST_RUNNER_CLIP_OUT_DIR="$run" TEST_RUNNER_CLIP_APPEARANCE="$look" TEST_RUNNER_CLIP_SCENE="$SCENE"
      xcodebuild test-without-building -xctestrun "$XCTESTRUN" \
        -destination "platform=iOS Simulator,id=$UDID" -parallel-testing-enabled NO \
        -only-testing:"CatchlightSiteClips/SiteClipFlows/${TESTS[$clip]}" >"$run/test.log" 2>&1
    ) &
    TEST_PID=$!
    # Wait for the app to be up and still, then start the screen recording, then say go.
    for _ in {1..600}; do [[ -f "$run/ready" ]] && break; kill -0 $TEST_PID 2>/dev/null || break; sleep 0.2; done
    [[ -f "$run/ready" ]] || { tail -30 "$run/test.log"; echo "flow never got ready" >&2; exit 1; }
    xcrun simctl io "$UDID" recordVideo --codec h264 --force "$run/raw.mov" >"$run/rec.log" 2>&1 &
    RECORDER_PID=$!
    sleep 1.5
    touch "$run/go"
    wait $TEST_PID || { tail -40 "$run/test.log"; echo "flow failed: $clip / $look" >&2; exit 1; }
    kill -INT $RECORDER_PID; wait $RECORDER_PID 2>/dev/null || true; RECORDER_PID=""
    grep -E "Executed [0-9]+ test" "$run/test.log" | tail -1
    stem="$clip-$look"; [[ $DRAFT == 1 ]] && stem="$stem-DRAFT"
    # Quality is never lowered past crf 34 to fit: a clip over its ceiling is kept and flagged.
    extra=(--max-crf 34 --ceiling "${CEILING[$clip]}")
    [[ "$clip" == shaping-a-take ]] && extra+=(--focus-tap 1)   # the editor's Iris is its second tap
    # SITE_CLIPS_DIR is set before the cd: after it, ${0:A:h} would resolve a relative $0 against the root.
    python3 "$SITE_CLIPS_DIR/encode.py" "$run/raw.mov" "$run/$clip.taps.json" "$OUT" "$stem$suffix$SCENE_SUFFIX" "$look" $extra | tee -a "$RESULTS"
   done
  done
done

# --- the note beside the files -----------------------------------------------------------
{
  echo "Catchlight-iOS commit: $(git rev-parse HEAD)$([[ -n "$(git status --porcelain -- Catchlight Tests project.yml)" ]] && echo ' (+ uncommitted changes)')"
  echo "Recorded: $(date '+%F %T')  Device: $DEVICE_NAME, $DEVICE_LABEL, iOS $IOS_VERSION"
  echo "Scene: ${(C)SCENE}. $([[ $DRAFT == 1 ]] && echo 'DRAFT: recorded before the card outline and Important shade changes landed.')"
  echo; cat "$RESULTS"
} > "$OUT/RECORDED.txt"
echo "done: $OUT"
