#!/bin/bash
# LAB-001 device runs (ADR-0006 R9, D04). Mac/host script, NOT run by the workstreams that write it (no phones there):
# the coordinator runs it with the owner. Compatible with the Mac's /bin/bash 3.2 (no mapfile, no associative arrays,
# no ${v^}, no |&, no &>>; arrays are only indexed, never expanded while empty).
#
# Usage: lab-001-run.sh            H2-H5 (docs/lab/LAB-001-procedure.md)
#        lab-001-run.sh media      the LAB-001 media step, cases M0-M10 (a feasibility record)
#        lab-001-run.sh g2media    the G2-MEDIA run (docs/lab/G2-MEDIA-procedure.md): M0, then M1 and M3-M9 in an
#                                  outgoing call and M2 and M3-M9 in an incoming call
# Check a run with: lab-001-report.py LOG_DIR STAMP (both printed at the end).
#
# H2-H5: drives the shell-uid helper on A over USB adb only and records events, states and scores. H3/H4 use the
# helper's in-memory detector score for the synthetic phrase; samples are discarded. H4 records line C's own answer.
# H5 checks whether the SERVING helper (started by lab-helper-start.sh) is still running after each disturbance, and
# keeps its SC.lab lines; it never starts a new app_process for that.
#
# media and g2media: the people do everything on the phones (the calls, the words read aloud, mute, routes, lock,
# Bluetooth, hang-up). The script checks the preconditions, prints the word lists, captures the phones' media and
# control lines, and records the people's answers per case. Words are printed to this terminal only and never logged:
# the run log holds counts ("4/5"), yes/no answers, verdicts and times. Line C is always "line C": the script never
# asks for a number. Every answer passes lab-001-report.py --scrub, and every captured line lab-001-report.py
# --capture, before it reaches the disk (number-like tokens become "<n>"; the filters are self-tested there):
# - iPhone: idevicesyslog over USB; only SimCompanion lines at Notice or Error level starting "LK1 MEDIA",
#   "LK1 CALLKIT", "LK1 CMD ", "LK1 state " or "MEDIA1 " (the relay's header, which names the device, is dropped).
#   Its own filter: capture-lt1.sh is not used.
# - Gateway: logcat tags SC.media, SC.lab, SC-CMD and SC-TEL, and SCLinkTest lines starting "LK1 media",
#   "LK1 state", "LK1 READY" or "central connected/disconnected".
#
# What it never does: turn debugging on, use Wireless debugging / adb tcpip / self-ADB, change a setting (Wi-Fi, data,
# Bluetooth, airplane mode), lock a screen, place or answer a call, record or store audio, or print or log a serial, a
# device name, a Bluetooth address or a phone number (LAB-001 "Forbidden"). Besides reading and H2-H4's helper commands
# (probe, selftest), its one action on a phone: the media modes force-stop the .dev app on A (one gateway at a time).
#
# Exit codes (CLAUDE.md): 0 ok, 1 fail, 2 usage, 3 BLOCKED (a tool or a device missing), 4 needs owner.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
REPORT="$HERE/lab-001-report.py"
MODE="${1:-h}"
case "$MODE" in h|media|g2media) ;; *) echo "usage: $0 [media|g2media]" >&2; exit 2 ;; esac
APPID="${LAB_APP_ID:-com.example.simcompanion.gateway.lab}"
DEV_APPID="${DEV_APP_ID:-com.example.simcompanion.gateway.dev}"
HELPER_CLASS="com.example.simcompanion.lab.helper.HelperMain"
HELPER_RX='com[.]example[.]simcompanion[.]lab[.]helper[.]HelperMain serve'  # never matches its own command line
WORDS_LANG="${LAB_WORDS_LANG:-en}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
LOGDIR="${LAB_LOGDIR:-$ROOT/evidence/lab-001/$STAMP}"
mkdir -p "$LOGDIR"
if [ "$MODE" = h ]; then LOG="$LOGDIR/lab-001-$STAMP.log"; else LOG="$LOGDIR/media-run-$STAMP.log"; fi
IOS_JOB=""
AND_JOB=""

