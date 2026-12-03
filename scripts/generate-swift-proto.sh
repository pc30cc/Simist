#!/usr/bin/env bash
# Regenerates Swift protobuf code for SimCompanionProtocol. --check verifies the committed
# output is identical to a fresh generation. Uses the protoc pinned in the Android build
# (resolved by Gradle into its cache) and protoc-gen-swift built from the swift-protobuf
# version pinned in apps/ios/Package.swift, so both languages compile the same schema.
source "$(dirname "$0")/lib.sh"
PROTOC_VERSION=$(sed -n 's/^protobuf = "\(.*\)"/\1/p' "$ROOT/apps/android/gradle/libs.versions.toml")
[[ -n "$PROTOC_VERSION" ]] || { say "cannot read protobuf version from libs.versions.toml"; exit "$EXIT_FAIL"; }
OUT="$ROOT/apps/ios/Sources/SimCompanionProtocol/Generated"

PROTOC="${PROTOC:-}"
if [[ -z "$PROTOC" ]]; then
  PROTOC=$(find "$HOME/.gradle/caches/modules-2/files-2.1/com.google.protobuf/protoc/$PROTOC_VERSION" \
           -name "protoc-$PROTOC_VERSION-*.exe" 2>/dev/null | head -1 || true)
fi
[[ -n "$PROTOC" && -f "$PROTOC" ]] || blocked "protoc $PROTOC_VERSION not found (run scripts/test-protocol.sh once so Gradle fetches it, or set PROTOC)"
chmod +x "$PROTOC" 2>/dev/null || true
SW=$(find_swift) || blocked "no Swift toolchain"

( cd "$ROOT/apps/ios" && "$SW" build -c release --product protoc-gen-swift >/dev/null )
PLUGIN="$ROOT/apps/ios/.build/release/protoc-gen-swift"
[[ -x "$PLUGIN" ]] || { say "protoc-gen-swift build failed"; exit "$EXIT_FAIL"; }

gen() {
  "$PROTOC" --proto_path="$ROOT/packages/protocol/proto" \
    --plugin=protoc-gen-swift="$PLUGIN" \
    --swift_opt=Visibility=Public \
    --swift_out="$1" \
    simcompanion/v1/envelope.proto
}

if [[ "${1:-}" == "--check" ]]; then
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  gen "$tmp"
  if diff -r "$tmp" "$OUT" >/dev/null; then say "OK: Swift generated code is up to date"; exit 0; fi
  say "STALE: $OUT differs from a fresh generation"; exit "$EXIT_FAIL"
fi
rm -rf "$OUT"; mkdir -p "$OUT"; gen "$OUT"
say "generated $(find "$OUT" -name '*.swift' | wc -l) file(s) into $OUT (protoc $("$PROTOC" --version))"
