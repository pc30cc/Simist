# ADR-0007 — Pairing bootstrap (PB1): QR contents, transcript binding, pairing window

Status: **ACCEPTED as the design, revision 2** (owner, 2026-12-04, DECISIONS D15 and D16). The QR is single use,
valid two minutes and allows at most five attempts. **No person compares a code (revision 2, D16):** the phones pair
as soon as the PAIRING session finished key confirmation, and only then is the pairing stored. The owner asked for
this change and said it must not be made by automating the confirm button or by the debug auto-confirm, which is
removed. The QR's PSK must be strong and random (32 bytes from the CSPRNG). The 6-digit value is still derived but
only logged, as a handshake check: it is never shown, never compared, never a key. G1 is not passed by this
acceptance: it needs every open item of ADR-0005 and the tests in docs/STATE.md. Revision 1 (code compared and
confirmed on both phones) was accepted earlier the same day (D15) and was PROPOSED before that. This ADR fills
ADR-0005 checklist item 3 in part.
**Amendments to decisions 8 and 10: PROPOSED 2026-12-06 (coordinator), awaiting the owner (DECISIONS D20); not
accepted. The hint of decision 8's amendment and the Revoke of decision 10's amendment (steps 4 and 7 of ADR-0005's
amendment) are implemented only on the held branch `ws-r/refusal-owner`: host-tested only (the iPhone app's wiring
not built on the Mac yet), not run on the phones, not merged.** They sit beside the accepted text of each decision and
in the section "Proposed amendment 2026-12-06" at the end. Until the owner accepts them, decisions 8 and 10 as
written stand.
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
6. **Key confirmation and commit** (revision 2):
   - The responder pins the companion when message 3 opens, **only if that call consumes the open window**
     (`PairingWindow.paired()` returns true, atomically). A PAIRING whose message 3 opens after the window closed is
     refused and pins nothing: the window was consumed by another PAIRING (two iPhones with the same QR at once),
     expired, was cancelled or closed on failures. Its session keys are freed at once.
   - The initiator pins the gateway when the gateway's first sealed record opens, with the key the QR named.
   - **The commit point is the PAIRING session's READY** (key confirmation on both sides; LINK.md 5.2). Then each
     phone stores the peer (PERSIST_PEER) and erases its attempt. Nothing earlier and nothing a person taps stores a
     peer. A pin from a PAIRING that never reached READY is dropped with its session when the attempt ends.
7. **The 6-digit value is a handshake check, not a user step.** Bytes 16..19 of the Noise handshake hash, read as a
   big-endian unsigned 32-bit number, modulo 10^6, with leading zeros (the session id uses bytes 0..15). Both phones
   log it at READY so device evidence can show they finished the same handshake. It is never shown, never compared by
   a person, and never used as a key or secret. In revision 1 the user compared it on both phones before PAIRED.
8. **Pairing states** (spec §11, with the owner's revision 2):
   - `UNPAIRED → PENDING_LOCAL_CONSENT → PAIRED`.
   - PENDING_LOCAL_CONSENT: the user started pairing on this phone (window open, or a QR scanned). The spec's
     VERIFYING_PEER step is the handshake's key confirmation inside this state; no phone waits in a separate state
     for a person.
   - Exceptional states: `EXPIRED_PAIRING_ATTEMPT` (window or scan expired), `REPAIR_REQUIRED` (a pinned peer
     refuses RECONNECT, or local keys were lost) and `REVOKED` (unpaired).
   - Spec §11 step 4 asks for "understandable device identity confirmation on both phones". In revision 2 the
     identity is confirmed by the act of scanning: the QR on the user's own Android screen carries that phone's
     static key, and the handshake proves it. Both phones then show that they are paired. A device label of the peer
     (for example its model) on the result screen is a follow-up for the product UI (E01); it needs a field in the
     authenticated Hello. This deviation from the spec's state list is the owner's decision (D16).
   - *PROPOSED amendment 2026-12-06 (awaiting the owner, D20; not accepted):* REPAIR_REQUIRED is entered for local
     key loss only (the stored trust does not open or decode: `TrustUnreadable`, action `CLEAR_TRUST`). A pinned
     peer that refuses RECONNECT does not move this phone to REPAIR_REQUIRED: without a session no refusal can be
     authenticated, so anyone in range could forge one. The companion stays PAIRED, keeps its pin and its search,
     and after repeated unanswered handshakes shows a hint that is never stored and gates nothing (ADR-0005,
     amendment 2026-12-06, decision 3). Note: today's flow already has no remote entry into REPAIR_REQUIRED (only
     `TrustUnreadable` leads there, `PairingFlow` in Kotlin and Swift), so the code differs from the accepted text
     above; until the owner decides, implementation steps 2–6 of that amendment knowingly keep that difference and
     add no remote entry.
