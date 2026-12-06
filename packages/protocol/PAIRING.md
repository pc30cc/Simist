# PB1 — Pairing bootstrap payload (QR), window and handshake check

Status: design ACCEPTED by the owner (ADR-0007 revision 2, DECISIONS D15/D16: no code comparison; the pairing is
committed at key confirmation); details PROPOSED. Implemented in Kotlin (`:protocol`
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
- `paired(now)`: the responder's message 3 opened (LINK.md 5.2). If the window is still `OPEN` and not
  expired, it closes as `CONSUMED`, erases the PSK and returns true: the PSK is single-use. Otherwise it
  returns false and changes nothing, and the gateway's keyring refuses that PAIRING (it pins nothing and
  frees the session's keys). This is one atomic step, so of two PAIRINGs that reach message 3 on one window
  (two iPhones with the same QR) only the first pairs; a message 3 that opens after expiry or cancel is
  refused although its handshake started inside the window.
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

## 6. Handshake check (formerly the confirmation code)

Both phones derive a 6-digit value after key confirmation:
`code = uint32_be(handshake_hash[16..20]) mod 1 000 000`, written with leading zeros. The
session id is `handshake_hash[0..16]` (LINK.md 5.2), so the two do not share bytes. Since ADR-0007
revision 2 it is **logged only** (`pairing confirmation code NNNNNN`, a line the device-run reports
compare between the phones); it is never shown, never compared by a person, never a key or a secret.
In revision 1 the user compared it on both phones before the state became PAIRED.

A phone logs the value only once its session is READY, that is after key confirmation (the peer's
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
after a pairing that reached key confirmation, the peer's static public key. PSKs, attempt ids, QR texts and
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
  `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), **bound to this install** (DECISIONS D15: not left
  to the Keychain's default behaviour). The app keeps a random 16-byte install id in the file
  `Application Support/sc-install-id-v1`, written with file protection "until first user
  authentication" and excluded from backups. Each save stores that id in the item's non-secret
  `kSecAttrGeneric` attribute (and refuses to save without one). Once per process, before any stored
  trust is used, the app's install check reads the id file and the item's attributes (never the record)
  and decides (`InstallBinding.decide`, host-tested):

  | Install id file | Keychain item | Decision |
  | --- | --- | --- |
  | missing (or not 16 bytes) | any | delete the item if there is one; write a new id |
  | present | missing | nothing to change |
  | present | bound to the same id | use it |
  | present | bound to another id, or unbound | delete the item |
  | cannot be read (before the first unlock) | — | change nothing; trust unavailable |
  | — | the Keychain does not answer | change nothing; trust unavailable |

  It logs which row applied and whether it deleted an item (`pairing: install check: …`), never an id.
  So a delete and reinstall (the container goes, the item may stay), a restore of a backup on the same
  phone (the item may come back, the id file does not) and a move to another phone all need a new pairing;
  an app update keeps it; offloading the app (iOS keeps its data) keeps it. Records of builds up to
  522d534 carry no binding and are deleted at the first launch of a build with it. The UserDefaults
  marker of those builds (`sc_trust_install_marker_v1`) is removed: UserDefaults is backed up, so a
  restore could bring it back together with the item.

When it is written: the static key pair when the app sets up its pairing state and finds no
readable record; the peer key only when the PAIRING session reached READY (key confirmation on both
sides, PENDING_LOCAL_CONSENT → PAIRED, actions `ERASE_ATTEMPT` then `PERSIST_PEER`; ADR-0007 revision 2).
No person's tap and no debug switch stores a peer. Unpair forgets the peer (in memory and stored) and
closes the session. **Revoke on Unpair** (ADR-0007 decision 10 amendment, PROPOSED; held for the owner on branch
`ws-r/refusal-owner`, not merged until the owner accepts it and the data decision, DECISIONS D20; host-tested only, not
run on the phones): Unpair while PAIRED first sends Revoke, sealed in the running session of the stored pairing, only
in READY or DEGRADED of an authenticated session, then forgets the peer and closes the session, whose Close follows
the Revoke (PAIRED + Unpair → REVOKED, actions `SEND_REVOKE`, `FORGET_PEER`, `CLOSE_SESSION`; LINK.md 5.1 "Revoke on
Unpair"). Unpair in REPAIR_REQUIRED sends nothing: no session of that pairing can authenticate. Local revocation never
waits for the Revoke or depends on its delivery. The receiving side's flow has the event `PeerRevoked`, accepted only
in PAIRED: PAIRED → REVOKED, actions `FORGET_PEER`, `CLOSE_SESSION`, never `CLEAR_TRUST` (the phone keeps its own
static key pair and its record without a peer) and no Revoke back; refused in every other state. Only the iPhone
applies it, and only for an authenticated session of its stored pairing while PAIRED (`PeerRevokeGate`): it forgets
its pin and stops its session, so it no longer reconnects, and keeps the Android phone's data it holds (a remote
message never deletes it; a delete option waits for the owner, D20 question 3); the Keychain item's protection does
not change. The gateway only logs an iPhone's Revoke and keeps its pairing. Tests (`TrustAndPairingFlowTest` /
`TrustAndPairingFlowTests`): `pairedUnpairSendsRevokeFirst`, `repairRequiredUnpairSendsNoRevoke`,
`peerRevokedFromPairedForgetsThePeerAndClosesTheSession`, `peerRevokedIsRefusedOutsidePaired`,
`eventsThatDoNotApplyChangeNothing` (with a totality check); `PeerRevokeGateTests`. On the gateway, Unpair also removes what the pairing left outside the record
(PRIVACY_DATA_MAP RG3, RG18; host-tested only, not checked on a device): the command layer's authorization
epoch, with the SHA-256 of the former iPhone's key, and every epoch's SIM references and event sequence
(SharedPreferences `commands`); and it moves the SMS observer's cursor to the newest SMS, so SMS received while
no pairing exists are never sent to a later pairing as live events (MESSAGES.md §5.3). A new pairing's first authorized session moves that cursor again
and removes any other epoch's data; a reconnect of the same pairing keeps both. A gateway start that finds no
paired companion (a record found unreadable, REPAIR_REQUIRED after `CLEAR_TRUST`; none stored yet; or a record kept
without a peer after Unpair) runs the same Unpair step (checked by reading only). An attempt that ends before READY (cancel, expiry, too many failures, a refused
message 3) stores nothing; a session that ran on a pin that was never stored is closed and the pin
forgotten. On the gateway, closing means the link driver's `closeSession()` (LINK.md section 5.1):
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
the iPhone without any stored record is not in it (removing its Keychain data needs an uninstall). The gateway's
LT1 echo test (LINK.md section 8) never authenticates: a paired gateway refuses it (`LT1 echo not started: …`)
unless a debug build was launched with the same `sc_link_unauthenticated` opt-in, and its screen disables the echo
Start while paired (EV-B04-BG-2 F8, a tap by mistake). The opt-in, like the gateway's pairing extras
(`sc_pairing_open`, `sc_pairing_cancel`, `sc_pairing_unpair`), is applied once per launch, not again when the activity
is recreated or relaunched from Recents with an old intent (a recreation does not unpair again). Host tests only,
with the pairing state given rather than read from the sealed record; not yet run on the phones.

What else goes on the iPhone (app data, not the record; host-tested where named, not checked on a device): Unpair, and a
new pairing when it is committed, delete what the app held about the earlier pairing's phone (its messages, contacts and
call log, the SMS notice mark, this iPhone's unlisted sends, the command client's operations, recent messages, missed
calls, sync cursors and last device status) and remove the app's delivered and pending message and missed-call
notifications (PRIVACY_DATA_MAP RC2, RC3). Calls already in the Phone app's Recents, copies on other devices and the
iPhone's own key pair stay.

Reading the record (DECISIONS D19 item 4, since 6c7285f): neither app keeps the private key in memory between
handshakes. At start each reads the record once for its public parts and erases it; for each handshake the keyring
asks for the private key (gateway: `TrustStore.localPrivateKey`, the sealed file opened again; iPhone:
`KeychainTrustStore.localPrivateKey`, the Keychain item read again), only if the stored public key is still the one
read at start, and zeroes that copy once the handshake object exists. Storing or forgetting the peer loads, changes,
saves and erases the record in one call (`updatePeer`). A record that cannot be read at that moment refuses the
handshake (fail closed); nothing falls back to a key kept in memory. The copies inside the binding and `snow` are an
accepted residual (docs/security/RA-001-snow-key-state.md).

The state machine (`PairingFlow`, spec §11) and its transitions are tested in Kotlin and Swift
(`TrustAndPairingFlowTest` / `TrustAndPairingFlowTests`); the Keystore sealing runs on the phone
only (device run EV-B02-PAIRQA).
