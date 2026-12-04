#!/usr/bin/env bash
# Cross-language Opus check (FRAMING.md 7.4, WS-A): libopus 1.5.2 (Swift, sc-opus-tool) and Concentus 1.0.2 (Kotlin,
# :core:opusTool) each encode the synthetic signal as MF1 records, and the other decodes them; a correlation score
# above the threshold passes (never a byte comparison). Fresh fixtures go to a temporary directory; --update writes
# them to packages/test-vectors/media/opus-cross/ (the committed fixtures the unit tests decode).
# Synthetic signal on the host: never evidence for G2-MEDIA. Exit 3 if Swift is missing.
source "$(dirname "$0")/lib.sh"
SW=$(find_swift) || blocked "no Swift toolchain"
OUT=$(mktemp -d); trap 'rm -rf "$OUT"' EXIT
[[ "${1:-}" == "--update" ]] && OUT_FINAL="$ROOT/packages/test-vectors/media/opus-cross" || OUT_FINAL=""
gradle_tool() { ( cd "$ROOT/apps/android" && env -u ANDROID_HOME -u ANDROID_SDK_ROOT ./gradlew --no-daemon -q :core:opusTool -PopusArgs="$1" ) 2>&1 | { grep -v '^Picked up' || true; }; }
status=0
say "== libopus encodes, Concentus decodes"
( cd "$ROOT/apps/ios" && "$SW" run -q sc-opus-tool encode "$OUT/libopus-encoded.json" )
gradle_tool "check|$OUT/libopus-encoded.json" || status=$EXIT_FAIL
say "== Concentus encodes, libopus decodes"
gradle_tool "encode|$OUT/concentus-encoded.json"
( cd "$ROOT/apps/ios" && "$SW" run -q sc-opus-tool check "$OUT/concentus-encoded.json" ) || status=$EXIT_FAIL
if [[ -n "$OUT_FINAL" && $status -eq 0 ]]; then
  cp "$OUT/libopus-encoded.json" "$OUT/concentus-encoded.json" "$OUT_FINAL/"
  say "updated $OUT_FINAL"
fi
exit $status
