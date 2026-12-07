#!/usr/bin/env bash
# Usage: scripts/ci/ios-ui-screenshots.sh [OUT_DIR]   (default build/ui-screenshots)
#
# LOCAL MAC TOOL ONLY: CI takes no UI screenshots (owner decision D28, 2026-12-07; docs/CI.md "No UI screenshots in
# CI"), and nothing in CI calls this script; the U12 workflow that once did was removed before the branch was merged.
#
# D17 step U12 (owner decision D21; docs/product/D17-UI-PLAN.md): an optional design-review set a person makes on
# their own Mac for the owner and the native reviewers. iOS simulator screenshots of the product shell's sample
# phone only (`-sc_ui product -sc_ui_demo YES`: made-up data, no command path, the sample banner on every screen), in
# the seven languages (en, ar, zh-Hans, id, fa, tr, ur; ar, fa and ur right to left), each at the default text size and
# at the largest accessibility text size (AX5, UIPreferredContentSizeCategoryName). The live mode is never opened here.
# The simulator has no Bluetooth link, no Android phone and no SIM: these pictures are review material, never evidence
# of function and never DEVICE_VERIFIED. The non-English text in them is a draft that NEEDS NATIVE REVIEW, except
# Persian, which the owner accepted as is on 2026-12-07 (D28) and checks in use (docs/l10n/REVIEW.md).
#
# Needs macOS with Xcode and the Debug simulator app built by `scripts/build-ios.sh simulator debug`
# (build/ios/DerivedData/Build/Products/Debug-iphonesimulator/SimCompanion.app; the shell's entry is DEBUG only). On
# other hosts, or without that app, exits 3 (BLOCKED), never "success".
#
# What it does: creates its own iPhone simulator (the newest iOS runtime installed, a standard iPhone model), boots it,
# fixes the status bar time, installs the app, then for each language and text size launches the app fresh with
# `-AppleLanguages (xx) -AppleLocale xx_YY`, waits SHOT_WAIT seconds (default 8), checks the app process is still
# running and saves `simctl io screenshot` as OUT_DIR/<lang>-<size>.png. Writes OUT_DIR/MANIFEST.txt (commit,
# toolchain, simulator, files with sha256). The simulator it created is deleted at the end; no other simulator is
# touched. Nothing is uploaded: OUT_DIR stays on the Mac (build/ is not tracked).
source "$(dirname "$0")/../lib.sh"
[[ $# -le 1 ]] || { say "usage: $0 [OUT_DIR]"; exit "$EXIT_USAGE"; }
OUT_ARG="${1:-$ROOT/build/ui-screenshots}"
SHOT_WAIT="${SHOT_WAIT:-8}"

[[ "$(uname -s)" == "Darwin" ]] || blocked "iOS simulator screenshots require macOS with Xcode (host is $(uname -s))"
command -v xcrun >/dev/null || blocked "xcrun not found"
APP="$ROOT/build/ios/DerivedData/Build/Products/Debug-iphonesimulator/SimCompanion.app"
[[ -f "$APP/Info.plist" ]] || blocked "no Debug simulator app at $APP: run scripts/build-ios.sh simulator debug first"
BID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")

# language | AppleLocale (ar: Modern Standard Arabic as read in Egypt; zh-Hans: Simplified Chinese)
LANGS=("en|en_US" "ar|ar_EG" "zh-Hans|zh_CN" "id|id_ID" "fa|fa_IR" "tr|tr_TR" "ur|ur_PK")
# size | UIPreferredContentSizeCategoryName | simctl ui content_size (the device setting, set as well where it works)
SIZES=("default|UICTContentSizeCategoryL|large" "ax5|UICTContentSizeCategoryAccessibilityXXXL|accessibility-extra-extra-extra-large")

# The newest installed iOS runtime and a standard iPhone model of it ("iPhone <n>" first, else any iPhone).
pick=$(xcrun simctl list devices available --json | python3 -I -c '
import json, re, sys
devices = json.load(sys.stdin)["devices"]
def version(key):
    m = re.search(r"iOS-(\d+)-(\d+)", key)
    return (int(m.group(1)), int(m.group(2))) if m else None
runtimes = sorted((k for k in devices if version(k) and any(d["name"].startswith("iPhone") for d in devices[k])),
                  key=version, reverse=True)
if not runtimes:
    sys.exit("no available iOS runtime with an iPhone simulator")
phones = [d for d in devices[runtimes[0]] if d["name"].startswith("iPhone")]
def rank(d):
    m = re.fullmatch(r"iPhone (\d+)", d["name"])
    return (0, -int(m.group(1))) if m else (1, 0)
phone = sorted(phones, key=rank)[0]
print(runtimes[0], phone.get("deviceTypeIdentifier", phone["name"]), phone["name"], sep="|")
') || blocked "no iPhone simulator available"
IFS='|' read -r runtime dtype dname <<<"$pick"

udid=$(xcrun simctl create "SimCompanion UI screenshots" "$dtype" "$runtime")
cleanup() { xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true; xcrun simctl delete "$udid" >/dev/null 2>&1 || true; }
trap cleanup EXIT
say "simulator: $dname ($dtype), runtime $runtime, udid $udid"
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b >/dev/null
# Cosmetic only (a fixed clock in every picture); a simulator without the override keeps its own status bar.
status_bar="09:41, full battery"
xcrun simctl status_bar "$udid" override --time "09:41" --batteryState charged --batteryLevel 100 >/dev/null 2>&1 \
  || status_bar="not overridden (simctl status_bar failed)"
xcrun simctl install "$udid" "$APP"

# Only this script's own files are replaced in OUT_DIR (macOS has no `realpath -m`, so the directory is made first).
mkdir -p "$OUT_ARG"; OUT="$(cd "$OUT_ARG" && pwd)"
rm -f "$OUT"/*-default.png "$OUT"/*-ax5.png "$OUT/MANIFEST.txt"
shots=()
for s in "${SIZES[@]}"; do
  IFS='|' read -r size category content_size <<<"$s"
  # The device-wide text size as well as the launch argument below; the launch argument is what the plan names.
  device_size="$content_size"
  xcrun simctl ui "$udid" content_size "$content_size" >/dev/null 2>&1 || device_size="not set (simctl ui failed)"
  for l in "${LANGS[@]}"; do
    IFS='|' read -r lang locale <<<"$l"
    file="$lang-$size.png"
    launched=$(xcrun simctl launch --terminate-running-process "$udid" "$BID" \
      -sc_ui product -sc_ui_demo YES \
      -AppleLanguages "($lang)" -AppleLocale "$locale" \
      -UIPreferredContentSizeCategoryName "$category")
    pid=${launched##*: }
    [[ "$pid" =~ ^[0-9]+$ ]] || { say "FAIL: $file: no process id from simctl launch ('$launched')"; exit "$EXIT_FAIL"; }
    sleep "$SHOT_WAIT"
    kill -0 "$pid" 2>/dev/null || { say "FAIL: $file: the app (pid $pid) is no longer running after ${SHOT_WAIT}s"; exit "$EXIT_FAIL"; }
    xcrun simctl io "$udid" screenshot --type=png "$OUT/$file" >/dev/null
    xcrun simctl terminate "$udid" "$BID" >/dev/null 2>&1 || true
    say "   $file: $lang ($locale), text size $size ($category; device setting: $device_size)"
    shots+=("$file")
  done
done
xcrun simctl ui "$udid" content_size large >/dev/null 2>&1 || true

{
  echo "SimCompanion iPhone product shell (D17 debug preview, owner decision D21): design-review screenshots (U12)"
  echo "Sample phone only (-sc_ui product -sc_ui_demo YES): made-up data, no command path, sample banner shown."
  echo "Review material only: never evidence of function, never DEVICE_VERIFIED (simulator: no Bluetooth link, no"
  echo "Android phone, no SIM). Non-English text: drafts, NEEDS NATIVE REVIEW."
  echo
  echo "commit: $(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo "${SC_SOURCE_COMMIT:-unknown}")"
  echo "macOS: $(sw_vers -productVersion) ($(uname -m))"
  echo "xcodebuild: $(xcodebuild -version | tr '\n' ' ')"
  echo "simulator: $dname ($dtype), runtime $runtime"
  echo "app: $BID (Debug, iphonesimulator)"
  echo "status bar: $status_bar"
  echo "wait before each screenshot: ${SHOT_WAIT}s"
  echo
  echo "files (sha256):"
  (cd "$OUT" && shasum -a 256 "${shots[@]}")
} > "$OUT/MANIFEST.txt"
say "OK: ${#shots[@]} screenshots (7 languages x default and AX5 text) in $OUT (MANIFEST.txt)"