9. **Storage** (ADR-0005 item 6; implementation follows this ADR):
   - X25519 keys are not a Keystore key type the Noise library can use, so on Android the static private key and
     the pinned peer key are stored encrypted with AES-256-GCM under a non-exportable Android Keystore key, in
     no-backup app storage. StrongBox is used where the phone has it; we do not claim hardware backing on every
     phone.
   - On iOS they are Keychain items with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. The companion must
     reconnect while its phone is locked (spec §11: decide accessibility against locked-screen requirements), and
     `ThisDeviceOnly` keeps the items out of backups and device migration.
   - Keychain items survive an app reinstall on current iOS versions, and a restore of an encrypted backup on the
     same phone can bring a `ThisDeviceOnly` item back. The app does not rely on either (owner, D15). It keeps a
     random 16-byte **install id** in a file of its own container that is excluded from backups and readable after
     the first unlock. Each Keychain save binds the record to that id (the item's non-secret `kSecAttrGeneric`). At
     launch the app's own check (`InstallCheck`, decided by the host-tested `InstallBinding`) deletes a record whose
     id is missing, different or absent, logs what it found and deleted, and writes a new id when there is none. So
     a delete and reinstall, a restore of the app's data (same phone or another) and a record of builds before the
     binding all need a new pairing; an app update keeps it. Before the first unlock nothing is decided.
     (Revision 1 used a marker in UserDefaults, which is backed up and could come back with a restore.)
   - PSKs and scanned payloads are never stored. They live in memory for one window and are erased at its end.
10. **Unpair** deletes the pinned peer key, closes the session and refuses the peer's RECONNECT from then on. The
    companion's own static key is replaced at the next pairing.
    *PROPOSED amendment 2026-12-06 (awaiting the owner, D20; not accepted. Implemented, with the recommended data
    choice (kept), only on the held branch `ws-r/refusal-owner`, which stays unmerged until the owner accepts this
    amendment and the data decision; host-tested only, the iPhone app wiring not built on Linux, not run on the
    phones; no delete button yet):* Unpair on a phone that is PAIRED while its link is READY or DEGRADED in
    an authenticated session first sends Revoke (the existing EV1 body, field 25) sealed in that session, then the
    existing Close; Unpair from REPAIR_REQUIRED, or with no authenticated session in READY or DEGRADED, sends nothing
    extra. A companion that receives Revoke in READY or DEGRADED of an authenticated session of its stored pairing
    forgets its pin (the same `FORGET_PEER` as a local Unpair: the pinned key goes from memory and from the stored
    record; its own static key and the Keychain item's protection are unchanged) and closes the session, so it stops
    reconnecting. It keeps the gateway's data held on the iPhone until the user deletes it or a new pairing commits,
    unless the owner chooses to clear it at once as a local Unpair does. A Revoke anywhere else (before READY, on a
    session without authentication, on a session that is not the stored pairing's) changes no trust. The gateway only
    logs a Revoke from the iPhone. An unpair while the other phone is away still needs a person: the iPhone shows the
    hint of decision 8's amendment and the user unpairs and scans a new QR. Residual: a stolen or compromised paired
    gateway can end the iPhone's pairing (a denial of service only: no data deleted, nothing unlocked, no pairing
    started).

## Rationale
- This is the smallest design that fits the chosen handshake: XK needs the responder key in the initiator's
  hands, and the PSK gives the out-of-band secret that T1 (unauthorized pairing, nearby impersonation) requires.
- Binding the attempt id costs 8 bytes and rejects stale or cross-attempt payloads at the cryptographic layer
  rather than only in app logic.
- Base32 keeps the QR in alphanumeric mode: 124 characters fit a version 6 code at ECC level M.

## What revision 2 gives up (owner's decision, D16)
XKpsk3 still authenticates both phones through the QR: the iPhone learns the gateway's static key from it, and the
PSK proves to the gateway that the iPhone saw this window's QR. The code comparison added a person's check on top,
and without it these cases are no longer stopped before the pairing is stored:
- **Someone else uses the QR first.** A person who sees or photographs the QR during its two minutes, and is within
  Bluetooth range, can pair their own phone before the user's iPhone does. With the comparison, the user would have
  seen no matching code on their iPhone and rejected it on the gateway. Now that phone is paired. The user notices
  only afterwards: their own iPhone's pairing fails (the QR is used up) while the gateway shows PAIRED, and the fix
  is to unpair on the gateway and pair again.
- **A substituted QR.** If something other than the user's own gateway app shows the QR (another app on the Android
  phone, or a picture held over the screen), the iPhone pairs with that device. The comparison would have shown no
  matching code on the real gateway.

What still limits these: FLAG_SECURE (no screenshot, screen recording or screen sharing of the QR), single use (one
companion per window; a concurrent second PAIRING is refused, decision 6), 120 s, 5 failures, the 10 m Bluetooth
range, and the iPhone's failure message when its QR was already used. Every other property is unchanged: no pairing
without the PSK, no pairing with a QR of another window or attempt, no pairing after expiry or cancel, no stored
peer before key confirmation, KK reconnects with pinned keys only.

## Alternatives
- **The iPhone shows the QR, the gateway scans it.** Rejected: it needs the iPhone to be the responder (or an IK/XX
  variant), and the gateway's camera flow is less reliable on low-end phones.
- **A public-key commitment instead of the key itself.** Rejected for now: it would need an XX-style pattern and an
  extra comparison, without benefit for an on-screen QR the user points the camera at.
- **A 6-digit manual code.** Not allowed without a vetted PAKE (spec §11). Not offered.
- **Keep the code comparison (revision 1).** It stops the two cases above before storage, at the cost of a step the
  owner does not want. Revision 2 keeps the code's derivation and log line, so it can come back without a protocol
  change if the owner decides so.
- **Confirm by automating the button or by the debug auto-confirm.** Rejected by the owner: it would keep the extra
  state and claim a check nobody makes. The debug auto-confirm switches are removed from both apps.
- **A time stamp in the QR.** Rejected: the clocks are not synchronised and the gateway enforces expiry anyway.

## Consequences
- Both apps need a pairing UI: a QR screen on the gateway (which hides the QR and shows that the check is running as
  soon as the window is consumed) and a scanner on the iPhone. No code screen. The iPhone needs
  `NSCameraUsageDescription`.
- Revision 2 removes the iPhone's record of builds up to 522d534 at the first launch of the new build (it has no
  install binding): the phones must pair again once after that update.
