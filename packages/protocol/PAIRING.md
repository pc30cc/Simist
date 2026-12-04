# PB1 — Pairing bootstrap payload (QR), window and confirmation code

Status: PROPOSED (ADR-0007; ADR-0005 candidate A, PROPOSED). Implemented in Kotlin (`:protocol`
`PairingBootstrap`, `PairingWindow`, `PairingAttempt`) and Swift (`SimCompanionProtocol`, same
names), checked against golden vectors `packages/test-vectors/pairing/pairing-v1.json` from the
independent Python reference `gen_pairing_vectors.py`. Constants: `constants.json` → `pairing`.

## 1. Payload

The gateway shows the payload as a QR code; the companion scans it. Binary form, 74 bytes:

| Offset | Bytes | Field | Rule |
|---|---|---|---|
| 0 | 1 | `format` | `1` |
| 1 | 1 | `flags` | `0` (all bits reserved in format 1) |
| 2 | 8 | `attempt_id` | fresh random bytes for each pairing window |
| 10 | 32 | `gateway_static_public` | the gateway's X25519 static public key; not all zero |
| 42 | 32 | `psk` | fresh random bytes for each pairing window, used once; not all zero |

Text form (what the QR encodes): `SCPB:` followed by the RFC 4648 base32 encoding of the 74 bytes,
upper case, without `=` padding: 119 characters, 124 in all. Every character is in the QR
alphanumeric set. The last base32 character carries 2 payload bits; its 3 unused bits are zero.

The payload is bootstrap material: it is never logged, stored, sent to a server or put in a crash
report. It lives in memory for one pairing window (section 3) and is erased at its end.

## 2. Decoding (fail-closed)

The checks run in this order; the first failure is the result.

| # | Check | Rejection |
|---|---|---|
| 1 | text length ≤ `max_text_chars` (256 Unicode code points) | `TOO_LONG` |
| 2 | text starts with `SCPB:` (case-sensitive) | `BAD_PREFIX` |
| 3 | every character after the prefix is in `A–Z`, `2–7`; the character count is not 1, 3 or 6 mod 8 (no whole byte fits); the unused bits of the last character are zero | `BAD_ENCODING` |
| 4 | at least 1 byte, and byte 0 (`format`) is `1` | `UNSUPPORTED_FORMAT` |
| 5 | exactly 74 bytes | `BAD_LENGTH` |
| 6 | `flags` is `0` | `RESERVED_FLAGS` |
| 7 | `gateway_static_public` is not 32 zero bytes | `BAD_GATEWAY_KEY` |
| 8 | `psk` is not 32 zero bytes | `WEAK_PSK` |

A payload whose format is not 1 is reported as `UNSUPPORTED_FORMAT` before its length is checked,
so a newer gateway's QR tells the user to update the app. Lower-case base32 and padding are not
accepted: the gateway never produces them, and one accepted spelling keeps decoding canonical
(re-encoding a decoded payload gives the same text).

## 3. Pairing window (gateway)

`PairingWindow` holds one attempt. Times come from an injected monotonic clock (ms).

- `open(now)`: draws a new `attempt_id` and `psk` from an injected secure random source, sets
  `expires_at = now + window_ms` (120 000, PROPOSED), `failures = 0`. State `OPEN`. The QR text is
  available while the window is open.
- `psk(now)`: the PSK while `OPEN` and `now < expires_at`; otherwise nothing. Reaching `expires_at`
  closes the window as `EXPIRED` and erases the PSK. The gateway's keyring asks for it when a
  PAIRING handshake starts, so an expired window refuses the handshake (`no keys for it`).
- `handshakeFailed(now)`: `failures += 1`; at `max_failures` (5, PROPOSED) the window closes as
  `TOO_MANY_FAILURES` and erases the PSK.
- `paired(now)`: the responder's message 3 opened (key confirmation, LINK.md 5.2). The window closes
  as `CONSUMED` and erases the PSK: the PSK is single-use.
- `cancel()`: closes as `CANCELLED` and erases the PSK.
- A closed window stays closed; a new `open` gives a new `attempt_id` and PSK.

## 4. Pairing attempt (companion)

`PairingAttempt` holds one scanned payload.

- `scan(text, now)`: decodes (section 2). On success the payload is held until
  `now + window_ms`; a rejection leaves nothing held.
- `bootstrap(now)`: the payload while it is held and not expired; reaching the expiry erases it
  (`EXPIRED`).
- `confirmed()`: the gateway's first sealed record opened (key confirmation). The PSK is erased; the
  gateway's static key is what the keyring pins.
- `cancel()`: erases the payload.

## 5. Transcript binding

The PAIRING prologue (LINK.md 5.2) is

    "SimCompanion LK1 Noise v0" || 0x01 || "PB" || format || flags || attempt_id

(25 + 1 + 2 + 1 + 1 + 8 = 38 bytes). Both sides build it from their own copy of the payload: the
gateway from its open window, the companion from the scanned payload. A companion holding another
attempt's payload fails the handshake. The gateway's static key and the PSK are bound by the
pattern (`Noise_XKpsk3`: `es`, `psk3`). The RECONNECT prologue stays
`"SimCompanion LK1 Noise v0" || 0x02`.

