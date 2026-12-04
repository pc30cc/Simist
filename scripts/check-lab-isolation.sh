#!/usr/bin/env bash
# LAB-001 isolation check (ADR-0006 R9, docs/lab/LAB-001-debugging-assisted-call-audio.md "Isolation").
#
# FAILS if any non-lab variant (development today; any future production flavor) carries lab/helper classes, the
# app_process launch, or the hidden telephony-audio API names the lab reaches by reflection. PASSES on the current
# tree, where none of that is in the development variant. The lab code lives only in the `.lab` flavor.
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

# The variants that must stay clean. The lab flavor is deliberately excluded. Add future production flavors here.
CLEAN_VARIANTS=(developmentDebug developmentRelease)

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

for v in "${CLEAN_VARIANTS[@]}"; do
  # assembleXxx -> apk path apps/android/app/build/outputs/apk/<flavor>/<buildtype>/...
  flavor="$(echo "$v" | sed -E 's/(Debug|Release)$//')"
  btype="$(echo "$v" | grep -oE '(Debug|Release)$' | tr 'A-Z' 'a-z')"
  apk_dir="app/build/outputs/apk/$flavor/$btype"
  apk="$(ls "$apk_dir"/*.apk 2>/dev/null | head -n1)"
  if [ -z "$apk" ]; then
    echo "building $v ..."
    "$GRADLEW" --no-daemon -q ":app:assemble${v^}" >/dev/null 2>&1 || { echo "  ! build of $v failed"; exit 1; }
    apk="$(ls "$apk_dir"/*.apk 2>/dev/null | head -n1)"
  fi
  if [ -z "$apk" ]; then echo "  ! no apk for $v at $apk_dir"; fail=1; continue; fi
  echo "scanning $v: $(basename "$apk")"
  scan_apk "$apk" "$v" || fail=1
done

# Also confirm the :labhelper library is NOT a dependency of a clean variant (compile classpath).
if "$GRADLEW" --no-daemon -q :app:dependencies --configuration developmentDebugRuntimeClasspath 2>/dev/null | grep -q ':labhelper'; then
  echo "  FAIL: :labhelper is on developmentDebug runtime classpath"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  echo "LAB ISOLATION: FAIL"
  exit 1
fi
echo "LAB ISOLATION: OK (no lab/helper/app_process/hidden-API symbols in: ${CLEAN_VARIANTS[*]})"
exit 0
