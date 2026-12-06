# The iPhone relay's filter for capture-lt1.sh (keep this file next to it: capture-lt1.sh stops BLOCKED without it).
#   idevicesyslog --no-colors -x | awk -v out=IOS_LOG -v hb=HEARTBEAT -v cnt=COUNTS -f lt1-ios-filter.awk
# (capture-lt1.sh reads this file once at its start and passes its text instead of -f, so a change to it takes effect
# with the next capture, not with a relay restart.)
# Relay line format (libimobiledevice 1.4.0, os_trace_relay): "Mon DD HH:MM:SS.ffffff process(image)[pid] <Level>: text",
# so $3 is the time, $4 the process, $5 the level and $6 the message's first word. The image is left out when its name
# equals the process name: the main binary logs as "SimCompanion[pid]", the debug build's code as
# "SimCompanion(SimCompanion.debug.dylib)[pid]"; "SimCompanion(SimCompanion)[pid]" (other versions, the reports'
# fixtures) is kept too. No field carries the device name.
#
# Writes to out only the app's own lines at Notice level whose message starts with a tag (LT1, LK1, DIAG1): another
# image in the app's process (framework lines that merely contain a tag, e.g. CoreFoundation string-table lookups
# ending in "LK1 session", seen 2026-12-04), another level, another process and the relay's own "[connected:...]" and
# "[disconnected:...]" lines (they carry the device's UDID) never match and are dropped.
#
# Writes to cnt one line per minute of the iPhone's clock: "HH:MM total=N app=N kept=N" (every relay line, the app
# process's lines of any image or level, the lines kept), and the last minute with "(relay ended)" when the relay ends.
# Counts only, never a line's text. A line without a time in $3 (a continuation line of a multi-line message, the
# relay's own lines) counts in the current minute and never starts one; lines before the first timed line count in
# the first minute. A line that comes late can open its minute again, so the counts are approximate: a diagnostic
# (EV-B04-BG-3 F13: single app lines were missing from the capture while the heartbeat stayed fresh).
#
# Refreshes the heartbeat hb at the first line and every 100 lines of any process (whole-stream stalls; the watchdog
# restarts the relay after 30 s without one). No strftime or systime: macOS awk has neither.
$3 ~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]\./ && substr($3, 1, 5) != min {
  if (min != "") { printf "%s total=%d app=%d kept=%d\n", min, tot, app, kept >> cnt; fflush(cnt); tot = app = kept = 0 }
  min = substr($3, 1, 5)
}
{ tot++ }
$4 ~ /^SimCompanion[([]/ { app++ }
$4 ~ /^SimCompanion(\(SimCompanion(\.debug\.dylib)?\))?\[[0-9]+\]$/ && $5 == "<Notice>:" && $6 ~ /^(LT1|LK1|DIAG1)$/ { print >> out; fflush(out); kept++ }
NR % 100 == 1 { system("date +%s > " hb) }
END { if (min != "" || tot) { printf "%s total=%d app=%d kept=%d (relay ended)\n", (min == "" ? "--:--" : min), tot, app, kept >> cnt; fflush(cnt) } }