- The B02 spike's fixture path (keys as launch arguments) must pass an attempt id as well, or a PB1 payload.
- A real camera scan needs a person holding the iPhone up to the gateway's screen. Automated device runs can decode
  the gateway's QR from a screenshot on the Mac instead. That proves the gateway's QR and the handshake but not the
  iPhone's camera path.

## Implementation notes (2026-12-04, still PROPOSED)
- **QR rendering (gateway):** ZXing core 3.5.4 (Apache-2.0, THIRD_PARTY_NOTICES; encoder only), ECC level M,
  4-module quiet zone, drawn without filtering. The iPhone scans with AVFoundation (no third-party code).
- **Check timing:** each phone logs the 6-digit check only at READY, after key confirmation (PAIRING.md section
  6). The first device run showed the iPhone computing codes for wrong-PSK handshakes when the driver reported the
  code at the handshake's end (EV-B02-PAIR-1, P5); fixed in both drivers.
- **No product data before the commit:** a PAIRING session carries only protocol control messages (Hello, Ping,
  capabilities) until READY stored the pairing (PAIRING.md section 8).
- **Debug-only automation (revision 2):** both apps accept debug launch arguments / intent extras that open a window,
  hand a QR text to the scan path, cancel or unpair, for unattended device runs. None confirms a pairing: the
  `sc_pairing_autoconfirm` and `sc_pairing_reject` switches of revision 1 are removed. Runs of revision 1 with them
  proved the handshake, storage and state machine, not a person comparing codes. On the gateway each extra acts once
  per launch, never again when its activity is recreated or relaunched from Recents with an old intent (host tests
  only: `MainActivityLaunchCommandsTest`).