## 6. Confirmation code

Both phones show a 6-digit code after key confirmation:
`code = uint32_be(handshake_hash[16..20]) mod 1 000 000`, written with leading zeros. The
session id is `handshake_hash[0..16]` (LINK.md 5.2), so the two do not share bytes. The user
confirms on both phones before the state becomes PAIRED (ADR-0007, decision 8).

A phone shows the code only once its session is READY, that is after key confirmation (the peer's
first transport record opened, LINK.md 5.2), never at the end of its own handshake: the XKpsk3
initiator finishes its handshake when it writes message 3, before the responder has checked it,
so with a wrong PSK the iPhone would compute a code the gateway never computed (device run
EV-B02-PAIR-1, case P5).

## 7. Tests

The vectors cover encoding (payload fields → text), decoding (text → fields or the rejection of
section 2, including each check's boundary), the prologue of section 5 and the code of section 6.
Kotlin and Swift run them, plus the window and attempt rules of sections 3–4 with a fake clock and
random source.

## 8. Stored trust record (TR1)

What each phone keeps across restarts (ADR-0007 decision 9): its own static X25519 key pair and,
after a confirmed pairing, the peer's static public key. PSKs, attempt ids, QR texts and
confirmation codes are never stored.

Encoding, version 1 (`TrustRecord` in Kotlin and Swift):

| Offset | Bytes | Field |
| --- | --- | --- |
| 0 | 1 | version = 1 |
| 1 | 1 | role: 1 gateway, 2 companion |
| 2 | 1 | flags: bit 0 = a peer is pinned; bits 1–7 reserved, 0 |
| 3 | 32 | own static private key |
| 35 | 32 | own static public key |
| 67 | 32 | peer static public key, present only when bit 0 is set |

Decoding is fail-closed: any other length, version, role or flag value, an all-zero key, or a
record of the other phone's role is unreadable. An unreadable record is never read as "unpaired":
the state becomes REPAIR_REQUIRED, the record is deleted (action `CLEAR_TRUST`) and the app makes
a new static key pair, so the user must pair again.

Storage:

- **Android (gateway).** The record is sealed with AES-256-GCM under a non-exportable Android
  Keystore key (alias `sc_trust_wrap_v1`; StrongBox when the phone has it, otherwise the phone's
  default Keystore, whose security level the app logs; no user authentication, because the gateway
  must answer while its screen is locked). Sealed form: format byte `1` || 12-byte IV chosen by the
  Keystore || ciphertext and 16-byte tag; associated data `"SimCompanion trust record v1"`. The
  file is `trust-v1.bin` in the app's no-backup directory. A record that does not open is
  unreadable.
- **iOS (companion).** One generic-password Keychain item (service
  `com.example.simcompanion.companion.trust`, account `trust-v1`,
  `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, so not in backups or migrations). Keychain
  items survive deleting the app; on the first launch after an install (no marker
  `sc_trust_install_marker_v1` in the app's own defaults) the app deletes the item before reading
  it, so a reinstall needs a new pairing. When the Keychain cannot be read at all (for example
  before the first unlock) the app changes nothing and reports the trust as unavailable.

When it is written: the static key pair when the app sets up its pairing state and finds no
readable record; the peer key only on the user's confirmation of the code (VERIFYING_PEER → PAIRED,
action `PERSIST_PEER`), never at key confirmation. Unpair, a rejected or expired code, and cancel
during VERIFYING_PEER forget the peer (in memory and stored) and close the session. A session that
ran on a pin that was never stored (the app stopped before the user confirmed) is closed and the
pin forgotten. On the gateway, closing means the link driver's `closeSession()` (LINK.md section 5.1):
Close(SHUTDOWN) to the iPhone and the session keys discarded at once, not only a request to the radio
to drop the iPhone, which on the phones left the session answering Pings (TEST_RESULTS #106); the
iPhone then reconnects and its RECONNECT is refused. On the iPhone, closing stops its link. Neither
app falls back to a session without authentication once it has a pairing: the gateway then answers
only Noise handshakes, and the iPhone, while its pairing cannot authenticate (unpaired, revoked,
expired attempt, repair needed), starts no session until a QR is scanned (QA case Q9). A phone that has
never set up pairing runs the session without authentication only in a debug build and only when a debug
launch argument asks for it (`sc_link_unauthenticated`, for the development link runs); otherwise it starts
no session until a pairing is begun. A release build never runs a session without authentication: the
condition is compiled in (`BuildConfig.DEBUG`, `#if DEBUG`), and no release build has been run on the
phones yet. `lk1-auth-gate-run.sh` checks the debug rules on the phones (EV-B02-AUTHGATE-1, cases U1–U4);
the iPhone without any stored record is not in it (removing its Keychain data needs an uninstall).

The state machine (`PairingFlow`, spec §11) and its transitions are tested in Kotlin and Swift
(`TrustAndPairingFlowTest` / `TrustAndPairingFlowTests`); the Keystore sealing runs on the phone
only (device run EV-B02-PAIRQA).