command -v python3 >/dev/null 2>&1 || { echo "BLOCKED: python3 not on PATH" >&2; exit 3; }
scrub() { printf '%s\n' "$*" | python3 -I "$REPORT" --scrub; }
# The run log: "HH:MM:SS text" in the Mac's local time (the phones' lines carry their own clocks).
log() { local line; line="$(date +%H:%M:%S) $(scrub "$*")"; printf '%s\n' "$line" >> "$LOG"; printf '%s\n' "$line" >&2; }
stop() { log "$2"; exit "$1"; }
[ "$MODE" = h ] || log "run mode=$MODE"
say() { printf '\n%s\n' "$*" >&2; }

ADB_BIN="$(command -v adb 2>/dev/null || true)"
[ -n "$ADB_BIN" ] || [ ! -x "$HOME/Library/Android/sdk/platform-tools/adb" ] || ADB_BIN="$HOME/Library/Android/sdk/platform-tools/adb"
[ -n "$ADB_BIN" ] || stop 3 "BLOCKED: adb not on PATH"
# Exactly the USB transport: adb marks it "usb:"; a network or emulator transport is refused by design.
SERIAL="${ANDROID_SERIAL:-$("$ADB_BIN" devices -l 2>/dev/null | awk '$2 == "device" && / usb:/ {print $1; exit}')}"
[ -n "$SERIAL" ] && [ -n "$("$ADB_BIN" devices -l 2>/dev/null | awk -v s="$SERIAL" '$1 == s && $2 == "device" && / usb:/')" ] \
  || stop 3 "BLOCKED: no USB-connected Android device (network adb is refused by design)"
adbc() { "$ADB_BIN" -s "$SERIAL" "$@"; }

APK="$(adbc shell pm path "$APPID" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -n1)"
[ -n "$APK" ] || stop 4 "needs owner: install the lab debug app ($APPID) on A first"
prop() { adbc shell getprop "$1" 2>/dev/null | tr -d '\r'; }
# Build facts only; never the serial or the device name.
log "build android_model=$(prop ro.product.model) android_release=$(prop ro.build.version.release) android_sdk=$(prop ro.build.version.sdk) android_patch=$(prop ro.build.version.security_patch) android_incremental=$(prop ro.build.version.incremental)"
log "build android_fingerprint=$(prop ro.build.fingerprint)"

# The helper's JSON as the H run keeps it: the device a track was routed to as its type only (an older helper wrote
# "TYPE:product name"; a headset's name is the owner's), number-like tokens scrubbed (lab-001-report.py --helper-json).
run_helper() { adbc shell "CLASSPATH=$APK app_process / $HELPER_CLASS $*" 2>&1 | python3 -I "$REPORT" --helper-json; }
helper_state() { # running | not_running | unknown (A not on adb)
  local s
  s="$(adbc shell "pgrep -f '$HELPER_RX' >/dev/null && echo running || echo not_running" 2>/dev/null | tr -d '\r')"
  case "$s" in running|not_running) echo "$s" ;; *) echo unknown ;; esac
}
phone_time() { adbc shell date +%m-%d\ %H:%M:%S.000 2>/dev/null | tr -d '\r'; }

# --- H2-H5 ---------------------------------------------------------------------------------------------------------
prompt() { # prompt the person; returns their line
  local msg="$1" ans; printf '\n>>> %s\n(press Enter when done, or type SKIP) ' "$msg" >&2; IFS= read -r ans; echo "${ans:-}"; }

