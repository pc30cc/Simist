#!/bin/zsh
# Capture LT1/LK1 link-test and DIAG1 diagnostics lines from both phones for at most $1 minutes
# (default 90). Android: logcat tag SCLinkTest only. iPhone: lines of the SimCompanion process
# that contain "LT1 ", "LK1 " or "DIAG1 " only; everything else (other processes, framework logs, and the
# relay's own header, which names the device) is dropped before anything is written.
#
# The first logcat prints the phone's whole log buffer (older runs too; the reports cut cases by time). A restarted
# logcat must not do that again: on 2026-12-04 (capture 20261204-163527) the stream ended mid-run, the restart
# replayed the buffer into the same file and the gateway's lines of the run were counted twice. A restart now asks
# only for lines since the last captured line's time (`-T`, the phone's own clock); the one line at that time comes
# again, and the reports drop identical lines. After a reboot of the gateway its buffer holds only lines of the new
# boot, so the restart then takes the whole buffer (no `-T`): nothing of the old boot can come twice, and no line of
# the new boot is skipped if the phone's clock started behind the last captured line.
#
# The gateway is watched every 5 s with `adb get-state` and its /proc/uptime (whole seconds only; never the boot id,
# the serial or any other identifier): on 2026-12-05 (capture 20261205-125741, state B10) the logcat restarted during
# the gateway's reboot stayed alive on "waiting for device" and delivered nothing (saved by hand). Now a gateway that
# leaves adb stops the logcat, none is started while it is away, and when it is back (and, after a reboot, has
# sys.boot_completed=1, waited for at most 120 s) a new logcat starts; uptime going backwards is a reboot even if the
# gateway was never seen away. Every 30 s the newest SCLinkTest line on the gateway (`adb shell logcat -d -t`) is
# compared with the newest captured one: a stream that stays alive but falls behind is restarted. That check goes
# through `adb shell`, which fails at once when no gateway is on adb; `adb logcat` itself would wait for one ("- waiting
# for device -", the hang above) and block the watchdog if the gateway left adb (a reboot, a cable pulled) between
# `get-state` and the check. Notes go to lt1-ios-$STAMP.status.
#
# The iPhone relay is watched: on 2026-12-04 a long-running `idevicesyslog -p SimCompanion` kept
# running but delivered nothing for 25 minutes. The relay now runs unfiltered into awk, which
# writes only our lines and refreshes a heartbeat; when the heartbeat is older than 30 s the relay
# is restarted and the restart is noted in lt1-ios-$STAMP.status. On 2026-12-05 (B9, iPhone restart) the relay ended
# with the iPhone's power-off and the heartbeat check alone noticed it only 30-40 s later, again and again while the
# iPhone booted, so its lines up to 14:44:23 were lost (the relay has no history). The relay process is now checked
# every second: an ended relay is started again after 2 s, as long as no iPhone answers, with one note when it ends and
# one when it delivers again (not one per try). The heartbeat is refreshed at the first line and every 100 lines.
# A relay that attaches to an iPhone that answers prints its first line at once (the iPhone's log never pauses). One
# started while the iPhone is back on USB but not yet unlocked since its boot cannot start the log service, stays alive
# and prints nothing, and does not try again by itself (libimobiledevice, from its source; not seen on a device): the
# 30 s rule alone would leave up to about 33 s after the first unlock uncaptured, the window of finding F5 (process
# start, early BLE lines, the CONNECTING timeout). So a new relay that has printed nothing after FIRST_LINE (4) s is
# restarted 1 s later: once the iPhone is unlocked, at most about 6 s are lost. The 30 s rule stays for a relay that
# has delivered. Neither restart adds a note while the relay is already noted as down.
MIN=${1:-90}
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
STAMP=$(date +%Y%m%d-%H%M%S)
IOS_LOG=$OUT/lt1-ios-$STAMP.log
STATUS=$OUT/lt1-ios-$STAMP.status
HB=$OUT/.lt1-ios-heartbeat
PIDS=$OUT/.lt1-capture.pids
zmodload zsh/datetime   # EPOCHSECONDS: the watchdogs' clock without a `date` per second
# Relay line format (checked 2026-12-04): "Mon DD HH:MM:SS.ffffff process(image)[pid] <Level>: text";
# no field carries the device name.
# Only the app's own image (SimCompanion or SimCompanion.debug.dylib) at Notice level, with the
# message starting with a tag, is kept: framework debug lines that merely contain a tag (seen
# 2026-12-04: CoreFoundation string-table lookups ending in "LK1 session") are dropped.

