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
# Product channels (WS-SELFADB S5, owner decision D40; app/channels.properties, docs/lab/CALL-AUDIO-2-product-route.md
# §6 component 8), each checked against its line in that file:
#  - every product release variant: no lab classes (either lab package) on its runtime classpath or in its dex;
#  - a `plain` channel is as clean as development: none of the self-ADB route (:callaudio, :prodhelper, :selfadb on the
#    runtime classpath; their packages, the app's own setup screens and pairing receiver (gateway/callaudio, S5-d),
#    `app_process` or the hidden call-audio names in the dex) and none of the
#    route's permissions (INTERNET, ACCESS_LOCAL_NETWORK, WRITE_SECURE_SETTINGS);
#  - a `selfadb` channel carries the route: :callaudio/:prodhelper/:selfadb on its runtime classpath, the helper's entry
#    point ProductHelperMain kept by name in its release dex (app_process loads it by name), and INTERNET and
#    WRITE_SECURE_SETTINGS declared; its debug APK (no R8) holds all three packages, the setup screens' package and
#    `app_process` (positive control);
#  - the toggle (negative control, skipped with --no-toggle): one `selfadb` channel is rebuilt with
#    -Psc.selfadb.off=<channel> and must then pass every `plain` rule, so dropping the route from a channel whose store
#    review requires it leaves nothing of it behind.
# R8 renames classes in release builds, so package names alone prove little there: the runtime-classpath check, the
# strings (`app_process`, the hidden names) and the permissions carry the release rules.
#
# Usage: check-lab-isolation.sh [--no-toggle]
# Exit codes (CLAUDE.md): 0 ok, 1 fail, 2 usage, 3 BLOCKED (no Android SDK / build tools).
set -u
TOGGLE=1
while [ $# -gt 0 ]; do
  case "$1" in
    --no-toggle) TOGGLE=0; shift ;;
    *) echo "usage: check-lab-isolation.sh [--no-toggle]"; exit 2 ;;
  esac
done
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

# The product channels and their route flag (app/channels.properties: name=selfadb|plain).
CHANNELS_FILE="app/channels.properties"
[ -f "$CHANNELS_FILE" ] || { echo "  ! no $CHANNELS_FILE"; exit 2; }
SELFADB_CHANNELS=()
PLAIN_CHANNELS=()
while IFS='=' read -r ch val; do
  case "$val" in
    selfadb) SELFADB_CHANNELS+=("$ch") ;;
    plain) PLAIN_CHANNELS+=("$ch") ;;
    *) echo "  ! $CHANNELS_FILE: $ch=$val (expected selfadb or plain)"; exit 2 ;;
  esac
done < <(grep -E '^[a-z]+=' "$CHANNELS_FILE" | tr -d ' \r')