h_run() {
  log "H2(idle): probe with no call"
  run_helper probe > "$LOGDIR/h2-idle.json"
  sed 's/^/  /' "$LOGDIR/h2-idle.json" >&2

  ans="$(prompt "H2/H3/H4 need a LIVE call A<->C to the CONSENTING line. Place the call from phone A to line C now, and have C ready to play the synthetic phrase.")"
  if [ "$ans" = "SKIP" ]; then stop 4 "owner skipped the live-call steps (H2-call/H3/H4 not run)"; fi

  log "H2(call): probe during the active call"
  run_helper probe > "$LOGDIR/h2-call.json"
  sed 's/^/  /' "$LOGDIR/h2-call.json" >&2

  prompt "H3: on line C, PLAY the synthetic phrase now (repeatedly). Keep it playing until this step prints a score." >/dev/null
  log "H3/H4(selftest): capture score + injection over the live call"
  run_helper selftest 6 > "$LOGDIR/h3h4-selftest.json"
  sed 's/^/  /' "$LOGDIR/h3h4-selftest.json" >&2

  # H4 is judged on line C only (VOICE_UPLINK on A can be blind to injected audio): its answer is recorded. C is
  # silent for it, so what C hears is A's phrase, not its own playback (run 20261208T135843Z injected while C still
  # played); the same selftest is the H3 control: with C silent no capture method may find the phrase.
  prompt "H4: STOP the phrase at line C now; C stays silent and listens (about 40 s) for A's phrase." >/dev/null
  log "H4(quiet): control capture with line C silent + injection over the live call"
  run_helper selftest 6 > "$LOGDIR/h4-quiet-selftest.json"
  sed 's/^/  /' "$LOGDIR/h4-quiet-selftest.json" >&2
  local present score
  while :; do
    printf '\n>>> H4: after C went silent, did line C detect (or hear) the injected phrase? [yes/no/unknown] > ' >&2
    IFS= read -r present || present=unknown
    case "$present" in yes|no|unknown) break ;; esac
  done
  printf '>>> H4: line C detector score, 0.00-1.00 (Enter if none) > ' >&2
  IFS= read -r score || score=""
  [[ $score =~ ^(0(\.[0-9]{1,3})?|1(\.0{1,3})?|\.[0-9]{1,3})$ ]] || score=""
  printf 'present=%s\nscore=%s\n' "$present" "$score" > "$LOGDIR/h4-far-end.txt"
  log "H4: line C answered present=$present score=${score:-none}"

  # H5: each disturbance is caused by the person; afterwards the script checks the serving helper process.
  if [ "$(helper_state)" != running ]; then
    prompt "H5 needs the SERVING helper: run lab-helper-start.sh in another terminal now." >/dev/null
    [ "$(helper_state)" = running ] || stop 4 "needs owner: H5 not run, the serving helper is not running (lab-helper-start.sh)"
  fi
  h5_case screen_lock "Lock A's screen, wait 10 s, unlock."
  h5_case wifi_off "Turn Wi-Fi off on phone A by hand (the USB cable stays); turn it on again after this step."
  h5_case process_kill "Kill the helper: run on the Mac, in another terminal: adb shell pkill -f 'lab[.]helper[.]HelperMain serve' (with ANDROID_SERIAL set if more than one phone is on USB)."
  h5_case reboot "Reboot phone A, unlock it, and reconnect USB. (After a reboot the helper must be started again.)"

  log "done"
  say "Summarise with: $REPORT $LOGDIR $STAMP"   # terminal only: paths can hold the Mac account's name
}

h5_case() { # name, instruction
  local name="$1" instr="$2" before since after n
  before="$(helper_state)"
  if [ "$before" != running ]; then
    prompt "H5[$name]: the serving helper is not running; start it again with lab-helper-start.sh (or SKIP)." >/dev/null
    before="$(helper_state)"
  fi
  since="$(phone_time)"
  prompt "H5[$name]: $instr" >/dev/null
  after="$(helper_state)"
  : > "$LOGDIR/h5-$name-sc-lab.log"
  if [ -n "$since" ] && [ "$after" != unknown ]; then
    adbc logcat -d -v time -t "$since" -s SC.lab:I 2>/dev/null | tr -d '\r' | grep ' SC\.lab' \
      | python3 -I "$REPORT" --scrub > "$LOGDIR/h5-$name-sc-lab.log"
  fi
  n=$(( $(wc -l < "$LOGDIR/h5-$name-sc-lab.log") ))
  printf 'helper_before=%s\nhelper=%s\nsc_lab_lines=%s\n' "$before" "$after" "$n" > "$LOGDIR/h5-$name.txt"
  log "H5[$name]: helper before=$before after=$after, SC.lab lines $n"
}

