#!/bin/zsh
# Host self-test of the ADR-0009 run scripts' zsh behaviours (second review round of report version 2: T2-5 and SH1;
# the report's own --self-test covers its Python and the awk filter). Hermetic: copies of the scripts in a temp dir, a
# sandbox HOME (the scripts write under ~/simist-work/logs and call adb from ~/Library/Android/sdk), and stubs on PATH
# for pkill (records its arguments only), pgrep, idevicesyslog and, for lk1-background-run.sh only, sleep; adb is a stub
# in the sandbox HOME. Nothing reaches a phone and nothing outside the temp dir is touched; synthetic lines only.
#   zsh scripts/mac/zsh-self-test.zsh     exit 0 OK, 1 a check failed, 3 BLOCKED (no awk or python3 on PATH)
# Checks:
#   - capture-lt1.sh and lk1-background-start.sh take MINUTES only as a whole number of at least 1 (else exit 2 before
#     anything is stopped, started or written); capture-lt1.sh stops BLOCKED (exit 3) without lt1-ios-filter.awk next
#     to it, or with an empty one, before it stops an earlier capture (no pkill);
#   - capture-lt1.sh keeps the filter it read at its start: after lt1-ios-filter.awk is removed during the capture, a
#     relay the watchdog starts later still writes the app's lines and drops another process's (SH1);
#   - lk1-background-run.sh's capture check after a trigger, the run started from another directory: an acknowledged
#     event without a receipt in the iPhone capture prints the coordinator's note and logs "Bn capture: ...", which the
#     report lists in capture_checks while the owner's answer still pairs with the event; a received event prints and
#     logs nothing; a report that fails prints "(capture check unavailable)" and the run goes on to its end (exit 0);
#   - lk1-battery-readback.sh's first copy (a copy that is not a record is BLOCKED and not kept);
#   - lk1-battery-start.sh (BAT-1 timed series): usage before any adb call, BLOCKED without a gateway or a capture,
#     "Alarms & reminders" off with the owner's q: exit 4 and nothing sent, and a whole start with a stub adb.
emulate -L zsh
set -u
zmodload zsh/datetime
SRC=${0:A:h}
for c in awk python3; do
  command -v $c > /dev/null || { print "BLOCKED: no $c on PATH"; exit 3; }
done
T=$(mktemp -d "${TMPDIR:-/tmp}/sc-zsh-self-test.XXXXXX")
H=$T/home
L=$H/simist-work/logs
BIN=$T/bin
mkdir -p $L $BIN $T/fast $T/cwd $H/Library/Android/sdk/platform-tools
fails=0
fail() { print -r -- "FAIL: $1"; (( ++fails )); }
# The watchdogs of a capture started in the sandbox (their pids are in the sandbox's own .lt1-capture.pids).
stop_capture() { [[ -f $L/.lt1-capture.pids ]] && kill $(cat $L/.lt1-capture.pids 2>/dev/null) 2>/dev/null; rm -f $L/.lt1-capture.pids; }
cleanup() { stop_capture; rm -rf $T; }
trap cleanup EXIT
# Waits up to $3 s for a line of file $1 matching the extended regex $2.
wait_for() {
  local i
  for (( i = 0; i < $3 * 5; i++ )); do
    grep -qE -- "$2" $1 2>/dev/null && return 0
    sleep 0.2
  done
  return 1
}

