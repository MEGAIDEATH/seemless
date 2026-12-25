#!/bin/bash
# Regenerates ios/Packages/SeemlessCore/Tests/SeemlessCoreTests/Fixtures/history*.json from the
# Kotlin reference (core module). Needs a Kotlin compiler; set KC to a kotlinc-compatible wrapper
# taking: <outdir> <classpath> <sources...>.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
OUT=$(mktemp -d)
"${KC:?set KC}" "$OUT" "" "$ROOT/core/src/main/kotlin" "$ROOT/loopengine/src/main/kotlin" "$ROOT/ios/scripts/kotlin_goldens/HistoryGoldens.kt"
java -cp "$OUT:${KOTLIN_STDLIB:?set KOTLIN_STDLIB}" HistoryGoldensKt "$ROOT/ios/Packages/SeemlessCore/Tests/SeemlessCoreTests/Fixtures"
"${KC}" "$OUT" "" "$ROOT/loopengine/src/main/kotlin" "$ROOT/ios/scripts/kotlin_goldens/DspGoldens.kt"
java -cp "$OUT:${KOTLIN_STDLIB}" DspGoldensKt "$ROOT/ios/Packages/SeemlessCore/Tests/SeemlessCoreTests/Fixtures"
"${KC}" "$OUT" "" "$ROOT/core/src/main/kotlin" "$ROOT/loopengine/src/main/kotlin" "$ROOT/ios/scripts/kotlin_goldens/TagGoldens.kt"
java -cp "$OUT:${KOTLIN_STDLIB}" TagGoldensKt "$ROOT/ios/Packages/SeemlessCore/Tests/SeemlessCoreTests/Fixtures"
"${KC}" "$OUT" "" "$ROOT/core/src/main/kotlin" "$ROOT/loopengine/src/main/kotlin" "$ROOT/ios/scripts/kotlin_goldens/ArchiveGoldens.kt"
java -cp "$OUT:${KOTLIN_STDLIB}" ArchiveGoldensKt "$ROOT/ios/Packages/SeemlessCore/Tests/SeemlessCoreTests/Fixtures"
