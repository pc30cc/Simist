#!/usr/bin/env bash
# Usage: scripts/build-ios.sh <simulator|device> <debug|release>
# Requires macOS + Xcode + XcodeGen. On other hosts exits 3 (BLOCKED) — never "success".
source "$(dirname "$0")/lib.sh"
[[ $# -eq 2 ]] || { say "usage: $0 <simulator|device> <debug|release>"; exit $EXIT_USAGE; }
dest=$1; type=$2
[[ "$(uname -s)" == "Darwin" ]] || blocked "iOS builds require macOS with Xcode (host is $(uname -s))"
command -v xcodebuild >/dev/null || blocked "xcodebuild not found"
command -v xcodegen >/dev/null || blocked "xcodegen not found (install it on the Mac; see apps/ios/README.md)"
[[ "$type" == "release" ]] && { say "NEEDS OWNER: release/archive signing is owner-controlled."; exit $EXIT_NEEDS_OWNER; }
cd "$ROOT/apps/ios"
xcodegen generate
case "$dest" in
  simulator) xcodebuild -project SimCompanion.xcodeproj -scheme SimCompanion -configuration Debug -destination 'generic/platform=iOS Simulator' build ;;
  device) xcodebuild -project SimCompanion.xcodeproj -scheme SimCompanion -configuration Debug -destination 'generic/platform=iOS' build ;;
  *) say "unknown destination: $dest"; exit $EXIT_USAGE;;
esac
