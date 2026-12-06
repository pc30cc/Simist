#!/usr/bin/env bash
# LAB-001 isolation check (ADR-0006 R9, docs/lab/LAB-001-debugging-assisted-call-audio.md "Isolation").
#
# FAILS if any non-lab variant (development today; any future production flavor) carries lab/helper classes, the
# app_process launch, or the hidden telephony-audio API names the lab reaches by reflection, or if its APK declares
# android.permission.INTERNET (the lab flavor alone declares it, for the loopback socket to the helper: audio r2 U2,
# PRIVACY_DATA_MAP G22/RG17). The lab debug APK must declare INTERNET: a positive control, so the INTERNET check cannot
# pass by reading nothing. PASSES on the current tree, where none of that is in the development variant. The lab code
# lives only in the `.lab` flavor.
#
# Every variant it reads is built first, and its old APK removed before the build, so it never scans a stale APK.
#
# Exit codes (CLAUDE.md): 0 ok, 1 fail, 2 usage, 3 BLOCKED (no Android SDK / build tools).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AND="$ROOT/apps/android"
cd "$AND" || { echo "no apps/android"; exit 2; }

SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$SDK" ] && [ -f local.properties ]; then
  SDK="$(sed -n 's/^sdk.dir=//p' local.properties | head -n1)"
fi
if [ -z "$SDK" ] || [ ! -d "$SDK" ]; then
  echo "BLOCKED: Android SDK not found (set ANDROID_HOME or sdk.dir); cannot inspect the built dex."
  exit 3
fi
DEXDUMP="$(ls "$SDK"/build-tools/*/dexdump 2>/dev/null | sort | tail -n1)"
AAPT2="$(ls "$SDK"/build-tools/*/aapt2 2>/dev/null | sort | tail -n1)"
if [ -z "$DEXDUMP" ]; then
  echo "BLOCKED: no build-tools/dexdump under $SDK."
  exit 3
fi
if [ -z "$AAPT2" ]; then
  echo "BLOCKED: no build-tools/aapt2 under $SDK; cannot read the APKs' permissions."
  exit 3
fi

# The variants that must stay clean. The lab flavor is deliberately excluded. Add future production flavors here.
CLEAN_VARIANTS=(developmentDebug developmentRelease)
# The positive control for the INTERNET check: the lab debug variant must declare it.
LAB_VARIANT=labDebug
INTERNET="name='android.permission.INTERNET'"

# Forbidden symbols in a clean variant's dex.
#  - lab/helper classes, in either package: `:labhelper` (com.example.simcompanion.lab.helper) and the app's own lab
#    sources in src/lab (com.example.simcompanion.gateway.lab: HelperBridge, LabActivity, LabMediaPort,
#    LabBridgeHolder). The second pattern was missing until the WS-G merge (coordinator, 2026-12-04);
#  - the app_process launch string;
#  - the hidden call-audio API names (so even a stray reflection string is caught).
PATTERNS=(
  'Lcom/example/simcompanion/lab/'
  'Lcom/example/simcompanion/gateway/lab/'
  'app_process'
  'getCallDownlinkExtractionAudioRecord'
  'getCallUplinkInjectionAudioTrack'
  'isPstnCallAudioInterceptable'
  'registerAudioPolicy'
)

GRADLEW="./gradlew"
fail=0

scan_apk() {
  local apk="$1" label="$2"
  case "$apk" in /*) ;; *) apk="$AND/$apk" ;; esac   # absolute, so the cd into $tmp below still finds it
  local tmp; tmp="$(mktemp -d)"
  # dexdump reads a single .dex; pull every classes*.dex out of the APK.
  ( cd "$tmp" && unzip -oq "$apk" 'classes*.dex' ) || { echo "  ! could not unzip $apk"; rm -rf "$tmp"; return 1; }
  local dumped="$tmp/all.txt"
  : > "$dumped"
  for dex in "$tmp"/classes*.dex; do
    [ -f "$dex" ] || continue
    "$DEXDUMP" -d "$dex" >> "$dumped" 2>/dev/null
  done
  local bad=0
  for p in "${PATTERNS[@]}"; do
    if grep -Fq "$p" "$dumped"; then
      echo "  FAIL [$label]: found forbidden symbol: $p"
      bad=1
    fi
  done
  rm -rf "$tmp"
  return $bad
}

# assembleXxx -> apk path apps/android/app/build/outputs/apk/<flavor>/<buildtype>/... (no ${v^}: bash 3.2 too)
apk_dir_of() { echo "app/build/outputs/apk/$(echo "$1" | sed -E 's/(Debug|Release)$//')/$(echo "$1" | grep -oE '(Debug|Release)$' | tr 'A-Z' 'a-z')"; }
task_of() { echo ":app:assemble$(echo "$1" | cut -c1 | tr 'a-z' 'A-Z')$(echo "$1" | cut -c2-)"; }

# Always build: an APK left from an older tree would pass or fail for the wrong code.
tasks=()
for v in "${CLEAN_VARIANTS[@]}" "$LAB_VARIANT"; do
  rm -f "$(apk_dir_of "$v")"/*.apk
  tasks+=("$(task_of "$v")")
done
echo "building ${CLEAN_VARIANTS[*]} $LAB_VARIANT ..."
"$GRADLEW" --no-daemon -q "${tasks[@]}" >/dev/null 2>&1 || { echo "  ! build failed: ${tasks[*]}"; exit 1; }

apk_of() { ls "$(apk_dir_of "$1")"/*.apk 2>/dev/null | head -n1; }

for v in "${CLEAN_VARIANTS[@]}"; do
  apk="$(apk_of "$v")"
  if [ -z "$apk" ]; then echo "  ! no apk for $v at $(apk_dir_of "$v")"; fail=1; continue; fi
  echo "scanning $v: $(basename "$apk")"
  scan_apk "$apk" "$v" || fail=1
  perms="$("$AAPT2" dump permissions "$apk" 2>/dev/null)" || { echo "  ! aapt2 could not read $apk"; fail=1; continue; }
  if printf '%s\n' "$perms" | grep -Fq "$INTERNET"; then
    echo "  FAIL [$v]: declares android.permission.INTERNET (only the lab flavor may, for its loopback socket)"
    fail=1
  fi
done

# Positive control: the INTERNET check reads the real permission list (the lab debug APK declares it).
lab_apk="$(apk_of "$LAB_VARIANT")"
if [ -z "$lab_apk" ]; then
  echo "  FAIL: no apk for $LAB_VARIANT at $(apk_dir_of "$LAB_VARIANT") (positive control)"
  fail=1
elif ! "$AAPT2" dump permissions "$lab_apk" 2>/dev/null | grep -Fq "$INTERNET"; then
  echo "  FAIL [$LAB_VARIANT]: positive control: android.permission.INTERNET not found; the INTERNET check reads nothing"
  fail=1
else
  echo "positive control $LAB_VARIANT: declares android.permission.INTERNET (loopback to the helper)"
fi

# Also confirm the :labhelper library is NOT a dependency of a clean variant (compile classpath).
if "$GRADLEW" --no-daemon -q :app:dependencies --configuration developmentDebugRuntimeClasspath 2>/dev/null | grep -q ':labhelper'; then
  echo "  FAIL: :labhelper is on developmentDebug runtime classpath"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  echo "LAB ISOLATION: FAIL"
  exit 1
fi
echo "LAB ISOLATION: OK (no lab/helper/app_process/hidden-API symbols and no INTERNET in: ${CLEAN_VARIANTS[*]}; INTERNET in $LAB_VARIANT)"
exit 0
