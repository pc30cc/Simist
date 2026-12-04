#!/bin/zsh
# Builds the secure-session library for Android arm64-v8a (B02 spike; ADR-0005 candidate A, PROPOSED)
# into apps/android/app/build/rustJniLibs/arm64-v8a/libsc_secure_session.so, where the app's
# jniLibs source set picks it up. Linked with 16 KB page alignment and checked with llvm-readelf.
# Needs cargo with the aarch64-linux-android target (CARGO, RUSTUP_HOME/CARGO_HOME may name an isolated
# toolchain) and an NDK at ANDROID_NDK_HOME. Installs nothing.
# Exit codes: 0 ok, 1 failure, 3 BLOCKED (tool, target or NDK missing).
emulate -L zsh
set -euo pipefail
ROOT=${0:A:h:h:h}
CRATE=$ROOT/packages/secure-session
OUT=$ROOT/apps/android/app/build/rustJniLibs/arm64-v8a
API=33   # = minSdk of :app
T=aarch64-linux-android

CARGO=${CARGO:-cargo}
if [[ $CARGO == */* ]]; then RUSTC=${RUSTC:-${CARGO:h}/rustc}; else RUSTC=${RUSTC:-rustc}; fi
command -v $CARGO >/dev/null || { echo "BLOCKED: cargo not found"; exit 3; }
[[ -d $($RUSTC --print sysroot)/lib/rustlib/$T ]] || { echo "BLOCKED: Rust target $T not installed"; exit 3; }
NDK=${ANDROID_NDK_HOME:-}
[[ -n $NDK && -f $NDK/source.properties ]] || { echo "BLOCKED: ANDROID_NDK_HOME does not name an NDK"; exit 3; }
BIN=$NDK/toolchains/llvm/prebuilt/darwin-x86_64/bin
[[ -x $BIN/${T}${API}-clang ]] || { echo "BLOCKED: no ${T}${API}-clang in the NDK"; exit 3; }
echo "NDK $(sed -n 's/^Pkg.Revision *= *//p' $NDK/source.properties)"

export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER=$BIN/${T}${API}-clang
export CC_aarch64_linux_android=$BIN/${T}${API}-clang
export AR_aarch64_linux_android=$BIN/llvm-ar
export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384"
(cd $CRATE && $CARGO build --locked --release --lib --target $T --target-dir $CRATE/target/android)

SO=$CRATE/target/android/$T/release/libsc_secure_session.so
[[ -f $SO ]] || { echo "missing $SO"; exit 1; }
mkdir -p $OUT
$BIN/llvm-strip --strip-debug -o $OUT/libsc_secure_session.so $SO
L=$OUT/libsc_secure_session.so
echo "size unstripped $(stat -f %z $SO) B, stripped $(stat -f %z $L) B"
shasum -a 256 $L | sed "s|$ROOT/||"
# Every PT_LOAD segment must be aligned to at least 16 KB (0x4000).
aligns=$($BIN/llvm-readelf -lW $L | awk '$1 == "LOAD" { print $NF }')
echo "LOAD alignments: $(echo $aligns | tr '\n' ' ')"
for a in ${(f)aligns}; do
  (( a >= 0x4000 )) || { echo "LOAD segment aligned to $a, below 16 KB"; exit 1; }
done
$BIN/llvm-readelf -dW $L | awk '/NEEDED/ { print "needs", $NF }'
echo "android so ok: ${L#$ROOT/}"
