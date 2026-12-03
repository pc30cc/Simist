#!/usr/bin/env bash
# Runs the host suites and stores machine-readable results in one evidence directory:
#   kotlin-junit/*.xml        Gradle JUnit XML (:protocol, :core)
#   swift-<version>-xunit*.xml  swift test --xunit-output
#   differential-report.json  scripts/differential-test.sh
#   summary.json              counts parsed from the files above + commit + tool versions
# Usage: scripts/host-evidence.sh <output-dir>
# Host evidence only: says nothing about Android/iOS devices or app builds.
source "$(dirname "$0")/lib.sh"
[[ $# -eq 1 ]] || { say "usage: $0 <output-dir>"; exit "$EXIT_USAGE"; }
OUT="$(realpath -m "$1")"; mkdir -p "$OUT/kotlin-junit"
SW=$(find_swift) || blocked "no Swift toolchain"
status=0

say "== Kotlin (:protocol, :core) with fresh test execution"
( cd "$ROOT/apps/android" && env -u ANDROID_HOME -u ANDROID_SDK_ROOT ./gradlew --no-daemon -q \
    :protocol:cleanTest :protocol:test :core:cleanTest :core:test ) || status=$EXIT_FAIL
rm -f "$OUT"/kotlin-junit/*.xml
cp "$ROOT"/apps/android/{protocol,core}/build/test-results/test/*.xml "$OUT/kotlin-junit/"

say "== Swift package"
SWV=$("$SW" --version 2>/dev/null | sed -n 's/.*Swift version \([0-9.]*\).*/\1/p' | head -1)
( cd "$ROOT/apps/ios" && "$SW" test --xunit-output "$OUT/swift-$SWV-xunit.xml" >/dev/null 2>&1 ) || status=$EXIT_FAIL

say "== Differential"
"$ROOT/scripts/differential-test.sh" --report "$OUT/differential-report.json" >/dev/null 2>&1 || status=$EXIT_FAIL

python3 -I - "$OUT" "$(git -C "$ROOT" rev-parse HEAD)" "$(git -C "$ROOT" status --porcelain=v1 | wc -l)" "$SWV" <<'PY'
import glob, json, sys, xml.etree.ElementTree as ET
from pathlib import Path
out, commit, dirty, swv = Path(sys.argv[1]), sys.argv[2], int(sys.argv[3]), sys.argv[4]
def junit(files):
    t = f = e = s = 0
    for p in files:
        r = ET.parse(p).getroot()
        for suite in ([r] if r.tag == "testsuite" else r.findall("testsuite")):
            t += int(suite.get("tests", 0)); f += int(suite.get("failures", 0))
            e += int(suite.get("errors", 0)); s += int(suite.get("skipped", 0))
    return {"files": len(files), "tests": t, "failures": f, "errors": e, "skipped": s}
diff = json.loads((out / "differential-report.json").read_text()) if (out / "differential-report.json").exists() else None
summary = {
    "format": "simcompanion-host-evidence", "format_version": 1, "commit": commit,
    "uncommitted_changes_at_run": dirty, "environment_kind": "host (Linux container), not a device",
    "kotlin_junit": junit(sorted(glob.glob(str(out / "kotlin-junit" / "*.xml")))),
    "swift_xunit": {"swift_version": swv, **junit(sorted(glob.glob(str(out / f"swift-{swv}-xunit*.xml"))))},
    "differential": None if diff is None else {k: diff[k] for k in ("checks", "passed", "corpus_messages", "fixture_only_messages")}
                                               | {"failures": len(diff["failures"])},
    "note": "Counts are test functions/cases as reported by each runner; Swift counts a parameterized test once.",
}
(out / "summary.json").write_text(json.dumps(summary, indent=1) + "\n")
print(json.dumps(summary, indent=1))
PY
exit $status