# The variants that must stay clean: development and the release variant of every `plain` channel. The lab flavor is
# deliberately excluded.
CLEAN_VARIANTS=(developmentDebug developmentRelease)
for ch in ${PLAIN_CHANNELS[@]+"${PLAIN_CHANNELS[@]}"}; do CLEAN_VARIANTS+=("${ch}Release"); done
# The release variant of every `selfadb` channel, and one debug variant as the route's positive control.
SELFADB_VARIANTS=()
for ch in ${SELFADB_CHANNELS[@]+"${SELFADB_CHANNELS[@]}"}; do SELFADB_VARIANTS+=("${ch}Release"); done
ROUTE_DEBUG=""
[ ${#SELFADB_CHANNELS[@]} -gt 0 ] && ROUTE_DEBUG="${SELFADB_CHANNELS[0]}Debug"
# The positive control for the INTERNET check: the lab debug variant must declare it.
LAB_VARIANT=labDebug
INTERNET="name='android.permission.INTERNET'"

# Forbidden symbols in a clean variant's dex.
#  - lab/helper classes, in either package: `:labhelper` (com.example.simcompanion.lab.helper) and the app's own lab
#    sources in src/lab (com.example.simcompanion.gateway.lab: HelperBridge, LabActivity, LabMediaPort,
#    LabBridgeHolder). The second pattern was missing until the WS-G merge (coordinator, 2026-12-04);
#  - the app_process launch string;
#  - the hidden call-audio API names (so even a stray reflection string is caught).
#  - the self-ADB route's packages (WS-SELFADB S5): only `selfadb` product channels may carry them.
PATTERNS=(
  'Lcom/example/simcompanion/lab/'
  'Lcom/example/simcompanion/gateway/lab/'
  'app_process'
  'getCallDownlinkExtractionAudioRecord'
  'getCallUplinkInjectionAudioTrack'
  'isPstnCallAudioInterceptable'
  'registerAudioPolicy'
  'Lcom/example/simcompanion/callaudio/'
  'Lcom/example/simcompanion/prodhelper/'
  'Lcom/example/simcompanion/selfadb/'
  'Lcom/example/simcompanion/gateway/callaudio/'
)
# In a `selfadb` channel only the lab is forbidden.
LAB_PATTERNS=(
  'Lcom/example/simcompanion/lab/'
  'Lcom/example/simcompanion/gateway/lab/'
)
# The route's permissions: none in a clean variant; INTERNET and WRITE_SECURE_SETTINGS required in a `selfadb` one.
ROUTE_PERMS=(INTERNET ACCESS_LOCAL_NETWORK WRITE_SECURE_SETTINGS)

GRADLEW="./gradlew"
fail=0

scan_apk() { # scan_apk APK LABEL [PATTERN...]: FAIL when the dex holds any pattern (default: PATTERNS)
  local apk="$1" label="$2"
  shift 2
  local pats=("$@")
  [ ${#pats[@]} -gt 0 ] || pats=("${PATTERNS[@]}")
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
  for p in "${pats[@]}"; do
    if grep -Fq "$p" "$dumped"; then
      echo "  FAIL [$label]: found forbidden symbol: $p"
      bad=1
    fi
  done
  rm -rf "$tmp"
  return $bad
}

dex_lacks() { # dex_lacks APK LABEL PATTERN...: FAIL when the dex lacks any pattern (positive controls)
  local apk="$1" label="$2"
  shift 2
  case "$apk" in /*) ;; *) apk="$AND/$apk" ;; esac
  local tmp; tmp="$(mktemp -d)"
  ( cd "$tmp" && unzip -oq "$apk" 'classes*.dex' ) || { echo "  ! could not unzip $apk"; rm -rf "$tmp"; return 1; }
  local dumped="$tmp/all.txt"
  : > "$dumped"
  for dex in "$tmp"/classes*.dex; do
    [ -f "$dex" ] || continue
    "$DEXDUMP" -d "$dex" >> "$dumped" 2>/dev/null
  done
  local bad=0
  for p in "$@"; do
    if ! grep -Fq "$p" "$dumped"; then
      echo "  FAIL [$label]: positive control: dex lacks $p"
      bad=1
    fi
  done
  rm -rf "$tmp"
  return $bad
}

runtime_deps() { # runtime_deps VARIANT [GRADLE_ARG...]: the project dependencies on the variant's runtime classpath
  local v="$1"
  shift
  # Gradle prints `project ':core'`: drop the quotes. Every variant has :core, so an empty or unparsed report is a
  # failure here, never a silent pass of the "not on the classpath" rules.
  local out
  out="$("$GRADLEW" --no-daemon -q ${1+"$@"} :app:dependencies --configuration "${v}RuntimeClasspath" 2>/dev/null \
    | grep -oE "project '?:[a-z]+" | tr -d "'" | sort -u)"
  if ! printf '%s\n' "$out" | grep -qx 'project :core'; then
    echo "  ! could not read the runtime classpath of $v" >&2
    return 1
  fi
  printf '%s\n' "$out"
}

has_perm() { printf '%s\n' "$1" | grep -Fq "name='android.permission.$2'"; }

# assembleXxx -> apk path apps/android/app/build/outputs/apk/<flavor>/<buildtype>/... (no ${v^}: bash 3.2 too)
apk_dir_of() { echo "app/build/outputs/apk/$(echo "$1" | sed -E 's/(Debug|Release)$//')/$(echo "$1" | grep -oE '(Debug|Release)$' | tr 'A-Z' 'a-z')"; }
task_of() { echo ":app:assemble$(echo "$1" | cut -c1 | tr 'a-z' 'A-Z')$(echo "$1" | cut -c2-)"; }

# Always build: an APK left from an older tree would pass or fail for the wrong code.
ALL_VARIANTS=("${CLEAN_VARIANTS[@]}" ${SELFADB_VARIANTS[@]+"${SELFADB_VARIANTS[@]}"} "$LAB_VARIANT")
[ -n "$ROUTE_DEBUG" ] && ALL_VARIANTS+=("$ROUTE_DEBUG")
tasks=()
for v in "${ALL_VARIANTS[@]}"; do
  rm -f "$(apk_dir_of "$v")"/*.apk
  tasks+=("$(task_of "$v")")
done
echo "channels: selfadb=[${SELFADB_CHANNELS[*]-}] plain=[${PLAIN_CHANNELS[*]-}]"
echo "building ${ALL_VARIANTS[*]} ..."
"$GRADLEW" --no-daemon -q "${tasks[@]}" >/dev/null 2>&1 || { echo "  ! build failed: ${tasks[*]}"; exit 1; }

apk_of() { ls "$(apk_dir_of "$1")"/*.apk 2>/dev/null | head -n1; }

for v in "${CLEAN_VARIANTS[@]}"; do
  apk="$(apk_of "$v")"
  if [ -z "$apk" ]; then echo "  ! no apk for $v at $(apk_dir_of "$v")"; fail=1; continue; fi
  echo "scanning $v: $(basename "$apk")"
  scan_apk "$apk" "$v" || fail=1
  perms="$("$AAPT2" dump permissions "$apk" 2>/dev/null)" || { echo "  ! aapt2 could not read $apk"; fail=1; continue; }
  for perm in "${ROUTE_PERMS[@]}"; do
    if has_perm "$perms" "$perm"; then
      echo "  FAIL [$v]: declares android.permission.$perm (only the lab flavor and selfadb product channels may)"
      fail=1
    fi
  done
  deps="$(runtime_deps "$v")" || { fail=1; continue; }
  for m in labhelper callaudio prodhelper selfadb; do
    if printf '%s\n' "$deps" | grep -qx "project :$m"; then echo "  FAIL [$v]: :$m is on the runtime classpath"; fail=1; fi
  done
done

# The `selfadb` product channels: the route is there, the lab is not.
for v in ${SELFADB_VARIANTS[@]+"${SELFADB_VARIANTS[@]}"}; do
  apk="$(apk_of "$v")"
  if [ -z "$apk" ]; then echo "  ! no apk for $v at $(apk_dir_of "$v")"; fail=1; continue; fi
  echo "scanning $v (selfadb): $(basename "$apk")"
  scan_apk "$apk" "$v" "${LAB_PATTERNS[@]}" || fail=1
  dex_lacks "$apk" "$v" 'Lcom/example/simcompanion/prodhelper/ProductHelperMain;' || fail=1
  perms="$("$AAPT2" dump permissions "$apk" 2>/dev/null)" || { echo "  ! aapt2 could not read $apk"; fail=1; continue; }
  for perm in INTERNET WRITE_SECURE_SETTINGS; do
    has_perm "$perms" "$perm" || { echo "  FAIL [$v]: does not declare android.permission.$perm (the route needs it)"; fail=1; }
  done
  deps="$(runtime_deps "$v")" || { fail=1; continue; }
  printf '%s\n' "$deps" | grep -qx 'project :labhelper' && { echo "  FAIL [$v]: :labhelper is on the runtime classpath"; fail=1; }
  for m in callaudio prodhelper selfadb; do
    printf '%s\n' "$deps" | grep -qx "project :$m" || { echo "  FAIL [$v]: :$m is not on the runtime classpath"; fail=1; }
  done
done
if [ -n "$ROUTE_DEBUG" ]; then
  apk="$(apk_of "$ROUTE_DEBUG")"
  if [ -z "$apk" ]; then
    echo "  FAIL: no apk for $ROUTE_DEBUG (route positive control)"; fail=1
  else
    echo "positive control $ROUTE_DEBUG (no R8): the route's packages, its setup screens and app_process"
    dex_lacks "$apk" "$ROUTE_DEBUG" 'Lcom/example/simcompanion/callaudio/' 'Lcom/example/simcompanion/prodhelper/' \
      'Lcom/example/simcompanion/selfadb/' 'Lcom/example/simcompanion/gateway/callaudio/' 'app_process' || fail=1
    scan_apk "$apk" "$ROUTE_DEBUG" "${LAB_PATTERNS[@]}" || fail=1
  fi
fi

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

# The toggle: rebuild one `selfadb` channel with the route dropped; it must then be as clean as a `plain` channel.
TOGGLED=""
if [ "$TOGGLE" -eq 1 ] && [ ${#SELFADB_CHANNELS[@]} -gt 0 ]; then
  ch="${SELFADB_CHANNELS[0]}"
  v="${ch}Release"
  TOGGLED="$v"
  rm -f "$(apk_dir_of "$v")"/*.apk
  echo "toggle: building $v with -Psc.selfadb.off=$ch ..."
  if ! "$GRADLEW" --no-daemon -q "-Psc.selfadb.off=$ch" "$(task_of "$v")" >/dev/null 2>&1; then
    echo "  FAIL: toggle build failed ($v, -Psc.selfadb.off=$ch)"; fail=1
  else
    apk="$(apk_of "$v")"
    scan_apk "$apk" "$v (route off)" || fail=1
    perms="$("$AAPT2" dump permissions "$apk" 2>/dev/null)"
    for perm in "${ROUTE_PERMS[@]}"; do
      has_perm "$perms" "$perm" && { echo "  FAIL [$v route off]: still declares android.permission.$perm"; fail=1; }
    done
    if deps="$(runtime_deps "$v" "-Psc.selfadb.off=$ch")"; then
      for m in labhelper callaudio prodhelper selfadb; do
        printf '%s\n' "$deps" | grep -qx "project :$m" && { echo "  FAIL [$v route off]: :$m is on the runtime classpath"; fail=1; }
      done
    else
      fail=1
    fi
    # Leave no toggled APK behind: a later reader must not take it for the channel's real build.
    rm -f "$(apk_dir_of "$v")"/*.apk
  fi
fi

if [ "$fail" -ne 0 ]; then
  echo "LAB ISOLATION: FAIL"
  exit 1
fi
echo "LAB ISOLATION: OK (clean, no lab/route symbols or permissions: ${CLEAN_VARIANTS[*]}; route present, no lab: ${SELFADB_VARIANTS[*]-none}${ROUTE_DEBUG:+, $ROUTE_DEBUG}; INTERNET in $LAB_VARIANT${TOGGLED:+; toggle $TOGGLED with the route off: clean})"
exit 0