- **Screenshots of the QR:** while the QR is on screen the gateway's window is `FLAG_SECURE` (screenshots, screen
  recorders and the recents thumbnail get a blank frame), so another app cannot capture the PSK. Debug builds accept
  the extra `sc_pairing_allow_screenshot` that leaves it off, so the QA run can read the QR from a screenshot; its
  case Q0 opens the window without the extra and expects three failed reads. That setting belongs to the activity: it
  lasts across a recreation and a restore after process death (saved state), and a new activity starts with
  `FLAG_SECURE` (host tests only: `MainActivityLaunchSettingsTest`).
- **Closing a session (decision 10, and, in revision 1, a rejected or expired code):** the gateway sends Close(SHUTDOWN) and drops
  the session keys at once (`LinkDriver.closeSession`, LINK.md 5.1). Asking Android to disconnect the iPhone was not
  enough: on the phones the session kept answering for 41 s after an unpair (EV-B02-PAIRQA-2, fixed in 3fb2653).
- **No session without authentication once paired:** a phone that has a pairing never offers or accepts the
  development session without authentication; an iPhone whose pairing cannot authenticate starts no session until a
  QR is scanned (742d3db; QA case Q9). A paired gateway also refuses the LT1 echo test, which never authenticates,
  unless a debug build was launched with the `sc_link_unauthenticated` opt-in (applied once per launch, not again when
  the activity is recreated or relaunched from Recents), and does not offer its Start button (EV-B04-BG-2 F8; host
  tests only, with the pairing state given rather than read from the sealed record).

