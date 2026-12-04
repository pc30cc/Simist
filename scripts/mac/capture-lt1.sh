#!/bin/zsh
# Capture LT1 link-test and DIAG1 diagnostics lines from both phones for at most $1 minutes
# (default 90). Android: logcat tag SCLinkTest only. iPhone: lines from the SimCompanion process
# that contain "LT1 " or "DIAG1 " only; everything else (other processes, framework logs, and the
# relay's own header, which names the device) is dropped by the filters.
MIN=${1:-90}
OUT=~/simist-work/logs
ADB=~/Library/Android/sdk/platform-tools/adb
STAMP=$(date +%Y%m%d-%H%M%S)
pkill -f "logcat -v time -s SCLinkTest" 2>/dev/null
pkill -f "idevicesyslog --no-colors" 2>/dev/null
$ADB logcat -v time -s SCLinkTest:I > $OUT/lt1-android-$STAMP.log 2>&1 &
A=$!
idevicesyslog --no-colors -p SimCompanion 2>/dev/null | grep -E --line-buffered "(LT1|DIAG1) " > $OUT/lt1-ios-$STAMP.log &
echo "$STAMP" > $OUT/lt1-current
( sleep $((MIN*60)); kill $A 2>/dev/null; pkill -f "idevicesyslog --no-colors -p SimCompanion" 2>/dev/null ) &
echo "capturing to lt1-*-$STAMP.log for $MIN min"
