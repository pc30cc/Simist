#!/usr/bin/env bash
# BAT-1 release-clean check (docs/lab/BAT-1-design.md sections 3.5 and 9.5): the battery-run tooling is debug-only by
# build, so a release build neither contains nor honours any of it.
#
# Gateway (needs the Android SDK; runs on the Mac and on Linux, CI included): builds developmentRelease, the release
# build of every product channel listed in apps/android/app/channels.properties (D40: direct, googleplay, bazaar,
# myket) and, as the positive control, developmentDebug (old APKs removed first, so a stale APK is never read), then
# for each release APK:
#   - its permissions have neither SCHEDULE_EXACT_ALARM nor USE_EXACT_ALARM (aapt2 dump permissions);
#   - its manifest names no SeriesAlarmReceiver (aapt2 dump xmltree);
#   - its dex holds none of: the series extras `sc_synthetic_series` and `sc_synthetic_series_stop`, the series state
#     file name `sc-synth-series`, the alarm's action `SERIES_ALARM`, SeriesAlarmReceiver, the history file name
#     `sc-synth-history`, the lines `SYNTH series` and `SYNTH history`, the history extra `sc_synthetic_history_new`,
#     the :synthrun package (Lcom/example/simcompanion/synthrun/: SeriesPlan, SyntheticSeries, the history) or
#     DebugSyntheticRun;
#   - the debug APK (positive control, else the scan reads nothing and proves nothing) holds the history and series
#     file names, both extras, the receiver and the :synthrun package; it declares SCHEDULE_EXACT_ALARM (never
#     USE_EXACT_ALARM) and names SeriesAlarmReceiver with android:exported=false.
#   Compiling developmentRelease at all shows that main does not reference :synthrun (it is debugImplementation only).
#   The timed series (owner decision D26) lives in src/debug and :synthrun; main's one hand-off
#   (LinkTestController.sendOneSyntheticEvent, GatewayLinkSession.sendOneSyntheticEvent, SyntheticEventSender.sendOne)
#   returns at once in a release build (BuildConfig.DEBUG), so R8 drops it.
# Product channels (WS-SELFADB S6, owner D42: the shell is the app, the development screens are out of shipping builds):
#   each channel's release manifest has exactly one LAUNCHER, the shell's alias shell.ShellLauncher, and declares
#   neither MainActivity (the development screens and their launch extras) nor the lab's LabActivity, and its dex holds
#   no MainActivity class (R8 drops it: nothing reachable names it); developmentRelease, whose LAUNCHER is MainActivity
#   and whose dex holds that class, is the positive control of the manifest reader and of that dex scan.
# iPhone (Mac only): with --ios-binary PATH (the Release build's executable), neither `sc-synth-history` nor `LK1 HIST`
#   may be in it (this also shows the package's `#if DEBUG` is off in Release). Without it: not checked, and said so.
#
# Usage: check-release-clean.sh [--ios-binary PATH] [--no-gateway]
# Exit codes (CLAUDE.md): 0 ok, 1 fail, 2 usage, 3 BLOCKED (no Android SDK / build tools, or nothing to check).
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
AND="$ROOT/apps/android"
IOS_BIN=""
GATEWAY=1
while [ $# -gt 0 ]; do
  case "$1" in
    --ios-binary) [ $# -ge 2 ] || { echo "usage: check-release-clean.sh [--ios-binary PATH] [--no-gateway]"; exit 2; }
                  IOS_BIN="$2"; shift 2 ;;
    --no-gateway) GATEWAY=0; shift ;;
    *) echo "usage: check-release-clean.sh [--ios-binary PATH] [--no-gateway]"; exit 2 ;;
  esac
done

fail=0
checked=0
FORBIDDEN_DEX=(
  'sc_synthetic_series'
  'sc-synth-series'
  'SERIES_ALARM'
  'SeriesAlarmReceiver'
  'sc-synth-history'
  'SYNTH series'
  'SYNTH history'
  'sc_synthetic_history_new'
  'Lcom/example/simcompanion/synthrun/'
  'DebugSyntheticRun'
)
CONTROL_DEX=(
  'sc-synth-history'
  'sc_synthetic_history_new'
  'Lcom/example/simcompanion/synthrun/'
  'sc_synthetic_series'
  'sc_synthetic_series_stop'
  'sc-synth-series'
  'SeriesAlarmReceiver'
)

