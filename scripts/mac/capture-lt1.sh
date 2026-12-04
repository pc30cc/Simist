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
# again, and the reports drop identical lines.
#
# The iPhone relay is watched: on 2026-12-04 a long-running `idevicesyslog -p SimCompanion` kept
# running but delivered nothing for 25 minutes. The relay now runs unfiltered into awk, which
# writes only our lines and refreshes a heartbeat; when the heartbeat is older than 30 s the relay
# is restarted and the restart is noted in lt1-ios-$STAMP.status. The Android side is a plain
# logcat stream, restarted the same way if adb exits.
MIN=${1:-90}
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
STAMP=$(date +%Y%m%d-%H%M%S)
IOS_LOG=$OUT/lt1-ios-$STAMP.log
STATUS=$OUT/lt1-ios-$STAMP.status
HB=$OUT/.lt1-ios-heartbeat
PIDS=$OUT/.lt1-capture.pids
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
  while (( SECONDS < END )); do
    since=$(grep -o '^[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]\.[0-9]*' $ALOG 2>/dev/null | tail -1)
    if [[ -n $since ]]; then
      $ADB logcat -v time -T "$since" -s SCLinkTest:I >> $ALOG 2>&1 &
    else
      $ADB logcat -v time -s SCLinkTest:I >> $ALOG 2>&1 &
    fi
    LC=$!
    while (( SECONDS < END )) && kill -0 $LC 2>/dev/null; do sleep 5; done
    kill $LC 2>/dev/null
    (( SECONDS < END )) && { note "android logcat ended, restarting"; sleep 2; }
  done
) &
WD_ANDROID=$!

(
  # iPhone watchdog
  END=$((SECONDS + MIN * 60))
  while (( SECONDS < END )); do
    date +%s > $HB
    idevicesyslog --no-colors -x 2>/dev/null | awk -v out="$IOS_LOG" -v hb="$HB" '
      / SimCompanion\(SimCompanion[.)]/ && /<Notice>: (LT1|LK1|DIAG1) / { print >> out; fflush(out) }
      NR % 500 == 0 { system("date +%s > " hb) }' &
    while (( SECONDS < END )); do
      sleep 10
      # awk rewrites the heartbeat with `date > $HB`, so a read can land between the truncation
      # and the write and get an empty string. An empty read means awk is writing it right now
      # (the relay is alive), so it counts as fresh. Never put an unchecked string in $(( )):
      # in zsh a bad math expression ends this whole watchdog subshell (seen 2026-12-04 13:21,
      # capture 20261204-131947: the relay kept running but nothing watched it any more).
      hb=$(cat $HB 2>/dev/null)
      [[ $hb == <-> ]] || hb=$(date +%s)
      age=$(( $(date +%s) - hb ))
      if (( age > 30 )); then note "iPhone relay silent for ${age} s, restarting"; break; fi
    done
    pkill -f "idevicesyslog --no-colors -x$" 2>/dev/null
    sleep 1
  done
  note "capture window ended"
) &
WD_IOS=$!
echo "$WD_ANDROID $WD_IOS" > $PIDS

echo "$STAMP" > $OUT/lt1-current
note "started for $MIN min"
echo "capturing to lt1-*-$STAMP.log for $MIN min (status: lt1-ios-$STAMP.status)"