cat > $BIN/pkill <<EOF
#!/bin/sh
echo "pkill \$*" >> "$T/pkill.calls"
exit 1
EOF
printf '#!/bin/sh\nexit 0\n' > $BIN/pgrep
cat > $BIN/idevicesyslog <<EOF
#!/bin/sh
n=\$(( \$(cat "$T/relay.n" 2>/dev/null || echo 0) + 1 ))
echo \$n > "$T/relay.n"
echo "[connected:SELFTEST-NOT-A-DEVICE]"
echo "Dec  6 13:01:35.000000 SimCompanion(SimCompanion.debug.dylib)[444] <Notice>: LK1 selftest relay \$n"
echo "Dec  6 13:01:35.100000 bluetoothd[90] <Notice>: LK1 selftest another process \$n"
sleep 1
EOF
printf '#!/bin/sh\nexit 0\n' > $T/fast/sleep
chmod +x $BIN/* $T/fast/sleep
cap() { HOME=$H PATH=$BIN:$PATH zsh "$@" > $T/out 2>&1 < /dev/null; }

# capture-lt1.sh: MINUTES, then the filter's presence, both before anything is stopped.
mkdir -p $T/cap1 && cp $SRC/capture-lt1.sh $T/cap1/
for v in 0 00 1.5 90m -5 abc " 5"; do
  rm -f $T/pkill.calls
  cap $T/cap1/capture-lt1.sh "$v"; rc=$?
  [[ $rc == 2 && $(cat $T/out 2>/dev/null) == "usage: capture-lt1.sh"* && ! -e $T/pkill.calls && ! -e $L/lt1-current ]] ||
    fail "capture-lt1.sh MINUTES '$v': exit $rc: $(cat $T/out)"
done
for v in 1 007 90 default; do
  rm -f $T/pkill.calls
  if [[ $v == default ]]; then cap $T/cap1/capture-lt1.sh; else cap $T/cap1/capture-lt1.sh $v; fi
  rc=$?
  [[ $rc == 3 && $(cat $T/out 2>/dev/null) == "BLOCKED: lt1-ios-filter.awk missing"* && ! -e $T/pkill.calls && ! -e $L/lt1-current ]] ||
    fail "capture-lt1.sh MINUTES $v without the filter: exit $rc: $(cat $T/out)"
done
: > $T/cap1/lt1-ios-filter.awk
cap $T/cap1/capture-lt1.sh 1; rc=$?
[[ $rc == 3 && $(cat $T/out 2>/dev/null) == "BLOCKED: lt1-ios-filter.awk next to capture-lt1.sh is empty"* && ! -e $T/pkill.calls ]] ||
  fail "capture-lt1.sh with an empty filter: exit $rc: $(cat $T/out)"

# lk1-background-start.sh: MINUTES before anything is written (its status log), a valid one reaches the build check.
mkdir -p $T/start && cp $SRC/lk1-background-start.sh $T/start/
for v in 0 1.5 abc -1; do
  rm -f $L/TAG-start-status.log
  cap $T/start/lk1-background-start.sh abc1234 TAG "$v"; rc=$?
  [[ $rc == 2 && $(cat $T/out 2>/dev/null) == *"a whole number of at least 1"* && ! -e $L/TAG-start-status.log ]] ||
    fail "lk1-background-start.sh MINUTES '$v': exit $rc: $(cat $T/out)"
done
cap $T/start/lk1-background-start.sh abc1234 TAG 1; rc=$?
[[ $rc == 3 && $(cat $L/TAG-start-status.log 2>/dev/null) == "build abc1234 missing" ]] ||
  fail "lk1-background-start.sh MINUTES 1: exit $rc: $(cat $T/out)"

# SH1: the filter read at the start keeps working for relays started after the file is gone.
mkdir -p $T/cap2 && cp $SRC/capture-lt1.sh $SRC/lt1-ios-filter.awk $T/cap2/
rm -f $T/relay.n $T/pkill.calls
cap $T/cap2/capture-lt1.sh 1; rc=$?
stamp=$(cat $L/lt1-current 2>/dev/null)
if (( rc != 0 )) || [[ -z $stamp ]]; then
  fail "capture-lt1.sh 1 with the filter: exit $rc: $(cat $T/out)"
else
  log=$L/lt1-ios-$stamp.log
  if ! wait_for $log 'LK1 selftest relay 1$' 10; then
    fail "SH1: the first relay's app line was not captured"
  else
    rm $T/cap2/lt1-ios-filter.awk
    # Two relays on: the next one's awk may have been starting while the file was removed.
    n=$(cat $T/relay.n 2>/dev/null)
    wait_for $log "LK1 selftest relay $(( n + 2 ))\$" 25 ||
      fail "SH1: no app line from a relay started after the filter file was removed (relays started: $(cat $T/relay.n 2>/dev/null))"
    grep -q 'another process' $log && fail "SH1: another process's line was kept"
  fi
fi
stop_capture
sleep 1.5   # the last relay (its stub runs 1 s) ends; nothing of this capture writes after this

# lk1-background-run.sh's capture check (run from another directory, its silence and waits stubbed). The stub adb
# writes the gateway's SYNTH lines of the trigger (and, if asked, the iPhone's receipt) 2 s after the call, so after the
# run's own trigger line; times of the Mac's clock, so not across midnight.
strftime -s now '%H %M %S' $EPOCHSECONDS
now=(${=now})
left=$(( 86400 - now[1] * 3600 - now[2] * 60 - now[3] ))
(( left < 120 )) && sleep $(( left + 2 ))
cat > $T/gw.py <<EOF
import datetime, pathlib
T = pathlib.Path("$T")
logs = T / "home/simist-work/logs"
mode = (T / "adb.mode").read_text().strip()
stamp = (logs / "lt1-current").read_text().strip()
q = datetime.datetime.now() + datetime.timedelta(seconds=2)
def g(dt, text):
    return f"{dt:%m-%d %H:%M:%S}.{dt.microsecond // 1000:03d} I/SCLinkTest( 900): {text}\n"
with open(logs / f"lt1-android-{stamp}.log", "a") as f:
    f.write(g(q, "SYNTH queued seq=1 t=1 session_ms=5000"))
    f.write(g(q + datetime.timedelta(seconds=1), "SYNTH acked seq=1 after_ms=1000"))
if mode == "received":
    r = q + datetime.timedelta(milliseconds=300)
    with open(logs / f"lt1-ios-{stamp}.log", "a") as f:
        f.write(f"Dec {r.day:2d} {r:%H:%M:%S.%f} SimCompanion(SimCompanion.debug.dylib)[444] <Notice>: LK1 SYNTH recv "
                "seq=1 state=READY authenticated=true app=background gw_session_ms=5000\n")
EOF
cat > $H/Library/Android/sdk/platform-tools/adb <<EOF
#!/bin/sh
case "\$1" in
  get-state) echo device ;;
  shell) python3 -I "$T/gw.py" ;;
esac
exit 0
EOF
chmod +x $H/Library/Android/sdk/platform-tools/adb
mkdir -p $T/run && cp $SRC/lk1-background-run.sh $SRC/lk1-background-report.py $T/run/
ASKED="B1 owner: Did a 'Test event' notification show on the iPhone within 15 s? -> ?"
run() {
  print -r -- $1 > $L/lt1-current
  : > $L/lt1-android-$1.log
  : > $L/lt1-ios-$1.log
  print -r -- $2 > $T/adb.mode
  ( cd $T/cwd && HOME=$H PATH=$T/fast:$BIN:$PATH zsh $T/run/lk1-background-run.sh --states B1 --silences 1 \
      --no-restore-trigger > $T/out 2>&1 < /dev/null )
}
run R1 acked; rc=$?
act=$L/lk1-bg-R1.log
if [[ $rc != 0 ]] || ! grep -qF -- "NOTE (coordinator only" $T/out ||
    ! grep -qE "^[0-9:.]{12} B1 capture: the gateway's probe Pong came at [0-9:.]{12} \\(gateway clock\\), acked after 1000 ms" $act; then
  fail "run: an acknowledged event without a receipt gave no note or no 'B1 capture:' line: exit $rc: $(cat $T/out)"
else
  order=$(grep -oE "B1 (trigger after 1 s silence|capture:|owner: Did)" $act | tr '\n' '|')
  [[ $order == "B1 trigger after 1 s silence|B1 capture:|B1 owner: Did|" ]] || fail "run: the note is not between the trigger and the question: $order"
  python3 -I $T/run/lk1-background-report.py $L R1 > $T/report.json 2>&1 || fail "run: the report failed: $(cat $T/report.json 2>/dev/null)"
  python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))["states"][0]
c = s["capture_checks"]
assert len(c) == 1 and " the gateway'"'"'s probe Pong came at " in c[0], c
assert s["events"][0]["owner_saw_notification"] == "?", s["events"]
' $T/report.json 2>/dev/null || fail "run: the report's capture_checks or answer pairing: $(head -c 400 $T/report.json)"
fi
run R2 received; rc=$?
if [[ $rc != 0 ]] || grep -q "NOTE\|unavailable" $T/out || grep -q " capture: " $L/lk1-bg-R2.log ||
    ! grep -qF -- $ASKED $L/lk1-bg-R2.log; then
  fail "run: a received event gave a note or a capture line: exit $rc: $(cat $T/out)"
fi
print 'import sys; sys.exit(1)' > $T/run/lk1-background-report.py
run R3 acked; rc=$?
if [[ $rc != 0 ]] || ! grep -qF -- "   (capture check unavailable)" $T/out || grep -q " capture: " $L/lk1-bg-R3.log ||
    ! grep -qF -- $ASKED $L/lk1-bg-R3.log || [[ $(tail -1 $L/lk1-bg-R3.log) != *" background run end" ]]; then
  fail "run: a failing report did not give '(capture check unavailable)' or ended the run: exit $rc: $(cat $T/out)"
fi

# lk1-battery-readback.sh's first copy (BAT-1 review): `adb exec-out` exits 0 and gives run-as's error in the copy's
# stream. A copy that does not begin with a record ("{") is no history: BLOCKED, exit 3, no R1 file kept. A record is
# kept and the read-back goes on, here to its capture step, which stops BLOCKED (no capture-lt1.sh next to the copy).
# The stub adb (SC_ADB) prints $T/rb/exec-out for exec-out; SC_LOG_DIR is the sandbox's log folder.
mkdir -p $T/rb && cp $SRC/lk1-battery-readback.sh $SRC/lk1-battery-report.py $T/rb/
cat > $T/rb/adb <<EOF
#!/bin/sh
case "\$1" in
  get-state) echo device ;;
  exec-out) cat "$T/rb/exec-out" ;;
esac
exit 0
EOF
chmod +x $T/rb/adb
RB=20261207-120000
R1=$L/battery-gw-$RB-R1.jsonl
readback() { # readback TEXT: exec-out gives TEXT and a newline (an empty TEXT: nothing at all)
  if [[ -n $1 ]]; then print -r -- $1; fi > $T/rb/exec-out
  rm -f $R1 $L/lk1-bat-$RB.log
  ( cd $T/cwd && SC_LOG_DIR=$L SC_ADB=$T/rb/adb PATH=$T/fast:$BIN:$PATH zsh $T/rb/lk1-battery-readback.sh $RB 1 \
      > $T/out 2>&1 < /dev/null )
}
for text in "run-as: package not debuggable: com.example.simcompanion.gateway.dev" \
    "run-as: unknown package: com.example.simcompanion.gateway.dev" \
    "cat: no_backup/sc-synth-history-v1.jsonl: No such file or directory" ""; do
  readback "$text"; rc=$?
  [[ $rc == 3 && -z $(ls $R1 2>/dev/null) ]] && grep -qF "BLOCKED: no gateway history on" $T/out &&
    grep -qF "copy battery-gw-$RB-R1.jsonl: no history" $L/lk1-bat-$RB.log ||
    fail "readback: a copy without a record ($text) is not BLOCKED or is kept: exit $rc: $(cat $T/out)"
done
rec='{"v":1,"i":0,"k":"proc","t":1,"up":1,"w":1,"why":"first","vc":1,"boot_w":0}'
readback $rec; rc=$?
if [[ $rc != 3 || $(cat $R1 2>/dev/null) != $rec ]] || grep -qF "BLOCKED" $T/out ||
    ! grep -qF "copy battery-gw-$RB-R1.jsonl bytes=$(( ${#rec} + 1 ))" $L/lk1-bat-$RB.log ||
    ! grep -qF "readback capture did not start" $L/lk1-bat-$RB.log; then
  fail "readback: a copy with a record is not kept or the read-back stopped at it: exit $rc: $(cat $T/out)"
fi

# lk1-battery-start.sh (BAT-1 timed series, D26): usage before anything else; BLOCKED without a gateway or a running
# capture; "Alarms & reminders" off and the owner stopping: exit 4 with nothing sent (no am start); and a whole start:
# the iPhone's new history, the start bracket's counts, the arm with the plan quoted for the phone's shell, the planned
# times and "unplugged". Its own sandbox log folder ($L2) with a capture "running" (this shell's pid), a stub adb that
# records its calls and answers from files, and a stub sleep that adds the iPhone's `LK1 HIST new` line (the script
# sleeps only while it waits).
mkdir -p $T/bs $T/bsfast
L2=$T/bslogs
cp $SRC/lk1-battery-start.sh $T/bs/
cat > $T/bs/adb <<EOF
#!/bin/sh
echo "adb \$*" >> "$T/bs/calls"
GW="$L2/lt1-android-\$(cat "$L2/lt1-current").log"
IOS="$L2/lt1-ios-\$(cat "$L2/lt1-current").log"
case "\$1" in
  get-state) [ -f "$T/bs/nogw" ] && exit 1; echo device ;;
  logcat)
    case "\$2" in
      -g) echo "main: ring buffer is 16 MiB (2 MiB consumed), max entry is 5120 B" ;;
      *) grep -q "sc_synthetic_series" "$T/bs/calls" && echo "12-07 10:00:01.000 I/SCLinkTest( 1): SYNTH series armed id=3 events=4 first_in_ms=120000 exact=yes" ;;
    esac ;;
  shell)
    case "\$2" in
      appops) cat "$T/bs/appops" ;;
      settings) echo 0 ;;
      dumpsys) [ "\$3" = battery ] && echo "  level: 91" || echo IDLE ;;
      date) echo "12-07 10:00:00.000" ;;
      am)
        case "\$*" in
          *sc_synthetic_event*)
            for s in 1 2 3 4 5; do
              echo "12-07 10:00:00.100 I/SCLinkTest( 1): SYNTH queued seq=\$s t=5000 session_ms=1200" >> "\$GW"
              echo "12-07 10:00:00.200 I/SCLinkTest( 1): SYNTH acked seq=\$s after_ms=80" >> "\$GW"
              echo "Dec  7 10:00:00.300000 SimCompanion[1] <Notice>: LK1 SYNTH recv seq=\$s state=READY authenticated=true app=front gw_session_ms=1200" >> "\$IOS"
              echo "Dec  7 10:00:00.400000 SimCompanion[1] <Notice>: LK1 SYNTH notification posted seq=\$s ok=true" >> "\$IOS"
            done ;;
        esac ;;
    esac ;;
esac
exit 0
EOF
cat > $T/bsfast/sleep <<EOF
#!/bin/sh
echo "Dec  7 10:00:00.000000 SimCompanion[1] <Notice>: LK1 HIST new prev=4" >> "$L2/lt1-ios-\$(cat "$L2/lt1-current").log"
exit 0
EOF
chmod +x $T/bs/adb $T/bsfast/sleep
BS=20261207-090000
start_run() { # start_run INPUT ARGS...: the start script in the sandbox, INPUT on its stdin
  local input=$1; shift
  rm -rf $L2 $T/bs/calls; mkdir -p $L2
  print -r -- $BS > $L2/lt1-current
  print -r -- $$ > $L2/.lt1-capture.pids
  print -r -- "12-07 09:59:00.000 I/SCLinkTest( 1): LK1 READY v1.2 send_limit=16384 B authenticated session=1" > $L2/lt1-android-$BS.log
  print -r -- "12-07 09:59:00.001 I/SCLinkTest( 1): LK1 state READY" >> $L2/lt1-android-$BS.log
  : > $L2/lt1-ios-$BS.log
  ( cd $T/cwd && print -rn -- $input | SC_LOG_DIR=$L2 SC_ADB=$T/bs/adb PATH=$T/bsfast:$BIN:$PATH \
      zsh $T/bs/lk1-battery-start.sh "$@" > $T/out 2>&1 )
}
print "SCHEDULE_EXACT_ALARM: allow" > $T/bs/appops
for args in "" "BAT1 settle=900;rm" "BAT1 settle=900;gaps=60,x" "BAT1 'settle=900'" "a\ b default" "BAT1 default extra"; do
  start_run "" ${(z)args}; rc=$?
  [[ $rc == 2 && ! -f $T/bs/calls ]] || fail "start: usage ($args) is not exit 2 before any adb call: exit $rc: $(cat $T/out)"
done
touch $T/bs/nogw
start_run "" BAT1 default; rc=$?
[[ $rc == 3 ]] && grep -qF "BLOCKED: no gateway on adb" $T/out || fail "start: no gateway is not BLOCKED: exit $rc: $(cat $T/out)"
rm -f $T/bs/nogw
start_run "" BAT1 default; rm -f $L2/lt1-current; rc=0
( cd $T/cwd && SC_LOG_DIR=$L2 SC_ADB=$T/bs/adb PATH=$T/bsfast:$BIN:$PATH zsh $T/bs/lk1-battery-start.sh BAT1 > $T/out 2>&1 < /dev/null )
rc=$?
[[ $rc == 3 ]] && grep -qF "BLOCKED: no capture running" $T/out || fail "start: no capture is not BLOCKED: exit $rc: $(cat $T/out)"
print "SCHEDULE_EXACT_ALARM: default; rejectTime=+1h" > $T/bs/appops
start_run $'q\n' BAT1 default; rc=$?
if [[ $rc != 4 ]] || grep -q " am " $T/bs/calls || ! grep -qF "check Alarms & reminders: not allowed" $L2/lk1-bat-$BS.log ||
    ! grep -qF "owner stopped the start" $L2/lk1-bat-$BS.log; then
  fail "start: exact alarms off and the owner's q is not exit 4 with nothing sent: exit $rc: $(cat $T/out)"
fi
print "SCHEDULE_EXACT_ALARM: allow" > $T/bs/appops
start_run $'\ny\n\n' BAT1 d0; rc=$?
if [[ $rc != 0 ]] || ! grep -qF -- "--es sc_synthetic_series 'settle=120;gaps=60,120,300'" $T/bs/calls ||
    ! grep -qF "start bracket: queued=5 acked=5 recv=5 posted=5 of 5" $L2/lk1-bat-$BS.log ||
    ! grep -qF "owner bracket: y" $L2/lk1-bat-$BS.log || ! grep -qF "iPhone history new" $L2/lk1-bat-$BS.log ||
    ! grep -qF "gateway: SYNTH series armed id=3 events=4 first_in_ms=120000 exact=yes" $L2/lk1-bat-$BS.log ||
    ! grep -qF "event 4 seq 3004 at about" $T/out || ! grep -qE "^[0-9-]{10} [0-9:.]{12} unplugged$" $L2/lk1-bat-$BS.log ||
    ! grep -qE "^[0-9-]{10} [0-9:.]{12} plan: 4 events, the last at about [0-9]{2}:[0-9]{2}; do not touch before" $L2/lk1-bat-$BS.log; then
  fail "start: a whole start did not arm, log its steps or print the plan: exit $rc: $(cat $T/out)"
fi

if (( fails )); then print "zsh self-test: $fails check(s) failed"; exit 1; fi
print "zsh self-test: OK (MINUTES of capture-lt1.sh and lk1-background-start.sh; the filter missing or empty stops the" \
  "capture BLOCKED before any pkill; the filter read once at the start serves relays started after the file is gone" \
  "(SH1); lk1-background-run.sh's capture check from another directory: the note and 'Bn capture:' line the report" \
  "lists, nothing for a received event, '(capture check unavailable)' with the run going on; lk1-battery-readback.sh's" \
  "first copy: run-as errors or nothing BLOCKED (exit 3) and not kept, a record kept; lk1-battery-start.sh: usage" \
  "(exit 2) before any adb call, BLOCKED without a gateway or a capture, exact alarms off and the owner's q exit 4 with" \
  "nothing sent, a whole start armed with the plan quoted, its steps logged and the plan printed; synthetic lines only)"
