#!/bin/bash
# The Simulator's audio service sometimes stops answering on a slow Mac; Apple's code then ends the test app
# ("Initialize: RPC timeout. Apparently deadlocked. Aborting now."). Only when that is the one thing that went
# wrong do the tests it hit run once more, alone. Any failed check, or any other crash, stays a failure.
# Usage: retry-audio-crash.sh LOG xcodebuild-arguments...
set -o pipefail
LOG=$1; shift
FAILED=$(sed -n '/^Failing tests:/,/^\*\* TEST FAILED/p' "$LOG" | sed -nE 's/^[[:space:]]+([A-Za-z0-9_]+)\.([A-Za-z0-9_]+)\(\)$/\1\/\2/p' | sort -u)
COUNT=$(printf '%s' "$FAILED" | grep -c . || true)
CRASHES=$(grep -c "RPC timeout. Apparently deadlocked" "$LOG" || true)
if [ "$COUNT" -eq 0 ] || [ "$COUNT" -gt "$CRASHES" ] || grep -qE "error: -\[" "$LOG"; then
  echo "Not a crash of the Simulator's audio service: the failures stand."
  exit 1
fi
ONLY=()
for t in $FAILED; do
  echo "AUDIO SERVICE CRASH, RUN AGAIN: $t"
  ONLY+=("-only-testing:SeemlessTests/$t")
done
xcodebuild test "$@" "${ONLY[@]}"
