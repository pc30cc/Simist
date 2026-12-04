# ADR-0007 — Pairing bootstrap (PB1): QR contents, transcript binding, pairing window

Status: **PROPOSED** (2026-12-04). Depends on ADR-0005 (PROPOSED). Fills ADR-0005 checklist item 3 in part.
Reversibility: medium (QR format; a new format version and prefix can replace it, both apps update together)

## Context
Spec §11 requires a short-lived, single-use QR bootstrap challenge shown on one phone and scanned on the other.
The bootstrap material must be bound to the authenticated handshake and to the intended peer roles, and key
confirmation must complete before any sensitive operation. It also says: "The exact format and transcript binding
must be specified in an ADR before implementation."

The handshake is fixed by ADR-0005 candidate A: `Noise_XKpsk3_25519_ChaChaPoly_SHA256` for the first pairing and
`Noise_KK_25519_ChaChaPoly_SHA256` for reconnects. The companion (iPhone, BLE central) is the initiator; the gateway
(Android, GATT server) is the responder (LINK.md 5.2). XK requires the initiator to know the responder's static
key before message 1. The phones' runs EV-B02-LK1N-1 to -3 used synthetic fixture keys passed as launch arguments.

## Decision
1. **The gateway shows the QR; the companion scans it.** The QR carries what the XKpsk3 initiator must know in
   advance: the gateway's static public key and a fresh 32-byte PSK. The iPhone scans with the system camera API
   (AVFoundation, no third-party code). Showing it on the iPhone would need the gateway to scan and the roles of
   the handshake to flip.
2. **Payload PB1** (`packages/protocol/PAIRING.md`): 74 bytes = format `1`, flags `0`, an 8-byte attempt id, the
   gateway's 32-byte X25519 public key and the 32-byte PSK. Text form `SCPB:` + RFC 4648 base32 (upper case, no
   padding) = 124 characters, all in the QR alphanumeric set. Decoding is fail-closed with named rejections: a
   wrong prefix, a bad base32 character or non-zero padding bits, an unknown format, a wrong length, reserved
   flags, or an all-zero key or PSK.
3. **No wall-clock time in the QR.** The phones' clocks are not synchronised. Expiry is enforced by the gateway,
   which holds the PSK: its pairing window lasts 120 s (PROPOSED) and then erases the PSK. The companion also
   forgets a scanned payload 120 s after the scan, so an old screenshot stops working on its side too.
4. **Single use and rate limit.** The gateway erases the PSK and closes the window at the first pairing whose
   message 3 opens. It also closes it after 5 failed PAIRING handshakes (PROPOSED), on cancel, and at expiry. A new
   window means a new attempt id, a new PSK and a new QR. The PSK has 256 bits, so the limit is a nuisance bound
   for a device that keeps connecting, not a guessing defence.
5. **Transcript binding.**
   - The PAIRING prologue is `"SimCompanion LK1 Noise v0" || mode || "PB" || format || flags || attempt id`.
   - The gateway key and the PSK are bound by the pattern itself (`es` and `psk3`).
   - The prologue binds the format version, the flags and this attempt, so a payload from another attempt or
     format fails the handshake.
   - The RECONNECT prologue stays `"SimCompanion LK1 Noise v0" || mode`: KK authenticates both pinned keys.
   - Downgrade is prevented because both the mode byte and the format are in the prologue. NV1 then runs inside
     the sealed session, so its messages cannot be altered.
6. **Key confirmation and commit** (already implemented, TEST_RESULTS #100, EV-B02-LK1N-3):
   - The responder commits when message 3 opens.
   - The initiator commits when the gateway's first sealed record opens.
   - A PAIRING commit consumes the gateway's window and erases the companion's scanned PSK.
7. **Identity confirmation shown to the user.** Both phones show a 6-digit confirmation code: bytes 16..19 of the
   Noise handshake hash, read as a big-endian unsigned 32-bit number, modulo 10^6, with leading zeros.
   - The session id uses bytes 0..15, so the two do not overlap.
   - The user confirms on both phones before the pairing state becomes PAIRED and the trust is persisted.
   - The modulo bias is below 2^-12 relative, which is negligible for a display check.
   - The code does not replace the QR's authentication. It shows that both phones finished the same handshake,
     which the spec's "understandable device identity confirmation" asks for.
8. **Pairing states** (spec §11):
   - `UNPAIRED → PENDING_LOCAL_CONSENT → VERIFYING_PEER → PAIRED`.
   - PENDING_LOCAL_CONSENT: the user started pairing on this phone (window open, or scanner open).
   - VERIFYING_PEER: key confirmation done, code shown, waiting for the user.
   - Exceptional states: `EXPIRED_PAIRING_ATTEMPT` (window or scan expired), `REPAIR_REQUIRED` (a pinned peer
     refuses RECONNECT, or local keys were lost) and `REVOKED` (unpaired).
9. **Storage** (ADR-0005 item 6; implementation follows this ADR):
   - X25519 keys are not a Keystore key type the Noise library can use, so on Android the static private key and
     the pinned peer key are stored encrypted with AES-256-GCM under a non-exportable Android Keystore key, in
     no-backup app storage. StrongBox is used where the phone has it; we do not claim hardware backing on every
     phone.
   - On iOS they are Keychain items with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. The companion must
     reconnect while its phone is locked (spec §11: decide accessibility against locked-screen requirements), and
     `ThisDeviceOnly` keeps the items out of backups and device migration.
   - Keychain items survive an app reinstall. The app therefore keeps a marker in its own container and deletes
     its Keychain items when the marker is missing (a fresh install), so a reinstall needs a new pairing (spec
     §11).
   - PSKs and scanned payloads are never stored. They live in memory for one window and are erased at its end.
10. **Unpair** deletes the pinned peer key, closes the session and refuses the peer's RECONNECT from then on. The
    companion's own static key is replaced at the next pairing.

## Rationale
- This is the smallest design that fits the chosen handshake: XK needs the responder key in the initiator's
  hands, and the PSK gives the out-of-band secret that T1 (unauthorized pairing, nearby impersonation) requires.
- Binding the attempt id costs 8 bytes and rejects stale or cross-attempt payloads at the cryptographic layer
  rather than only in app logic.
- Base32 keeps the QR in alphanumeric mode: 124 characters fit a version 6 code at ECC level M.

## Alternatives
- **The iPhone shows the QR, the gateway scans it.** Rejected: it needs the iPhone to be the responder (or an IK/XX
  variant), and the gateway's camera flow is less reliable on low-end phones.
- **A public-key commitment instead of the key itself.** Rejected for now: it would need an XX-style pattern and an
  extra comparison, without benefit for an on-screen QR the user points the camera at.
- **A 6-digit manual code.** Not allowed without a vetted PAKE (spec §11). Not offered.
- **A time stamp in the QR.** Rejected: the clocks are not synchronised and the gateway enforces expiry anyway.

## Consequences
- Both apps need a pairing UI: a QR screen on the gateway, a scanner and a confirmation screen on the iPhone, and
  the code on both. The iPhone needs `NSCameraUsageDescription`.
- The B02 spike's fixture path (keys as launch arguments) must pass an attempt id as well, or a PB1 payload.
- A real camera scan needs a person holding the iPhone up to the gateway's screen. Automated device runs can decode
  the gateway's QR from a screenshot on the Mac instead. That proves the gateway's QR and the handshake but not the
  iPhone's camera path.

## Evidence
None yet. Implementation and host tests follow this ADR (TEST_RESULTS from #102).
