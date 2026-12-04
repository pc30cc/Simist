#!/usr/bin/env bash
# Regenerates cross-language vectors from the Python references. --check verifies freshness.
source "$(dirname "$0")/lib.sh"
status=0
for gen in gen_link_framing_vectors.py gen_envelope_vectors.py gen_negotiation_vectors.py gen_pairing_vectors.py \
           gen_catalogue_vectors.py gen_catalogue_semantics.py gen_stream_framing_vectors.py gen_media_vectors.py; do
  python3 -I "$ROOT/packages/test-vectors/generator/$gen" "$@" || status=$EXIT_FAIL
done
exit $status
