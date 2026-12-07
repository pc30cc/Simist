#!/usr/bin/env bash
# Protocol/core checks runnable on a plain host: vector freshness, Kotlin JVM tests, Swift
# package tests, cross-implementation differential test. Exits 3 if a language toolchain is missing (never reports it as passed).
source "$(dirname "$0")/lib.sh"
status=0
say "== Vector freshness"; "$ROOT/scripts/generate-vectors.sh" --check || status=$EXIT_FAIL
say "== Media playout traces (r1/r2, audio r2 U6: fails on the detector self-check, the r2 invariant or any change from the pinned output; the gate decision is printed)"
python3 -I "$ROOT/packages/test-vectors/generator/gen_media_vectors.py" --trace-check || status=$EXIT_FAIL
say "== Kotlin (:protocol, :core, :synthrun)"
( cd "$ROOT/apps/android" && env -u ANDROID_HOME -u ANDROID_SDK_ROOT ./gradlew --no-daemon -q :protocol:test :core:test :synthrun:test ) || status=$EXIT_FAIL
say "== Swift package (SimCompanionKit)"
if SW=$(find_swift); then
  "$ROOT/scripts/generate-swift-proto.sh" --check || status=$EXIT_FAIL
  ( cd "$ROOT/apps/ios" && "$SW" test 2>&1 | grep -E "Test run with|✘|error:" ) ; [[ ${PIPESTATUS[0]} -eq 0 ]] || status=$EXIT_FAIL
else
  say "BLOCKED: no Swift toolchain"; [[ $status -eq 0 ]] && status=$EXIT_BLOCKED
fi
say "== Differential (official Python runtime / Kotlin / Swift)"
"$ROOT/scripts/differential-test.sh" 2>&1 | grep -E "^differential:|^selftest|BLOCKED|FAIL" ; rc=${PIPESTATUS[0]}
if [[ $rc -eq $EXIT_BLOCKED ]]; then [[ $status -eq 0 ]] && status=$EXIT_BLOCKED; elif [[ $rc -ne 0 ]]; then status=$EXIT_FAIL; fi
exit $status
