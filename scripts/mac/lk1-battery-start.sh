#!/bin/zsh
# BAT-1 start (docs/lab/BAT-1-design.md section 8 C; owner decision D26), with the owner at the phones and a capture
# running (capture-lt1.sh 60 first). USB only; nothing is installed, removed, paired or granted, no setting is changed:
# the script reads settings and asks the owner to change what section 8 A marks. Usage:
#   lk1-battery-start.sh TAG [default|d0|PLAN]
# TAG names the run in the action log (letters, digits, '-', '_'). The plan: default (BAT-1:
# settle=900;gaps=60,300,900,1800,3600,60,300,900,3600,7200), d0 (the USB dry run: settle=120;gaps=60,120,300) or a
# plan text "settle=<s>;gaps=<s>,…" (digits only; the gateway checks its bounds and refuses anything else).
# Steps, each time-stamped in lk1-bat-STAMP.log ("YYYY-MM-DD HH:MM:SS.fff <text>", Mac wall, full date; STAMP: the
# running capture's, from lt1-current):
#   checks       read-only: adb, the capture, `appops get … SCHEDULE_EXACT_ALARM` ("Alarms & reminders"), battery saver
#                (`settings get global low_power`), Wi-Fi (`wifi_on`), `dumpsys deviceidle get deep` and `light`, the
#                battery level, `logcat -g`; an authenticated READY in the gateway's capture. "Alarms & reminders" off
#                or no authenticated READY: the owner fixes it (turns it on, or taps Start on the gateway) and presses
#                Enter (checked again; q stops, exit 4).
#   history      the owner opens the iPhone app (READY) and taps "New test history (debug)"; the script waits for the
#                iPhone's `LK1 HIST new` line in the capture.
#   start bracket  5 adb events (--ei sc_synthetic_event 5); the script counts their queued and acked lines in the
#                gateway's capture and their recv and posted lines in the iPhone's (up to 60 s), and asks the owner
#                whether 5 "Test event" notifications showed ("owner bracket: …").
#   arm          --es sc_synthetic_series "<plan>"; the gateway answers `SYNTH series armed …` or
#                `SYNTH series refused: …` (its log since the arm, up to 20 s). Then the planned times (Mac clock,
#                approximate: each gap counts from the previous event's actual fire) and "do not touch before HH:MM".
#   unplugged    the owner locks the iPhone, turns the gateway's screen off, lays both down, unplugs both cables and
#                presses Enter: logged "unplugged" (the report's window starts there).
# The series is the gateway's: it fires on its own exact alarms whether this script runs or not. To end it early:
# `am start --activity-single-top -n …/…MainActivity --ez sc_synthetic_series_stop true` (lk1-battery-readback.sh sends
# it at the end). Environment: SC_LOG_DIR (default ~/simist-work/logs), SC_ADB (default the Mac SDK's adb).
# Exit codes: 0 armed and unplugged, 1 the gateway did not arm (release build, or no answer), 2 usage (or a plan the
# gateway refused as invalid), 3 BLOCKED (no adb gateway, no capture running), 4 the owner stopped, or a check the owner
# must fix still failed (exact alarms not allowed, no authenticated READY session, no iPhone history line).
emulate -L zsh
set -u
usage() { print -u2 "usage: lk1-battery-start.sh TAG [default|d0|PLAN]  (PLAN: \"settle=<s>;gaps=<s>,<s>,...\", digits only)"; exit 2; }
(( $# >= 1 && $# <= 2 )) || usage
TAG=$1
CHOICE=${2:-default}
[[ $TAG =~ '^[A-Za-z0-9_-]{1,40}$' ]] || usage
case $CHOICE in
  default) PLAN="settle=900;gaps=60,300,900,1800,3600,60,300,900,3600,7200" ;;
  d0) PLAN="settle=120;gaps=60,120,300" ;;
  *) PLAN=$CHOICE ;;
