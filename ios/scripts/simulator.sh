#!/bin/bash
# The Simulator for the UI tests (used by .github/workflows/ios.yml).
#   simulator.sh pick [small|large]   prints "<udid> <name>" (without a size: the newest iPhone in the list)
#   simulator.sh warm <udid>          starts it and opens the app once, before the first test
#   simulator.sh test <udid> <log> <xcodebuild options>   runs tests, and what failed once more
#
# The first test after a cold start used to fail with "Failed to launch" or "Timed out waiting for AX loaded":
# a new Simulator is still setting itself up for minutes, and the app's first start is its slowest.
set -u
BUNDLE=io.github.megaideath.seemless

# Runs a command for at most so many seconds: a stuck Simulator or test run otherwise lasts until GitHub's limit.
limit() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }

# Waits (at most two minutes) until the new Simulator's own first-start work no longer fills the Mac.
settle() {
  for i in $(seq 8); do
    LOAD=$(ps -A -o %cpu= | awk '{ s += $1 } END { print int(s) }')
    [ "$LOAD" -lt 120 ] && break
    sleep 15
  done
  echo "the Mac's processor is at $LOAD % (of $(sysctl -n hw.ncpu)00 %), mostly:"
  ps -A -r -o '%cpu=,comm=' 2>/dev/null | head -8 | sed -E 's|^ *([0-9.]+) .*/|  \1 % |'
}

case "${1:-}" in
pick)
  xcrun simctl list devices available -j | WANT="${2:-}" python3 -c '
import json, os, sys
d = json.load(sys.stdin)["devices"]
runtimes = sorted(rt for rt in d if "iOS" in rt and any(x["name"].startswith("iPhone") for x in d[rt]))
phones = [x for x in d[runtimes[-1]] if x["name"].startswith("iPhone")] if runtimes else []
want = os.environ["WANT"]
if not want:
    if phones: print(phones[-1]["udid"] + " " + phones[-1]["name"])
else:
    for p in {"small": ["iPhone SE", "e", "mini"], "large": ["Pro Max", "Plus", "Air"]}[want]:
        m = [x for x in phones if (x["name"].endswith(p) if p == "e" else p in x["name"])]
        if m: print(m[0]["udid"] + " " + m[0]["name"]); break
'
  ;;
warm)
  U=$2
  sudo mdutil -a -i off > /dev/null 2>&1   # the Mac's own file indexing competes with the Simulator
  xcrun simctl boot "$U" 2>/dev/null
  limit 900 xcrun simctl bootstatus "$U" -b | tail -1
  APP=$(find ~/Library/Developer/Xcode/DerivedData -maxdepth 6 -type d -path '*Debug-iphonesimulator/Seemless.app' | head -1)
  [ -d "$APP" ] || { echo "the app has not been built"; exit 1; }
  limit 300 xcrun simctl install "$U" "$APP"
  for try in 1 2 3; do
    if limit 180 xcrun simctl launch "$U" "$BUNDLE" -uiTestSeed; then sleep 25; xcrun simctl terminate "$U" "$BUNDLE"; echo "warm after $try"; settle; exit 0; fi
    sleep 20
  done
  echo "the app did not start"; exit 1
  ;;
test)
  # Runs the chosen UI tests. What fails runs once more in a restarted Simulator: on a Mac without a graphics
  # chip, drawing the glass can keep the app from answering for minutes, and a stuck app also fails the tests
  # after it. The second round therefore has Reduce Transparency on. The log keeps both results.
  U=$2; LOG=$3; shift 3
  run() { limit 6000 xcodebuild test-without-building -project Seemless.xcodeproj -scheme Seemless -destination "id=$U" "$@" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 1800 -maximum-test-execution-time-allowance 1800 \
    CODE_SIGNING_ALLOWED=NO 2>&1 | tee -a "$LOG" "$LOG.round"; return "${PIPESTATUS[0]}"; }
  # what the app and the Mac are doing, beside the screenshots: tells a slow drawing from an endless loop
  if [ -n "${TEST_RUNNER_SCREENSHOT_DIR:-}" ]; then
    ( n=0
      while [ $n -lt 60 ] && sleep 15 && kill -0 $$ 2>/dev/null; do
        # it looks through the Simulator's photos on all cores for many minutes
        sudo pkill -STOP -x mediaanalysisd
        { date; ps -A -r -o '%cpu=,comm=' | head -6 | sed -E 's|^ *([0-9.]+) .*/|  \1 % |'; } >> "$TEST_RUNNER_SCREENSHOT_DIR/processes.txt"
        P=$(pgrep -x Seemless | head -1); [ -n "$P" ] || continue
        # after the first ones only a busy app is worth a look: it may get stuck an hour into the run
        [ $n -lt 16 ] || [ "$(ps -o %cpu= -p "$P" | cut -d. -f1 | tr -d ' ')" -ge 85 ] 2>/dev/null || continue
        n=$((n + 1)); sample "$P" 2 -mayDie -file "$TEST_RUNNER_SCREENSHOT_DIR/app-$n.txt" > /dev/null 2>&1
      done ) &
  fi
  : > "$LOG.round"
  run "$@" && { rm -f "$LOG.round"; exit 0; }
  # everything that has not passed runs again, also what never started because the run got stuck
  AGAIN=("$@"); while read -r t; do AGAIN+=("-skip-testing:SeemlessUITests/SeemlessUITests/$t"); done < <(
    sed -nE "s/.*Test Case '-\[SeemlessUITests\.SeemlessUITests ([A-Za-z0-9_]+)\]' passed.*/\1/p" "$LOG.round" | sort -u)
  rm -f "$LOG.round"
  echo "SECOND ROUND in a restarted Simulator with Reduce Transparency: ${AGAIN[*]}" | tee -a "$LOG"
  xcrun simctl shutdown "$U"
  xcrun simctl boot "$U"; limit 900 xcrun simctl bootstatus "$U" -b | tail -1
  xcrun simctl spawn "$U" defaults write com.apple.Accessibility EnhancedBackgroundContrastEnabled -bool true
  "$0" warm "$U"
  run "${AGAIN[@]}"; R=$?
  xcrun simctl spawn "$U" defaults delete com.apple.Accessibility EnhancedBackgroundContrastEnabled 2>/dev/null
  rm -f "$LOG.round"; exit $R
  ;;
*) sed -n 2,6p "$0"; exit 2 ;;
esac
