#!/usr/bin/env bash
# Differential test of EV1 envelopes and the catalogue bodies (MESSAGES.md) across independent protobuf implementations
# (packages/test-vectors/differential/README.md):
#   producers: fixture bytes (hand codec), official Python runtime, Kotlin (protobuf-javalite),
#              Swift (swift-protobuf)
#   consumers: official Python runtime + Python EV1 reference, Kotlin receiver, Swift receiver
# Compares verdicts and SF1 semantic values; byte equality between producers is informational.
# Usage: scripts/differential-test.sh [--report <path>]   (default build/differential/report.json)
source "$(dirname "$0")/lib.sh"
WORK="$ROOT/build/differential"
REPORT="$WORK/report.json"
if [[ "${1:-}" == "--report" ]]; then REPORT="$(realpath -m "${2:?--report needs a path}")"; fi
DIFF="$ROOT/packages/test-vectors/differential"
mkdir -p "$WORK" "$(dirname "$REPORT")"

PROTOC=$(find_protoc) || blocked "protoc $(protoc_version) not found (run scripts/test-protocol.sh once, or set PROTOC)"
SW=$(find_swift) || blocked "no Swift toolchain"

say "== Python: venv with hash-pinned official runtime"
VENV="$WORK/venv"
[[ -x "$VENV/bin/python" ]] || python3 -m venv "$VENV"
"$VENV/bin/python" -m pip install -q --disable-pip-version-check --require-hashes \
  -r "$DIFF/requirements.txt" || { say "pip install failed"; exit "$EXIT_BLOCKED"; }
PY="$VENV/bin/python"
say "   protobuf $("$PY" -I -c 'import google.protobuf as p; print(p.__version__)'), protoc $("$PROTOC" --version)"

say "== Python: generate envelope_pb2 with the pinned protoc"
GEN="$WORK/pygen"; rm -rf "$GEN"; mkdir -p "$GEN"
"$PROTOC" --proto_path="$ROOT/packages/protocol/proto" --python_out="$GEN" simcompanion/v1/envelope.proto
export SC_PY_GEN="$GEN"

run_py() { "$PY" -I "$DIFF/differential.py" "$@"; }
CORPUS="$WORK/corpus.json"
run_py corpus "$CORPUS"
run_py fixture "$CORPUS" "$WORK/payloads-fixture.json"
run_py encode "$CORPUS" "$WORK/payloads-python.json"

say "== Swift: build and encode"
( cd "$ROOT/apps/ios" && "$SW" build --product sc-difftool >/dev/null )
SWTOOL="$ROOT/apps/ios/.build/debug/sc-difftool"
"$SWTOOL" encode "$CORPUS" "$WORK/payloads-swift.json"

say "== Kotlin: encode"
gradle_tool() {
  ( cd "$ROOT/apps/android" && env -u ANDROID_HOME -u ANDROID_SDK_ROOT \
      ./gradlew --no-daemon -q :protocol:diffTool -PdiffArgs="$(IFS='|'; echo "$*")" )
}
gradle_tool encode "$CORPUS" "$WORK/payloads-kotlin.json"

PAYLOADS=("$WORK"/payloads-{fixture,python,kotlin,swift}.json)
say "== Decode: every consumer reads every producer's payloads"
run_py decode "$CORPUS" "$WORK/results-python.json" "${PAYLOADS[@]}"
"$SWTOOL" decode "$CORPUS" "$WORK/results-swift.json" "${PAYLOADS[@]}"
gradle_tool decode "$CORPUS" "$WORK/results-kotlin.json" "${PAYLOADS[@]}"

say "== Compare"
run_py compare "$CORPUS" "$REPORT" --payloads "${PAYLOADS[@]}" \
  --results "$WORK"/results-{python,kotlin,swift}.json || { say "report: $REPORT"; exit "$EXIT_FAIL"; }
say "== Negative control: compare must detect planted divergences"
run_py selftest "$CORPUS" --payloads "${PAYLOADS[@]}" \
  --results "$WORK"/results-{python,kotlin,swift}.json | grep '^selftest' || { say "selftest failed"; exit "$EXIT_FAIL"; }
say "report: $REPORT"
