#!/usr/bin/env bash
# Usage: scripts/build-ios.sh <simulator|device> <debug|release>
# Requires macOS + Xcode + XcodeGen. On other hosts exits 3 (BLOCKED) — never "success".
# Records the actual toolchain (macOS, Xcode, Swift, XcodeGen) in build/ios/build-info.txt and
# checks it against docs/toolchain-lock.md: Xcode >= 26.0 is required (swift-protobuf 1.42.1
# needs Swift 6.2+); 27.2 is the pinned/recommended version (other versions print a warning).
# `device` is an unsigned compile check (CODE_SIGNING_ALLOWED=NO); installing on a phone is
# done by the owner in Xcode with their own team (spec §32), never configured here.
# First executed on macOS on 2026-12-04 (Intel Mac, Xcode 26.4; TEST_RESULTS 2026-12-04 #34-#35).
# Outside a git checkout (e.g. a source tarball) set SC_SOURCE_COMMIT to the source commit.
# SC_CONTACT_PROVIDER=1 (opt-in, D22 switch 3): generate from apps/ios/project-contacts.yml instead, which adds the
# Contact Provider extension (iOS 18+) and the App Group entitlement; unset, the default build is unchanged.
source "$(dirname "$0")/lib.sh"
[[ $# -eq 2 ]] || { say "usage: $0 <simulator|device> <debug|release>"; exit $EXIT_USAGE; }
dest=$1; type=$2
spec=project.yml; [[ "${SC_CONTACT_PROVIDER:-0}" == "1" ]] && spec=project-contacts.yml
PINNED_XCODE="27.2"; MIN_XCODE_MAJOR=26; PINNED_XCODEGEN="2.49.0"
[[ "$(uname -s)" == "Darwin" ]] || blocked "iOS builds require macOS with Xcode (host is $(uname -s))"
command -v xcodebuild >/dev/null || blocked "xcodebuild not found"
command -v xcodegen >/dev/null || blocked "xcodegen not found (install $PINNED_XCODEGEN on the Mac; see apps/ios/README.md)"
[[ "$type" == "release" ]] && { say "NEEDS OWNER: release/archive signing is owner-controlled."; exit $EXIT_NEEDS_OWNER; }
case "$dest" in simulator|device) ;; *) say "unknown destination: $dest"; exit $EXIT_USAGE;; esac
# The app links the secure-session xcframework (B02 spike), which is built from Rust on the Mac first.
[[ -d "$(dirname "$0")/../packages/secure-session/swift/build/sc_secure_sessionFFI.xcframework" ]] \
  || blocked "secure-session xcframework missing: run scripts/mac/build-secure-xcframework.sh first"

xcode_version=$(xcodebuild -version | sed -n 's/^Xcode \([0-9.]*\).*/\1/p')
xcodegen_version=$(xcodegen --version 2>/dev/null | sed -n 's/.*\([0-9]\{1,\}\.[0-9]\{1,\}\.[0-9]\{1,\}\).*/\1/p' | head -1)
mkdir -p "$ROOT/build/ios"
{
  echo "commit: $(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo "${SC_SOURCE_COMMIT:-unknown (not a git checkout; set SC_SOURCE_COMMIT)}")"
  echo "macOS: $(sw_vers -productVersion) ($(uname -m))"
  echo "xcodebuild: $(xcodebuild -version | tr '\n' ' ')"
  echo "swift: $(xcrun swift --version 2>&1 | head -1)"
  echo "xcodegen: ${xcodegen_version:-unknown}"
  echo "destination: $dest"
  echo "spec: $spec"
} | tee "$ROOT/build/ios/build-info.txt"
[[ "${xcode_version%%.*}" -ge $MIN_XCODE_MAJOR ]] || { say "FAIL: Xcode $xcode_version < $MIN_XCODE_MAJOR.0 (swift-protobuf 1.42.1 needs Swift 6.2+)"; exit $EXIT_BLOCKED; }
[[ "$xcode_version" == "$PINNED_XCODE" ]] || say "WARNING: Xcode $xcode_version differs from the pinned $PINNED_XCODE (record this in TEST_RESULTS)"
[[ "$xcodegen_version" == "$PINNED_XCODEGEN" ]] || say "WARNING: XcodeGen ${xcodegen_version:-unknown} differs from the pinned $PINNED_XCODEGEN"