# --- media and g2media ------------------------------------------------------------------------------------------------
IOS_LOG="$LOGDIR/media-ios-$STAMP.log"
AND_LOG="$LOGDIR/media-android-$STAMP.log"
CASE=""
SLOT_KEY=()
SLOT_B=()

ask() { # ask QUESTION REGEX HINT -> the answer on stdout; status 1 when input ends
  local a
  while :; do
    printf '\n>>> %s\n    [%s] > ' "$1" "$3" >&2
    IFS= read -r a || return 1
    if [[ $a =~ $2 ]]; then printf '%s\n' "$a"; return 0; fi
    printf '    not understood; answer %s\n' "$3" >&2
  done
}
answer() { ANSWER="$(ask "$1" "$2" "$3")" || stop 4 "input ended: run stopped by the owner"; }
rec() { log "$CASE $1"; }
yn() { answer "$2" '^(yes|no)$' 'yes/no'; rec "$1=$ANSWER"; }
count() { # FIELD QUESTION: words heard of 5
  answer "$2" '^([0-5]|NOT_RUN)$' '0-5, or NOT_RUN'
  if [ "$ANSWER" = NOT_RUN ]; then rec "$1=NOT_RUN"; else rec "$1=$ANSWER/5"; fi
}
whole() { answer "$2" '^[0-9]{1,4}$' 'whole number'; rec "$1=$ANSWER"; }
note() {
  answer "Anything to note for $CASE? A few words, no names, no numbers (Enter for nothing)." '^.*$' 'text or Enter'
  [ -z "$ANSWER" ] || rec "note=$ANSWER"
}
lines_of() { if [ -f "$1" ]; then echo $(( $(wc -l < "$1") )); else echo 0; fi; }
begin() { # CASE TEXT: 0 = run it; 1 = skipped (recorded as NOT_RUN)
  CASE="$1"
  CASE_IOS0=$(lines_of "$IOS_LOG")
  CASE_AND0=$(lines_of "$AND_LOG")
  say "=== $CASE: $2"
  log "$CASE start"
  answer "Run $CASE now? (Enter to run it, or type skip)" '^(skip)?$' 'Enter/skip'
  if [ "$ANSWER" = skip ]; then rec "verdict=NOT_RUN"; log "$CASE end"; return 1; fi
  return 0
}
finish() { # the people's verdict, then the case's end
  local di da
  di=$(( $(lines_of "$IOS_LOG") - CASE_IOS0 ))
  da=$(( $(lines_of "$AND_LOG") - CASE_AND0 ))
  [ "$di" -gt 0 ] || say "    (note: no new iPhone line was captured during $CASE: check the USB cable and idevicesyslog)"
  [ "$da" -gt 0 ] || say "    (note: no new gateway line was captured during $CASE)"
  note
  answer "Your verdict for $CASE (the people's judgement; the procedure's pass rule is in G2-MEDIA-procedure.md)" \
    '^(PASS|FAIL|NOT_RUN)$' 'PASS/FAIL/NOT_RUN'
  rec "verdict=$ANSWER"
  log "$CASE end"
}

