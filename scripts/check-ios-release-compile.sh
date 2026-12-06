#!/usr/bin/env bash
# Usage: scripts/check-ios-release-compile.sh
# Compiles the iPhone app in the Release configuration for the simulator, unsigned (CODE_SIGNING_ALLOWED=NO), with no
# archive, no export and no upload (D17 step U7; owner decision D21). Release builds stay owner-controlled
# (scripts/build-ios.sh release exits NEEDS OWNER); this is only a compile check: it proves that everything the debug
# preview adds outside `#if DEBUG` (the product shell's views, its string tables, the SimCompanionShell module) builds
# in Release, where the root stays DiagnosticsView alone and the shell has no entry.
# Requires macOS + Xcode + XcodeGen and the secure-session xcframework (scripts/mac/build-secure-xcframework.sh); on
# other hosts exits 3 (BLOCKED), never "success". Shares build/ios/DerivedData with build-ios.sh (Release-* products).
source "$(dirname "$0")/lib.sh"
[[ $# -eq 0 ]] || { say "usage: $0"; exit $EXIT_USAGE; }
[[ "$(uname -s)" == "Darwin" ]] || blocked "the iOS Release compile requires macOS with Xcode (host is $(uname -s))"
command -v xcodebuild >/dev/null || blocked "xcodebuild not found"
command -v xcodegen >/dev/null || blocked "xcodegen not found (see apps/ios/README.md)"
[[ -d "$ROOT/packages/secure-session/swift/build/sc_secure_sessionFFI.xcframework" ]] \
  || blocked "secure-session xcframework missing: run scripts/mac/build-secure-xcframework.sh first"

say "commit: $(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo "${SC_SOURCE_COMMIT:-unknown}")"
say "xcodebuild: $(xcodebuild -version | tr '\n' ' ')"
cd "$ROOT/apps/ios"
xcodegen generate
# One simulator architecture: the xcframework's simulator slice is built for this Mac only (see build-ios.sh).
xcodebuild -project SimCompanion.xcodeproj -scheme SimCompanion -configuration Release \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$ROOT/build/ios/DerivedData" \
  ARCHS="$(uname -m)" CODE_SIGNING_ALLOWED=NO build

app="$ROOT/build/ios/DerivedData/Build/Products/Release-iphonesimulator/SimCompanion.app"
[[ -f "$app/Info.plist" ]] || { say "FAIL: no Release SimCompanion.app at $app"; exit $EXIT_FAIL; }
display=$(/usr/libexec/PlistBuddy -c "Print :CFBundleDisplayName" "$app/Info.plist" 2>/dev/null || true)
[[ "$display" == "SIM Companion (dev)" ]] \
  || { say "FAIL: Release CFBundleDisplayName is '${display}', expected 'SIM Companion (dev)'"; exit $EXIT_FAIL; }
say "OK: iOS Release compile (simulator, unsigned, no archive); CFBundleDisplayName = SIM Companion (dev)"
