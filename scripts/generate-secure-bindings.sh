#!/usr/bin/env bash
# Regenerates, or with --check verifies, the UniFFI bindings of packages/secure-session
# (ADR-0005 candidate A, PROPOSED). Generated files are committed; never edit them by hand.
#   Kotlin: apps/android/securesession/src/main/kotlin/com/example/simcompanion/securesession/sc_secure_session.kt
#   Swift:  packages/secure-session/swift/Sources/SimCompanionSecure/SimCompanionSecureFFI.swift
#           packages/secure-session/swift/ffi/include/{sc_secure_sessionFFI.h,module.modulemap}
# The bindings come from the metadata compiled into the host library, so any host gives the same
# output. Exit codes: 0 ok, 1 stale (--check) or failure, 3 BLOCKED (no cargo).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
CRATE=$ROOT/packages/secure-session
CARGO=${CARGO:-cargo}
command -v "$CARGO" >/dev/null || { echo "BLOCKED: cargo not installed"; exit 3; }
CHECK=0
[[ ${1:-} == --check ]] && CHECK=1

TARGET=$CRATE/target/bindgen
(cd "$CRATE" && "$CARGO" build -q --locked --release --target-dir "$TARGET" --features bindgen --bin uniffi-bindgen \
  && "$CARGO" build -q --locked --release --target-dir "$TARGET" --lib)
LIB=
for f in "$TARGET"/release/libsc_secure_session.{so,dylib}; do [[ -f $f ]] && { LIB=$f; break; }; done
[[ -n $LIB ]] || { echo "no host library built"; exit 1; }

OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
(cd "$CRATE" && "$TARGET/release/uniffi-bindgen" generate --library "$LIB" --language kotlin --no-format --out-dir "$OUT/kotlin" >/dev/null)
(cd "$CRATE" && "$TARGET/release/uniffi-bindgen" generate --library "$LIB" --language swift --no-format --out-dir "$OUT/swift" >/dev/null)

KT_SRC=$OUT/kotlin/com/example/simcompanion/securesession/sc_secure_session.kt
KT_DST=$ROOT/apps/android/securesession/src/main/kotlin/com/example/simcompanion/securesession/sc_secure_session.kt
SW_DIR=$ROOT/packages/secure-session/swift
pairs=(
  "$KT_SRC|$KT_DST"
  "$OUT/swift/SimCompanionSecureFFI.swift|$SW_DIR/Sources/SimCompanionSecure/SimCompanionSecureFFI.swift"
  "$OUT/swift/sc_secure_sessionFFI.h|$SW_DIR/ffi/include/sc_secure_sessionFFI.h"
  "$OUT/swift/sc_secure_sessionFFI.modulemap|$SW_DIR/ffi/include/module.modulemap"
)
stale=0
for p in "${pairs[@]}"; do
  src=${p%%|*}; dst=${p##*|}
  [[ -f $src ]] || { echo "generator did not produce $(basename "$src")"; exit 1; }
  if (( CHECK )); then
    cmp -s "$src" "$dst" || { echo "STALE: ${dst#$ROOT/}"; stale=1; }
  else
    mkdir -p "$(dirname "$dst")"; cp "$src" "$dst"; echo "wrote ${dst#$ROOT/}"
  fi
done
(( CHECK && stale )) && { echo "run scripts/generate-secure-bindings.sh"; exit 1; }
(( CHECK )) && echo "secure-session bindings are up to date"
exit 0
