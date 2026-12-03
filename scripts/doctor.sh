#!/usr/bin/env bash
# Reports the host toolchain and which project builds are possible here. Read-only:
# installs nothing, prints no secrets, contacts no provider. Always exits 0 unless broken.
source "$(dirname "$0")/lib.sh"
ok=(); blk=()
check() { local name=$1; shift; if out=$("$@" 2>/dev/null | head -1); then say "  [ok]      $name: $out"; ok+=("$name"); else say "  [missing] $name"; blk+=("$name"); fi; }

say "== Host"; say "  $(uname -srm)"; [[ -r /etc/os-release ]] && say "  $(. /etc/os-release; echo "$PRETTY_NAME")"
say "== Tools"
check git git --version
check java bash -c 'java -version 2>&1 | grep -v "Picked up" | head -1'
check python3 python3 --version
check go go version
check node node --version
SW=$(find_swift || true)
if [[ -n "$SW" ]]; then say "  [ok]      swift: $("$SW" --version 2>&1 | head -1) ($SW)"; else say "  [missing] swift"; blk+=(swift); fi
check xcodebuild xcodebuild -version
check adb adb version
say "== Android SDK"
if SDK=$(android_sdk_dir); then
  say "  sdk dir: $SDK"
  say "  platforms: $(ls "$SDK/platforms" 2>/dev/null | tr '\n' ' ' || true)"
  say "  build-tools: $(ls "$SDK/build-tools" 2>/dev/null | tr '\n' ' ' || true)"
  [[ -d "$SDK/licenses" ]] && say "  licenses dir present (contents not printed)" || say "  licenses: NOT ACCEPTED on this host (owner decision)"
else
  say "  not configured (set ANDROID_HOME or apps/android/local.properties)"
fi
say "== Devices"
if command -v adb >/dev/null 2>&1; then adb devices -l | sed 's/^/  /'; else say "  adb unavailable: no Android device access"; fi
if command -v xcrun >/dev/null 2>&1; then xcrun xctrace list devices 2>/dev/null | sed 's/^/  /' | head -20; else say "  xcrun unavailable: no iPhone/simulator access (requires macOS)"; fi
say "== What this host can do"
say "  protocol vectors + Kotlin JVM tests: $([[ " ${ok[*]} " == *" java "* && " ${ok[*]} " == *" python3 "* ]] && echo yes || echo NO)"
say "  Swift package tests:                 $([[ -n "$SW" ]] && echo yes || echo NO)"
say "  Android app build:                   $([[ -n "${SDK:-}" && -d "${SDK:-/nonexistent}/platforms" ]] && echo 'possible' || echo 'BLOCKED (no usable Android SDK)')"
say "  iOS app build:                       $([[ " ${ok[*]} " == *" xcodebuild "* ]] && echo possible || echo 'BLOCKED (requires macOS + Xcode)')"
say "  physical device tests:               BLOCKED unless devices are listed above"