cd "$ROOT/apps/ios"
xcodegen generate --spec "$spec"
# The secure-session xcframework has one simulator slice, for this Mac's architecture
# (scripts/mac/build-secure-xcframework.sh); a generic simulator build would also link the other
# architecture and fail (GitHub Actions run 1 on macos-26: x86_64 link of an arm64-only library).
arch_args=()
case "$dest" in
  simulator) platform='generic/platform=iOS Simulator'; arch_args=(ARCHS="$(uname -m)") ;;
  device)    platform='generic/platform=iOS' ;;
esac
xcodebuild -project SimCompanion.xcodeproj -scheme SimCompanion -configuration Debug \
  -destination "$platform" -derivedDataPath "$ROOT/build/ios/DerivedData" \
  ${arch_args[@]+"${arch_args[@]}"} CODE_SIGNING_ALLOWED=NO build

# Background modes: exactly `audio` (ADR-0008 decision 7, amendment 2026-12-04: only while CallKit's audio session is
# active for a call) and `bluetooth-central` (ADR-0009 decision 1: the GATT control link to the paired gateway, with
# state restoration). Never voip (PushKit), never anything else; the microphone string must be there for the engine;
# the order is the one in project.yml.
case "$dest" in simulator) products=Debug-iphonesimulator ;; device) products=Debug-iphoneos ;; esac
plist="$ROOT/build/ios/DerivedData/Build/Products/$products/SimCompanion.app/Info.plist"
modes=$(/usr/libexec/PlistBuddy -c "Print :UIBackgroundModes" "$plist" 2>/dev/null | sed -n 's/^ *\([a-z-]*\) *$/\1/p' | tr '\n' ' ')
if [[ "$modes" != "audio bluetooth-central " ]]; then
  say "FAIL: UIBackgroundModes is '${modes}', expected exactly 'audio bluetooth-central'"; exit $EXIT_FAIL
fi
/usr/libexec/PlistBuddy -c "Print :NSMicrophoneUsageDescription" "$plist" >/dev/null 2>&1 \
  || { say "FAIL: NSMicrophoneUsageDescription missing from the app's Info.plist"; exit $EXIT_FAIL; }
say "OK: Info.plist UIBackgroundModes = audio, bluetooth-central; NSMicrophoneUsageDescription present"
if [[ "$spec" == project-contacts.yml ]]; then
  appex="$ROOT/build/ios/DerivedData/Build/Products/$products/SimCompanion.app/Extensions/SimCompanionContacts.appex"
  point=$(/usr/libexec/PlistBuddy -c "Print :EXAppExtensionAttributes:EXExtensionPointIdentifier" "$appex/Info.plist" 2>/dev/null || true)
  [[ "$point" == "com.apple.contact.provider.extension" ]] \
    || { say "FAIL: the Contact Provider extension is missing or has extension point '${point}'"; exit $EXIT_FAIL; }
  say "OK: SimCompanionContacts.appex embedded (com.apple.contact.provider.extension)"
fi

# D17 (step U7): the display name (2Tell, owner decision D36), never localized (COPY-RULES section 1), and the four
# language folders the app ships in every configuration (owner decision D34: en, ar, fa, tr), each with the shell's
# tables and the localized Bluetooth and camera prompts (InfoPlist.strings; Xcode may compile .strings to binary
# property lists, so they are read with plutil). The languages D34 removed (zh-Hans, id, ur) must not be in the app.
display=$(/usr/libexec/PlistBuddy -c "Print :CFBundleDisplayName" "$plist" 2>/dev/null || true)
[[ "$display" == "2Tell" ]] \
  || { say "FAIL: CFBundleDisplayName is '${display}', expected '2Tell'"; exit $EXIT_FAIL; }
