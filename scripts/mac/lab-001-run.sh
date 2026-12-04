#!/usr/bin/env bash
# LAB-001 H2–H5 device run (ADR-0006 R9, D04; procedure in docs/lab/LAB-001-procedure.md).
# Mac/host script — NOT run by this workstream. The coordinator runs it with the owner on the phones and a consenting
# remote line C (spec §19, 3 devices: A gateway, B iPhone, C remote line). It drives the shell-uid helper on A over
# USB adb only and records events/states/scores. NO audio is captured to a file, logged or sent anywhere: H3/H4 use the
# helper's in-memory detector score for the synthetic phrase; samples are discarded.
#
# What it does NOT do: turn debugging on, use Wireless debugging / adb tcpip / self-ADB, change any setting, record a
# real conversation, or store audio (LAB-001 "Forbidden"). The person places the test call to the consenting line C
# and plays the synthetic phrase there; the script only prompts and records.
#
# Exit codes (CLAUDE.md): 0 ok, 1 fail, 2 usage, 3 BLOCKED, 4 needs owner (a step only the owner/person can do).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
APPID="${LAB_APP_ID:-com.example.simcompanion.gateway.dev.lab}"
HELPER_CLASS="com.example.simcompanion.lab.helper.HelperMain"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
LOGDIR="${LAB_LOGDIR:-$ROOT/evidence/lab-001/$STAMP}"
mkdir -p "$LOGDIR"
LOG="$LOGDIR/lab-001-$STAMP.log"

log() { echo "[$(date -u +%H:%M:%S)] $*" | tee -a "$LOG"; }
prompt() { # prompt the person; returns their line
  local msg="$1"; printf '\n>>> %s\n(press Enter when done, or type SKIP) ' "$msg" >&2; read -r ans; echo "${ans:-}"; }

command -v adb >/dev/null 2>&1 || { log "BLOCKED: adb not on PATH"; exit 3; }
SERIAL="${ANDROID_SERIAL:-$(adb devices -l | awk '/usb:/{print $1; exit}')}"
[ -n "$SERIAL" ] || { log "BLOCKED: no USB device (network adb refused by design)"; exit 3; }
ADB=(adb -s "$SERIAL")

APK="$(${ADB[@]} shell pm path "$APPID" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -n1)"
[ -n "$APK" ] || { log "needs owner: install the lab app ($APPID) on $SERIAL first"; exit 4; }
FINGERPRINT="$(${ADB[@]} shell getprop ro.build.fingerprint | tr -d '\r')"
SDK="$(${ADB[@]} shell getprop ro.build.version.sdk | tr -d '\r')"
PATCH="$(${ADB[@]} shell getprop ro.build.version.security_patch | tr -d '\r')"
log "device $SERIAL  sdk=$SDK  patch=$PATCH  fingerprint=$FINGERPRINT  apk=$APK"

run_helper() { ${ADB[@]} shell "CLASSPATH=$APK app_process / $HELPER_CLASS $*" 2>&1; }

# --- H2: interceptable while idle, then during a live call --------------------------------------------------------
log "H2(idle): probe with no call"
run_helper probe | tee "$LOGDIR/h2-idle.json" | sed 's/^/  /' | tee -a "$LOG" >/dev/null

ans="$(prompt "H2/H3/H4 need a LIVE call A<->C to the CONSENTING line. Place the call from phone A to line C now, and have C ready to play the synthetic phrase.")"
if [ "$ans" = "SKIP" ]; then log "owner skipped the live-call steps (H2-call/H3/H4 not run)"; exit 4; fi

log "H2(call): probe during the active call"
run_helper probe | tee "$LOGDIR/h2-call.json" | sed 's/^/  /' | tee -a "$LOG" >/dev/null

# --- H3 + H4: synthetic phrase capture score / injection ----------------------------------------------------------
prompt "H3: on line C, PLAY the synthetic phrase now (repeatedly). Keep it playing until this step prints a score." >/dev/null
log "H3/H4(selftest): capture score + injection over the live call"
run_helper selftest 6 | tee "$LOGDIR/h3h4-selftest.json" | sed 's/^/  /' | tee -a "$LOG" >/dev/null
prompt "H4: did the far end (line C) run its own detector on the injected phrase? Record C's score here" >/dev/null

# --- H5: persistence and revocation ------------------------------------------------------------------------------
# Each case: a disturbance only the person can cause; then re-probe to see whether the helper survived.
h5_case() { # name, instruction
  local name="$1" instr="$2"
  prompt "H5[$name]: $instr" >/dev/null
  local out; out="$(run_helper probe 2>&1)"
  echo "$out" > "$LOGDIR/h5-$name.json"
  if echo "$out" | grep -q '"sdk"'; then log "H5[$name]: helper STILL responds"; else log "H5[$name]: helper does NOT respond (stopped)"; fi
}
h5_case screen_lock "Lock the screen, wait 10 s, unlock."
h5_case process_kill "Kill the helper: run on the Mac: ${ADB[*]} shell pkill -f HelperMain ; then continue."
h5_case wifi_off "Turn Wi-Fi off on phone A (the USB cable stays)."
h5_case reboot "Reboot phone A, unlock it, and reconnect USB. (After reboot the helper must be started again.)"

log "done. Summarise with: $HERE/lab-001-report.py $LOGDIR $STAMP"
echo "LOGDIR=$LOGDIR"
echo "STAMP=$STAMP"
exit 0
