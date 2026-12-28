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

# Waits (at most four minutes) until the new Simulator's own first-start work no longer fills the Mac.
settle() {
  for i in $(seq 16); do
    LOAD=$(ps -A -o %cpu= | awk '{ s += $1 } END { print int(s) }')
    [ "$LOAD" -lt 120 ] && break
    sleep 15
  done
  echo "the Mac's processor is at $LOAD % (of $(sysctl -n hw.ncpu)00 %)"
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
  xcrun simctl bootstatus "$U" -b | tail -1
  APP=$(find ~/Library/Developer/Xcode/DerivedData -maxdepth 6 -type d -path '*Debug-iphonesimulator/Seemless.app' | head -1)
  [ -d "$APP" ] || { echo "the app has not been built"; exit 1; }
  xcrun simctl install "$U" "$APP"
  for try in 1 2 3; do
    if xcrun simctl launch "$U" "$BUNDLE" -uiTestSeed; then sleep 25; xcrun simctl terminate "$U" "$BUNDLE"; echo "warm after $try"; settle; exit 0; fi
    sleep 20
  done
  echo "the app did not start"; exit 1
  ;;
test)
  # Runs the chosen UI tests. What fails runs once more in a restarted Simulator: on a Mac without a graphics
  # chip, drawing the glass can keep the app from answering for minutes, and a stuck app also fails the tests
  # after it. The second round therefore has Reduce Transparency on. The log keeps both results.
  U=$2; LOG=$3; shift 3
  run() { xcodebuild test-without-building -project Seemless.xcodeproj -scheme Seemless -destination "id=$U" "$@" CODE_SIGNING_ALLOWED=NO 2>&1 | tee -a "$LOG" "$LOG.round"; return "${PIPESTATUS[0]}"; }
  : > "$LOG.round"
  run "$@" && { rm -f "$LOG.round"; exit 0; }
  AGAIN=(); while read -r t; do AGAIN+=("-only-testing:SeemlessUITests/SeemlessUITests/$t"); done < <(
    sed -nE "s/.*Test Case '-\[SeemlessUITests\.SeemlessUITests ([A-Za-z0-9_]+)\]' failed.*/\1/p" "$LOG.round" | sort -u)
  rm -f "$LOG.round"
  # nothing is named when the test runner itself did not start: then everything runs again
  [ ${#AGAIN[@]} -gt 0 ] || AGAIN=("$@")
  echo "SECOND ROUND in a restarted Simulator with Reduce Transparency: ${AGAIN[*]}" | tee -a "$LOG"
  xcrun simctl shutdown "$U"
  xcrun simctl boot "$U"; xcrun simctl bootstatus "$U" -b | tail -1
  xcrun simctl spawn "$U" defaults write com.apple.Accessibility EnhancedBackgroundContrastEnabled -bool true
  "$0" warm "$U"
  run "${AGAIN[@]}"; R=$?
  xcrun simctl spawn "$U" defaults delete com.apple.Accessibility EnhancedBackgroundContrastEnabled 2>/dev/null
  rm -f "$LOG.round"; exit $R
  ;;
*) sed -n 2,6p "$0"; exit 2 ;;
esac
