#!/bin/zsh
# Builds packages/secure-session/swift/build/sc_secure_sessionFFI.xcframework on a Mac (B02 spike;
# ADR-0005 candidate A, PROPOSED) and, with --test, runs `swift test` on the Swift binding.
# Slices:
#   macOS (host arch)            built WITH the vector-testing feature: for `swift test` only
#   iOS device arm64             built without it: app builds
#   iOS simulator (host arch)    built without it: app builds
# Needs Xcode and cargo with those Rust targets installed. CARGO may name an isolated toolchain
# (set RUSTUP_HOME/CARGO_HOME to match); nothing is installed by this script.
# Exit codes: 0 ok, 1 failure, 2 usage, 3 BLOCKED (tool or Rust target missing).
emulate -L zsh
set -euo pipefail
ROOT=${0:A:h:h:h}
CRATE=$ROOT/packages/secure-session
PKG=$CRATE/swift
TEST=0
case ${1:-} in
  --test) TEST=1 ;;
  "") ;;
  *) echo "usage: $0 [--test]"; exit 2 ;;
esac

CARGO=${CARGO:-cargo}
if [[ $CARGO == */* ]]; then RUSTC=${RUSTC:-${CARGO:h}/rustc}; else RUSTC=${RUSTC:-rustc}; fi
for tool in $CARGO $RUSTC xcodebuild xcrun lipo; do
  command -v $tool >/dev/null || { echo "BLOCKED: $tool not found"; exit 3; }
done

case $(uname -m) in
  x86_64) MAC_T=x86_64-apple-darwin; SIM_T=x86_64-apple-ios ;;
  arm64)  MAC_T=aarch64-apple-darwin; SIM_T=aarch64-apple-ios-sim ;;
  *) echo "BLOCKED: unknown Mac architecture $(uname -m)"; exit 3 ;;
esac
IOS_T=aarch64-apple-ios
SYSROOT=$($RUSTC --print sysroot)
for t in $MAC_T $IOS_T $SIM_T; do
  [[ -d $SYSROOT/lib/rustlib/$t ]] || { echo "BLOCKED: Rust target $t not installed"; exit 3; }
done

# The committed headers must match this source tree before they go into the xcframework.
CARGO=$CARGO $ROOT/scripts/generate-secure-bindings.sh --check

export IPHONEOS_DEPLOYMENT_TARGET=17.0 MACOSX_DEPLOYMENT_TARGET=14.0
T=$CRATE/target/xcframework
(cd $CRATE
 $CARGO build --locked --release --lib --target $MAC_T --features vector-testing --target-dir $T/test
 $CARGO build --locked --release --lib --target $IOS_T --target-dir $T/app
 $CARGO build --locked --release --lib --target $SIM_T --target-dir $T/app)

H=$T/headers
rm -rf $H && mkdir -p $H
cp $PKG/ffi/include/sc_secure_sessionFFI.h $PKG/ffi/include/module.modulemap $H/

libs=($T/test/$MAC_T/release/libsc_secure_session.a
      $T/app/$IOS_T/release/libsc_secure_session.a
      $T/app/$SIM_T/release/libsc_secure_session.a)
args=()
for a in $libs; do
  [[ -f $a ]] || { echo "missing $a"; exit 1; }
  lipo -info $a
  shasum -a 256 $a | sed "s|$ROOT/||"
  args+=(-library $a -headers $H)
done
OUT=$PKG/build/sc_secure_sessionFFI.xcframework
rm -rf $OUT && mkdir -p ${OUT:h}
xcodebuild -create-xcframework $args -output $OUT
ls $OUT
echo "xcframework ok: ${OUT#$ROOT/}"

if (( TEST )); then
  (cd $PKG && xcrun swift test)
fi