add_slot() { # KEY: two fresh disjoint lists; B is kept in memory for the case, C is printed now as the tester's sheet
  local lists
  lists="$(python3 -I "$REPORT" --words 5 --lists 2 --lang "$WORDS_LANG")" || stop 1 "fail: word lists"
  SLOT_KEY[${#SLOT_KEY[@]}]="$1"
  SLOT_B[${#SLOT_B[@]}]="$(printf '%s\n' "$lists" | sed -n 1p)"
  printf '    sheet %-18s %s\n' "$1" "$(printf '%s\n' "$lists" | sed -n 2p)" >&2
}
b_list() {
  local i=0
  while [ "$i" -lt "${#SLOT_KEY[@]}" ]; do
    if [ "${SLOT_KEY[$i]}" = "$1" ]; then printf '%s\n' "${SLOT_B[$i]}"; return 0; fi
    i=$((i + 1))
  done
  return 1
}
fresh_b() { python3 -I "$REPORT" --words 5 --lang "$WORDS_LANG" || stop 1 "fail: word list"; }
show_b() { printf '\n    LIST B (owner reads at B, clearly, once): %s\n' "$1" >&2; }
both_ways() { # KEY SUFFIX: list B read at B, the tester's sheet KEY read at C, then both counts
  show_b "$(b_list "$1")"
  say "    The tester reads sheet $1 at C. Each side writes down the words it heard."
  count "heard_at_B$2" "How many of the 5 words of sheet $1 did you hear at B?"
  count "heard_at_C$2" "How many of the 5 words of list B did the tester hear at C? (relayed by the tester)"
}

start_captures() {
  set -m  # each capture pipeline in its own process group, so it can be stopped whole
  ( idevicesyslog --no-colors </dev/null 2>/dev/null | python3 -I -u "$REPORT" --capture ios >> "$IOS_LOG" ) &
  IOS_JOB=$!
  ( adbc logcat -v time -T 1 -s SC.media:I SC.lab:I SC-CMD:I SC-TEL:I SCLinkTest:I </dev/null 2>/dev/null \
      | python3 -I -u "$REPORT" --capture android >> "$AND_LOG" ) &
  AND_JOB=$!
  set +m
}
stop_captures() {
  if [ -n "$IOS_JOB" ]; then kill -TERM -- "-$IOS_JOB" 2>/dev/null; IOS_JOB=""; fi
  if [ -n "$AND_JOB" ]; then kill -TERM -- "-$AND_JOB" 2>/dev/null; AND_JOB=""; fi
}
trap 'stop_captures' EXIT
trap 'stop_captures; exit 130' INT TERM

battery() { # WHEN: A's level and temperature (tenths of a degree C), B's level; numbers only
  local a lvl tmp b=""
  a="$(adbc shell dumpsys battery 2>/dev/null | tr -d '\r')"
  lvl="$(printf '%s\n' "$a" | awk -F': ' '$1 ~ /^ *level$/ {print $2; exit}')"
  tmp="$(printf '%s\n' "$a" | awk -F': ' '$1 ~ /^ *temperature$/ {print $2; exit}')"
  if command -v ideviceinfo >/dev/null 2>&1; then
    b="$(ideviceinfo -q com.apple.mobile.battery -k BatteryCurrentCapacity 2>/dev/null | tr -cd '0-9')"
  fi
  rec "battery_A_$1=${lvl:-unknown}"
  rec "temp_A_tenths_C_$1=${tmp:-unknown}"
  rec "battery_B_$1=${b:-unknown}"
}

media_setup() {
  local t idv skew
  log "media run begins (capture $STAMP)"
  case "$WORDS_LANG" in en|fa) ;; *) stop 2 "usage: LAB_WORDS_LANG is en or fa" ;; esac
  for t in idevicesyslog idevice_id; do
    command -v "$t" >/dev/null 2>&1 || stop 3 "BLOCKED: $t not on PATH (libimobiledevice)"
  done
  idv="$(idevice_id -l 2>/dev/null)"   # identifiers: tested for presence only, never printed
  [ -n "$idv" ] || stop 3 "BLOCKED: no iPhone on USB"
  [ "$(helper_state)" = running ] || stop 4 "needs owner: start the helper with lab-helper-start.sh and tap Connect in the lab screen"
  log "setup words_lang=$WORDS_LANG"
  log "build commit=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
  log "build lab_app_$(adbc shell dumpsys package "$APPID" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+' || echo versionName=unknown)"
  if command -v ideviceinfo >/dev/null 2>&1; then
    log "build ios_model=$(ideviceinfo -k ProductType 2>/dev/null) ios_version=$(ideviceinfo -k ProductVersion 2>/dev/null) ios_build=$(ideviceinfo -k BuildVersion 2>/dev/null)"
  fi
  # The case windows need A's clock to read like the Mac's (same time zone, within about a second).
  skew="$(adbc shell date +%H:%M:%S 2>/dev/null | tr -d '\r' | awk -F: -v m="$(date +%H:%M:%S)" '
    { split(m, b, ":"); d = ($1 * 3600 + $2 * 60 + $3) - (b[1] * 3600 + b[2] * 60 + b[3]);
      if (d > 43200) d -= 86400; if (d < -43200) d += 86400; if (d < 0) d = -d; print d }')"
  log "setup clock_diff_A_s=${skew:-unknown}"
  if [ -z "$skew" ] || [ "$skew" -gt 2 ]; then
    say "    A's clock differs from the Mac's by ${skew:-an unknown number of} s: set both to automatic time and the same time zone."
  fi

  answer "Were LAB-001 H2-H4 recorded as PASS on A for this build's helper?" '^(yes|no)$' 'yes/no'
  [ "$ANSWER" = yes ] || stop 4 "needs owner: LAB-001 H2-H4 first (lab-001-run.sh without arguments)"
  log "setup h2_h4_pass=yes"
  answer "Are the lab app on A and the iPhone app on B both built from this commit?" '^(yes|no)$' 'yes/no'
  [ "$ANSWER" = yes ] || stop 4 "needs owner: install both debug builds of this commit"
  log "setup same_commit=yes"
  answer "Is B paired with the LAB app (its .dev pairing removed first; D19 item 6)?" '^(yes|no)$' 'yes/no'
  [ "$ANSWER" = yes ] || stop 4 "needs owner: pair B with the lab app's QR"
  log "setup paired_lab=yes"
  adbc shell am force-stop "$DEV_APPID" >/dev/null 2>&1
  log "setup dev_app=force_stopped"

  answer "Line C: an independent line with a consenting tester (independent), the owner's own third line with a consenting tester (owner_third_line), or none?" \
    '^(independent|owner_third_line|none)$' 'independent/owner_third_line/none'
  log "setup line_c=$ANSWER"; LINE_C="$ANSWER"
  answer "Are A, B and C in three acoustically separated locations (A alone in a closed room, face down, microphones covered; B and C out of each other's earshot)?" '^(yes|no)$' 'yes/no'
  log "setup locations_separated=$ANSWER"; LOCS="$ANSWER"
  answer "Describe the three locations in a few words (rooms or buildings; no addresses, names or numbers)." '^.+$' 'text'
  log "setup locations=$ANSWER"
  answer "How is A's own microphone kept from hearing B's or C's room (the method, in a few words)?" '^.*$' 'text, or Enter for none'
  log "setup isolation=$ANSWER"; ISO="$ANSWER"
  answer "On A: mobile data and Wi-Fi OFF, voice and SMS on?" '^(yes|no)$' 'yes/no'
  log "setup data_off_A=$ANSWER"; DA="$ANSWER"
  answer "On B: Wi-Fi and cellular data OFF, Bluetooth on?" '^(yes|no)$' 'yes/no'
  log "setup data_off_B=$ANSWER"; DB="$ANSWER"
  if [ "$MODE" = g2media ]; then
    if [ "$LINE_C" = none ] || [ "$LOCS" != yes ] || [ -z "$ISO" ] || [ "$DA" != yes ] || [ "$DB" != yes ]; then
      stop 4 "needs owner: a G2-MEDIA run needs line C with a consenting tester, three separated locations, the isolation method and the data paths off (G2-MEDIA-procedure.md); a run without them is the media mode, a feasibility record"
    fi
  fi
  start_captures

  begin M0 "preflight" || stop 4 "needs owner: M0 is needed before any call"
  yn helper_connected "Does the lab screen on A show CONNECTED?"
  [ "$ANSWER" = yes ] || { rec "verdict=FAIL"; log "M0 end"; stop 4 "needs owner: tap Connect in the lab screen (after lab-helper-start.sh)"; }
  yn mic_permission "Is B's microphone permission for 2Tell granted (Settings > Privacy & Security > Microphone)?"
  [ "$ANSWER" = yes ] || { rec "verdict=FAIL"; log "M0 end"; stop 4 "needs owner: grant B's microphone permission"; }
  finish
}

print_sheets() { # the tester's sheets for every case of the run, before the tester leaves for C's location
  local sfx k
  say "Word sheets for the TESTER at line C. Write each on its own paper (one sheet per case) and hand them over before the tester goes to C's location. The words are never logged."
  if [ "$MODE" = g2media ]; then
    for sfx in .out .in; do
      if [ "$sfx" = .out ]; then add_slot M1; else add_slot M2; fi
      for k in M3 M5@speaker M5@headset M5@receiver M6 M7 M8 M9@r1 M9@r2 M9@r3 M9@r4 M9@r5; do
        case "$k" in
          *@*) add_slot "${k%%@*}$sfx@${k#*@}" ;;
          *) add_slot "$k$sfx" ;;
        esac
      done
    done
  else
    for k in M1 M3 M5@speaker M5@headset M5@receiver M6 M7 M8 M2 M9@r1 M9@r2 M9@r3 M9@r4 M9@r5; do add_slot "$k"; done
  fi
  answer "Press Enter when the tester has the sheets and is at C's location." '^.*$' 'Enter'
}

