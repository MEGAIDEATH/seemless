#!/bin/bash
# Produces goldens.json from the Kotlin loop detector. Needs a JDK and kotlinc (or the Kotlin
# compiler jars). Usage: make_goldens.sh <kotlinc command> <fixtures dir>
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
KOTLINC=${1:-kotlinc}; FIX=${2:-$HERE/../Packages/SeemlessCore/Tests/SeemlessCoreTests/Fixtures}
OUT=$(mktemp -d)
$KOTLINC "$ROOT/loopengine/src/main/kotlin" "$HERE/kotlin_goldens/Goldens.kt" -d "$OUT"
java -cp "$OUT:$(dirname "$(command -v $KOTLINC)")/../lib/kotlin-stdlib.jar" GoldensKt "$FIX" > "$FIX/goldens.json"
