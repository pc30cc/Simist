#!/usr/bin/env bash
# Usage: scripts/build-android.sh <flavor> <debug|release>
# Only the `development` flavor exists in P00; store flavors are DEFERRED (spec §25).
source "$(dirname "$0")/lib.sh"
[[ $# -eq 2 ]] || { say "usage: $0 <development> <debug|release>"; exit $EXIT_USAGE; }
flavor=$1; type=$2
case "$flavor" in
  development) ;;
  bazaar|myket|googleplay|direct) say "DEFERRED: flavor '$flavor' is not created until its billing work package (WP-F02/F05)."; exit $EXIT_BLOCKED;;
  *) say "unknown flavor: $flavor"; exit $EXIT_USAGE;;
esac
case "$type" in
  debug) ;;
  release) say "NEEDS OWNER: release signing identity is owner-controlled and not configured (spec §32)."; exit $EXIT_NEEDS_OWNER;;
  *) say "unknown build type: $type"; exit $EXIT_USAGE;;
esac
SDK=$(android_sdk_dir) || blocked "no Android SDK configured (ANDROID_HOME or apps/android/local.properties)"
[[ -d "$SDK/platforms" ]] || blocked "Android SDK at $SDK has no platforms installed (SDK license acceptance is an owner decision)"
cap=$(tr '[:lower:]' '[:upper:]' <<< "${flavor:0:1}")${flavor:1}
cd "$ROOT/apps/android"
ANDROID_HOME="$SDK" ./gradlew --no-daemon ":app:assemble${cap}Debug" ":app:test${cap}DebugUnitTest" :protocol:test :core:test
ls -la app/build/outputs/apk/"$flavor"/debug/ 2>/dev/null