call_case() { # CASE DIRECTION: M1 (outgoing B->C, dialled on the iPhone) or M2 (incoming C->B, answered on the iPhone)
  if [ "$2" = out ]; then
    begin "$1" "outgoing call: on B, dial line C in 2Tell; the tester answers and says aloud that they consent" || return 0
  else
    begin "$1" "incoming call: the tester calls A's line from C; answer on B; the tester says aloud that they consent" || return 0
  fi
  answer "Time the tester stated consent (HH:MM)" '^[0-2][0-9]:[0-5][0-9]$' 'HH:MM'
  rec "consent=$ANSWER"
  both_ways "$1" ""
  finish
}

in_call_cases() { # SUFFIX (.out, .in or empty) LAST: the cases inside one call; M9 when LAST says so
  local s="$1" step b
  if begin "M3$s" "simultaneous speech: list B and the sheet are read AT THE SAME TIME"; then
    both_ways "M3$s" ""
    say "    Now switch B to the speaker for a few sentences and back to the receiver."
    yn echo "Did the tester hear an echo of their own voice on either route?"
    yn pumping "Did the level pump (rise and fall by itself) at either end?"
    finish
  fi
  if begin "M4$s" "mute: CallKit mute on B"; then
    say "    Mute B now in the call screen. Then read this list at B while muted."
    show_b "$(fresh_b)"
    count heard_at_C_muted "How many of those 5 words did the tester hear at C? (expected 0)"
    say "    Unmute B now. Then read this list."
    show_b "$(fresh_b)"
    count heard_at_C "How many of these 5 words did the tester hear at C?"
    finish
  fi
  if begin "M5$s" "route changes: receiver -> speaker -> hands-free headset or AirPods -> receiver"; then
    for step in speaker headset receiver; do
      if [ "$step" = headset ]; then
        answer "Is a Bluetooth hands-free headset or AirPods paired with B and at hand?" '^(yes|no)$' 'yes/no'
        if [ "$ANSWER" = no ]; then
          rec "heard_at_B@headset=NOT_RUN"; rec "heard_at_C@headset=NOT_RUN"
          say "    Headset step NOT RUN: the record says headsets are untested."
          continue
        fi
      fi
      say "    Switch B's audio to the $step now (the call screen's audio menu)."
      whole "recovery_s@$step" "Seconds until the call audio worked again after the switch (whole number)"
      both_ways "M5$s@$step" "@$step"
    done
    finish
  fi
  if begin "M6$s" "lock: the owner locks B for 60 s"; then
    answer "Lock B now with the side button and press Enter here." '^.*$' 'Enter'
    b=$(date +%s)
    both_ways "M6$s" ""
    b=$(( 60 - ($(date +%s) - b) ))
    if [ "$b" -gt 0 ]; then say "    Keep B locked for $b s more."; sleep "$b"; fi
    answer "Unlock B now; press Enter." '^.*$' 'Enter'
    finish
  fi
  if begin "M7$s" "interruption: a Clock timer or alarm fires on B during the call (or Siri, if it can be invoked)"; then
    answer "Start a short Clock timer on B now; press Enter after it fired and you dismissed it." '^.*$' 'Enter'
    both_ways "M7$s" ""
    finish
  fi
  if begin "M8$s" "link loss: Bluetooth off on B in Settings for 10 s, then on (or carry B out of range and back)"; then
    answer "Turn Bluetooth OFF on B in Settings now, wait 10 s, turn it ON again; press Enter." '^.*$' 'Enter'
    yn call_stayed_up "Is the call still up (the tester still on the line)?"
    yn audio_returned "Did the call audio come back on B?"
    whole recovery_s "Seconds until it came back (0 if it did not)"
    both_ways "M8$s" ""
    finish
  fi
}