app="$(dirname "$plist")"
for lang in en ar fa tr; do
  for file in Shell.strings Shell.stringsdict InfoPlist.strings; do
    [[ -f "$app/$lang.lproj/$file" ]] || { say "FAIL: $lang.lproj/$file missing from SimCompanion.app"; exit $EXIT_FAIL; }
  done
  usage=$(plutil -p "$app/$lang.lproj/InfoPlist.strings" 2>/dev/null || true)
  for key in NSBluetoothAlwaysUsageDescription NSCameraUsageDescription; do
    grep -q "\"$key\" => \"[^\"]" <<<"$usage" \
      || { say "FAIL: $lang.lproj/InfoPlist.strings has no $key text"; exit $EXIT_FAIL; }
  done
  if grep -Eq '"(CFBundleDisplayName|NSMicrophoneUsageDescription)"' <<<"$usage"; then
    say "FAIL: $lang.lproj/InfoPlist.strings localizes CFBundleDisplayName or NSMicrophoneUsageDescription"; exit $EXIT_FAIL
  fi
done
for lang in zh-Hans id ur; do
  [[ ! -e "$app/$lang.lproj" ]] || { say "FAIL: $lang.lproj is in SimCompanion.app (owner decision D34 removed it)"; exit $EXIT_FAIL; }
done
say "OK: CFBundleDisplayName = 2Tell; en ar fa tr lproj each with Shell.strings, Shell.stringsdict and localized Bluetooth and camera texts; no zh-Hans, id or ur"

# D17 (step U10): the legal notices the shell's Help and About show (LicencesView reads THIRD_PARTY_NOTICES from
# the bundle; project.yml copies it as a resource): present in the built app and equal to the repository's file.
[[ -f "$app/THIRD_PARTY_NOTICES" ]] || { say "FAIL: THIRD_PARTY_NOTICES missing from SimCompanion.app"; exit $EXIT_FAIL; }
cmp -s "$app/THIRD_PARTY_NOTICES" "$ROOT/THIRD_PARTY_NOTICES" \
  || { say "FAIL: SimCompanion.app/THIRD_PARTY_NOTICES differs from the repository's THIRD_PARTY_NOTICES"; exit $EXIT_FAIL; }
say "OK: THIRD_PARTY_NOTICES in SimCompanion.app, equal to the repository's"

# The shell's Persian font (owner request 2026-12-08; Vazirmatn 33.0.3, SIL OFL 1.1): the four files of
# apps/ios/App/SimCompanion/Fonts, which ShellFonts.swift registers from the bundle, present in the built app and equal
# to the repository's. XcodeGen makes them resources of the App/SimCompanion source folder, which Xcode copies to the top
# of the bundle; a Fonts folder in the bundle is accepted too (the app looks in both).
for face in Regular Medium SemiBold Bold; do
  font="Vazirmatn-$face.ttf"
  built="$app/$font"; [[ -f "$built" ]] || built="$app/Fonts/$font"
  [[ -f "$built" ]] || { say "FAIL: $font missing from SimCompanion.app"; exit $EXIT_FAIL; }
  cmp -s "$built" "$ROOT/apps/ios/App/SimCompanion/Fonts/$font" \
    || { say "FAIL: SimCompanion.app/${built#"$app"/} differs from apps/ios/App/SimCompanion/Fonts/$font"; exit $EXIT_FAIL; }
done
say "OK: the four Vazirmatn fonts in SimCompanion.app, equal to the repository's"

# The app must resolve the same swift-protobuf revision as the Linux-tested package.
want=$(sed -n 's/.*"revision" : "\([0-9a-f]*\)".*/\1/p' Package.resolved | head -1)
got=$(find SimCompanion.xcodeproj -name Package.resolved -exec sed -n 's/.*"revision" : "\([0-9a-f]*\)".*/\1/p' {} \; | head -1)
if [[ -n "$got" && "$got" != "$want" ]]; then
  say "FAIL: Xcode resolved swift-protobuf $got, Package.resolved pins $want"; exit $EXIT_FAIL
fi
say "OK: iOS $dest Debug build (unsigned); swift-protobuf revision ${got:-not recorded by Xcode} (pinned $want)"
