#!/bin/zsh
# BAT-1 read-back after replug (docs/lab/BAT-1-design.md sections 5 and 6.2), with the owner at the phones. USB only: no
# private API, no system log archive, no devicectl; nothing is installed, removed or paired, no key or pairing state is
# read. Usage:
#   lk1-battery-readback.sh STAMP [MINUTES]
# STAMP is the run's capture stamp (its lt1-*-STAMP.log hold the start bracket); MINUTES (default 30) bounds the new
# capture. Steps, each time-stamped in lk1-bat-STAMP.log ("YYYY-MM-DD HH:MM:SS.fff <text>", Mac wall, full date):
#   replugged    logged first; the owner types what the lock screen showed before the replug and what was touched
#                (kept apart in the report, exempt from its privacy scan: type no number, name or message text).
#   R1           the gateway history right after the replug, before anything is sent:
#                adb exec-out run-as PKG cat no_backup/sc-synth-history-v1.jsonl > battery-gw-STAMP-R1.jsonl
#   S2           a new capture (capture-lt1.sh), its stamp S2 logged as "readback capture S2".
#   end bracket  the owner opens the iPhone app (READY, in front); 5 adb events (--ei sc_synthetic_event 5); the script
#                waits up to 60 s for their 5 outcomes in the gateway's log.
#   dump         the owner taps "Dump test history to log (debug)"; the LK1 HIST lines of lt1-ios-S2.log are merged
#                by index (lk1-battery-report.py --merge-ios-dump): battery-ios-STAMP.jsonl and
#                battery-ios-delivered-STAMP.json. Records missing: the owner taps Dump again (at most 3 times).
#   stop         `--ez sc_synthetic_series_stop true` (design 8 step 11): a series still active ends (`end{stopped}`,
#                its alarm cancelled); one that ended already logs `SYNTH series stop: no series active`.
#   R2           the history again (battery-gw-STAMP-R2.jsonl) and the phone's own `sha256sum` of it (the hash only,
#                battery-gw-sha256-STAMP.txt); the series state file (battery-gw-series-STAMP.json; none when no series
#                was ever armed on this install);
#                `adb logcat -d -v epoch -s SCLinkTest:I` through `lk1-battery-report.py --ring-filter`
#                (battery-gw-ring-STAMP.log: only the SYNTH lines the report's C5 reads, cut after what it reads, so no
#                other SCLinkTest text reaches the Mac copy) and `adb logcat -g` (sizes only).
#   report       lk1-battery-report.py LOG_DIR STAMP --readback-stamp S2 (its exit code is this script's when every
#                step ran).
# A copy over `adb exec-out` is a history only when it begins with a record ("{"): exec-out puts the phone's stderr in
# the same stream and exits 0 whatever happened, so a missing file or package, or a build that is not debuggable,
# would otherwise be copied as a "history" (its error text).
# Exit codes: 0 every check ok, 1 a check failed or the dump did not merge (two dumps differ, a digest mismatch, a
# record cut off in every dump), 2 usage, 3 BLOCKED (no adb gateway, no capture, no history on the gateway, the
# capture's log missing at the merge), 4 the owner stopped, or the dump stayed incomplete after 3 taps.
emulate -L zsh
set -u
(( $# >= 1 && $# <= 2 )) || { print -u2 "usage: lk1-battery-readback.sh STAMP [MINUTES]"; exit 2; }
STAMP=$1
MIN=${2:-30}
[[ $STAMP == <->-<-> ]] || { print -u2 "usage: lk1-battery-readback.sh STAMP [MINUTES] (STAMP as YYYYMMDD-HHMMSS)"; exit 2; }
[[ $MIN == <1-> ]] || { print -u2 "usage: lk1-battery-readback.sh STAMP [MINUTES] (a whole number of at least 1)"; exit 2; }
OUT=${SC_LOG_DIR:-~/simist-work/logs}
KB=${0:A:h}
ADB=${SC_ADB:-~/Library/Android/sdk/platform-tools/adb}
PKG=com.example.simcompanion.gateway.dev
ACT=$PKG/com.example.simcompanion.gateway.MainActivity
HIST=no_backup/sc-synth-history-v1.jsonl
SERIES=no_backup/sc-synth-series-v1.json
LOG=$OUT/lk1-bat-$STAMP.log
REPORT=$KB/lk1-battery-report.py

ts() { python3 -c 'import datetime; print(datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S.%f")[:-3])'; }
act() { print -r -- "$(ts) $1" >> $LOG; print -r -- "$1"; }
drain_input() { local junk i; for i in {1..100}; do read -t 0 -r junk || break; done; }
owner() { # owner PROMPT: Enter goes on, q stops
  local answer
  drain_input
  print -n -- "$1 [Enter = done, q = stop] "
  read -r answer
  [[ $answer == q ]] && { act "owner stopped the read-back"; exit 4; }
  return 0
}
note() { # note KEY PROMPT: the owner's typed words, kept apart
  local answer
  drain_input
  print -n -- "$2 "
  read -r answer
  act "owner $1: ${answer:-?}"
}
copy() { # copy FILE: the gateway history, byte for byte (exec-out: no tty, no line-end changes). 1: no history.
  local first
  $ADB exec-out run-as $PKG cat $HIST > $1 2>/dev/null
  first=$(head -c 1 $1 2>/dev/null)
  if [[ $first == "{" ]]; then
    act "copy ${1:t} bytes=$(wc -c < $1 | tr -d ' ')"
    return 0
  fi
  # Not a record: run-as's or cat's error (exec-out exits 0), or nothing. Its first line goes to the terminal only.
  print -r -- "  the copy began with: $(head -n 1 $1 2>/dev/null | cut -c 1-120 | tr -cd '[:print:]')"
  rm -f $1
  act "copy ${1:t}: no history (the copy does not begin with a record)"
  return 1
}

[[ -f $REPORT ]] || { print "BLOCKED: $REPORT missing"; exit 3; }
$ADB get-state > /dev/null 2>&1 || { print "BLOCKED: no gateway on adb"; exit 3; }
act "replugged"
act "read-back begins (run capture $STAMP)"
note seen_before_replug "What did the iPhone's lock screen show just before you replugged (test events, none, other)?"
note touched "Did you touch either phone during the run (no, or what)?"

# R1 -------------------------------------------------------------------------------------------------------------------
copy $OUT/battery-gw-$STAMP-R1.jsonl || { act "BLOCKED: no gateway history on $PKG: nothing more to read"; exit 3; }

# S2 -------------------------------------------------------------------------------------------------------------------
OLD=$(cat $OUT/lt1-current 2>/dev/null)
nohup zsh $KB/capture-lt1.sh $MIN > $OUT/capture-readback-$STAMP.out 2>&1 &
for i in {1..20}; do [[ "$(cat $OUT/lt1-current 2>/dev/null)" != "$OLD" ]] && break; sleep 1; done
S2=$(cat $OUT/lt1-current 2>/dev/null)
[[ -n $S2 && $S2 != $OLD ]] || { act "readback capture did not start within 20 s"; exit 3; }
act "readback capture $S2"
sleep 3

# End bracket ------------------------------------------------------------------------------------------------------------
owner "Open the iPhone app, wait for READY and keep it in front."
T0=$($ADB shell date "+%m-%d\ %H:%M:%S.000" | tr -d '\r')
$ADB shell am start --activity-single-top -n $ACT --ei sc_synthetic_event 5 > /dev/null 2>&1
act "end bracket: 5 adb events sent rc=$?"
n=0
for i in {1..60}; do
  n=$($ADB logcat -d -s SCLinkTest:I -T "$T0" 2>/dev/null | grep -cE 'SYNTH (acked|not acknowledged|not sent) seq=[1-5][: ]')
  (( n >= 5 )) && break
  sleep 1
done
act "end bracket: $n of 5 outcomes in the gateway's log"
note bracket "Did 5 test events show on the iPhone (y/n)?"

# Dump -----------------------------------------------------------------------------------------------------------------
rc=4
for try in 1 2 3; do
  owner "Tap 'Dump test history to log (debug)' on the iPhone (try $try of 3), then wait until the button is enabled again."
  for i in {1..120}; do # this try's dump has ended: one more end line than before (no log yet: none)
    ends=$(grep -c 'LK1 HIST end n=' $OUT/lt1-ios-$S2.log 2>/dev/null)
    (( ${ends:-0} >= try )) && break
    sleep 1
  done
  sleep 2
  python3 -I $REPORT --merge-ios-dump $OUT $STAMP $S2 >> $LOG 2>&1
  rc=$?
  act "dump merge (try $try) rc=$rc"
  (( rc == 4 )) || break
done
(( rc == 0 )) || act "the iPhone history did not merge completely (rc=$rc): the report's C2 fails"

# Stop, R2, sha256, series state, ring ---------------------------------------------------------------------------------
T1=$($ADB shell date "+%m-%d\ %H:%M:%S.000" | tr -d '\r')
$ADB shell am start --activity-single-top -n $ACT --ez sc_synthetic_series_stop true > /dev/null 2>&1
act "series stop sent rc=$?"
for i in {1..10}; do
  sl=$($ADB logcat -d -s SCLinkTest:I -T "$T1" 2>/dev/null | grep -oE 'SYNTH series (end id=[0-9]+: stopped|stop: no series active)' | head -n 1)
  [[ -n $sl ]] && break
  sleep 1
done
act "series stop: ${sl:-no answer in the gateway's log within 10 s}"
copy $OUT/battery-gw-$STAMP-R2.jsonl || act "R2: no gateway history (the report's C3 fails)"
# The hash only, and only a hash (64 hex digits): an error line is not kept.
$ADB shell run-as $PKG sha256sum $HIST 2>/dev/null | tr -d '\r' |
  awk 'length($1) == 64 && $1 !~ /[^0-9a-f]/ {print $1"  "$2}' > $OUT/battery-gw-sha256-$STAMP.txt
st=(${pipestatus[@]})
act "gateway sha256sum rc=${st[1]} hash=$([[ -s $OUT/battery-gw-sha256-$STAMP.txt ]] && print yes || print no)"
$ADB exec-out run-as $PKG cat $SERIES > $OUT/battery-gw-series-$STAMP.json 2>/dev/null
if [[ $(head -c 1 $OUT/battery-gw-series-$STAMP.json 2>/dev/null) == "{" ]]; then
  act "series state copied"
else
  rm -f $OUT/battery-gw-series-$STAMP.json
  act "no series state (no series was armed on this install: the report's C3 fails)"
fi
RING=$OUT/battery-gw-ring-$STAMP.log
$ADB logcat -d -v epoch -s SCLinkTest:I 2>/dev/null | python3 -I $REPORT --ring-filter > $RING
st=(${pipestatus[@]})
act "logcat ring copied, SYNTH lines only: adb rc=${st[1]} filter rc=${st[2]} lines=$(wc -l < $RING | tr -d ' ')"
$ADB logcat -g > $OUT/battery-gw-ringsize-$STAMP.txt 2>/dev/null
act "logcat ring sizes rc=$?"

# Report ---------------------------------------------------------------------------------------------------------------
python3 -I $REPORT $OUT $STAMP --readback-stamp $S2
rr=$?
act "report rc=$rr"
case $rc in
  0) exit $rr ;;
  3|4) exit $rc ;;
  *) exit 1 ;;
esac