m9() { # SUFFIX: the long call, at least 10 minutes, a round of lists every 2 minutes; ends with the hang-up from B
  local s="$1" t0 r due now
  begin "M9$s" "long call: at least 10 minutes, a round of lists every 2 minutes; DTMF, hold/resume and the hang-up from B" || return 0
  t0=$(date +%s)
  battery start
  r=1
  while [ "$r" -le 5 ]; do
    due=$(( t0 + r * 120 ))
    now=$(date +%s)
    if [ "$now" -lt "$due" ]; then
      say "    Round $r of 5 starts in $(( due - now )) s. Keep talking normally meanwhile."
      sleep $(( due - now ))
    fi
    both_ways "M9$s@r$r" "@r$r"
    if [ "$r" -eq 2 ]; then
      say "    On B, open the keypad in the call screen and press one key."
      yn dtmf_ok "Did the tester hear the key's tone?"
    fi
    if [ "$r" -eq 3 ]; then
      say "    On B, put the call on hold for about 10 s, then resume it."
      yn hold_ok "Did the hold and the resume both take effect (the tester heard the hold and then you again)?"
    fi
    r=$((r + 1))
  done
  battery end
  answer "Hang up from B now; press Enter." '^.*$' 'Enter'
  yn hangup_ok "Did the call end on A and at C?"
  rec "minutes=$(( ($(date +%s) - t0) / 60 ))"
  finish
}

