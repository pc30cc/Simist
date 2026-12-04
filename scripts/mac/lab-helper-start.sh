#!/usr/bin/env bash
# LAB-001: start the shell-uid call-audio helper on the owner's USB-connected test phone (ADR-0006 R9, D04).
# Mac/host script — NOT run by this workstream; the coordinator runs it with the owner (D15).
#
# It ONLY does this: over an existing USB adb connection, push nothing (the helper classes are already inside the
# installed `.lab` APK), mint a one-shot token, resolve the lab app's uid, and start the helper as the shell uid with
#   adb shell CLASSPATH=<lab apk> app_process / com.example.simcompanion.lab.helper.HelperMain serve <port> <token> <uid>
# then print the helper's state.
#
# It NEVER turns debugging on, never uses `adb tcpip`/Wireless-debugging/self-ADB, never pairs with adbd, never
# changes any setting (LAB-001 "Forbidden"; docs/product/2tell-old-comparison.md section 3). If the only adb transport
# is a network/emulator one (no USB device), it refuses.
#
# Exit codes (CLAUDE.md): 0 ok, 1 fail, 2 usage, 3 BLOCKED (no adb / no USB device), 4 needs owner.
set -u

APPID="${LAB_APP_ID:-com.example.simcompanion.gateway.dev.lab}"
PORT="${LAB_PORT:-$(( 47000 + RANDOM % 2000 ))}"
HELPER_CLASS="com.example.simcompanion.lab.helper.HelperMain"

command -v adb >/dev/null 2>&1 || { echo "BLOCKED: adb not on PATH."; exit 3; }

# Require exactly one USB device. adb marks USB transports with 'usb:'; network/emulator ones do not.
mapfile -t USB < <(adb devices -l 2>/dev/null | awk '/\tdevice / || / device /{print}' | grep -E 'usb:' || true)
if [ "${#USB[@]}" -eq 0 ]; then
  echo "BLOCKED: no USB-connected device. This script refuses Wireless debugging / network adb by design (LAB-001)."
  echo "Connect the test phone by cable, with USB debugging enabled by the owner on the phone (never scripted)."
  exit 3
fi
if [ "${#USB[@]}" -gt 1 ]; then
  echo "usage: more than one USB device; set ANDROID_SERIAL to choose one."
  exit 2
fi
SERIAL="$(printf '%s\n' "${USB[0]}" | awk '{print $1}')"
ADB=(adb -s "$SERIAL")

# The lab APK path and the app's uid, read from the phone (the APK must already be installed by the owner).
APK="$(${ADB[@]} shell pm path "$APPID" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -n1)"
if [ -z "$APK" ]; then
  echo "needs owner: the lab app ($APPID) is not installed on $SERIAL. Install the lab debug APK first."
  exit 4
fi
UID_LINE="$(${ADB[@]} shell dumpsys package "$APPID" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'userId=[0-9]+')"
APP_UID="${UID_LINE#userId=}"
if [ -z "$APP_UID" ]; then echo "fail: could not resolve the lab app's uid."; exit 1; fi

TOKEN="$(head -c 16 /dev/urandom | xxd -p | tr -d '\n')"
echo "lab helper: app=$APPID uid=$APP_UID apk=$APK port=$PORT (token minted, not shown in logs)"

# Stop an older helper, then start detached. The class name is spelled through a shell variable so pkill never
# matches this launching shell. No setting is changed; the helper binds 127.0.0.1 only.
${ADB[@]} shell "pkill -f 'com[.]example[.]simcompanion[.]lab[.]helper[.]HelperMain serve' 2>/dev/null; sleep 0.3; \
  (M=HelperMain; setsid sh -c \"CLASSPATH=$APK exec app_process / com.example.simcompanion.lab.helper.\$M serve $PORT $TOKEN $APP_UID\" \
   </dev/null >/data/local/tmp/sim-lab-helper.log 2>&1 &); sleep 1; echo launched" >/dev/null 2>&1

sleep 1
echo "--- helper probe (read-only, H2) ---"
${ADB[@]} shell "CLASSPATH=$APK app_process / $HELPER_CLASS probe" 2>&1 | sed 's/^/  /' || true

# Hand the port/token to the lab app for its own connect, as intent extras (debug build).
echo
echo "To drive from the lab app on the phone:"
echo "  ${ADB[*]} shell am start -n $APPID/com.example.simcompanion.gateway.lab.LabActivity --ei sc_lab_port $PORT --es sc_lab_token $TOKEN"
echo
echo "PORT=$PORT"
echo "TOKEN=$TOKEN"
exit 0
