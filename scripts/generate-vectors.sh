#!/usr/bin/env bash
# Regenerates cross-language vectors from the Python reference. --check verifies freshness.
source "$(dirname "$0")/lib.sh"
exec python3 -I "$ROOT/packages/test-vectors/generator/gen_link_framing_vectors.py" "$@"
