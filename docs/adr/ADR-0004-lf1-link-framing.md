# ADR-0004 — LF1 fail-closed link framing for BLE GATT units

Status: ACCEPTED for implementation (2026-12-03); physical validation pending (G1)
Reversibility: medium (wire format; bump LF version)

## Context
GATT carries small units (ATT MTU dependent). Records must be fragmented before the secure
record layer is selected (WP-B02), and outer metadata is untrusted (spec §12).

## Decision
`packages/protocol/FRAMING.md`: 10-byte FIRST header / 6-byte continuation header, big-endian;
per-channel record sequence and fragment index; declared length bounded by
`max_record_bytes` (66 560); budget 256 KiB; ≤ 4 incomplete records; **any error is fatal for
the link session** (receiver enters FAILED; owner must establish a fresh session).

## Rationale
Fail-closed is required anyway because the candidate secure layers (Noise transport
messages / TLS records) are ordered and cannot skip a lost record. Early sequence/index
checks give precise diagnostics for write-without-response drops.

## Alternatives
- Length-only framing without index: loses early gap detection.
- Per-unit encryption: rejected; protection happens once per record in the secure layer.
- Stream transports (L2CAP/TCP) will use a separate length-prefixed framing (WP-D04).

## Evidence
Python reference + Kotlin + Swift agree on 39 vectors; property/fuzz tests in both languages
(see TEST_RESULTS). No device evidence yet.
