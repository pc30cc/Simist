# Shared helpers for project scripts. Exit codes (contract for all scripts):
#   0 success, 1 check/build failure, 2 usage error,
#   3 BLOCKED: prerequisite missing on this host, 4 needs owner authorization.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXIT_FAIL=1; EXIT_USAGE=2; EXIT_BLOCKED=3; EXIT_NEEDS_OWNER=4

say() { printf '%s\n' "$*"; }
blocked() { say "BLOCKED: $*" >&2; exit "$EXIT_BLOCKED"; }

find_swift() {
  if [[ -n "${SWIFT:-}" && -x "${SWIFT}" ]]; then echo "$SWIFT"; return 0; fi
  if command -v swift >/dev/null 2>&1; then command -v swift; return 0; fi
  local c; c=$(ls -d "$HOME"/swift-*/usr/bin/swift 2>/dev/null | sort -V | tail -1 || true)
  [[ -n "$c" ]] && echo "$c"
}

android_sdk_dir() {
  local d="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  if [[ -z "$d" && -f "$ROOT/apps/android/local.properties" ]]; then
    d=$(sed -n 's/^sdk\.dir=//p' "$ROOT/apps/android/local.properties")
  fi
  [[ -n "$d" && -d "$d" ]] && echo "$d"
}

# protoc pinned by apps/android/gradle/libs.versions.toml, resolved by Gradle into its cache
# (scripts/test-protocol.sh fetches it). PROTOC overrides.
protoc_version() { sed -n 's/^protobuf = "\(.*\)"/\1/p' "$ROOT/apps/android/gradle/libs.versions.toml"; }
find_protoc() {
  if [[ -n "${PROTOC:-}" && -f "${PROTOC}" ]]; then echo "$PROTOC"; return 0; fi
  local v c; v=$(protoc_version)
  [[ -n "$v" ]] || return 1
  c=$(find "$HOME/.gradle/caches/modules-2/files-2.1/com.google.protobuf/protoc/$v" \
        -name "protoc-$v-*.exe" 2>/dev/null | head -1 || true)
  [[ -n "$c" && -f "$c" ]] || return 1
  chmod +x "$c" 2>/dev/null || true
  echo "$c"
}
