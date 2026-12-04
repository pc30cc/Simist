#!/usr/bin/env bash
# Host tests of the secure-session spike (packages/secure-session, ADR-0005 candidate A, PROPOSED):
# cargo test (published Noise vectors through the wrapper, live handshakes, negative tests) and
# cargo-deny (RustSec advisories, licences, sources) on the committed Cargo.lock.
# Exit codes: 0 ok, 1 fail, 3 BLOCKED (no cargo / cargo-deny).
set -u
cd "$(dirname "$0")/../packages/secure-session" || exit 1
command -v cargo >/dev/null || { echo "BLOCKED: cargo not installed"; exit 3; }
cargo test --locked --release || exit 1
if cargo deny --version >/dev/null 2>&1; then
  cargo deny --locked check || exit 1
else
  echo "BLOCKED: cargo-deny not installed (cargo install --locked cargo-deny)"; exit 3
fi