## Evidence
- Host: TEST_RESULTS #102 onward (vectors, codec, window, attempt, flow, trust record; mutation smoke).
- Devices: EV-B02-PAIR-1 (fixture QR text as a launch argument; P5 FAIL, cause fixed), EV-B02-PAIR-2 (the same
  cases after the fix), EV-B02-PAIRQA-1 / -2 / -3 / -4 (the apps' own pairing: stored keys, the QR read from the
  gateway's screen; -2 found the session still answering after an unpair or a rejected code, fixed in 3fb2653;
  -3 on 3fb2653 adds Q0, FLAG_SECURE, 9/9 PASS; -4 on 742d3db adds Q9, no session from an unpaired iPhone, 10/10 PASS; -5 on 522d534 10/10 PASS). EV-B02-AUTHGATE-1
  (522d534, cases U1–U4, 4/4 PASS): no session without authentication unless a debug build asks for it. None of them
  is G1 evidence: no person scanned with the camera or compared the codes. A pairing by a person was prepared once
  and not performed (TEST_RESULTS #108), then **performed** on 522d534 (TEST_RESULTS #114, EV-B02-PAIRHUMAN-1): camera
  scan, code compared and confirmed on both phones, both PAIRED, reconnect from the stored trust after a restart. That
  is the person-run pairing G1 needs; G1 also needs this ADR and ADR-0005 accepted.
- EV-B02-KEYSTORE-1 (TEST_RESULTS #113): the gateway's stored record across a restart, a reinstall and a restore of an
  old copy (5/5 PASS). EV-B02-IOSREINSTALL-1 (TEST_RESULTS #115, revision 1 build): the iPhone's old pairing was gone
  after a reinstall, but the log could not show whether the app or iOS removed it; the install binding of decision 9
  logs it. EV-B02-IOSREINSTALL-2 (TEST_RESULTS #121, f68ade2, 7/7 PASS, with the owner): after an uninstall and
  install the app's own install check found the old Keychain item without an install id and deleted it; a second
  launch found none; the owner paired by the QR alone before and after the reinstall (no code, no button), and both
  phones reconnected from their stored trust after a restart.
- Revision 2, host (TEST_RESULTS #116): the flow commits only at key confirmation; a wrong QR (another window, a
  changed attempt id, a wrong PSK, another gateway's key), an expired, cancelled or consumed window, two concurrent
  PAIRINGs on one window and a message 3 after expiry or cancel are all refused and pin nothing; the install binding
  decisions. Revision 2 on the phones (f68ade2, with the owner): EV-B02-QRONLY-1 (TEST_RESULTS #122, R0–R8 9/9:
  FLAG_SECURE, pairing with no button, consumed / expired / cancelled / wrong QR refused with nothing stored, restart
  from stored trust, unpair closes the session; QR text never logged) and EV-B02-IOSREINSTALL-2 above (the owner
  pairing by camera). Not run: backup, same-phone restore and new-phone transfer (TEST_RESULTS "Not executed").

## Proposed amendment 2026-12-06: decisions 8 and 10 (PROPOSED, awaiting the owner)
- **Status:** PROPOSED by the coordinator, 2026-12-06 (DECISIONS D20). Not accepted, not run on the phones. Both
  amendments' new behaviour is implemented only on the held branch `ws-r/refusal-owner`, not merged until the owner
  decides: decision 8's hint (implementation step 4 of the design: `UnansweredHint` and the iPhone's footnote under
  "Paired", wording awaiting the owner; device checks D1–D5 and D8 not run) and decision 10's Revoke (step 7:
  PairingFlow `SEND_REVOKE` / `PeerRevoked`, `LinkDriver.sendRevokeIfOpen` and the authenticated-only Revoke report,
  `PeerRevokeGate`, both apps' wiring; device check D9 not run), with the recommended data choice (kept, no delete
  button). The flows, the drivers, `UnansweredHint`, `PeerRevokeGate` and the gateway app's routing of the Revoke
  (LINK.md 5.1 "Revoke on Unpair") are host-tested only; the iPhone app's wiring is not host-tested and not built on
  the Mac yet. The accepted text of decisions 8 and 10 stands until the owner decides; each amendment is written beside
  it, marked PROPOSED.
- **Why.** A gateway that lost its pin (reinstalled, unpaired while the iPhone was away, paired with another iPhone)
  refuses the companion's KK message 1 and sends nothing, because before a session nothing can be authenticated
  (ADR-0005, amendment 2026-12-06, the design this follows). Decision 8 as written moves the companion to
  REPAIR_REQUIRED when "a pinned peer refuses RECONNECT". With no authenticated refusal possible, that transition
  could only be driven by a drop or a timeout that anyone in range can cause, and it would take a working pairing out
  of PAIRED on a forgeable signal. So the amendment keeps REPAIR_REQUIRED for local key loss and gives the user a hint
  instead. For a planned unpair while both phones are connected the session is there, so decision 10's amendment
  tells the other phone with a sealed Revoke instead of leaving it to reconnect for ever.
- **Unchanged.** Pairing stays QR only (revision 2, D19 item 1): no automatic fallback from RECONNECT to PAIRING, no
  reuse of a scanned payload after it expired or was consumed (a payload lives at most 120 s, serves every PAIRING
  attempt within that time, as the window's five failures expect, and its PSK is erased at key confirmation: PAIRING.md
  section 4), no pairing without the fresh QR on the gateway's screen, "already paired: unpair first" on the iPhone.
  The PB1 payload, the prologues, the window (120 s, single use, five failures), the commit at key
  confirmation, the storage and its protection, and the install binding are not touched. No new wire record; Revoke
  (EV1 field 25) exists since protocol 1.0 and its EV1 rules do not change.
- **Owner decisions:** accept or reject each amendment; for decision 10, also what happens to the iPhone's copy of
  the gateway's data after a remote Revoke (kept until deleted or until a new pairing commits, recommended, or cleared
  at once). The other owner questions of the design (the wording of the hint and of the removed-by-gateway text shown
  after a remote Revoke, the attempt rate until the battery run, and whether to equalise the refusal drop's timing
  later) are listed in ADR-0005's amendment.