esac
# Only the plan's own characters reach the phone's shell (the gateway checks the bounds and refuses the rest).
[[ $PLAN =~ '^settle=[0-9]{1,9}(;gaps=([0-9]{1,9}(,[0-9]{1,9}){0,30})?)?$' ]] || usage
OUT=${SC_LOG_DIR:-~/simist-work/logs}
ADB=${SC_ADB:-~/Library/Android/sdk/platform-tools/adb}
PKG=com.example.simcompanion.gateway.dev
ACT=$PKG/com.example.simcompanion.gateway.MainActivity

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; print -r -- "$1"; }
# Keys typed before a prompt never answer it (a terminal only; piped answers are read as given).
drain_input() { [[ -t 0 ]] || return 0; local junk i; for i in {1..100}; do read -t 0 -r junk || break; done; }
owner() { # owner PROMPT: Enter goes on, q (or the end of the input) stops, exit 4
  local answer
  drain_input
  print -n -- "$1 [Enter = done, q = stop] "
  read -r answer || answer=q
  [[ $answer == q ]] && { act "owner stopped the start"; exit 4; }
  return 0
}
note() { # note KEY PROMPT: the owner's typed words, kept apart (the report's owner fields; no number, name or text)
  local answer
  drain_input
  print -n -- "$2 "
  read -r answer || answer=""
  act "owner $1: ${answer:-?}"
}
lines() { local n; n=$(wc -l < $1 2>/dev/null | tr -d ' '); print -r -- ${n:-0}; }
# count FILE FROM REGEX: lines of FILE after its first FROM lines that match REGEX.
count() { tail -n +$(( $2 + 1 )) $1 2>/dev/null | grep -cE -- $3; }
gwtime() { $ADB shell date "+%m-%d\ %H:%M:%S.000" | tr -d '\r'; }

$ADB get-state > /dev/null 2>&1 || { print "BLOCKED: no gateway on adb"; exit 3; }
STAMP=$(cat $OUT/lt1-current 2>/dev/null)
GW=$OUT/lt1-android-$STAMP.log
IOS=$OUT/lt1-ios-$STAMP.log
alive=0
for p in $(cat $OUT/.lt1-capture.pids 2>/dev/null); do kill -0 $p 2>/dev/null && alive=1; done
[[ -n $STAMP && -f $GW && $alive == 1 ]] || { print "BLOCKED: no capture running (start capture-lt1.sh 60 first)"; exit 3; }
LOG=$OUT/lk1-bat-$STAMP.log
act "battery start $TAG plan $PLAN (run capture $STAMP)"

# Checks (read-only) ---------------------------------------------------------------------------------------------------
exact_on() { [[ $($ADB shell appops get $PKG SCHEDULE_EXACT_ALARM 2>/dev/null | tr -d '\r') == *"SCHEDULE_EXACT_ALARM: allow"* ]]; }
ready_in_capture() { # an authenticated READY in the gateway's capture, and READY or DEGRADED its last state
  local last
  grep -qE 'LK1 READY v[0-9.]+ send_limit=[0-9]+ B authenticated session=[0-9]+' $GW 2>/dev/null || return 1
  last=$(grep -oE 'LK1 state [A-Z]+' $GW 2>/dev/null | tail -n 1)
  [[ $last == "LK1 state READY" || $last == "LK1 state DEGRADED" ]]
}
for try in 1 2 3; do
  if exact_on; then act "check Alarms & reminders: allowed"; break; fi
  act "check Alarms & reminders: not allowed (appops: $($ADB shell appops get $PKG SCHEDULE_EXACT_ALARM 2>/dev/null | tr -d '\r' | head -n 1 | cut -c 1-60))"
  (( try == 3 )) && { act "exact alarms still not allowed: the series cannot arm (it never uses an inexact alarm)"; exit 4; }
  owner "Gateway: Settings > Apps > 2Tell (SIM Companion (dev) on builds before D36) > Alarms & reminders: turn it on."
done
act "check battery saver low_power=$($ADB shell settings get global low_power 2>/dev/null | tr -d '\r')"
act "check wifi_on=$($ADB shell settings get global wifi_on 2>/dev/null | tr -d '\r')"
act "check deviceidle deep=$($ADB shell dumpsys deviceidle get deep 2>/dev/null | tr -d '\r') light=$($ADB shell dumpsys deviceidle get light 2>/dev/null | tr -d '\r')"
act "check battery level=$($ADB shell dumpsys battery 2>/dev/null | tr -d '\r' | awk -F': ' '$1 ~ /^ *level$/ {print $2; exit}')"
act "check logcat ring: $($ADB logcat -g 2>/dev/null | tr -d '\r' | grep -oE '^[a-z]+: ring buffer is [0-9.]+ ?[KMG]i?B' | tr '\n' ';')"
for try in 1 2 3; do
  if ready_in_capture; then act "check gateway: authenticated READY in the capture"; break; fi
  act "check gateway: no authenticated READY in the capture"
  (( try == 3 )) && { act "no authenticated READY: the series would be refused"; exit 4; }
  owner "Gateway: tap 'Start LK1 session' (or open the iPhone app) until it shows READY."