media_run() {
  media_setup
  print_sheets
  if [ "$MODE" = g2media ]; then
    say "CALL 1 (outgoing). M1, then M3-M9 in the same call."
    call_case M1 out; in_call_cases .out; m9 .out
    say "CALL 2 (incoming). M2, then M3-M9 in the same call."
    call_case M2 in; in_call_cases .in; m9 .in
  else
    say "CALL 1 (outgoing). M1, then M3-M8 in the same call."
    call_case M1 out; in_call_cases ""
    answer "Hang up from B now; press Enter." '^.*$' 'Enter'
    say "CALL 2 (incoming). M2, then M9 in the same call."
    call_case M2 in; m9 ""
    answer "Run M10 (optional, never G2-MEDIA evidence): Reset Media Services on B during a call?" '^(yes|no)$' 'yes/no'
    if [ "$ANSWER" = yes ] && begin M10 "media services reset on B during a call (Settings > Developer > Reset Media Services)"; then
      answer "Place a call, confirm audio both ways, then Reset Media Services on B; press Enter." '^.*$' 'Enter'
      yn audio_returned "Did the call audio come back both ways after the reset?"
      answer "Hang up from B now; press Enter." '^.*$' 'Enter'
      finish
    fi
  fi
  stop_captures
  log "media run ends"
  say "Check the run with: $REPORT $LOGDIR $STAMP"
  say "At the end (owner): turn USB debugging off on A, turn A's and B's data paths back on, and pair B with the .dev build again."
}

if [ "$MODE" = h ]; then h_run; else media_run; fi
echo "LOGDIR=$LOGDIR"
echo "STAMP=$STAMP"
exit 0