# receiver_exported XMLTREE NAME: prints the android:exported value of the <receiver> whose android:name ends in NAME
# (empty when the receiver is absent or has no android:exported attribute).
receiver_exported() {
  awk -v want="$2" '
    /E: / { if (inrecv && found) { print exported; done = 1; exit } inrecv = ($0 ~ /E: receiver /); found = 0; exported = "" }
    inrecv && /:name\(0x01010003\)=/ && index($0, want "\"") > 0 { found = 1 }
    inrecv && /:exported\(0x01010010\)=/ { v = $0; sub(/.*:exported\(0x01010010\)=/, "", v); sub(/[ (].*/, "", v); exported = v }
    END { if (!done && inrecv && found) print exported }
  ' <<EOF
$1
EOF
}

# launchers XMLTREE: the android:name of every <activity> or <activity-alias> that holds a LAUNCHER category, one a line.
launchers() {
  awk '
    /E: (activity|activity-alias) / { pending = 1; cur = ""; next }
    /E: (service|receiver|provider|application|uses-permission|uses-feature) / { pending = 0; cur = ""; next }
    pending && /:name\(0x01010003\)="/ { v = $0; sub(/.*:name\(0x01010003\)="/, "", v); sub(/".*/, "", v); cur = v; pending = 0; next }
    /"android.intent.category.LAUNCHER"/ { if (cur != "") print cur }
  ' <<EOF
$1
EOF
}

dex_has() { # dex_has APK STRING: the string is in one of the APK's classes*.dex (raw bytes: dex strings are MUTF-8)
  local tmp rc=1
  tmp="$(mktemp -d)"
  ( cd "$tmp" && unzip -oq "$1" 'classes*.dex' ) || { rm -rf "$tmp"; echo "  ! could not unzip $1"; return 2; }
  for dex in "$tmp"/classes*.dex; do
    if LC_ALL=C grep -aqF -- "$2" "$dex"; then rc=0; break; fi
  done
  rm -rf "$tmp"
  return $rc
}

if [ "$GATEWAY" -eq 1 ]; then
  cd "$AND" || { echo "no apps/android"; exit 2; }
  SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  if [ -z "$SDK" ] && [ -f local.properties ]; then
    SDK="$(sed -n 's/^sdk.dir=//p' local.properties | head -n1)"
  fi
  if [ -z "$SDK" ] || [ ! -d "$SDK" ]; then
    echo "BLOCKED: Android SDK not found (set ANDROID_HOME or sdk.dir)."
    exit 3
  fi
  AAPT2="$(ls "$SDK"/build-tools/*/aapt2 2>/dev/null | sort | tail -n1)"
  [ -n "$AAPT2" ] || { echo "BLOCKED: no build-tools/aapt2 under $SDK."; exit 3; }
  # The product channels (D40), from the same file the Gradle build reads; a missing file means none.
  CHANNELS=()
  if [ -f app/channels.properties ]; then
    while IFS= read -r line; do
      case "$line" in ''|'#'*) continue ;; esac
      CHANNELS+=("${line%%=*}")
    done < app/channels.properties
  fi
  RELEASES=(development ${CHANNELS[@]+"${CHANNELS[@]}"})
  DBG_DIR=app/build/outputs/apk/development/debug
  TASKS=()
  for f in "${RELEASES[@]}"; do
    rm -f "app/build/outputs/apk/$f/release"/*.apk
    TASKS+=(":app:assemble$(echo "$f" | cut -c1 | tr 'a-z' 'A-Z')$(echo "$f" | cut -c2-)Release")
  done
  rm -f "$DBG_DIR"/*.apk
  echo "building ${RELEASES[*]/%/Release} developmentDebug ..."
  ./gradlew --no-daemon -q "${TASKS[@]}" :app:assembleDevelopmentDebug >/dev/null 2>&1 \
    || { echo "  FAIL: build failed (${TASKS[*]} :app:assembleDevelopmentDebug)"; exit 1; }
  DBG="$AND/$(ls "$DBG_DIR"/*.apk 2>/dev/null | head -n1)"
  [ -f "$DBG" ] || { echo "  FAIL: the developmentDebug APK is missing after the build"; exit 1; }
  for f in "${RELEASES[@]}"; do
    REL="$AND/$(ls "app/build/outputs/apk/$f/release"/*.apk 2>/dev/null | head -n1)"
    [ -f "$REL" ] || { echo "  FAIL: the ${f}Release APK is missing after the build"; fail=1; continue; }
    checked=1
    echo "release: $(basename "$REL")"
    perms="$("$AAPT2" dump permissions "$REL" 2>/dev/null)" || { echo "  FAIL: aapt2 could not read $REL"; fail=1; }
    for p in SCHEDULE_EXACT_ALARM USE_EXACT_ALARM; do
      if printf '%s\n' "$perms" | grep -Fq "android.permission.$p"; then
        echo "  FAIL [${f}Release]: declares android.permission.$p"; fail=1
      fi
    done
    if "$AAPT2" dump xmltree --file AndroidManifest.xml "$REL" 2>/dev/null | grep -Fq 'SeriesAlarmReceiver'; then
      echo "  FAIL [${f}Release]: the manifest names SeriesAlarmReceiver"; fail=1
    fi
    for s in "${FORBIDDEN_DEX[@]}"; do
      dex_has "$REL" "$s"; rc=$?
      if [ $rc -eq 0 ]; then echo "  FAIL [${f}Release]: dex holds '$s'"; fail=1; fi
      if [ $rc -eq 2 ]; then fail=1; fi
    done
    tree="$("$AAPT2" dump xmltree --file AndroidManifest.xml "$REL" 2>/dev/null)"
    found="$(launchers "$tree" | tr '\n' ' ' | sed 's/ $//')"
    if [ "$f" = development ]; then
      # Positive control of the manifest reader: the development release still opens the development screens.
      if [ "$found" = "com.example.simcompanion.gateway.MainActivity" ]; then
        echo "  ${f}Release: LAUNCHER MainActivity (positive control)"
      else
        echo "  FAIL [${f}Release]: positive control: LAUNCHER entries '$found', not MainActivity (the reader reads nothing)"; fail=1
      fi
      dex_has "$REL" 'Lcom/example/simcompanion/gateway/MainActivity;'; rc=$?
      if [ $rc -ne 0 ]; then echo "  FAIL [${f}Release]: positive control: dex lacks the MainActivity class (the scan reads nothing)"; fail=1; fi
      continue
    fi
    if [ "$found" = "com.example.simcompanion.gateway.shell.ShellLauncher" ]; then
      echo "  ${f}Release: the only LAUNCHER is the shell's alias"
    else
      echo "  FAIL [${f}Release]: LAUNCHER entries '$found' (want only com.example.simcompanion.gateway.shell.ShellLauncher)"; fail=1
    fi
    for a in com.example.simcompanion.gateway.MainActivity com.example.simcompanion.gateway.lab.LabActivity; do
      if printf '%s\n' "$tree" | grep -Fq "\"$a\""; then echo "  FAIL [${f}Release]: the manifest declares $a"; fail=1; fi
    done
    dex_has "$REL" 'Lcom/example/simcompanion/gateway/MainActivity;'; rc=$?
    if [ $rc -eq 0 ]; then echo "  FAIL [${f}Release]: dex holds the MainActivity class"; fail=1; fi
    if [ $rc -eq 2 ]; then fail=1; fi
  done
  echo "debug (positive control): $(basename "$DBG")"
  for s in "${CONTROL_DEX[@]}"; do
    dex_has "$DBG" "$s"; rc=$?
    if [ $rc -ne 0 ]; then echo "  FAIL [debug]: positive control: dex lacks '$s'; the scan reads nothing"; fail=1; fi
  done
  dperms="$("$AAPT2" dump permissions "$DBG" 2>/dev/null)" || { echo "  FAIL: aapt2 could not read $DBG"; fail=1; }
  if ! printf '%s\n' "$dperms" | grep -Fq "android.permission.SCHEDULE_EXACT_ALARM"; then
    echo "  FAIL [debug]: positive control: no android.permission.SCHEDULE_EXACT_ALARM (the permission check reads nothing)"; fail=1
  fi
  if printf '%s\n' "$dperms" | grep -Fq "android.permission.USE_EXACT_ALARM"; then
    echo "  FAIL [debug]: declares android.permission.USE_EXACT_ALARM (only SCHEDULE_EXACT_ALARM is wanted)"; fail=1
  fi
  dtree="$("$AAPT2" dump xmltree --file AndroidManifest.xml "$DBG" 2>/dev/null)"
  exported="$(receiver_exported "$dtree" "SeriesAlarmReceiver")"
  case "$exported" in
    false|0x0) echo "debug: SeriesAlarmReceiver declared, android:exported=false" ;;
    "") echo "  FAIL [debug]: positive control: no SeriesAlarmReceiver with android:exported in the manifest"; fail=1 ;;
    *) echo "  FAIL [debug]: SeriesAlarmReceiver is exported ($exported)"; fail=1 ;;
  esac
fi

if [ -n "$IOS_BIN" ]; then
  [ -f "$IOS_BIN" ] || { echo "  FAIL: no iPhone binary at $IOS_BIN"; exit 1; }
  checked=1
  echo "iPhone Release binary: $(basename "$IOS_BIN")"
  for s in 'sc-synth-history' 'LK1 HIST'; do
    if LC_ALL=C grep -aqF -- "$s" "$IOS_BIN"; then echo "  FAIL [iPhone Release]: holds '$s'"; fail=1; fi
  done
else
  echo "iPhone Release binary: not checked (give --ios-binary PATH on the Mac)"
fi

[ "$checked" -eq 1 ] || { echo "BLOCKED: nothing checked"; exit 3; }
if [ "$fail" -ne 0 ]; then
  echo "RELEASE CLEAN: FAIL"
  exit 1
fi
echo "RELEASE CLEAN: OK (no BAT-1 tooling in the release builds$( [ "$GATEWAY" -eq 1 ] && echo ": ${RELEASES[*]/%/Release} APKs"; [ -n "$IOS_BIN" ] && echo ", iPhone Release binary"); debug APK holds it$( [ "$GATEWAY" -eq 1 ] && [ ${#CHANNELS[@]} -gt 0 ] && echo "; product channels: the shell is the only launcher, no MainActivity"))"
exit 0