done

# New iPhone history ---------------------------------------------------------------------------------------------------
seen=0
for try in 1 2 3; do
  n0=$(lines $IOS)
  owner "iPhone: open 2Tell from the home screen, go to the session tab, wait for READY, then tap 'New test history (debug)'."
  for i in {1..60}; do
    (( $(count $IOS $n0 'LK1 HIST new prev=[0-9]+') > 0 )) && { seen=1; break; }
    sleep 1
  done
  (( seen )) && break
  act "no LK1 HIST new in the iPhone capture within 60 s (try $try of 3)"
done
(( seen )) || { act "the iPhone history was not renewed"; exit 4; }
act "iPhone history new"

# Start bracket --------------------------------------------------------------------------------------------------------
g0=$(lines $GW); i0=$(lines $IOS)
$ADB shell am start --activity-single-top -n $ACT --ei sc_synthetic_event 5 > /dev/null 2>&1
act "start bracket: 5 adb events sent rc=$?"
for i in {1..60}; do
  q=$(count $GW $g0 'SYNTH queued seq=[1-5] '); a=$(count $GW $g0 'SYNTH acked seq=[1-5] ')
  r=$(count $IOS $i0 'LK1 SYNTH recv seq=[1-5] '); n=$(count $IOS $i0 'LK1 SYNTH notification posted seq=[1-5] ok=true')
  (( q >= 5 && a >= 5 && r >= 5 && n >= 5 )) && break
  sleep 1
done
act "start bracket: queued=$q acked=$a recv=$r posted=$n of 5"
note bracket "Did 5 test events show on the iPhone (y/n)?"

# Arm ------------------------------------------------------------------------------------------------------------------
T0=$(gwtime)
$ADB shell am start --activity-single-top -n $ACT --es sc_synthetic_series "'$PLAN'" > /dev/null 2>&1
act "arm sent rc=$?"
answer=""
for i in {1..20}; do
  answer=$($ADB logcat -d -s SCLinkTest:I -T "$T0" 2>/dev/null | tr -d '\r' | grep -oE 'SYNTH series (armed|refused:) .*' | tail -n 1)
  [[ -n $answer ]] && break
  sleep 1
done
case $answer in
  "SYNTH series armed "*) act "gateway: $answer" ;;
  *"plan invalid"*) act "gateway: $answer"; exit 2 ;;
  *"release build"*) act "gateway: $answer"; exit 1 ;;
  "SYNTH series refused: "*) act "gateway: $answer"; exit 4 ;;
  *) act "the gateway did not answer the arm within 20 s"; exit 1 ;;
esac
id=${${answer#*id=}%% *}
now=$(date +%s)
settle=${${PLAN#settle=}%%;*}
gaps=()
[[ $PLAN == *";gaps="?* ]] && gaps=(${(s:,:)${PLAN#*;gaps=}})
at=$(( now + settle ))
k=1
print "planned (Mac clock, approximate; each gap counts from the previous event's actual fire):"
print "  event $k seq $(( 1000 * id + k )) at about $(date -r $at +%H:%M 2>/dev/null || date -d @$at +%H:%M)"
for g in $gaps; do
  (( k++, at += g ))
  print "  event $k seq $(( 1000 * id + k )) at about $(date -r $at +%H:%M 2>/dev/null || date -d @$at +%H:%M)"
done
until=$(( at + 900 ))
act "plan: $k events, the last at about $(date -r $at +%H:%M 2>/dev/null || date -d @$at +%H:%M); do not touch before $(date -r $until +%H:%M 2>/dev/null || date -d @$until +%H:%M)"

# Unplug ---------------------------------------------------------------------------------------------------------------
owner "iPhone: home screen, lock it with the side button, lay it face up. Gateway: press the side button (screen off), lay it face up about 1 m from the iPhone. Unplug both cables, then press Enter."
act "unplugged"
print "Write down the time you leave (iPhone clock). Do not touch either phone before the time above; then lk1-battery-readback.sh $STAMP."
exit 0
