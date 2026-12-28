#!/bin/bash
# The Simulator for the UI tests (used by .github/workflows/ios.yml).
#   simulator.sh pick [small|large]   prints "<udid> <name>" (without a size: the newest iPhone in the list)
#   simulator.sh warm <udid>          starts it and opens the app once, before the first test
#   simulator.sh watch                prints now and then what the app's main thread is doing
#
# The first test after a cold start used to fail with "Failed to launch" or "Timed out waiting for AX loaded":
# a new Simulator is still setting itself up for minutes, and the app's first start is its slowest.
set -u
BUNDLE=io.github.megaideath.seemless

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
  xcrun simctl boot "$U" 2>/dev/null
  xcrun simctl bootstatus "$U" -b | tail -1
  APP=$(find ~/Library/Developer/Xcode/DerivedData -maxdepth 6 -type d -path '*Debug-iphonesimulator/Seemless.app' | head -1)
  [ -d "$APP" ] || { echo "the app has not been built"; exit 1; }
  xcrun simctl install "$U" "$APP"
  for try in 1 2 3; do
    if xcrun simctl launch "$U" "$BUNDLE" -uiTestSeed; then sleep 25; xcrun simctl terminate "$U" "$BUNDLE"; echo "warm after $try"; exit 0; fi
    sleep 20
  done
  echo "the app did not start"; exit 1
  ;;
watch)
  while sleep 12; do
    P=$(pgrep -x Seemless | tail -1); [ -n "$P" ] || continue
    echo "== $(date +%T) app $(ps -o %cpu= -p "$P") % CPU; busiest: $(ps -Aro %cpu=,comm= | head -4 | awk '{n=$2; sub(".*/","",n); printf "%s %s, ", n, $1}')"
    # a sample can hang with the app it looks at: at most 100 seconds
    T=$(date +%s); perl -e 'alarm 100; exec @ARGV' sudo sample "$P" 1 -mayDie 2>/dev/null | python3 -c '
import re, sys
frames, inside = [], False
for l in sys.stdin:
    if "Thread_" in l:
        if inside: break
        inside = "main-thread" in l
        if inside: total = int(re.search(r"(\d+) Thread_", l).group(1))
        continue
    if not inside: continue
    m = re.match(r"([ +!:|]*)(\d+) (.+?)  \(in (.+?)\)", l)
    if not m: continue
    depth = len(m.group(1))
    while frames and frames[-1][0] >= depth: frames.pop()
    if int(m.group(2)) * 2 < total: continue
    if len(frames) and frames[-1][0] >= depth: continue
    frames.append((depth, int(m.group(2)), m.group(3), m.group(4)))
    best = list(frames) if len(frames) > len(globals().get("best", [])) else globals().get("best", [])
best = globals().get("best", [])
if best: print("main thread, " + str(total) + " samples:\n" + "\n".join("  %d %s [%s]" % (c, n[:110], b) for _, c, n, b in best[-40:]))
'
    echo "(sample took $(( $(date +%s) - T )) s)"
  done
  ;;
*) sed -n 2,6p "$0"; exit 2 ;;
esac