# Stop an earlier capture: its watchdog loops first, then its streams.
[[ -f $PIDS ]] && kill $(cat $PIDS) 2>/dev/null
pkill -f "logcat -v time.*-s SCLinkTest" 2>/dev/null
pkill -f "idevicesyslog --no-colors" 2>/dev/null
sleep 1
: > $IOS_LOG
: > $STATUS

note() { print -r -- "$(date '+%b %e %H:%M:%S') capture: $1" >> $STATUS; }

(
  # Android watchdog
  END=$((SECONDS + MIN * 60))
  ALOG=$OUT/lt1-android-$STAMP.log
  LC=""        # pid of the running logcat; empty while none runs
  UP=""        # the gateway's last uptime in whole seconds (checked to be a number before any use)
  AWAY=""      # set while the gateway is not on adb
  STARTED=""   # set once the first logcat ran
  n=0
  TIME_RX='^[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]\.[0-9]*'
  last_time() { grep -o "$TIME_RX" $ALOG 2>/dev/null | tail -1; }
  gw_uptime() {
    local u
    u=$($ADB shell cat /proc/uptime 2>/dev/null)
    u=${u%%[. ]*}
    [[ $u == <-> ]] && print -r -- $u
  }
  # $1 = whole: the whole buffer (the first start, or after a reboot); otherwise lines since the last captured one.
  start_logcat() {
    local since
    since=$(last_time)
    if [[ ${1:-} != whole && -n $since ]]; then
      $ADB logcat -v time -T "$since" -s SCLinkTest:I >> $ALOG 2>&1 &
    else
      $ADB logcat -v time -s SCLinkTest:I >> $ALOG 2>&1 &
    fi
    LC=$!
  }
  stop_logcat() { [[ -n $LC ]] && kill $LC 2>/dev/null; LC=""; }
  wait_boot() {
    local i
    for i in {1..60}; do
      [[ $($ADB shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') == 1 ]] && return 0
      (( SECONDS < END )) || return 1
      sleep 2
    done
    return 1
  }
  # The gateway logged SCLinkTest lines newer than the newest captured one: the stream is stuck. Checked twice, 3 s
  # apart, so a line still on its way into the file does not count. Only times are compared; no line is kept.
  logcat_behind() {
    local have dev
    have=$(last_time)
    [[ -n $have ]] || return 1
    # One argument for the gateway's shell, the time quoted there ($have holds digits, '-', ' ', ':' and '.' only).
    dev=$($ADB shell "logcat -d -v time -t '$have' -s SCLinkTest:I" 2>/dev/null | grep -o "$TIME_RX" | tail -1)
    [[ -n $dev && $dev > $have ]] || return 1
    sleep 3
    have=$(last_time)
    [[ $dev > $have ]]
  }
  while (( SECONDS < END )); do
    if [[ $($ADB get-state 2>/dev/null) != device ]]; then
      if [[ -z $AWAY ]]; then
        AWAY=$SECONDS
        stop_logcat
        note "android: gateway not on adb (rebooting, unplugged or not yet connected), no logcat until it is back"
      fi
      sleep 5
      continue
    fi
    up=$(gw_uptime)
    rebooted=""
    if [[ -n $up && -n $UP ]] && (( up < UP )); then rebooted=1; fi
    [[ -n $up ]] && UP=$up
    if [[ -z $STARTED ]]; then
      start_logcat whole
      STARTED=1
      [[ -n $AWAY ]] && note "android: gateway on adb, logcat started"
      AWAY=""
    elif [[ -n $AWAY || -n $rebooted ]]; then
      stop_logcat
      wait_boot || note "android: gateway on adb but sys.boot_completed not 1 after 120 s; starting the logcat anyway"
      if [[ -n $rebooted ]]; then
        start_logcat whole
        note "android: gateway rebooted or offline, logcat restarted (rebooted: its whole buffer, which holds only the new boot)"
      else
        start_logcat
        note "android: gateway rebooted or offline, logcat restarted (back on adb: lines since the last captured one)"
      fi
      AWAY=""
    elif [[ -z $LC ]] || ! kill -0 $LC 2>/dev/null; then
      note "android logcat ended, restarting"
      start_logcat
    elif (( ++n % 6 == 0 )) && logcat_behind; then
      stop_logcat
      note "android: logcat delivered nothing new while the gateway logged newer lines, logcat restarted"
      start_logcat
    fi
    sleep 5
  done
  stop_logcat
) &
WD_ANDROID=$!

(
  # iPhone watchdog
  END=$((SECONDS + MIN * 60))
  DOWN=""   # SECONDS when the relay was found ended or silent; empty while it delivers (one note each way)
  FIRST_LINE=4   # seconds a new relay may take to print its first line (see above)
  while (( SECONDS < END )); do
    S=$EPOCHSECONDS
    print -r -- $(( S - 1 )) > $HB   # older than any line of this relay: a heartbeat >= S means it delivered
    idevicesyslog --no-colors -x 2>/dev/null | awk -v out="$IOS_LOG" -v hb="$HB" '
      / SimCompanion\(SimCompanion[.)]/ && /<Notice>: (LT1|LK1|DIAG1) / { print >> out; fflush(out) }
      NR % 100 == 1 { system("date +%s > " hb) }' &
    RELAY=$!   # awk, the pipeline's last process: it ends when the relay ends (-x: also when the iPhone goes away)
    why=""
    while (( SECONDS < END )); do
      sleep 1
      # awk rewrites the heartbeat with `date > $HB`, so a read can land between the truncation
      # and the write and get an empty string. An empty read means awk is writing it right now
      # (the relay is alive), so it counts as fresh. Never put an unchecked string in $(( )):
      # in zsh a bad math expression ends this whole watchdog subshell (seen 2026-12-04 13:21,
      # capture 20261204-131947: the relay kept running but nothing watched it any more).
      hb=$(cat $HB 2>/dev/null)
      [[ $hb == <-> ]] || hb=$EPOCHSECONDS
      if [[ -n $DOWN ]] && (( hb >= S )); then
        note "iPhone relay back after $(( SECONDS - DOWN )) s (lines of that gap are not recoverable)"
        DOWN=""
      fi
      if ! kill -0 $RELAY 2>/dev/null; then why=ended; break; fi
      # Alive but nothing since it started (the heartbeat is still S-1): an iPhone not unlocked since its boot.
      if (( hb < S && EPOCHSECONDS - S >= FIRST_LINE )); then why=mute; break; fi
      age=$(( EPOCHSECONDS - hb ))
      if (( age > 30 )); then why=silent; break; fi
    done
    pkill -f "idevicesyslog --no-colors -x$" 2>/dev/null
    if [[ -n $why && -z $DOWN ]]; then
      DOWN=$SECONDS
      case $why in
        silent) note "iPhone relay silent for ${age} s, restarting" ;;
        mute) note "iPhone relay printed nothing in its first $FIRST_LINE s (iPhone not yet unlocked since its boot, or not answering); restarting it until it delivers" ;;
        *) note "iPhone relay ended (iPhone off, restarting or unplugged, or the relay quit); starting it again 2 s after each end, and again when it prints nothing in its first $FIRST_LINE s, until it delivers" ;;
      esac
    fi
    # A mute relay was alive for FIRST_LINE s already: no quick loop, start the next one sooner.
    (( SECONDS < END )) && sleep $([[ $why == mute ]] && print 1 || print 2)
  done
  note "capture window ended"
) &
WD_IOS=$!
echo "$WD_ANDROID $WD_IOS" > $PIDS

echo "$STAMP" > $OUT/lt1-current
note "started for $MIN min"
echo "capturing to lt1-*-$STAMP.log for $MIN min (status: lt1-ios-$STAMP.status)"
