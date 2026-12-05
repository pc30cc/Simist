# ADR-0008 — L2CAP CoC channels next to the GATT control link

- **Status:** PROPOSED (2026-12-04). The BULK path ran on the phones on 2026-12-05 (below); the background observation
  and MEDIA on a phone are still open.
  - Host pieces (WS-L): LS1, prologue, offer book/check, CHANNEL authenticator: AUTOMATED_TEST_VERIFIED on the host.
  - Wiring (WS-W, `docs/workstreams/WS-W.md`): channel managers `L2capGatewayChannels` / `L2capCompanionChannels`
    (Kotlin `:protocol`, Swift `SimCompanionProtocol`; every failure path of decisions 2-6 host-tested in both
    languages), `l2cap_*` handled in both apps, `peripheral(_:didOpen:error:)` forwarded, a bound channel counted as
    in use for renewal, no channel opened or kept while the iPhone app is in the background, a debug BULK probe and
    `scripts/mac/lk1-l2cap-run.sh` / `lk1-l2cap-report.py` for the device evidence below. IMPLEMENTED; host parts
    AUTOMATED_TEST_VERIFIED, Android app BUILD_VERIFIED, iOS app compiled by CI only.
  - Device run with the owner (2026-12-05, TEST_RESULTS #158–#161, `evidence/EV-B03-L2CAP-1.json`), BULK with debug
    users, both apps in the foreground: run 3 PASS (offer, accept, KK channel handshake, bind, 20 records byte-equal
    at 135 kbit/s, a stale offer refused at message 1, the decline of an unused purpose, releases, control session
    unaffected). LE CoC `tx_mtu` 1251 / `rx_mtu` 65535 on the gateway. Run 2 found that Android ends the LE link 7.6 s
    after the last CoC channel closes when no GATT app of the gateway holds it; the gateway now holds it with
    `BluetoothGattServer.connect(device, false)` (4e06dac, LINK.md 5.3).
- **Context documents:** master spec §10 ("BLE L2CAP CoC", "CoreBluetooth"), §15, §20; `packages/protocol/LINK.md`
  sections 5.2 and 6; `packages/protocol/FRAMING.md` section 5; `packages/protocol/MESSAGES.md` section 5.7
  (`l2cap_offer`, `l2cap_bind`, `l2cap_release`, WS-P); `docs/product/2tell-old-comparison.md` (WS-L, verdict ADAPT
  DESIGN: the earlier project ran L2CAP CoC with a GATT fallback, a listener reopen ladder, a wake characteristic and an
  LE "pulse").
- **Decides:** how an L2CAP channel is opened, authenticated, framed and closed, and what runs in the background. It
  does not change the GATT control link, LK1, PB1 or the pairing.

## Context
- LK1 runs over GATT today and works on the phones (EV-B02-QRONLY-1, EV-B02-IOSREINSTALL-2). One Noise session covers
  all LF1 channels because GATT delivers every record in one order (LINK.md 5.2). Noise transport messages use
  implicit, sequential nonces: two transports that share one cipher state can reorder records and break decryption.
- Bulk transfers (history pages, contact lists) and, later, media need more throughput than GATT notifications give.
  An L2CAP connection-oriented channel (LE CoC) is a byte stream with credit-based flow control.
- The PSM of an Android LE CoC listener is assigned by the stack each time it listens, so the companion can only learn
  it from the gateway. The spec requires it to come from inside the authenticated session, never from discovery.
- The spec forbids keepalive tricks and perpetual background timers (§15, §20) and allows documented background modes
  only for their purpose; a restored CoreBluetooth peripheral is not trusted.

## Decision
1. **Control stays on GATT.** The LK1 session (handshake, Hello, heartbeat, commands, events, `l2cap_*` messages) always
   runs on the GATT link. L2CAP channels are auxiliary: one per purpose (`BULK`, `MEDIA`), opened on demand and closed
   when the work is done. A failed or closed channel never ends the control session; its work falls back to GATT
   (bulk) or stops (media).
2. **Offer.** The gateway opens an LE CoC listener with `listenUsingInsecureL2capChannel()` (security comes from Noise,
   not from LE pairing or bonding, which the product does not use) and sends `l2cap_offer{offer_id (16 random bytes),
   psm, purpose, valid_for_ms}` in the authenticated control session. An offer is single use and dies at
   `valid_for_ms` (monotonic clock, at most 30 s), on `l2cap_release`, or with the control session. The listener is
   closed as soon as its offer is used, expires or is released: no PSM stays open without an offer.
3. **Each channel is its own Noise session.** The companion connects to the PSM (`CBPeripheral.openL2CAPChannel`) and
   runs a new handshake on the channel: mode `3` CHANNEL = `Noise_KK_25519_ChaChaPoly_SHA256` with the pinned static
   keys of the pairing, companion initiator, gateway responder. The prologue is the LK1 prologue
   (`"SimCompanion LK1 Noise v0"`, mode byte `3`) followed by the channel binding: `"L2"`, the control session's id
   (16 bytes: the first 16 bytes of its handshake hash), `offer_id` (16 bytes) and the purpose (1 byte). Only the two
   paired phones can finish it, and only for an offer of the current control session; a channel to a stale or
   foreign offer fails at message 1. Separate cipher states remove the cross-channel ordering problem; no key is
   derived by our own code (no custom cryptography).
4. **Bind.** The first record after the channel handshake is `l2cap_bind{offer_id, purpose}` (EV1, protocol 1.1) on the
   purpose's LF1 channel. The gateway accepts the channel only if the offer is open, unused, unexpired, of this
   control session and of the same purpose; then it marks the offer used and closes the listener. Otherwise it closes
   the channel and sends `l2cap_release{BIND_REFUSED}` on control. After the bind the channel carries only records of
   its purpose.
5. **Stream framing LS1.** On the channel every record is `u32 big-endian length || record` (FRAMING.md section 5):
   `1 ≤ length ≤ limit`; the limit is `max_channel_handshake_record_bytes` (256) until the channel handshake has
   finished, then `max_record_bytes`. The receiver accumulates partial reads, never allocates more than the declared
   and allowed length, and fails closed: length 0 or above the limit, or the stream ending inside a record, ends the
   channel. The sender keeps a bounded queue and resumes after partial writes. LF1 is not used on the channel: one
   channel carries one purpose, so nothing interleaves.
6. **Close.** Either side sends `l2cap_release{offer_id, reason}` on control and closes the stream; a stream that ends
   without a release is treated as `OPEN_FAILED` (or `SESSION_ENDED` when the control session ended). Records already
   delivered stay delivered; an operation that had not completed is reported by the operation journal as usual
   (never resent automatically).
7. **Background.** The companion uses the documented `bluetooth-central` background mode and CoreBluetooth state
   restoration for the GATT control link only. A restored peripheral is untrusted until a new RECONNECT handshake.
   **No application keepalive in the background:** while the companion app is in the background it sends no LK1
   heartbeat and keeps no L2CAP channel open; link loss is detected by the BLE supervision timeout and by the next
   operation. The LK1 heartbeat (LINK.md 5.1) runs only while the companion app is in front or an operation or channel
   is active. The earlier project's 3-minute wake and 30-second LE pulse are not taken. The gateway keeps its existing
   `connectedDevice` foreground service; it opens no listener in the background without an offer.

   **Amendment (coordinator, 2026-12-04; WS-G).** One narrow exemption, for a call only: the MEDIA channel of an active
   CallKit call is kept when the companion app goes to the background (the screen locks during a call), and a MEDIA
   offer is accepted in the background while that call is up. The app tells the channel manager with
   `keepInBackground(MEDIA, true)` when CallKit has a call and `keepInBackground(MEDIA, false)` when it has none (Kotlin
   and Swift managers, host-tested with the same cases); clearing it in the background releases the channel at once.
   Only MEDIA can be kept; every other channel is still released and every other offer still declined in the
   background. The iPhone app declares the documented `UIBackgroundModes` `audio` for this and nothing else: it is used
   only while CallKit's audio session is active for a call (the audio engine runs between CallKit's `didActivate` and
   `didDeactivate`, with real call audio). No `voip` mode, no PushKit, no silent audio, no timer, no application
   keepalive; the LK1 heartbeat rules above are unchanged. Whether iOS actually keeps the L2CAP channel and the GATT link
   alive with a locked screen during a call is to be measured on the phones, not assumed (G2-MEDIA, ADR-0006).

## Consequences
- New host pieces (Kotlin `:protocol`, Swift `SimCompanionProtocol`, Python reference with vectors): LS1 framer and
  deframer with partial reads and limits; the channel prologue builder; a gateway `L2capOfferBook` (open, use, expire,
  release, end of session) and a companion offer check; the CHANNEL mode in the authenticator with a channel-only
  keyring. Then the platform adapters: Android listener and `BluetoothSocket` streams; iOS `CBL2CAPChannel` streams.
- The secure-session wrapper needs no change: it already takes a prologue and exposes the handshake hash.
- A channel handshake costs one round trip and a half (KK) per channel. Channels are opened only for transfers that
  need them.
- Open questions: whether iOS keeps an L2CAP channel open in the background (to be measured, not assumed); the LE CoC
  credits (the MTU was measured: 1251 / 65535 on the SM-A185N, TEST_RESULTS #161); whether media ever uses L2CAP
  (ADR-0006; G2-MEDIA).
- Evidence needed before ACCEPTED: host tests and vectors in both languages; a device run with the owner (offer, bind,
  bulk transfer, refused stale offer, release, control unaffected by a channel failure) and a background observation.
