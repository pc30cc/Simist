# LK1 — Link lifecycle (version negotiation's host, the transport's manager)

Status: **DOCUMENTED + host-implemented** (2026-12-04). The pure state machine and its constants
(control plane), the `UnitTransport` / `RecordLink` data plane and the `BoundedUnitQueue` send
queue are implemented and host-tested in Kotlin (`:protocol`) and Swift (`SimCompanionProtocol`).
The GATT device adapters (Android `GattServerTransport`, iOS `BLECentralTransport`) and the LT1
link test (section 8) are implemented in the apps; LT1 **passed on the real phones** (iPhone19,7 ↔
SM-A185N, 2 runs × 13/13, ATT MTU 517; `docs/TEST_RESULTS.md` #66, `evidence/EV-B03-LT1-1.json`). The state machine is not yet driven by a real transport: the AUTHENTICATE
phase needs ADR-0005 (B02).

This document is the single description of the link lifecycle. It is the contract the platform
transports (Android GATT server / iOS CoreBluetooth central, later L2CAP CoC) and the UI implement
against. Wire constants live in `constants.json → link`; the framing of records on the link is LF1
(`FRAMING.md`); version negotiation is NV1 (`NEGOTIATION.md`); the authenticated handshake is
ADR-0005 (not yet chosen-final).

## 1. Scope and non-goals

The link layer manages **discovery, connection, the authenticated handshake, version negotiation,
readiness and reconnect**. It does **not** decide whether a phone number may be called, whether a
peer is trusted, or whether a receipt is valid — those live above it (spec §10). It does not parse
application envelopes (EV1) or own call/SMS logic.

The state machine (`LinkStateMachine`) is **pure and deterministic**: no clock, no transport, no
crypto, no storage. The *driver* (platform code) performs I/O, arms timers, and feeds results back
as events. This keeps the lifecycle fully host-testable and identical on both platforms.

## 2. States (constants.json `link.states`, spec §10)

| State | Meaning | Timed? (phase) |
|---|---|---|
| DISCONNECTED | idle; no link, no attempt in progress | no |
| DISCOVERING | scanning/advertising for the paired peer | yes — DISCOVERY |
| CONNECTING | a peer was found; opening the transport | after link up — `gatt_setup` (20 s; no deadline while the connect is pending; 5.1 "Pending work") |
| AUTHENTICATING | transport open; running the ADR-0005 handshake | yes — AUTHENTICATE |
| NEGOTIATING | handshake done; running NV1 version negotiation | yes — NEGOTIATE |
| READY | authenticated, negotiated; records may flow | no (app traffic) |
| DEGRADED | READY but link quality dropped; grace timer running | yes — degraded_grace |
| RECONNECTING | link lost mid-session; backing off then retrying | no (driver paces backoff; the central scans throughout, 5.1 "Pending work") |
| REVOKED | trust revoked; terminal until an explicit reset | no |

## 3. Session epoch (the anti-stale rule)

Every asynchronous result the driver feeds back carries the **epoch** it was started under. The
machine increments `epoch` whenever a fresh connection attempt begins — entering CONNECTING
(`PeerFound`) and re-entering AUTHENTICATING after a successful reconnect (`ReconnectSucceeded`).
An event whose epoch no longer equals the current one is **ignored as stale** (rejection
`STALE_EPOCH`), so a superseded connection's late callbacks cannot mutate the new session. This is
the mechanism for spec §10's rule: *"A previous session's tasks must not mutate the new session."*
User-driven events (`StartDiscovery`, `Stop`, `Revoked`) are not epoch-tagged.

A successful reconnect **always** returns through AUTHENTICATING, never straight to READY: the
session is authenticated afresh after any reconnect or process restart (spec §11 key requirements).

## 4. Transition table

Each row: trigger → next state, [driver actions], user indication. "—" = no action / no indication.
Any (state, event) pair not listed is rejected `ILLEGAL_TRANSITION` with no change (the machine is
total: every pair is defined, and rejections are inert). Timeouts use the duration for the current
state's phase; `degraded_grace` for DEGRADED; `gatt_setup` for CONNECTING, armed at link up (EV-B04-BG-3 F12; until
then CONNECTING used `connect`, which now only bounds a reconnect attempt's scan window).

### Global (valid from any state unless noted)
| Trigger | Next | Actions | Indication | Notes |
|---|---|---|---|---|
| Revoked | REVOKED | cleanup(current) + ERASE_TRUST | REVOKED | from every state except REVOKED (there: illegal) |
| Stop | DISCONNECTED | cleanup(current) | DISCONNECTED | from every state except DISCONNECTED (there: illegal). From REVOKED this is the only exit, to allow re-pairing |

`cleanup(current)` = STOP_SCAN then CLEANUP when leaving DISCOVERING; otherwise CLEANUP.

### DISCONNECTED
| Trigger | Next | Actions | Indication |
|---|---|---|---|
| StartDiscovery | DISCOVERING | START_SCAN | SEARCHING |

### DISCOVERING
| Trigger | Next | Actions | Indication |
|---|---|---|---|
| PeerFound | CONNECTING | STOP_SCAN, OPEN_CONNECTION | CONNECTING | *(epoch++)* |
| Timeout (DISCOVERY) | DISCONNECTED | STOP_SCAN, CLEANUP | DISCONNECTED |

### CONNECTING
| Trigger | Next | Actions | Indication |
|---|---|---|---|
| Connected | AUTHENTICATING | BEGIN_HANDSHAKE | CONNECTING |
| Timeout (CONNECT) / LinkLost / Failed(CONNECT) | RECONNECTING | SCHEDULE_RECONNECT | RECONNECTING |

The CONNECT timer is armed when the port reports **link up**, not on entering CONNECTING (section 5.1 "Pending
work"): until then a pending connect is a wait for the peer and has no deadline. The table itself is unchanged.

### AUTHENTICATING
| Trigger | Next | Actions | Indication |
|---|---|---|---|
| Authenticated | NEGOTIATING | BEGIN_NEGOTIATION | CONNECTING |
| Failed(AUTHENTICATE) | DISCONNECTED | CLEANUP | DISCONNECTED | *definitive: wrong peer / bad key; discard state, do not retry the same state* |
| Timeout (AUTHENTICATE) / LinkLost | RECONNECTING | SCHEDULE_RECONNECT | RECONNECTING | *transient* |

### NEGOTIATING
| Trigger | Next | Actions | Indication |
|---|---|---|---|
| Negotiated | READY | ENTER_READY | CONNECTED |
| Failed(NEGOTIATE) | DISCONNECTED | CLEANUP | DISCONNECTED | *definitive: NV1 rejection (incompatible versions/roles)* |
| Timeout (NEGOTIATE) / LinkLost | RECONNECTING | SCHEDULE_RECONNECT | RECONNECTING |

### READY
| Trigger | Next | Actions | Indication |
|---|---|---|---|
| QualityDropped | DEGRADED | — | DEGRADED |
| LinkLost | RECONNECTING | SCHEDULE_RECONNECT | RECONNECTING |

### DEGRADED
| Trigger | Next | Actions | Indication |
|---|---|---|---|
| QualityRecovered | READY | — | CONNECTED |
| Timeout (degraded_grace) / LinkLost | RECONNECTING | SCHEDULE_RECONNECT | RECONNECTING |

### RECONNECTING
| Trigger | Next | Actions | Indication |
|---|---|---|---|
| ReconnectSucceeded | AUTHENTICATING | BEGIN_HANDSHAKE | CONNECTING | *(epoch++; fresh session)* |
| ReconnectExhausted | DISCONNECTED | CLEANUP | DISCONNECTED | *the driver counts attempts against `reconnect.max_attempts` and paces `reconnect.*_backoff_ms` with ±`jitter_ratio_percent`* |

### REVOKED
Terminal. Only global `Stop` leaves it (→ DISCONNECTED). Every other event: `TERMINAL`.

## 5. Driver responsibilities (transport-adapter contract, spec §10)

The driver owns the transport and the clock. For each state it must:

- **Arm one timer** on entering a timed state (duration from `link.timeouts_ms`), cancel it on
  leaving, and feed `Timeout` tagged with the epoch recorded on entry. CONNECTING's timer is armed at
  link up instead (section 5.1 "Pending work").
- **Tag every async result** (`Connected`, `Authenticated`, `Negotiated`, `LinkLost`,
  `QualityDropped/Recovered`, `Failed`, `PeerFound`, `ReconnectSucceeded/Exhausted`) with the epoch
  current when the underlying work started, so superseded work is dropped.
- **Perform the actions** returned, in order: start/stop scan; open/close the transport; begin the
  ADR-0005 handshake; begin NV1; enter the ready data path; schedule a jittered reconnect; clean up
  resources; erase stored trust on revoke.
- **Never** make a trust/authorization decision in the transport; expose the real payload limit
  (effective MTU) and backpressure, and report link state and errors upward.

The spec's transport responsibilities (`start/stop discovery; connect/cancel; payload limit;
read/write bounded records; readiness/backpressure; link state + errors; close; diagnostics`) are
split across two planes:

- **Control plane** — discovery, connect/cancel, link state and errors: the driver plus
  `LinkStateMachine` (sections 2–4).
- **Data plane** — implemented: `UnitTransport` carries bounded units and exposes the payload limit
  (`maxUnitBytes`, the effective MTU); `RecordLink` fragments outgoing records into LF1 units sized
  to it and reassembles incoming units into records with `LinkReassembler`, reporting LF1 errors
  upward. A `RecordLink` is created when a connection opens (the handshake already runs over LF1
  records) and discarded when the connection ends, so per-channel record sequence numbers restart
  at 0 with every connection. A record the encoder
  rejects (empty or too large) sends nothing and does not advance the sequence.
- **Readiness / backpressure:** `BoundedUnitQueue` (both languages) holds outgoing units with hard
  limits on count and bytes (adapters use 8 192 units / 256 KiB: one maximum record fragmented at
  the smallest MTU fits with room to spare). A full queue throws and enqueues nothing; the adapter
  then fails the link rather than buffering without limit. Each adapter drains it at its
  platform's pace: the Android GATT server keeps **one notification in flight** and sends the next
  on `onNotificationSent` (retrying after 5 ms when the stack reports busy); the iOS central
  writes **while `canSendWriteWithoutResponse`** and resumes on
  `peripheralIsReady(toSendWriteWithoutResponse:)`. A notification that completes with an error
  fails the link, because a lost unit would desynchronize LF1 reassembly at the peer. L2CAP
  stream partial writes will need the same treatment.

The GATT transports implement `UnitTransport`: Android `GattServerTransport`
(`apps/android/app/.../gateway/link/`) and iOS `BLECentralTransport`
(`apps/ios/App/SimCompanion/Link/`). The effective unit size is `min(ATT_MTU - 3, 512)` on both
sides (512 = the ATT maximum attribute value); Android learns the MTU from `onMtuChanged` and uses
20 bytes until then.

### 5.1 `LinkDriver` (implemented in both languages; run on the phones, unauthenticated: TEST_RESULTS #82, #86–#89)

`LinkDriver` (Kotlin `:protocol`, Swift `SimCompanionProtocol`; the two mirror each other) is the
driver of this section. Platform code supplies a `LinkPort` (central: scan / connect; peripheral:
advertise; `openConnection` is a no-op there), a `LinkClock` (one-shot timers) and a
`LinkAuthenticator`; it reports `peerFound`, `linkUp`, `connected(transport)`, `connectFailed` and
`linkLost(transport)` back.

- **Serialization.** Every input (app call, port callback, timer, record) is queued and processed
  one at a time on the caller's single context (Android: one Handler thread; iOS: the main queue).
  Re-entrant calls made while an input is processed are queued behind it.
- **Timers.** One timer per timed state (DISCOVERING, CONNECTING, AUTHENTICATING, NEGOTIATING,
  DEGRADED), tagged with the state it was armed in and the epoch; it is cancelled on every accepted
  transition. CONNECTING's is armed at link up, not on entry ("Pending work" below).
- **Stale connections.** Callbacks carry the transport they concern; a loss or record from any
  transport other than the current one is ignored.
- **`connected`** means units can flow both ways: the central reports it after service discovery
  and enabling notifications, the peripheral when the central has enabled notifications. A
  peripheral's `connected` while DISCOVERING implies `PeerFound`. **`linkUp`** comes before it: the
  central's `didConnect`; the peripheral's central connection, before the central subscribes ("Gateway link up"
  below; until EV-B04-BG-3 F12 the peripheral reported both together at the subscription).
- **AUTHENTICATING.** `BEGIN_HANDSHAKE` creates the `RecordLink` and starts the authenticator;
  records arriving meanwhile go to the handshake. Success yields a `SecureSession` (session id,
  seal/open for one record each way, `authenticated` flag); failure is definitive.
  `DevelopmentNoAuthentication` is **not authentication**: development builds only until ADR-0005
  (B02) is implemented; it completes at once, uses the all-zero session id as a visible marker, and
  flags the session unauthenticated. Such sessions are transport tests, never G1 evidence.
- **NEGOTIATING.** `BEGIN_NEGOTIATION` creates an `EnvelopeReceiver` for the session and sends this
  side's Hello (sequence 1). Hello must be the first message received; on NV1 AGREED the driver
  sends Capabilities then Ready, and feeds `Negotiated` once its own Ready is sent and the peer's
  Ready received. NV1 REJECTED, any EV1 rejection, a message other than Hello / Capabilities /
  Ready / Close, or Capabilities / Ready before Hello: send Close(PROTOCOL_ERROR) and feed
  `Failed(NEGOTIATE)` (definitive). A peer Close(PROTOCOL_ERROR) is also definitive; any other peer
  Close is a link loss.
- **READY.** Ping is answered with Pong (correlation id = the Ping's message id); other bodies go to
  the app. A per-message EV1 rejection drops that message only; a fatal EV1 rejection, a record
  that fails `open`, or an LF1 error drops the connection (`LinkLost` → reconnect). Peer
  Close(USER_DISCONNECT) is a `Stop`; any other Close is a link loss.
- **Envelopes sent.** Random 16-byte message ids; `sequence` from 1 per session and direction;
  `sent_session_ms` from the session start; `protocol_major/minor` = the agreed version. A body
  whose envelope exceeds 65 536 bytes, or whose sealed record exceeds the peer's negotiated receive
  limit (1 024 bytes before NV1 agrees), is refused locally and nothing is sent.
- **Reconnect pacing.** Attempt n waits `min(16 000, 500 * 2^(n-1))` ms scaled by a uniform factor in
  [0.75, 1.25]; each attempt starts discovery and, while it only scans, lasts at most `connect` (10 s); from
  link up `gatt_setup` (20 s) bounds its service discovery and subscribing.
  An attempt that opens a connection feeds `ReconnectSucceeded` (fresh epoch, fresh handshake); after 6 failed
  attempts the driver feeds `ReconnectExhausted`. The counter resets on READY. The central's rules for the
  back-off and for an attempt that found the peer are under "Pending work" below; the peripheral's pacing is
  unchanged, but a central's connection is its attempt's link up ("Gateway link up" below).
- **Gateway link up** (the peripheral; EV-B04-BG-3 F12; PROPOSED, host-tested only; ADR-0009 amendment 2026-12-06).
  The gateway reports `linkUp` when a central connects (GattServerTransport's first `STATE_CONNECTED`), once per
  connection, before the central subscribes; at the subscription only if the connection was not seen. While
  DISCOVERING, and in every state but RECONNECTING, it changes nothing: `PeerFound` comes with `connected` at the
  subscription, as before, and nothing is logged. In RECONNECTING it is the attempt's link up: the attempt's limit
  becomes `gatt_setup` from the central's connection (`central connected: it must subscribe within 20000 ms`), no
  longer the attempt's 10 s window from its start; a central that connects during the back-off starts the attempt
  at once (`reconnect attempt n: central connected during the back-off, the attempt starts now`) instead of being
  closed at its subscription. A central that goes before subscribing, after its link up was reported, is a failed
  connect for the driver (`reconnect attempt n: the central disconnected before subscribing`); one that never
  subscribes ends the attempt at the limit (`the central did not subscribe in time`). The driver is told nothing more
  about a connection it closed itself (`closeConnection`) until the central disconnects: a subscription that still
  comes on it is no link up, and its disconnect no failed connect. The session still gives such a subscription to the
  driver, and a connection given to the driver in RECONNECTING without an attempt is closed (`connection in
  RECONNECTING: closed`); since the session reports link up before every other connection it gives the driver, that is
  only a subscription after its attempt ended (one that comes once the next attempt runs is taken by it, as before).
  Before the review of this change such a subscription was told as a new link up and started an attempt on the
  connection the driver had just dropped. Evidence: B9 #1 of EV-B04-BG-3, where the gateway cut two connections by its
  attempt window, 3.5 s and 2.0 s after the iPhone connected, and closed one in its back-off. Bookkeeping per
  connection: `CentralLinkUp`, and its use by `GatewayLinkSession` (gateway app, JVM-tested: `CentralLinkUpTest`,
  `GatewayLinkSessionTest`, and `LinkTestControllerLinkUpTest` for the link test controller's forwarding of the GATT
  server's central events to the session). The gateway also logs the subscribe time: `notifications enabled (N ms
  after the central connected)`. Tests (both languages, same names):
  `aPeripheralReportsLinkUpAtTheCentralsConnection`, `aCentralThatConnectsDuringThePeripheralsBackOffIsUsed`,
  `thePeripheralsAttemptCountsFromTheCentralsConnection`, `aCentralThatGoesBeforeSubscribingEndsThePeripheralsAttempt`;
  with the refusal contract (5.2 "Failure", added at the merge of both): a central that starts the attempt during the
  back-off and whose RECONNECT the gateway refuses is dropped once, in the failure's driver turn, and the gateway then
  takes its idle pause, not the reconnect back-off, with no failed connect for the subscribed central
  (`aRefusedCentralThatStartsThePeripheralsAttemptIsDroppedAndTheGatewayPausesIdle`).
- **Exchange limits** (EV-B04-BG-3 F12; PROPOSED, host-tested only; ADR-0009 decision 5(a) amendment 2026-12-06).
  `negotiate` is 15 s (5 s before) and the GATT setup after link up has its own limit, `gatt_setup` (20 s; before it
  used `connect`, 10 s, which now only bounds an attempt's scan window). In B9 #1 of EV-B04-BG-3, right after an iPhone
  restart, the iPhone ran seconds slow for about 100 s (cause UNKNOWN): the gateway cut one connection by its 10 s
  subscribe guard and two by NEGOTIATE (as the KK responder it enters NEGOTIATING when it sends message 2, so its
  window also covers the iPhone reading message 2 and sending Hello). Both limits stay bounded: an exchange that does
  not finish still fails within them (owner rule). Costs: a replayed KK message 1 (the gateway answers it, then waits
  for a Hello that never comes) holds the gateway's responder for 15 s instead of 5 s; a stray central that connects
  and never subscribes holds the gateway, which serves one central at a time, for up to 20 s instead of 10 s
  ("Transport guards" below). No device run has used these limits yet. Tests: `gattSetupAfterLinkUpStillTimesOut`
  (both languages), the constants parity tests, and
  `GattServerTransportAdapterPowerTest.aCentralThatDoesNotSubscribeIsDroppedAfterTheGattSetupLimit` (gateway app).
- **Pending work** (the central; PROPOSED, host-tested only; ADR-0009 amendment 2026-12-05; EV-B04-BG-1 B9,
  TEST_RESULTS #173 F5). A suspended iPhone app runs only when a Bluetooth event wakes it, and its timers may fire
  late or not at all (iOS's clock does not advance in sleep). After an iPhone restart its background scan found the
  gateway (`BLE CONNECTING` 14:45:57.7) and the connect stayed pending without completing (the gateway
  logged no central): at least about 20 s and most likely about 38 s, until the owner opened the app (14:46:35.7); see
  the next sentence and the record's corrections. The CONNECTING timer, armed on entry, fired about
  9.7 s late (14:46:17.4; the log does not show what ran the app then) and moved the driver to RECONNECTING, but it
  cancelled nothing: no transport had been adopted, so the connect stayed pending. Most likely the back-off's own
  timer ran only when the owner opened the app, and that attempt's transport replaced the pending connect (an
  inference: the attempt's `BLE SCANNING` line is missing at both candidate times and the capture is shown to drop
  lines, so the timer may instead have run at about 14:46:18, ending the connect after about 20 s, with a fresh
  background scan then not reporting the advertising gateway for about 18 s); the new connect, from a new scan,
  reached the gateway in about 0.26 s. (Corrected in review: an earlier text here said the timer ended the connect and that
  nothing was pending in the back-off.) So the deadline did not end B9's connect, and removing it alone would not
  have changed B9: under B9's conditions the rules below help only if (i) a pending connect completes when it has no
  deadline, (ii) the gateway's advertising address changes, so the scan kept next to the connect reports a new
  peripheral and wakes the app, or (iii) the app runs when the 30 s refresh is due (or the owner opens it). Why the
  B9 connect did not complete is not known (risk below). Rules:
  - *No deadline before link up.* `linkUp()` is a port input: the central reports it at `didConnect`, before service
    discovery. A pending connect has no deadline (waiting for the peer is not a failure). From link up the `gatt_setup`
    limit (20 s; 10 s, the `connect` constant, until EV-B04-BG-3 F12) bounds service discovery and subscribing, like the handshake: an exchange with
    the peer, so a late limit is **not** extended (the late-timer rule of "Liveness" does not apply to it). The
    handshake, negotiation and probe timeouts are unchanged. While DISCOVERING `linkUp` implies `PeerFound`. The
    peripheral (gateway) reports it at the central's connection ("Gateway link up" above): only in RECONNECTING does
    it change anything, and it logs none of the central's lines below.
  - *The scan runs until link up.* The companion's transport keeps its service scan next to a held gateway and a
    pending connect, and stops it at link up. For the link session the transport holds the gateway its scan finds
    (`BLE FOUND`, reported as `peerFound`) and connects only when the driver asks (`openConnection`), so the driver's
    pacing applies to every connect; the LT1 link test connects at once. A scan result for another peripheral
    replaces the held one, or the pending connect (an unbonded gateway's new address looks like a new peripheral;
    trust still comes only from the handshake); a connect that replaces a paced one keeps the rest of its start delay
    (`CentralLinkRules.replacementStartDelayMs`). A transport the port replaces (a new discovery, a stop, a close) is
    retired at once: it neither scans nor connects any more, also on a Bluetooth state change delivered before its
    deferred teardown (else it could take the scan over and its teardown would end the only scan). A pending connect
    that ends with a disconnect before link up ends the transport's scan too, as a failed one does; except a restored
    peripheral's pending connect, which is no failed connection and goes on with a new scan (*Restoration* below). `CentralLinkRules.scanResult` / `connectsOnOpen` / `scanRuns`
    (Swift, iOS only).
  - *Never wait with nothing pending.* At the start of each back-off the central drops what it left pending (a
    connect or a link no transport adopted) and its scan runs. Once an attempt found the peer it has no deadline
    until link up (the attempt's scan window then ends nothing). Attempts are still counted, and exhaustion still
    ends in DISCONNECTED (the app then starts discovery again for a stored pairing). A failed connect ends the port's
    scan too, so the driver scans again; `stop()` cancels a pending connect (also one with a start delay) and stops
    the scan. No exception: after rejected handshakes too the scan runs (*Rejection back-off* below; review round 6
    replaced the round-5 hold, which waited with nothing pending).
  - *A discovery during the back-off.* A discovery during the back-off starts the next attempt at once and connects
    at once: the back-off timer may never fire while iOS keeps the app suspended, and a background scan reports a
    peripheral once, so after that report only a pending connect can still wake the app for this gateway. A
    discovery is never held without a connect. After a lost session (from READY or DEGRADED), and while the attempts
    since found nothing, the connect starts at once. After a connection that failed once the peer was found
    (CONNECTING and later before READY, or an attempt past its scan), the back-off is still a real pause: the
    connect is issued at once with a start delay until the back-off ends (`LinkPort.openConnection(startDelayMs)`),
    timed by the platform's Bluetooth stack, not by a timer of the app (iOS: `CBConnectPeripheralOptionStartDelayKey`,
    public API since iOS 6, in seconds); a port that cannot delay connects at once. The count of such failures resets
    on READY and at every return to DISCONNECTED or REVOKED (stop, revoke, attempts used up, a discovery timeout, a
    definitive authentication or negotiation failure); a new round paces itself from its first failed connection.
    So a gateway that advertises but fails every connect is retried at the back-off's pace within a round, and each
    round starts with one connect at once. A link up during the back-off starts the attempt at once in either case:
    the link is already there.
  - *Rejection back-off (EV-B04-BG-2 F7; PROPOSED, host-tested only).* A definitive session-setup failure ends in
    DISCONNECTED (a rejected Noise handshake, Failed(AUTHENTICATE), or an NV1 rejection, Failed(NEGOTIATE)), and the
    iPhone app restarts discovery at once for the stored pairing's session, which never gives up (ADR-0009 decision 5).
    Without a pace a gateway that rejects every handshake is retried as fast as a connect, a GATT setup and one
    handshake message allow: EV-B04-BG-2 B12 logged 45 rejected handshakes in 78 s against the gateway's LT1 echo test
    (one about every 1.8 s, about 2 000 an hour). The central now counts such failures in a row and paces its next
    connect: after the n-th, no connect starts before `min(max_ms, base_ms * 2^(n-1))` ms have passed
    (constants.json `link.rejection_backoff`: 2 000 ms doubling to 300 000 ms, no jitter); from a peer's own
    `exclude_after_in_a_row`-th (12th) failure in a row on, that peer is also passed over for 300 s (below). An NV1 rejection
    counts too: it is as definitive and the app restarts after it the same way (the gateway's idle restart also pauses
    after both). BLE failures (a failed connect, a lost link)
    and timeouts (connect, GATT setup, authenticate, negotiate) are transient, go to RECONNECTING and are paced by
    the reconnect back-off: they neither count nor reset the count. Reset: an authenticated READY, `stop()` (the
    app's Stop; its Start also makes a new driver), `revoke()`, and `resetRejectionBackoff(why)`, which the app calls
    when it comes to the front (`app in front`, right before `refreshPendingConnect`) and for a pairing QR scanned
    while the session runs with the same keyring (`new pairing`; another keyring means Stop and a new session). Every
    reset also readmits the peers passed over (`LinkPort.readmitExcludedPeers`). DISCONNECTED, a discovery timeout and
    a round's end do not reset it. The count has no time window: rejections from different peers and encounters add
    up until a reset (so do each peer's own counts, below). Only a rejection counts, so a paired gateway that works is
    never counted and never passed over. A failure of this side before the peer sent anything on the connection (the
    iPhone's own key read: `no keys for RECONNECT` fails before message 1) is paced like a rejection but held against
    no peer (review round 7).
    **What is pending during the back-off (decision).** The back-off arms no timer: it is a start delay on the next
    connect, the mechanism of the paced connect above. After the failure the app's restart runs the scan
    (DISCOVERING); once the scan reports the gateway the connect is issued at once with the rest of the back-off as
    its start delay (`LinkPort.openConnection(startDelayMs)`, iOS `CBConnectPeripheralOptionStartDelayKey`), timed by
    the Bluetooth stack, so the pending connect can still wake the suspended app when the stack starts it. Every
    connect the driver asks for carries at least the rest of the back-off (also in RECONNECTING); a timer-driven
    refresh of a pending connect comes only after the back-off has ended (its window counts from the delayed start),
    and the app's refresh at the front follows the reset. So "never wait with nothing pending" holds through every
    back-off.
    **Passing a peer over (review round 6; per peer and for a window since review round 7; replaces the round-5
    hold).** The driver counts each peer's failures apart, by `LinkPort.lastPeer`: on the iPhone the CoreBluetooth
    identifier of the peripheral whose connection last became ready, which the driver only compares, keeps in memory
    until a reset and never logs (a port that cannot tell peers apart counts every peer as one). A failure is held
    against that peer only if the peer sent a record on that connection; this side's own failure before that (the
    key read above) blames no peer. At a peer's own 12th failure in a row since the last reset, and at each later
    one, the driver asks the port to pass that peer over for one back-off cap, 300 s
    (`LinkPort.excludeLastPeer(forMs:)`); each later failure of it starts its window again. Review round 7: with one
    shared count, a stray's twelve rejections followed by one rejection, one NV1 failure or one key-read fault on the
    paired gateway's first connection passed the gateway over at once, until the owner acted (host model, Swift and
    Kotlin). The iPhone's port keeps one window per identifier (`CentralLinkRules.PassedOver`, on `CLOCK_MONOTONIC`,
    which goes on while the phone sleeps), and while it runs its transports ignore that peripheral's scan reports
    (`CentralLinkRules.scanResult(…, excluded:)`): it is never held, connected to or used to replace a held peripheral
    or a pending connect. The scan goes on, so a Bluetooth event can still wake the app, and any other peripheral is
    held and connected to as before, at the back-off's pace (from the 9th on each delay is 300 s). A reset readmits
    every peer; a transport that only scans then starts a new scan, so that a readmitted peripheral is reported again
    (iOS reports a peripheral once per scan).
    **The window ends by itself (review round 7).** The identifier is not authenticated: iOS derives it from the
    over-the-air address, which every advertisement carries in clear (THREAT_MODEL TB1: nearby BLE is hostile). So a
    peer that advertises the service from the paired gateway's address while the gateway is away gets the gateway's
    identifier passed over; with a set that lasted until a reset, that outlasted the peer (the gateway, back and
    healthy, stayed passed over until the owner opened the app; host model). Now, once the window has ended, the
    peer's next scan report counts again. Since iOS reports a peripheral once per scan, that is the next new scan. In
    front a scan that only ignores reports ends at the discovery timeout and the app starts a new one, so the gateway
    reaches an authenticated READY at the first scan after the window, at most one discovery window (30 s) later
    (tests `aPeerPassedOverIsLookedForAgainAfterItsWindow`, Swift and Kotlin, with the scan pending all along). **In
    the background this is weaker:** a discovery timer that runs late is armed again instead of ending the scan, so a
    new scan starts only when the app runs at that moment for another reason, after a failure, or at the front (a
    reset). A peripheral the running background scan already reported, and ignored during its window, is therefore
    reported again only then, unless iOS reports it anew after it went away and came back (UNKNOWN, device questions
    in *Risk* below). No timer was added for the window's end: it would not run in a suspended app either.
    **What the window bounds, and what it does not (review round 7).** Passing a peer over is the bound that does not
    depend on the stack honouring the start delay, which is UNKNOWN for a suspended app (*Risk* below), but only for
    a peer that keeps its identifier: such a peer gets 12 connects (back to back if iOS ignores the delay, about 20 s
    at EV-B04-BG-2's pace), then at most one per window (300 s), also when iOS ignores the delay. It bounds nothing
    for this side's own failure before the peer sent anything (the key read above), which passes no peer over, also
    with a gateway that keeps its identifier: only the start delay paces it, and if iOS ignores the delay a
    persistent key-read fault is retried back to back, as fast as a connect and a GATT setup allow (about every 2 s),
    for as long as it lasts (host model, review round 8: one hour of it with the delay ignored, 102 connects in one
    burst, stopped only by the harness, none passed over; 21 in the hour with the delay honoured; round 6's shared
    count passed the gateway over at the 12th instead). A new identifier is a new peer to the count: with AOSP's
    rotating private address (every 7 to 15 min, ASK-1 notes) that is up to 12 more per rotation; and a responder
    whose every new advertisement gets a new address (the gateway app stops
    advertising while a central is connected and starts again after the disconnect) is not bounded by the window at
    all if iOS also ignores the delay (one attempt about every 1.8 s, as in EV-B04-BG-2 B12; review round 7's host
    model of the shared count: 101 rejected connects in one burst, stopped only by the harness; with the per-peer
    count no identifier reaches twelve, so none is passed over, which changes nothing for that pace). With the delay
    honoured the back-off still paces it (from the 9th failure in a row one connect per 300 s, whoever the peer).
    Both device facts are UNKNOWN.
    **A stray and the paired gateway (review round 6, narrowed in review round 7).** The iPhone connects to any
    peripheral that advertises the public service UUID (identity comes only from the Noise handshake), so anything
    that does so and answers message 1 is counted: the LT1 echo test of an unpaired gateway (allowed without an
    opt-in; a paired gateway refuses it since c8770c7 unless a debug build was launched with
    `sc_link_unauthenticated`, EV-B04-BG-2 F8), or any hostile peer. The round-5 hold stopped the whole central, so
    such a peer in range for about 24 minutes (about 20 s if iOS ignores the delay) left the paired iPhone
    DISCONNECTED with nothing pending after it was gone, also with the real gateway back in range, until the owner
    opened the app (review round 6, host model). Now a stray's failures are never held against the gateway: after a
    stray's twelve, one rejection or one key-read fault on the gateway's connection passes nothing over and the
    gateway reaches READY by itself (tests `aStraysRejectionsNeverPassThePairedGatewayOver`); a stray with its own
    stable identifier gets 12 connects and then one per window, and the gateway is connected at most one back-off
    (300 s) after its scan report, at once if iOS ignores the delay (tests
    `aStrayResponderNeverKeepsTheCentralFromItsGateway`). What a stray in range can still do: a newer scan report
    replaces a held peripheral or a pending connect (`CentralLinkRules.scanResult`, last report wins, the replacement
    keeping the rest of the start delay; this is what lets a delayed connect follow the gateway when its address
    changes meanwhile, B9). So a stray that changes its identifier faster than the back-off's delay is always the
    latest report and takes every paced connect, and the gateway gets none while that stray stays (at the back-off's
    pace if iOS honours the delay, unpaced if not); once it has gone the gateway reaches READY within about one
    back-off (tests `withThePortsScanRulesAStrayKeepsTheGatewayAwayOnlyWhileItIsThere`, a World with the port's scan
    rules: the scan runs next to a held peer and a pending connect and a newer report replaces them). A stray that
    advertises from the gateway's own address gets the gateway passed over for a window, as above. Neither outlasts
    the stray, except through the background caveat above; a present attacker could also jam the radio. Not chosen:
    keeping a held or pending connect on the last authenticated peer's identifier during a back-off. When the
    gateway's address changes during a delayed connect (an unbonded Android gateway's private address rotates), the
    connect to the old identifier never starts, the newer report could no longer replace it, and in the background
    nothing would wake the app to re-issue it: the B9 stall again.
    **Trade-off (battery against recovery).** With the delay honoured the attempts come at 0, 2, 6, 14, 30, 62, 126,
    254, 510, 810, 1 110 and 1 410 s, each later by the time the earlier attempts took until their rejection (about 1
    to 2 s each in EV-B04-BG-2): at most 5 in any minute (the first), 12 in about 24 minutes and then at most one per
    300 s window to that peer (12 an hour), instead of about 2 000 an hour; no single wait is longer than 300 s.
    Recovery: once the gateway accepts again the next attempt succeeds, at most one back-off later (2 s after one
    rejection, never more than 300 s; a gateway passed over: **Accepted** below), or at once when the owner opens the
    app. For EV-B04-BG-2 B12's timing (the LK1
    start about 96 s after the echo start) the iPhone would have reached READY about 40 s after the LK1 start (its
    7th attempt, about 131 to 135 s after the first rejection: the schedule plus about 1 to 1.7 s per rejected
    attempt), instead of 1.6 s (an estimate, if iOS honours the delay). What the count can see is narrower than "a
    gateway that refuses us" (corrected in review round 5): a responder that does not run LK1's handshake at all and
    answers message 1 (the LT1 echo test, a malformed or hostile peer: the companion's initiator rejects the answer),
    an NV1 incompatibility (the builds' protocol versions do not meet), and a local failure (`no keys for
    RECONNECT`, paced, blaming no peer). **Accepted:** a paired gateway that itself failed 12 times in a row (an NV1
    skew then fixed by updating the gateway app, or B12's echo test followed by the LK1 session on the same gateway)
    is passed over a window at a time: in front it is connected again at the first scan after its window (at most
    about 330 s after its last failure), in the background at the next new scan (above) or at once when the owner
    opens the app, perhaps sooner under a new identifier (whether iOS reports an unbonded Android gateway whose
    private address changed as a new peripheral is UNKNOWN). The iPhone's own key read failing never passes the
    gateway over, however often: it is paced like a rejection (the session does not start before the first unlock,
    it waits for protected data, and the key is readable after it, `AfterFirstUnlockThisDeviceOnly`, so such a
    failure is a Keychain fault, not the lock screen). Retrying at the 300 s cap for ever with no exclusion (at most 12
    an hour) bounds nothing if iOS does not honour the start delay; the window keeps that pace for a peer with one
    identifier also then, but not for the key read, which is retried that way (*What the window bounds* above).
    **Unanswered handshakes and the not-answered hint** (ADR-0005 amendment 2026-12-06, decision 3, PROPOSED;
    diagnostics only; host-tested only). A gateway re-paired with another iPhone, reinstalled (new keys), unpaired
    while the iPhone was away (no pin), or another gateway running this app refuses the companion's RECONNECT message 1
    (Noise KK's `e, es, ss` does not decrypt there, or there is no pin): it sends nothing and drops the central (5.2
    "Failure", the refusal contract). The companion sees a lost link in AUTHENTICATING or, where the drop does not reach
    it, its authenticate timeout, both transient (RECONNECTING), never a rejection: nothing is counted as a rejection and
    nothing is passed over (tests `aGatewayWithOtherKeysIsNoRejection`, `aRefusedReconnectEndsAuthenticatingAtTheGatewaysDrop`,
    `withoutTheGatewaysDropTheAuthenticateTimeoutStillBounds`). A gateway gone out of reach after message 1, a device
    posing as the gateway that stays silent or drops, and a jammed link end the same way; nothing tells them apart. So
    the central, and only the central, counts in memory each **unanswered handshake**: the link ended by one of exactly
    two sources, the transport's loss (`onLinkLost` / `linkLost`: a disconnect, iOS's `didModifyServices`) or the
    AUTHENTICATING timer (`authenticate_timeout_ms`), while in AUTHENTICATING, after this side's first handshake record
    was handed to the transport (a send that throws marks nothing) and before any whole record from the peer on that
    connection. Not counted: a failed connect and the GATT setup timeout (CONNECTING: no handshake record was sent; a
    link that is lost before the connection opened reaches the driver as a failed connect), a first record whose send
    threw, a handshake that sends nothing first, this side's own failure before it sent (`no keys for RECONNECT`, which
    stays on the paced, blame-free rejection path above), a connection on which the peer sent a record (the LT1 echo
    test, a stray or malformed responder: the rejection path above), an LF1 error from the peer (it sent bytes), this
    side's own close (`closeSession`, `stop`), and anything in NEGOTIATING. The driver ignores the mode: an unanswered
    PAIRING counts alike and changes nothing either (the iPhone is to show the hint only while PAIRED, when every
    handshake is a RECONNECT).
    The count runs since the last **authenticated** READY, and only that READY resets it, or a new driver (the iPhone
    makes one at each Start of its session: after Stop, after an Unpair, and for a pairing scanned while the session
    runs with another keyring; the driver's own `stop` keeps the count, and so does a pairing scanned while the session
    already runs with that pairing's keyring, until its authenticated READY).
    Not reset by `resetRejectionBackoff` (`app in front`, `new pairing`), `refreshPendingConnect`, DISCONNECTED,
    `ReconnectExhausted`, a discovery timeout, a rejection, a peer passed over, or a development READY (never
    authenticated). The hint is due (`notRecognisedHintDue`) once at least `link.unanswered_hint.after_in_a_row` (6) are
    counted and the first of them ended at least `min_span_ms` (120 000 ms) ago on the driver's clock, computed when
    read: no timer is armed for it (on the iPhone that clock is uptime, so in real time the hint can only come later,
    never sooner). Neither the count nor the hint ever changes keys, the pin, a Keychain or Keystore item or its
    protection, the pairing state, the mode (no fallback from RECONNECT to PAIRING: pairing is QR only), a timeout, the
    pacing, a rejection count or a peer passed over; neither is persisted and nothing is sent. Against such a gateway
    the pace stays what it was: the reconnect back-off and its rounds and the gateway's idle pause (at most 16 s), about
    225 connections and handshakes an hour in a review model (round 5); no companion pace is added, because a pace
    driven by an unauthenticated count would let anyone in range slow the recovery to a healthy gateway. So the
    "another key or pairing" part of EV-B04-BG-2 F7 is now seen, not bounded. The driver exposes
    `unansweredHandshakesSinceReady` and `notRecognisedHintDue` (read on the driver's context; always 0 and false on
    the gateway); the iPhone's text under "Paired" that reads them is a later step of the amendment, not built. Tests
    (Kotlin and Swift, same names; mutations KP41–KP50, SP52–SP61, and KP58/SP73 for the due line logged again after a
    reset): the three above,
    `theHintNeedsSixUnansweredHandshakesOverTwoMinutes`, `onlyAnAuthenticatedReadyClearsTheHint` (also a second run
    after the reset, with its own due line),
    `aRecordFromThePeerMeansAnswered`, `anLf1ErrorFromThePeerIsNotUnanswered`, `aLocalCloseIsNotUnanswered`,
    `aLossBeforeTheFirstHandshakeRecordIsNotCounted`, `anUnansweredPairingIsCountedButChangesNothing`,
    `theGatewayNeverCountsUnanswered`. Nothing of this has run on the phones (device checks D1, D2 and D5 of the
    amendment). Logs (the app adds `LK1 `): one line per unanswered handshake, `handshake unanswered: the link ended
    (lost link | authenticate timeout) N ms after this side's first handshake record, before any record from the peer:
    K since the last authenticated READY (transient; nothing changed)`; once since the last reset, at the first
    unanswered handshake at which the hint is due, `handshake unanswered K times over S s since the last authenticated
    READY: the gateway may no longer know this iPhone, or the link is disturbed; nothing changed, the search goes on`;
    and at the authenticated READY that ends a count, `unanswered handshakes reset (authenticated READY) after K`.
    Logs (the app adds `LK1 `): one line per back-off, `handshake rejected N times in a row: next attempt in X ms`
    ("handshake" covers an NV1 rejection too), followed by ` (this side failed before the peer sent anything: no
    peer is held responsible)` for a local failure; from a peer's own 12th on `handshake rejected N times in a row, M
    by that peer: it is passed over for 300000 ms; the scan goes on, next attempt in X ms`; `rejection back-off: the
    connect starts in X ms`; `rejection back-off reset (WHY) after N rejected
    handshake(s) in a row` (WHY: `authenticated READY`, `stop`, `revoke`, `app in front`, `new pairing`). The iPhone's
    port: `BLE peripheral passed over for 300000 ms after rejected handshakes (N passed over); the scan goes on` (N:
    windows still running), `BLE N peripheral(s) passed over are looked for again` (at a reset), and `BLE no
    peripheral to pass over` if no connection became ready before (not expected). The app restarts discovery after every DISCONNECTED as before (`LK1 restarting discovery
    (round N)`), and its session screen shows the back-off under the phase (`N rejected handshake(s) in a row: the
    next connect starts later (rejection back-off).`, followed once a peer is passed over by ` K Bluetooth device(s)
    that kept rejecting are passed over for 5 minutes after each rejection; the search goes on for the others. Tap
    Stop, then Start, or leave the app and open it again, to try them at once.`; K counts identifiers, so a peer that
    changed its address counts once per address), read from the driver's `rejectedHandshakesInARow` /
    `peersExcludedAfterRejections` (review round 5: the phase alone read CONNECTING through each delayed connect).
  - *A pending connect is refreshed, not failed.* A connect still pending one discovery window (`discovery`, 30 s)
    after it was issued (for a delayed connect: after its start delay) is re-issued: the port's connect and scan are
    cancelled, a new scan starts (the iPhone stops a running scan first: iOS reports a peripheral once per scan and
    documents a repeated `scanForPeripherals` only as replacing its parameters), and the port connects to the first
    gateway the new scan reports, at once. It is neither a failure nor an attempt: the state, the attempt and the
    count stay as they are. The window counts from the connect the port actually issued: the port reports each
    connect it issues once asked (`connectStarted(startDelayMs:)` / `onConnectStarted`, a port input like `linkUp()`;
    the companion's transport issues a refreshed connect only at its new scan's report, and a replacing one at a newer
    advertisement), and the driver arms a new window from it (plus its start delay). When the timer runs, the refresh
    waits one turn of the driver's context, once, behind what is already queued: the Bluetooth event that woke the
    app goes first; a link up leaves nothing to refresh, and a connect the port issues meanwhile arms a new window.
    Every timer-driven refresh waits this turn, not only a late one: the driver's clock (iOS: uptime) stops while the
    phone sleeps, so how late a timer ran says little about how long the app was suspended (a timer more than
    `check_interval_ms` late is logged). Whether CoreBluetooth's `didConnect` is already queued when the timer runs
    is not known: if not, the refresh still cancels that completed connection, and a new scan and connect follow
    (in that wake if the app keeps running, else at its next wake). (Review round 4: the window used to count from
    the driver's ask and only a timer more than `check_interval_ms` late waited the turn, so a scan report 29.5 s
    into the window, or one that woke the app with the timer overdue, started a connect that the refresh cancelled
    0.5 s or one turn later; host tests and a CoreBluetooth stand-in, not a phone.) The app asks for the same when it
    comes to the front (`refreshPendingConnect`), also for a connect whose start delay has not ended (the owner is
    there): at `willEnterForeground`, and, when that did not mark the app in front, when its scene becomes active
    (where DIAG1 logs app-active; logged `app front state=S (became active)`): EV-B04-BG-1 B9 logged DIAG1's
    app-active at the owner's opening but no `app front` (ios-bg.txt:949-950), while B7's opening logged it (line
    790). Nothing happens without a pending connect, nor once the link is up (the GATT setup limit runs then). An
    earlier transport's deferred stop cancels only its own connect, never the new transport's connect to the same
    gateway, and clears the peripheral's delegate only if it is still its own (iOS keeps one `CBPeripheral` per
    peripheral, which the new transport may already have connected and made its delegate).
    Reason (B9): a connect stayed pending at least about 20 s (most likely about 38 s) while the gateway advertised
    without a restart (all of it in the shorter reading, its first ~29 s in the longer one); the connect issued, from a
    new scan, when the owner opened the app completed in about 0.26 s.
  - *Bluetooth not on.* A Bluetooth state other than powered on (off, resetting, unknown, …) fails a transport that
    held the gateway, had a connect pending or had the link up, since no other callback reports that loss: the
    driver gets `connectFailed` or `linkLost` and looks again. A transport that only scans waits for Bluetooth.
    `CentralLinkRules.bluetoothNotOn` (Swift, iOS only). The refresh above is the backstop if no state change is
    reported at all.
  - *Restoration.* A peripheral that iOS restores while a connect is pending (`CBPeripheralState.connecting`) is kept
    as the next transport's pending connect, not cancelled, when a session will run in the process, and cancelled
    (still offered later) when none will; only a restored connection is dropped (a new connection and a new
    handshake follow). A kept pending connect that completes before a transport took it over is dropped like a
    restored connection. A peripheral a transport connects to (also one its scan reported) is no longer offered for
    adoption, so a later transport cannot take it for a restored pending connect. A restored scan continues only with
    a session, or while a transport scans. When Bluetooth leaves powered on (off, resetting, unknown, no longer
    allowed or unsupported: the same states as for a transport; `unknown` too since review round 6), every restored
    peripheral not yet taken over is forgotten, with the restored scan: those connections,
    pending connects and the scan went with the radio and no callback reports them, and a restored connection whose
    drop had not yet reported its disconnect would otherwise stay listed and take the disconnect of a later
    connection to the same peripheral away from its transport (review round 5); a new scan finds the gateway.
    A forgotten pending connect that still completes has no owner and is dropped at once (above).
    `CentralLinkRules.restored` / `restoredScanContinues` / `forgetsRestored` (Swift, iOS only); `SharedCentral` only
    carries them out.
    A transport that takes over a kept pending connect reports it as found, and the driver runs a new handshake on
    the connection: a restored BLE link is never a session. A restored peripheral's pending connect that ends before
    link up (a failed connect, or a disconnect before `didConnect`) is **no failed connection** (EV-B04-BG-3 F12;
    PROPOSED, host-tested only; `CentralLinkRules.restoredConnectEnded`): the driver did not ask for or pace it, so
    the transport reports nothing to the driver, which stays in CONNECTING (no `Failed(CONNECT)`, no count of failed
    connections, no start delay on later connects); the transport takes over the next restored peripheral, or else
    starts a new scan (iOS reports a peripheral once per scan, and the running scan may already have reported the
    gateway) whose report the driver's pending ask connects to at once, without a start delay. A failed connect is
    cancelled, as any failed one; a disconnect is not (no second late didDisconnect). After an iPhone restart in B9 #1
    of EV-B04-BG-3 the restored connects failed and each counted, so the next connects went out paced, with start
    delays that iOS refused (`invalidParameters`). Any other connect, and a link that was up, fails as before.
    Test (Swift only; the rule and the driver with a port that carries it out):
    `aRestoredPendingConnectThatEndsBeforeLinkUpIsNotAFailedConnection`.
  - *Logs.* New lines only: `link up: service discovery and subscribing within N ms`, `reconnect attempt n: peer
    found during the back-off, the attempt starts now` (or `link up during …`), `reconnect attempt n: peer found
    during the back-off after k failed connection(s): connecting, the connect starts when the back-off ends, in N
    ms`, `reconnect attempt n: service discovery and subscribing timed out`,
    `pending connect refreshed (…): scanning and connecting again, not a failure`, `connect failure in S: looking
    again`, `refresh timer ran N ms late: this side was paused, a link up queued behind it goes first`, `BLE
    connection with no owner dropped`, `app front state=S (became active)`, `BLE FOUND
    (RSSI … dBm)`, `BLE CONNECTING (RSSI … dBm, replaces the pending connect[, starts in N ms])`, `BLE CONNECTING
    (RSSI … dBm, starts in N ms)`, `BLE FAILED (Bluetooth …)`, the restoration counts and `BLE restored peripheral(s) forgotten: N; they went with
    the radio, a new scan finds the gateway`; since EV-B04-BG-3 F12 `BLE restored peripheral's pending connect ended
    before link up (connect failed: … (domain code) | disconnected: …): not a failed connection; the next restored
    peripheral | a new scan` (never `BLE FAILED` or `BLE DISCONNECTED`; a `BLE SCANNING` and a `BLE CONNECTING` may
    follow it; the run report gives the restored connect the outcome `restored ended`, not `failed` or `replaced`), and
    connect errors with their domain and code (`BLE FAILED (connect failed: text (domain code))`).
    Since EV-B04-BG-3 F12 (option E, both drivers) the bounded exchange timers and the back-off timer say how late
    they fired, once per firing and only from 1 s late on: `S limit fired N ms late` (S: CONNECTING after link up,
    AUTHENTICATING, NEGOTIATING), `reconnect attempt n: GATT setup limit fired N ms late` and `reconnect attempt n:
    back-off timer fired N ms late`. A note only: the timer does what it did, a late limit is not extended, and the
    line never says `this side was paused` (that is the waits' rule above, unchanged); the renewal, idle and refresh
    timers and the attempt's scan window add no such line. Both apps also give their reporting keyring a clock, so
    each handshake's steps get one line of their own when it finishes or ends: `Noise M handshake steps as R: keys N
    ms, message k sent|read at N ms, …, finished at N ms` (or `ended at N ms before it finished`); `keys` is how long
    the keyring took to give the engine (keys are read per handshake), each time counts from the handshake's start, and
    the line is never appended to `Noise M as R` (the run report anchors that line's end). The iPhone's transport says
    `BLE send waiting N ms (at most k unit(s) queued), then sent` once at the end of a wait for the Bluetooth stack to
    take more writes that lasted at least 500 ms, and `BLE send waiting N ms (k unit(s) still queued) when the link
    ended` once when the link ends during one (`SendWaitMeter`, Linux-tested). At the first authenticated READY of a
    process the iPhone logs `restart summary (first authenticated READY of this process): iOS restored Bluetooth state
    yes|no, READY on a restored peripheral yes|no|unknown, restored connects ended before link up N[, process CPU N
    ms]` (`CentralLinkRules.restartSummary`): `SharedCentral` compares the identifiers of the peripherals iOS restored
    with the READY's peripheral in memory, and no identifier is ever logged. A DEBUG build launched with
    `-sc_start_delay_probe front|background` runs no link session and logs only its probe's `PROBE start delay …`
    lines (ADR-0009, amendment of 2026-12-06, option D). `BLE CONNECTING`, `on timeout`, `READY … authenticated
    session=N after N ms` and `timer ran N ms late` keep their formats. Tests of the EV-B04-BG-3 lines (both
    languages, same names): `boundedTimersThatFireLateSayHowLateOncePerFiring`,
    `theReportingKeyringTimesEachHandshakesStepsOnALineOfItsOwn`, and with the unanswered handshakes (added at the
    merge with the refusal work) `aLateAuthenticateTimeoutSaysHowLateAndIsStillAnUnansweredHandshake`: a late
    authenticate timeout logs its late line, then counts the unanswered handshake with the time since this side's
    first record, then ends AUTHENTICATING; Swift `TransportDiagnosticsTests` (send waits, the
    restart summary, the start-delay probe's plan, lines and waits).
  - *Risk (open).* Why the B9 connect did not complete is unconfirmed; the refresh bounds how long one pending
    connect is relied on, it does not explain it. As said above, these rules change B9's outcome only through (i),
    (ii) or (iii). UNKNOWN until run on the phones: whether a pending or re-issued connect completes for a suspended
    app; whether iOS honours a connect's start delay while the app is suspended or the phone sleeps (if it ignores
    the delay the connect starts at once: no stall, less pacing; a persistent failure of the iPhone's own key read is
    then bounded by nothing else, about one connect every 2 s while it lasts); whether the CoreBluetooth identifier
    of an unbonded Android peripheral changes after a reconnect (the gateway app stops advertising while connected
    and starts again after) or every 7 to 15 min with its private address, and whether a background scan reports a
    peripheral again after it went away and came back (the rejection back-off's exclusion bounds a peer only while
    it keeps its identifier, and a peer passed over comes back in the background only when it is reported again;
    review round 7, for the B12 and B9 re-runs); whether a new background scan reports the same
    gateway again after the running one is stopped (the refresh relies on it); whether the refresh timer fires in
    time while the app is suspended (the scan and the connect stay pending meanwhile); whether a kept restored
    pending connect completes; whether a `didConnect` that woke the app is already queued when the refresh timer runs
    (the one-turn wait above); how long a fresh background scan takes to report an advertising gateway (B9's
    alternative reading above: `BLE SCANNING` → `BLE FOUND`, or `BLE CONNECTING` for a refreshed connect, which has
    no FOUND line; the report's `scans` in the re-run); whether a connect aimed at an advertisement that had just
    stopped can complete (the gateway restarts advertising at every 30 s DISCOVERING timeout and between reconnect
    attempts; B9's first connect came 0.77 s after such a restart; the report's `gateway_advertising` next to
    `connects` in the re-run); whether `willEnterForeground` comes when the owner opens a process iOS launched in the
    background (B9 logged none; the scene-active fallback above covers it only if the scene's activation is
    reported then, as DIAG1's line was; the re-run notes whether `app front` and `pending connect refreshed (asked
    by the app)` follow DIAG1 at the RESTORE step). Known race, not a stall: a `didDisconnect` for a cancelled
    connect that arrives after a new scan reported the same gateway is routed to the new transport and fails it (its
    scan ends with it); the driver then retries at the back-off's pace. UNKNOWN there: whether CoreBluetooth still
    holds that transport's own connect pending, with no owner (the transport does not cancel it again, since a second
    cancel brings another late `didDisconnect`). If such a connect completes, `didConnect` finds no owner and cancels
    the connection at once (`BLE connection with no owner dropped`; its `didDisconnect` has no owner either): the
    gateway serves one central and stops advertising while connected, so an ownerless connection would hold it, unseen
    by any scan, until the gateway dropped it (review round 4, in a CoreBluetooth stand-in, not on a phone). **B9 re-run
    criterion:** READY before the owner opens the app (the background report's `ready_before_restore_step`), not
    the absence of a CONNECTING timeout: CONNECTING has no timer before link up any more, so "no connect timeout"
    passes even if the background connect never completes, and a GATT setup timeout after link up is not the F5
    signature. The owner gets the app READY before the run starts and must not open it before the RESTORE step: a
    READY after the app came to the front or left it (`app background`), or after an iPhone relay gap past the first
    unlock, is not judged (null, with a reason), and so is a missing iPhone READY line before the step (none, or the
    first after it) when the gateway's READY or SYNTH lines or an authenticated event show a session before the step
    (a capture gap). A READY lost in the capture's restart gap (the relay back at most 10 s after the first unlock) is
    read as true when the gateway's READY lies in that gap and an authenticated event in the background follows
    before the step with no app line or other gap in between (the reason says so). The restart's lines are taken from
    the owner's lock-screen step on. **Combination:** the re-run's B9 passes only with three true B9 occurrences and
    a true B13; any false occurrence fails it; a null occurrence is repeated (one more B9 or B13), never counted as
    true or false. `lk1-background-report.py` (from main) was changed right after the merge
    with main: `ready_before_restore_step` per occurrence (summarised as `iphone_restart_pass`, reported, not an
    exit-code check), `connect_timeouts` a diagnostic, and the lines above (`BLE FOUND`, each `BLE CONNECTING` with
    its start delay and outcome, the refreshes, the first link up; from review round 4 also `scans` and
    `gateway_advertising`) in `iphone_restart`. Report version 2 (`report_version` in its JSON; EV-B04-BG-3 F13,
    F14): the verdict still judges the first authenticated iPhone READY, whether the gateway also reached it or not
    (`verdict_ready_two_sided` says which), so the criterion above is unchanged; `first_authenticated_ready` and the
    restart timings use the first READY both phones reached (the iPhone's READY inside a gateway READY interval, 1 s
    allowed for the two clocks), and a READY only the iPhone reached is reported apart (`first_one_sided_ready`). An
    event whose probe Pong the gateway logged but whose `SYNTH recv` is not in the iPhone capture is `received: null`
    with its basis, not false (the Pong shows only that the iPhone's link received the record); `capture_line_gaps`
    (from the app's own transition and attempt lines, also an attempt number skipped or an attempt line without its
    `reconnect attempt N/6 in` back-off line; each with `since`, the last captured line before the loss, and `at`, the
    next line after it; listed in every window their stretch overlaps, and in `capture_line_gaps_outside_states` when
    it overlaps no state; a lower bound) are a diagnostic and never part of the verdict.
  Tests (both languages, same names): `aPendingConnectHasNoDeadlineBeforeTheLinkIsUp`,
  `gattSetupAfterLinkUpStillTimesOut`, `theCentralNeverWaitsWithNothingPending`,
  `aDiscoveryDuringBackoffStartsTheNextAttempt`, `aGatewayWhoseConnectsFailIsStillPaced`,
  `aConnectThatFailsInAnAttemptPacesTheNextOne`, `anAttemptStartedByItsTimerHasNoDeadlineOnceThePeerIsFound`,
  `aStuckPendingConnectIsRefreshedNotFailed`, `aLinkUpOutsideAPendingConnectStartsTheGattLimit`,
  `aConnectFailureOutsideAnAttemptLooksAgain`, `aConnectThePortStartedItselfRunsANewHandshake`,
  `aFrozenClockStillReconnectsOnAScanResult`, `aPeripheralReportsLinkUpAtTheCentralsConnection`,
  `aFrozenClockAfterAFailedConnectStillReconnects`, `aPacedConnectIsReissuedAtOnceWhenTheAppComesToTheFront`,
  `anOverdueRefreshLetsAQueuedLinkUpGoFirst`, `aScanReportThatWakesTheAppStartsAConnectTheRefreshKeeps`,
  `aConnectIssuedLateInTheWindowGetsAWholeWindow`, `aRefreshTimerAtMostFiveSecondsLateLetsAQueuedLinkUpGoFirst`;
  for the rejection back-off `aGatewayThatRejectsEveryHandshakeIsRetriedAtABoundedPace` (also with start delays
  ignored), `oneRejectionThenSuccessRecoversWithinTheFirstBackoff`, `theAppComingToTheFrontResetsTheRejectionBackoff`,
  `stopStartAndANewPairingResetItAndBleFailuresAndTimeoutsNeitherCountNorReset`, `aGatewayWithOtherKeysIsNoRejection`,
  `aStrayResponderNeverKeepsTheCentralFromItsGateway` (the world can put the LT1 echo test or a silent connection in
  the gateway's place, or add a stray echo responder next to it, which its scan reports first; its port passes peers
  over by identity for their windows, and its Bluetooth stack can ignore start delays); from review round 7
  `aStraysRejectionsNeverPassThePairedGatewayOver`, `aPeerPassedOverIsLookedForAgainAfterItsWindow`,
  `everyLaterRejectionPassesItsPeerOverAgainAndAnotherPeerIsCountedApart` (the stray's identity can be set, e.g. to
  the gateway's or a new one) and, Swift only, `withThePortsScanRulesAStrayKeepsTheGatewayAwayOnlyWhileItIsThere`
  (`portScanRules`: the scan runs next to a held peer and a pending connect, every peer is reported once per scan
  and a newer report replaces them, as the iPhone's port) and `aPeripheralIsPassedOverUntilItsWindowEnds`;
  Swift also the rule tests
  `aRestoredPendingConnectIsKeptAndAConnectionIsDropped`, `aReplacementConnectKeepsThePacingOfTheConnectItReplaces`,
  `aScanResultReplacesAPendingConnectUntilTheLinkIsUp` (also: a peripheral passed over is ignored at every stage),
  `aBluetoothResetEndsAPendingConnectOrLink`. The tests' world
  reports a peer once per scan (a connect asked before the report is pended at the report), starts a delayed connect
  by the gateway's clock, and counts a scan as pending work only until it reported; it reports each connect it
  pends as issued (`connectStarted`), as the companion's port does. Mutation smoke KP1–KP20 /
  SP1–SP28 (KB8–KB20 / SB8–SB26 before the merge with main, whose KB8–KB20 are the gateway transport's, section 6);
  the rejection back-off KP21–KP32 / SP29–SP41 (KP30/KP31/SP38/SP39 from review round 5's repair; KP22/SP30, KP25/SP33,
  KP26/SP34 and KP31/SP39 retargeted and KP32/SP40/SP41 added in review round 6 for passing a peer over; KP22/SP30,
  KP25/SP33, KP31/SP39 and KP32/SP40 retargeted in review round 7 to the per-peer count); SP42 (a restored peripheral
  is forgotten also on `unknown`, review round 6); review round 7's per-peer count and window KP33–KP38 /
  SP43–SP49; the report's PB38–PB42; report version 2's PB43–PB76 (PB56–PB76 and PB48's retarget from its review: each
  rule of the gateway's READY interval alone, the windows of `capture_line_gaps_before_ready` and `capture_line_gaps`,
  a pid reused after a process start, a line captured twice, a skipped attempt number, `capture_checks` of another
  state, `--capture-check`'s seq) with PB13 retargeted from `ready` to `both`, and the iPhone capture filter's PA1–PA6
  (`lt1-ios-filter.awk`, run by the report's self-test); from the second review round of version 2 PB77–PB89 (the
  READY interval's edges, the gaps before a READY when no RESTORE step was shown, the app's place at the READY of both
  phones, the back-off line rule, `since`, the overlap windows, the gaps outside the states; PB62, PB63, PB70, PB73 and
  PB76 retargeted), PA7 (the heartbeat at a relay's first line) and PC1–PC9 (PZ1–PZ9 on their branch;
  `zsh-self-test.zsh`: MINUTES of `capture-lt1.sh` and `lk1-background-start.sh`, the capture's filter guard and the
  filter it keeps in memory for every relay restart, `lk1-background-run.sh`'s capture check); all host-only, nothing
  of it ran on a phone.
- **Idle restart (gateway).** With `restartDiscoveryWhenIdle` the driver starts discovery again
  after a discovery timeout, after `ReconnectExhausted`, and after a peer's user disconnect, so the
  gateway keeps waiting for its companion. After a definitive authentication / negotiation failure
  it waits for a **new connection with fresh state** after a pause: the reconnect backoff without
  jitter (`min(16 000, 500 * 2^(n-1))` ms for the n-th failure in a row), reset on READY, and it
  logs `waiting for a new connection in … ms (failure n in a row)`. The failed connection's state is
  never reused, so the failure stays definitive for that connection. (Until 2026-12-04 the gateway
  stayed DISCONNECTED after such a failure: on the phones one refused handshake left it no longer
  advertising until the app was restarted, TEST_RESULTS #96, so any nearby device could take the
  gateway out of service with one bad handshake.) It does not restart after a local `stop()` or
  `revoke()`, which also cancel a pending pause. The central's own pace after such failures is the rejection
  back-off under "Pending work" (the app, not the driver, restarts the central's discovery); this pause of the
  gateway is unchanged.
  **Ending the pause from the gateway's own UI** (ADR-0005, amendment 2026-12-06, step 6). `resumeDiscoveryNow(why)`
  ends a pending pause at once: it cancels the pause's timer, resets the failure count (the next failure pauses
  500 ms again), logs `idle pause ended (<why>) after n failure(s) in a row` and starts discovery (DISCONNECTED →
  DISCOVERING, advertising again). Only the gateway's own UI calls it: Pair, once its pairing window is open
  (`MainActivity.beginPairing`, from the Pair button or the debug `sc_pairing_open` extra, and in debug builds of the
  development flavor the D17 preview shell's "Pair an iPhone", which runs the same sequence through `PairingLauncher`;
  `GatewayPairing.begin` runs its callback only when the window opened, not when the flow refuses Begin; then
  `LinkTestController` and `GatewayLinkSession`, why = `pairing window opened`). So a running session that paused for up to 16 s after a run of
  failed handshakes advertises at once for the person who is pairing: for example an iPhone that still holds a pin the
  gateway forgot by its own Unpair (CLOSE_SESSION keeps the session running, and Pair is accepted in REVOKED), or,
  after a reinstall, a later Pair while the session that the first Pair started still runs (its window expired or was
  cancelled). No peer event, timer or transport callback calls it: a link loss, a new
  connection (closed in DISCONNECTED as before), a record, a failed connect, a peer found, the drop at the drain's
  bound, the central leaving, the service registered again or a transport error during the pause leave the pause
  running to its end, and its count goes on. Outside a pause it does nothing, the count included: not started,
  DISCOVERING or later, after the pause ended at its own timer (the count is kept, so the next failure pauses twice
  as long, as before), after `stop()`. A session that Pair starts or restarts has a new driver, so there is no pause to
  end. That is the first Pair after a reinstall: with no stored trust there is no pairing and no session before it (a
  session start without keys is refused, and `BootReceiver` starts nothing without a pairing), so Pair starts the
  session (`LinkTestService.start`, which starts it later, on the service's start; the callback finds no session and
  does nothing). The debug fixture's PB1 window (a launch extra, before the session starts) does not call it. Tests:
  `theGatewayEndsItsIdlePauseWhenAPairingWindowOpens`, `resumeDiscoveryNowOutsideAPauseDoesNothing`,
  `aPeerCannotEndTheIdlePause` (`LinkDriverTest` / `LinkDriverTests`);
  `onlyTheGatewaysOwnUiEndsTheSessionsIdlePauseEarly` (`GattServerTransportAdapterPowerTest`: `GatewayLinkSession`'s
  transport callbacks during a pause, through the test's copy of the controller's listener) and, with the review
  fixes, `onlyTheControllersResumeEndsTheRunningSessionsIdlePause` (the same through the real `LinkTestController` on
  its link thread, a debug build's opt-in session without keys: its own listener, and its `resumeDiscoveryNow`). Also
  with the review fixes, the Pair itself, over the app's `KeystoreSealer` and `TrustStore` with a test-only in-memory
  stand-in for the Android Keystore provider (`FakeAndroidKeyStore`; nothing of the phone's Keystore is tested) and a
  synthetic stored record: `GatewayPairingBeginTest` (`GatewayPairing.begin` runs its callback once, after the window
  opened and its QR was published, and never when the flow ignores Begin: PAIRED, or a window already open) and
  `MainActivityPairTest` (the real `MainActivity`'s Pair, through the `sc_pairing_open` extra, which calls the same
  `beginPairing` as the Pair button, ends the running session's pause after a refused KK message 1 once the window is
  open; on a paired gateway, whose Pair the flow ignores, the pause runs its full 500 ms). The Pair button's own
  wiring to `beginPairing` is not host-tested. Mutation smoke KP51/SP63 (a failed handshake ends its own pause),
  KP52/SP64 (the count not reset), KP56/SP69 (a connection in DISCONNECTED ends the pause), KB32–KB34 and KB58 (the
  session's central-disconnected, subscribed and transport-error callbacks, and since EV-B04-BG-3 F12 its
  central-connected callback, end it), KB37–KB39 and KB59 (the controller's listener ends it on the same events), KB40 (the controller's `resumeDiscoveryNow` does not reach the session), KB41–KB43
  (`GatewayPairing.begin` runs the callback also when the flow ignores Begin, or never; `MainActivity`'s Pair passes
  none).
  Host-tested only; not run on the phones. Device check D14 needs a
  running session with a pause pending at the Pair tap: the gateway paired and its session running, the iPhone away
  (out of range or its Bluetooth off, so that it keeps its pin), Unpair on the gateway; with the iPhone back, its
  refused handshakes grow the pause; once `LK1 waiting for a new connection in 16000 ms (failure n in a row)` appears
  (the pauses before it last 8 s or less), tap Pair within those 16 s, then expect `LK1 idle pause ended (pairing
  window opened) after n failure(s) in a row` followed at once by `LK1 state DISCOVERING` (advertising). A later Pair
  after an expired or cancelled window, with the session still running, sets it up as well. The first Pair after a
  reinstall (device check D6) starts a new session and does not reach this code.
- **Stop.** `stop()` sends Close(USER_DISCONNECT) best effort and drops the connection right after.
- **Close session.** `closeSession()` ends the current session without stopping the link: Close(SHUTDOWN) best
  effort, then the session keys are discarded and the connection dropped, as after a link loss (the peer treats the
  Close as a link loss too and reconnects). The pairing uses it for CLOSE_SESSION (PAIRING.md section 8). Nothing is
  read from the old connection afterwards, whether or not the radio link ends: on the phones the gateway's request to
  drop the iPhone left the link up, and the gateway kept answering the iPhone's Pings after an unpair (TEST_RESULTS
  #106). Tests: `LinkDriverTest` / `LinkDriverTests`, `closeSession…`.
- **Liveness** (`link.liveness`, PROPOSED; ADR-0009 decision 4, revised 2026-12-05). **Idle silence is never a
  failure.** Neither driver judges a link by the time since its last record, and nobody requires a Heartbeat or a
  periodic Ping: a companion app that iOS suspends in the background or on the lock screen sends nothing for minutes,
  and its LE link is still healthy (lifecycle run EV-B04-LIFE-1, TEST_RESULTS #163: the old 15 s silence rule made
  the gateway end such a link after ~18 s + the grace, then reconnect six times). Link loss comes from the LE link
  (disconnect callbacks, which wake a `bluetooth-central` app), from the gateway's service disappearing
  (`didModifyServices`, R21), and from an **exchange that times out**:
  - *Bounded exchanges.* The handshake phases keep their timeouts (unchanged). A **probe** is a Ping of the driver's
    own whose Pong must arrive within `probe_reply_ms` (10 000); `probe()` sends one, and
    `sendAcknowledged(channel, fill)` sends an envelope followed by a probe, for a record whose arrival the sender must
    know (records arrive in order, so the Pong also acknowledges the record). A probe missed while READY feeds
    `QualityDropped` (DEGRADED; one more probe is sent as a last chance), then RECONNECTING after `degraded_grace`;
    any record received while DEGRADED feeds `QualityRecovered`. Commands keep the command client's deadlines. The
    driver answers every Ping in READY/DEGRADED, also when the app was woken in the background for it. Probe Pongs,
    including one that arrives after its deadline, are consumed by the driver, never passed to the app.
    `sendAcknowledged` returning true means only that the transport took the record; its optional outcome callback
    (Kotlin driver, used by the gateway) is told once, from a timer of its own and never inside a driver call,
    ACKNOWLEDGED (the Pong came), NO_PONG (the probe deadline passed: when the oldest waiting probe's deadline passes,
    every probe still waiting is told NO_PONG, also one sent later that waited less) or SESSION_ENDED (the session
    ended, or the probe could not be sent, first). On the phones a transport failure inside the send had ended the
    session before the call returned and the event was logged as sent (device run 20261205-125741 B4). The Swift driver
    has no outcome callback yet.
  - *Heartbeats are optional.* A side may send a Heartbeat through `send` (e.g. the iPhone's development screen
    sends RTT Pings only while it is in front); the receiving driver consumes it. Neither driver sends any by itself.
  - *Suspended time is never a failure.* A timer that runs more than `check_interval_ms` (5 000) late means this
    process itself was paused, suspended or frozen, and the peer's records may be queued behind it (TEST_RESULTS #87,
    #88). Then a probe deadline gives every outstanding probe a new full window; the DEGRADED grace and the
    DISCOVERING timeout wait again (DEGRADED with a new probe); a reconnect attempt's timeout lets the attempt
    continue, so suspended time never uses up the reconnect attempts. The handshake timeouts are not extended.
  - *A presence notice is not required.* If one is added later (authenticated, inside the session), it may only tune
    policy; the rules above hold without it.
  - *Epoch and re-authentication unchanged.* A reconnected or restored BLE link is never a valid session: every new
    connection runs a new handshake and gets a new epoch; records of an older connection are dropped; a connection that
    turns up while a session runs is closed, not adopted.
  Tests (both languages, same names): `anIdleSessionStaysReadyForTenMinutesWithoutRecords`,
  `anUnansweredProbeDegradesThenReconnects`, `anAcknowledgedEventThatIsAnsweredStaysReady`,
  `anAcknowledgedEventThatIsNotAnsweredDegrades`, `aStalledLinkRecoversWithoutReconnecting`,
  `aLateTimerAfterASuspensionDoesNotDegrade`, `aLateProbeDeadlineStillCatchesADeadPeer`,
  `aLateGraceTimerAfterASuspensionWaitsForThePeer`, `aLateReconnectAttemptTimerDoesNotUseUpTheAttempts`,
  `aRecordOfAnOlderConnectionIsDroppedAfterAReconnect`, `aNewConnectionAlwaysRunsANewHandshake`; mutation smoke
  KB1–KB7 / SB1–SB7 / PB1.
  (Until 2026-12-05: a Heartbeat after 5 s without sending and `QualityDropped` after 15 s without receiving, added
  on 2026-12-04 for a gateway process force-stopped while the radio kept the LE link up, TEST_RESULTS #82. That case
  is now caught by the iPhone's `didModifyServices` and the gateway's GATT guard below, and by any probe or command
  deadline.)
- **Session lifetime** (`link.session_renewal`, PROPOSED; DECISIONS D19 item 4). A driver built with a
  `SessionRenewalPolicy` (the companion, which is the initiator) checks when the session reaches its maximum age (and
  then every `check_interval_ms` while the renewal is deferred) whether the
  session is at least `max_session_age_ms` (3 600 000) old. If it is and the app's `renewNow()` says nothing is in use
  (no call, no command waiting for a result, no transfer), it sends Close(SHUTDOWN), drops the connection and feeds
  `LinkLost`: the usual reconnect then runs a new RECONNECT handshake (KK with the stored pairing, fresh ephemeral keys,
  new session keys; no QR). While something is in use the renewal is deferred, never forced; it is logged once
  (`session renewal due … but deferred: the link is in use`) and retried every `check_interval_ms`. The iPhone app's
  `renewNow()` also says no while the app is not in front: renewal never runs in a short background wake (ADR-0009
  decision 4). A driver without a policy
  (the gateway, the responder) never renews: it follows the companion's Close. Renewal limits how long one set of
  session keys is used and stays referenced by our code; it is **not** a wipe of the copies `snow` leaves in freed
  memory (docs/security/RA-001-snow-key-state.md). Tests: `LinkDriverTest` / `LinkDriverTests`,
  `anIdleSessionIsRenewedAfterItsMaximumAgeWithANewHandshake`, `renewalWaitsWhileTheLinkIsInUse`,
  `withoutARenewalPolicyASessionIsNeverRenewed`.
- **Transport guards for the same case.** The gateway's GATT server disconnects a central that does not enable
  notifications within `gatt_setup` (20 s; a literal 10 s until EV-B04-BG-3 F12) of connecting (a restarted gateway
  app inherits the old LE link). The guard and the iPhone's GATT setup limit are the same constant, but they do not
  start together: the guard (and, in RECONNECTING, the gateway driver's attempt limit) runs from the gateway's own
  `STATE_CONNECTED`, the iPhone's limit from its later `didConnect` (about 9.8 s and 6 s later in B9 #1 of
  EV-B04-BG-3, two clocks), so the gateway can still drop a central that the iPhone would have waited for; 20 s only
  leaves more room than 10 s did. Cost: a stray central (one that connects and never subscribes) holds the gateway,
  which serves one central at a time, for up to 20 s instead of 10 s. The iPhone's central fails the connection when
  notifications are switched off while ready or when the gateway service is invalidated (`didModifyServices`).

### 5.2 Noise authenticator (B02 spike; ADR-0005 candidate A, PROPOSED)

`NoiseLinkAuthenticator` (Kotlin `:protocol`, Swift `SimCompanionProtocol`) fills the handshake
slot. All cryptography is in `packages/secure-session` (a thin Rust wrapper over `snow` =0.10.3),
reached through its UniFFI bindings; the authenticator only moves handshake messages.

- **Roles.** The companion (central) is the Noise initiator; the gateway is the responder.
- **Modes.** `1` PAIRING = `Noise_XKpsk3_25519_ChaChaPoly_SHA256` (the companion knows the gateway's
  static key and the PSK, later from the QR); `2` RECONNECT = `Noise_KK_25519_ChaChaPoly_SHA256`
  (both static keys pinned after a pairing). The initiator picks RECONNECT when it has a pinned
  peer key. A responder that cannot run the requested mode (no PSK, no pinned key) fails.
- **Key confirmation and pinning.** A side commits a PAIRING (pins the peer's static key) only
  once it knows the peer holds the same keys. The responder knows it when XKpsk3 message 3 opens
  (it proves the initiator's PSK and static key), so it pins when its handshake finishes. The
  initiator writes message 3 itself, so its finished handshake proves nothing about the PSK: it
  pins only when the first record the gateway sealed in the new session opens. The authenticator
  calls `NoiseKeyring.sessionConfirmed(mode, initiator)` once per session, on the first record
  that opens; a record that fails to open confirms nothing. (EV-B02-LK1N-2 N5 found the companion
  pinning at the end of its handshake, so after one wrong-PSK pairing it only ever tried
  RECONNECT, which that gateway refused; fixed with TEST_RESULTS #100.)
- **Wire.** Each handshake message is one CONTROL record. The first record is `mode (1 byte) ||
  Noise message 1`; later records are bare Noise messages. Handshake payloads are empty; a
  non-empty one fails the handshake. A handshake record on any other channel fails it.
- **Prologue.** `"SimCompanion LK1 Noise v0"` (ASCII) followed by the mode byte, so a changed mode
  byte fails the handshake. A PAIRING prologue then carries the keyring's PB1 binding (`NoiseKeyring.pairingBinding()`,
  12 bytes: `"PB"`, format, flags, attempt id; PAIRING.md section 5), so a companion holding another pairing
  attempt's QR fails at message 1. A keyring with no binding (no scanned payload; no open pairing window) cannot run a
  PAIRING: the companion fails `no pairing bootstrap for PAIRING`, the gateway `cannot run PAIRING: no pairing
  window`. RECONNECT's prologue is unchanged (PROPOSED: ADR-0005 item 3, ADR-0007).
- **Session.** The session id is the first 16 bytes of the Noise handshake hash (equal on both
  sides, new for every handshake). Each LF1 record after the handshake is one Noise transport
  message: `seal` / `open` per record, in order. All channels share one ordered stream, which GATT
  gives; a transport that could reorder records across channels (L2CAP CoC channels) needs a
  separate design first. A Noise message carries at most 65 519 B of plaintext, below
  `max_logical_payload_bytes` (65 536): `seal` returns nothing for a larger envelope and the driver
  does not send it.
- **Failure.** Any error (decryption, wrong key or PSK, bad length, unknown mode) is definitive; the handshake state is
  dropped and never retried (`Failed(AUTHENTICATE)`). With XK the initiator finishes before the responder has checked
  message 3, so a wrong PSK surfaces at the companion not as a handshake failure but as the end of its NEGOTIATING with
  no Hello from the gateway: at the gateway's drop (the refusal contract below; section 6, the refusal drop), where iOS
  reports the service change or a disconnect as a lost link, and otherwise at its negotiate timeout (15 s since
  EV-B04-BG-3 F12, 5 s before). On the phones it was the negotiate timeout, 5.2 s (EV-B02-LK1N-2, when `negotiate` was
  5 s), measured before the gateway re-registered its service when it
  drops a central (ab6f0c7); the lost link at the drop is host-tested only
  (`aWrongPskIsSeenOnlyByTheGatewaySoTheCompanionNeverPinsAndPairsAgain`, Kotlin and Swift) and not yet measured on the
  phones (device check D7 of the ADR-0005 amendment 2026-12-06). The gateway waits for a new connection (section 5.1,
  idle restart); the companion treats the lost link or the timeout as transient (RECONNECTING) and reconnects with a new
  handshake, a PAIRING again because nothing confirmed the last one.
  **Refusals before a session exists (contract; ADR-0005 amendment 2026-12-06, decision 1, PROPOSED; it states today's
  behaviour, locked by host tests, no behaviour change).** On every definitive failure in AUTHENTICATING the gateway
  sends no record for it: no refusal, no reason, no Close (`sendCloseIfOpen` needs a session); a refused message 1 is
  answered by nothing at all. In the driver turn of the failure it drops the central (`Failed(AUTHENTICATE)` → CLEANUP →
  `LinkPort.closeConnection`; section 6, the refusal drop), before it logs `waiting for a new connection in … ms`. The
  causes: `noise <exception>` (other keys, a bad message), `cannot run RECONNECT` (no pin), `cannot run PAIRING: no
  pairing window`, a PAIRING refused because its window closed before message 3 (`noise PairingRefused`), `unknown
  mode`, `unexpected first record`, `handshake record on <channel>` and `unexpected handshake payload`. Every one of
  them gives the same records and the same BLE events: nothing new after the record that failed (for a refused message
  1, nothing after the companion's message 1; units of an earlier handshake message still queued or in flight, those
  of PAIRING message 2 when a central wrote message 3 before all of message 2 had left, may finish leaving during the
  gateway's bounded drain, at most 250 ms: section 6, "The bounded drain before the drop"), then a disconnect request
  and a service change. Their timing may differ by cause (section 6, the refusal drop: an open residual). The pause
  that follows is the same for every cause (section 5.1, idle restart). Where a session exists (NEGOTIATING: an NV1
  rejection, a record that fails to open, a body before READY) the sealed Close(PROTOCOL_ERROR) is sent first, as
  before. A refused RECONNECT therefore ends the
  companion's AUTHENTICATING at the gateway's drop, where iOS reports the service change (`didModifyServices`, the
  transport's link loss) or a disconnect, and otherwise at its authenticate timeout (15 s); both are transient
  (RECONNECTING), never a rejection and never authenticated. The companion counts either as an unanswered handshake
  (section 5.1, "Unanswered handshakes and the not-answered hint"), never as a rejection, and changes nothing else.
  The companion does not fall back from RECONNECT to PAIRING
  when the gateway has lost its pin: pairing is QR only (ADR-0007 revision 2; ADR-0005 item 3). Tests:
  `everyPreReadyRefusalLooksTheSameOnTheWire` (`LinkDriverTest` / `LinkDriverTests`, toy keyrings: through both drivers,
  every cause above but one: no pin, other keys, no pairing window, an unknown mode, a handshake record on BULK and a
  message 1 with a payload, each with no unit from the gateway; and at PAIRING message 3 a wrong PSK and a window closed
  before message 3, each with message 2's unit only; then the same drop and pause),
  `aRefusedReconnectEndsAuthenticatingAtTheGatewaysDrop`, `withoutTheGatewaysDropTheAuthenticateTimeoutStillBounds`
  (`LinkDriverTest` / `LinkDriverTests`),
  `aRefusedReconnectSendsNothing` (`NoiseLinkAuthenticatorTest`, real library); mutation smoke KP40/SP51 (a notice on
  every cause), KP57/SP72 (on a message 1 with a payload only). `unexpected first record` (an empty first record) is not
  run through a driver: it cannot arrive, since LF1 refuses an empty record (`EMPTY_RECORD`) before the authenticator
  sees it. Host-tested only: on the phones the iPhone's view of the drop was
  measured in READY (TEST_RESULTS #140), not in AUTHENTICATING.
  **Rules for any future wire refusal notice** (none exists; rejected for now, ADR-0005 amendment 2026-12-06): one
  merged code only, never split by cause (a split such as "try later" against "refused" would tell anyone in range
  whether the gateway holds a pin or has an open window, because `GatewayNoiseKeyring.newHandshake` checks the pin or
  the window first); recognised by an exact length shorter than 16 B, the smallest Noise transport message, and so
  shorter than any handshake message; and fed at most into the not-answered hint (section 5.1, "Unanswered handshakes
  and the not-answered hint"), never into trust, pacing or a rejection count.
- **Failed PAIRINGs count.** Every failure is reported to `NoiseKeyring.handshakeFailed(mode, initiator)` (mode
  null when it was never known); the gateway's keyring counts PAIRING failures against its pairing window, which
  closes after `max_failures` (PAIRING.md section 3). A refused RECONNECT is not counted, whether the gateway
  has no pin or another one, and leaves an open window open (`aRefusedReconnectDoesNotCountAgainstTheWindow`, K52).
- **Confirmation code.** After a PAIRING the session carries `confirmationCode`, six digits from the handshake hash
  (PAIRING.md section 6), equal on both phones. The driver hands it to the app (`onPairingCode` / `linkPairingCode`)
  and logs `pairing confirmation code NNNNNN` only on entering READY, after key confirmation, never at the end of
  the handshake: the XKpsk3 initiator's handshake ends before the responder has checked message 3, so with a wrong
  PSK the initiator would otherwise show a code the gateway never computed (EV-B02-PAIR-1, P5; tests in
  `LinkDriverTest` / `LinkDriverTests`, mutations K14 / S15). A RECONNECT has none. Both apps' development pairing
  screens show it for the user to compare (PairingFlow, PAIRING.md section 8).
- **Diagnostics.** `ReportingNoiseKeyring` wraps a keyring and reports each handshake's mode and
  role (`Noise RECONNECT as responder`, `…: no keys for it`) and each confirmation (`Noise PAIRING
  confirmed as initiator: first record from the peer opened`), never key material. The gateway's
  `GatewayNoiseKeyring` reports each new pairing window state (`pairing window OPEN`, `CONSUMED`,
  `TOO_MANY_FAILURES`, `EXPIRED` when a PAIRING finds it expired). The central's driver logs each unanswered
  handshake (`handshake unanswered: the link ended (…) …`), once that the not-answered hint is due (`handshake
  unanswered K times over S s …`) and the reset at an authenticated READY (`unanswered handshakes reset (authenticated
  READY) after K`): section 5.1, "Unanswered handshakes and the not-answered hint". None of these lines names a key, a
  peripheral identifier or an address.
- **Ordering.** A handshake result reported from inside `onRecord` takes effect before the next
  queued record, so a peer's Hello queued right behind its last handshake message is not lost.
- **Keyrings.** `GatewayNoiseKeyring` (responder) runs a PAIRING only while its `PairingWindow` is open, with the
  window's PSK, and consumes the window when message 3 opens; `CompanionNoiseKeyring` (initiator) runs one with the
  `PairingAttempt` it scanned and pins the gateway key at key confirmation, erasing the scanned PSK
  (`apps/android/securesession`, `apps/ios/App/…/SecureNoise.swift`). `InMemoryNoiseKeyring` (the N1–N6 fixture)
  keeps a reusable PSK and binds the all-zero attempt id.
- **Not yet.** Keys and pins live in memory only (debug fixture: launch arguments with synthetic
  per-run keys; the QR text reaches the iPhone as a launch argument); the QR display and camera scan, the code
  comparison screens, Keystore/Keychain storage and unpair are ADR-0007 steps P2–P3 and ADR-0005 item 6.

### 5.3 Channel sessions (L2CAP CoC; ADR-0008 PROPOSED)

Host pieces: Kotlin `StreamFraming`, `ChannelPrologue`, `L2capOfferBook`, `L2capOfferCheck`, `ChannelAuthenticator`
(`:protocol`), Swift equivalents (`SimCompanionProtocol`), Python reference `gen_stream_framing_vectors.py`. Wired
into both apps by WS-W (merged 052449d, TEST_RESULTS #152): the channel managers `L2capGatewayChannels` /
`L2capCompanionChannels` with `ControlChannelKeyring` (a channel handshake is the keyring's RECONNECT, Noise KK with the
pinned keys, over the channel prologue), `l2cap_*` routed to them before the command router, `startSession` at an
authenticated READY and `endSession` when control leaves READY/DEGRADED. The gateway offers; the companion accepts
through a per-purpose acceptor (no companion → gateway request exists). **Run on the phones on 2026-12-05 with BULK
channels and debug users** (TEST_RESULTS #158–#161, `evidence/EV-B03-L2CAP-1.json`: offer, accept, KK handshake, bind,
20 echoed records, a stale offer refused at message 1, decline and release, control unaffected). MEDIA has not run on a
phone.

- **Control stays on GATT.** The LK1 session of sections 5.1–5.2 carries the handshake, Hello, probes, commands,
  events and the `l2cap_offer` / `l2cap_release` messages. A channel is auxiliary: one per purpose (`BULK` = 1,
  `MEDIA` = 2, `constants.json` → `l2cap.purposes`), opened on demand, closed when its work is done. A channel that
  fails or closes never ends the control session; bulk work falls back to GATT, media stops.
- **Offer (gateway, `L2capOfferBook`).** The book belongs to one control session (`startSession` / `endSession`).
  `open(purpose, psm, valid_for_ms)` with the injected monotonic clock and random source:
  1. refusals in this order: `NO_SESSION`; `UNKNOWN_PURPOSE`; `BAD_PSM` (outside `catalogue.l2cap_min_psm..
     l2cap_max_psm`); `BAD_VALIDITY` (outside `1..catalogue.max_l2cap_offer_valid_ms`); `PURPOSE_BUSY` (the purpose
     has a live open offer or a bound channel); `ID_COLLISION` (three random `offer_id`s in a row were already
     known in this session);
  2. else the offer is OPEN with 16 random bytes as `offer_id` and dies at `opened_at + valid_for_ms`. The gateway
     opens one listener for it and sends `l2cap_offer` on control.
  - An offer is **expired** when `now - opened_at >= valid_for_ms`, or when the clock reads less than `opened_at`
    (a monotonic clock that went backwards fails closed). `expire(now)` removes the expired OPEN offers and returns
    them; the gateway closes their listeners (it may send `l2cap_release{EXPIRED}`).
  - `bind(now, channel_offer_id, offer_id, purpose)` — `channel_offer_id` is the offer whose listener accepted the
    channel, `offer_id`/`purpose` come from the `l2cap_bind` record. Checks in order, each with its release reason
    (`l2cap.bind_refusals`): `NO_SESSION` → `SESSION_ENDED`; the offer ended earlier in this session → `ALREADY_USED`
    or `EXPIRED` (how it ended); unknown → `UNKNOWN_OFFER`; already bound → `ALREADY_USED`; expired → `EXPIRED`;
    `offer_id != channel_offer_id` → `OFFER_MISMATCH`; other purpose → `PURPOSE_MISMATCH`; all `BIND_REFUSED` unless
    named. A bind that reaches an OPEN offer uses it up whatever the outcome (**single use**); on `OK` it is BOUND.
  - `release(offer_id)` ends an OPEN offer or a BOUND channel (`true`) or does nothing (`false`). `endSession()`
    returns every OPEN offer and BOUND channel (the gateway closes their listeners and streams, reason
    `SESSION_ENDED`) and forgets everything, so no offer outlives its control session.
  - Ended ids are remembered for the session, at most `l2cap.max_tracked_offers` (32), oldest dropped first; a
    dropped id answers `UNKNOWN_OFFER` (still `BIND_REFUSED`).
- **Offer check (companion, `L2capOfferCheck`).** Per control session. `receive(now, offer)` rejects in order:
  `NO_SESSION`, `BAD_OFFER_ID` (not 16 bytes), `BAD_PSM`, `UNKNOWN_PURPOSE`, `BAD_VALIDITY`, `DUPLICATE_OFFER` (the id
  is pending or ended in this session), `TOO_MANY_OFFERS` (32 pending). An accepted offer is pending until
  `received_at + valid_for_ms` **by the companion's own monotonic clock** (the same expiry rule). `take(now, id)`
  hands out a pending offer once (`OK` with `psm` and `purpose`), else `NO_SESSION`, `ALREADY_USED`, `EXPIRED` or
  `UNKNOWN_OFFER`; `release(id)` drops a pending offer or ends the channel of a taken one (`l2cap_release` either
  way, or the channel closed). `inUse()` (companion: a taken offer's channel not yet released; gateway: a BOUND
  channel) feeds the renewal policy below. The PSM is used only from an
  offer accepted here: never from discovery data or advertising.
- **Channel prologue (`ChannelPrologue`, 61 bytes).**

      "SimCompanion LK1 Noise v0" || 0x03 || "L2" || control_session_id (16) || offer_id (16) || purpose (1)

  `control_session_id` is the control session's id (first 16 bytes of its handshake hash, section 5.2). Wrong
  lengths (`BAD_SESSION_ID`, `BAD_OFFER_ID`) or a purpose outside `l2cap.purposes` (`UNKNOWN_PURPOSE`) build no
  prologue. The gateway builds it from the offer of the listener that accepted the channel; the companion from
  the offer it took.
- **Channel handshake (`ChannelAuthenticator`).** Mode `3` CHANNEL = `Noise_KK_25519_ChaChaPoly_SHA256` with the
  static keys pinned by the pairing; the companion is the initiator, the gateway the responder. It runs through the
  secure-session binding (`NoiseHandshake.reconnect(initiator, local, pinned_peer, prologue)`; a channel-only keyring,
  `ChannelKeyring`, hands it out) — no key is derived by our code. Wire: each handshake message is one LS1 record
  holding the bare Noise message (no mode byte: the channel's mode is fixed and is bound by the prologue); payloads
  are empty, a non-empty one fails. KK has two messages (companion → gateway, gateway → companion). A channel to a
  stale or foreign offer, another control session or another key fails when the gateway reads message 1. Any
  failure closes the channel only; it is not counted against a pairing window and never changes a pin.
- **After the handshake.** Both sides switch LS1 to `max_record_bytes` (FRAMING.md 5.3). Each LS1 record is one Noise
  transport message of the **channel's own** cipher state (no shared nonces with control or another channel). The
  first record, from the companion, is the EV1 envelope with `l2cap_bind{offer_id, purpose}` on the purpose's LF1
  channel number (`l2cap.purpose_channels`); the gateway sends nothing on the channel before its bind check. After
  `OK` the channel carries only records of its purpose; on a refusal the gateway closes the channel and sends
  `l2cap_release{offer_id, reason}` on control.
- **Timing.** Accept, handshake and bind must finish before the offer expires: the gateway's accept timeout is the
  offer's remaining validity; a bind after expiry is refused (`EXPIRED`).
- **Close.** Either side sends `l2cap_release{offer_id, reason}` on control and closes the stream. A stream that ends
  without a release is `OPEN_FAILED`, or `SESSION_ENDED` when the control session ended. Records delivered stay
  delivered; an unfinished operation is reported by the operation journal (never resent automatically).
- **Envelopes on a channel** (PROPOSED, coordinator 2026-12-04). They carry the **control** session's `session_id`,
  with sequence numbers per LF1 channel as on control (the purpose's channel number), and pass the same EV1 checks;
  the channel's own handshake hash only names its cipher state. The operation journal stays keyed to the control
  session.
- **Expiry message** (PROPOSED). When an open offer expires the gateway sends `l2cap_release{offer_id, EXPIRED}` on
  control, best-effort; the companion also expires the offer by its own clock. Neither side depends on the message.
- **Renewal and end of the control session** (PROPOSED; DECISIONS D19). A bound channel counts as "in use" for the
  control session's `SessionRenewalPolicy` (section 5.1): renewal is deferred while a transfer runs, never forced
  over it. When the control session ends (renewal `Close(SHUTDOWN)`, an error, an unpair), `endSession` returns every
  open offer and bound channel; the gateway closes their listeners and streams and both sides close each channel's
  cipher state (`SecureSession.close`). No channel outlives its control session.
- **Wiring** (WS-W, merged): the iOS `peripheral(_:didOpen:error:)` callback is forwarded to `CentralL2capConnector`
  (opens matched by PSM); `L2CAPChannelTransport` is the iPhone `ChannelStream`; the GATT paths are unchanged. Measured on the phones
  (TEST_RESULTS #161): LE CoC `tx_mtu` 1251 and `rx_mtu` 65535 on the gateway, 135 kbit/s for echoed BULK records of
  16–65 000 bytes, both apps in the foreground. Background behaviour is not measured (ADR-0008 open questions).
- **Holding the LE link (gateway, 4e06dac).** The iPhone opens the LE link; with no GATT client of the gateway's own on
  it, Android's stack ended the whole link 7.6 s after its last L2CAP CoC channel closed (`l2c_link_timeout All channels
  closed`, TEST_RESULTS #159), taking the GATT control session with it. `GattServerTransport` therefore calls
  `BluetoothGattServer.connect(device, false)` for the connected central, which registers the server as a user of the
  link; `cancelConnection` and `close()` release it. With it, the link stayed up after the last channel closed
  (TEST_RESULTS #161).

## 6. Mapping to the transports (GATT built; L2CAP CoC host-built, not run)

- **Carrier**: LF1 units (`FRAMING.md`) are the bounded records the transport carries. Each LF1 unit
  is sized to the effective MTU and becomes one GATT write/notification. L2CAP CoC channels carry LS1
  frames instead (FRAMING.md section 5).
  Reassembly to a logical record is LF1's `LinkReassembler`, above the transport.
- **GATT first** (spec §10): Android advertises `ble.service_uuid` and serves three characteristics
  — `characteristic_discovery_info_uuid` (unauthenticated discovery/capability metadata only),
  `characteristic_companion_to_gateway_uuid` (iOS→Android writes) and
  `characteristic_gateway_to_companion_uuid` (Android→iOS notifications). Authenticated application
  traffic is kept off the discovery characteristic.
- **L2CAP CoC** (ADR-0008 PROPOSED; section 5.3; host-built adapters, never run): the gateway listens with
  `BluetoothAdapter.listenUsingInsecureL2capChannel()` only for an open offer (security comes from the channel's
  Noise session, not from LE pairing or bonding), reads the stack-assigned PSM from the server socket, accepts
  **one** connection on a worker thread with the offer's remaining validity as timeout, and closes the server socket
  after that accept or on expiry, release or end of the control session (`L2capChannelListener.kt`). The companion
  opens the channel with `CBPeripheral.openL2CAPChannel(psm)` on the peripheral of the authenticated control link
  and drives the channel's input/output streams with a stream delegate on the Bluetooth queue, a bounded send queue
  and partial writes resumed (`L2CAPChannelTransport.swift`). Both feed LS1 (FRAMING.md section 5), not LF1; the
  LE CoC MTU and credits are the stacks' (to be measured). BLUETOOTH_CONNECT is checked before listening. While the
  companion app is in the background it keeps no channel open (ADR-0008 decision 7).
- Discovery identity is untrusted: a peer is authorized only by the ADR-0005 handshake, never by BLE
  address, name or proximity (spec §11).
- Advertising carries only the service UUID: no device name, no TX power. A fixed product UUID
  still lets a nearby observer see that the app is advertising; whether production needs a
  rotating or resolvable identifier is open (to be decided with ADR-0005's pairing design).
- One central at a time: the gateway stops advertising while a central is connected, cancels any
  second connection, and resumes advertising on disconnect whenever advertising is wanted (always
  in echo mode; in session mode when the driver asked for discovery while that central was still
  connected, as after a refused handshake). Each connection gets a fresh `RecordLink` (sequence
  numbers restart at 0).
- The gateway cannot drop a central: after a refused handshake it asks to
  (`BluetoothGattServer.cancelConnection`, logged `disconnecting the central`), yet in every
  refusal on the phones the iPhone stayed connected until its own timeout, or until its process
  was ended by a relaunch (EV-B02-LK1N-2, EV-B02-LK1N-3). Until the service change below, the companion therefore
  learned of a refusal only by its timeout (15 s authenticating, 5 s negotiating then; 15 s since EV-B04-BG-3 F12)
  (RISKS R23).
  The same held after the gateway ended a session for a replayed record: the iPhone noticed only by its silence
  timeout and grace, 35 s later (TEST_RESULTS #137, P3). Since then the gateway also removes its LK1 service and
  registers it again when it drops a central; a connected iPhone sees that as `didModifyServices` and ends the link at
  once, as after a gateway restart (TEST_RESULTS #86). Advertising resumes once the service is registered again and
  no central is connected. On the phones after a refused replayed record: the iPhone saw the change at once and was
  READY again 2.6 s after the refusal (TEST_RESULTS #140, P3). After a refused handshake: not yet measured.
- **The bounded drain before the drop (ADR-0005 amendment 2026-12-06, item 5, PROPOSED; host-tested only).** When the
  driver drops a connection while units the gateway already queued for the subscribed central are still queued or in
  flight (the sealed Close(PROTOCOL_ERROR) after a failure in NEGOTIATING or a record that fails to open in READY, the
  Close(SHUTDOWN) of a closed session; the Revoke of an Unpair only if the owner accepts step 7 of that amendment,
  PROPOSED and held, not on this tree), `disconnectCentral` waits until
  `onNotificationSent` leaves nothing queued or in flight, or `DRAIN_BEFORE_DISCONNECT_MS` (250 ms) passes, whichever
  comes first, and then asks for the `cancelConnection` and the service change as above. So those units leave before
  the service change ends the iPhone's link; before this, `removeService` could run right after the last
  `notifyCharacteristicChanged`. The bound is local to the gateway, not a wire value. A notification that fails or is
  refused is reported as before and ends the wait with the drop at once, and so does the central turning notifications
  off (reported as before; nothing more can leave, as with a central not subscribed below); the central's disconnect
  ends it with no cancel and no service change (advertising resumes at once if wanted); Bluetooth going off and Stop
  end it with no service change: the central is cancelled as it was before the drain, with no `resetService`, and the
  drain's timer is removed. With nothing queued the drop is at once as before. That is every refusal of a message 1,
  since the gateway has sent nothing on that connection, so the refusal drop below is unchanged for it; and
  normally a refused XKpsk3 message 3 too, since an honest initiator writes message 3 only after it has received all
  of message 2. A central that writes message 3 without waiting for message 2 (any central in range can, while a
  pairing window is open) can make that refusal wait, at most 250 ms, for the units of message 2 still queued or in
  flight: the transport cannot tell them from authenticated units. That tells it nothing new (message 2 already showed
  that a window is open), and the gateway's idle pause starts at the failure and runs meanwhile. The drop is also at
  once with a central not subscribed, and once a unit for that central was lost: a notification failed or was
  refused, or the transport could not queue a unit (queue full, unit too large). After such a send failure
  `GatewayLinkSession` logs `LK1 send failed` and asks for the drop with the connection still attached, so later units
  would follow the gap; that drop does not wait, as before the drain. Every other drop of an LK1 session is asked by
  the driver's `closeConnection` after the session detached the connection, so during the wait writes from that
  central reach nobody (the LT1 echo test has no session: its responder still answers during a wait). The central
  stays the connected one, so a second central is still cancelled and nothing is advertised; a further request to
  drop it changes nothing. Notes: `disconnecting the central once N queued unit(s) are sent (at most 250
  ms)`, then `disconnecting the central (queued units sent)`, `disconnecting the central (250 ms passed, N unit(s) not
  sent)`, `disconnecting the central (a notification failed)`, `disconnecting the central (the central turned
  notifications off)` or `the central disconnected during the drain`. Tests
  (`GattServerTransportAdapterPowerTest`, Robolectric): `disconnectWaitsForQueuedNotificationsAtMost250Ms`,
  `aDropWaitsForTheOneUnitInFlight` (the case expected on the phones, not measured: at the ATT MTU of 517 seen in LT1,
  TEST_RESULTS #66, a sealed Close fits one unit, so it is in flight and none queued; device check D10),
  `disconnectWithAnEmptyQueueIsImmediate`, `aDrainEndsAtTheCentralsDisconnect`,
  `aDrainEndsAtANotificationFailure`, `aDrainEndsWhenTheCentralTurnsNotificationsOff`,
  `aDropAskedAtANotificationFailureIsImmediate`, `aDropAskedAfterAUnitCouldNotBeQueuedIsImmediate`,
  `closeDuringADrainCancelsIt`, `adapterOffDuringADrainEndsItWithNoServiceChange`; mutation smoke KB22-KB31, KB35.
  Not run on the phones: how often the
  bound is reached, and whether the iPhone now gets the authenticated Close before `didModifyServices` (the replay
  probe, P3, and renewals, P4), is device check D10 of the amendment.
- **The refusal drop (contract; ADR-0005 amendment 2026-12-06, decision 1, PROPOSED; today's behaviour, locked by host
  tests).** A refusal before a session exists (section 5.2, "Failure") reaches the transport only as this drop:
  `LinkPort.closeConnection` → `GatewayLinkSession.closeConnection` → `GattServerTransport.disconnectCentral`, which asks
  for `cancelConnection` once and at once removes the LK1 service and registers it again, in the driver turn of the
  failure (for a refused message 1 nothing is queued, so the bounded drain above does not wait; for a refused PAIRING
  message 3 normally nothing is queued either, see above). No unauthenticated byte goes
  out for it. Every cause gives the same sequence on the air: nothing new after the record that failed (for a refused
  message 1, no record at all; units of an earlier handshake message still queued or in flight, those of PAIRING
  message 2 when message 3 came before all of message 2 had left, may finish leaving during the bounded drain above,
  at most 250 ms), a disconnect request and a service change, then
  advertising again once the central has gone, the service is registered again and the gateway's pause (the same for
  every cause) has ended. There is no reason code, no wait that depends on the cause (the bounded drain waits only
  for units the gateway already sent towards that central, which a refused message 1 never has), no new LF1 record
  type, channel, flag or version, no Noise mode or prologue change and no discovery-info key: the discovery info stays
  `{"lt":1,"lf":1,"pv":…,"role":"gateway","auth":"none"}`, with no field that tells anyone in range whether a pairing
  exists or a pairing window is open. The companion treats the drop only as a lost link (on iOS `didModifyServices` is
  the transport's link loss), never as authenticated and never as a rejection. Tests:
  `everyPreReadyRefusalLooksTheSameOnTheWire` (Kotlin, Swift; the causes it runs: section 5.2, "Failure"),
  `aDroppedCentralSeesTheServiceChangeAtOnce` and `aRefusedHandshakeDropsTheCentralThroughTheSession`
  (`GattServerTransportAdapterPowerTest`, Robolectric; the second runs the hop through `GatewayLinkSession`'s port, over
  a keyring stub with no keys and the test's copy of `LinkTestController`'s listener, not the Keystore-sealed keyring),
  `aRefusedReconnectSendsNothing` (`NoiseLinkAuthenticatorTest`, real library); mutation smoke KB21, KB36, KP39/SP50,
  KP40/SP51, KP57/SP72, K52, K53. These show the same units, the same drop and the
  same pause for every cause, on a fake clock: not the same timing. Not run on the phones in AUTHENTICATING: which BLE
  event the iPhone sees and when is device check D1 of the amendment.
  **Open residual: the drop's timing may differ by cause (RISKS R23; not measured).** With a pin (RECONNECT) or an open
  pairing window (PAIRING) the gateway reads its sealed stored private key before the handshake can fail: a file read
  and an Android Keystore AES-GCM decrypt (StrongBox when the phone has it, else the phone's default Keystore;
  `GatewayNoiseKeyring.newHandshake` → `GatewayPairing.readLocalPrivate` → `TrustStore.localPrivateKey` →
  `KeystoreSealer.open`), then the X25519 and AEAD work of reading message 1, which then fails. With no pin (`cannot run
  RECONNECT`: `pinnedPeer` is null) or no window (`cannot run PAIRING: no pairing window`) it fails before any of this,
  and the drop follows with no key read. A Keystore decrypt is a call into the Keystore system service (and into
  StrongBox or the TEE where the key lives there), with no bound that fits it in a connection interval (7.5 ms and up);
  how long it takes on these phones is not measured. A prober in range that times the drop after its message 1, over
  repeated probes, may therefore learn whether the gateway is paired (mode byte 2) or has an open window (mode byte 1).
  Whether the difference reaches the air is device check D13 of the amendment: time the drop after a refused message 1
  with and without a pin, and with and without an open window. Equalising the timing (for example reading the stored key
  on every refusal path) would be a behaviour change, for a later step with the owner.
- **A replayed KK message 1 (pre-existing; ADR-0005 item 7, RISKS R23; not changed).** A recorded KK message 1, replayed
  by anyone in range, completes the gateway's KK responder each time (message 2 and a session), but nothing opens in
  that session, since the replayer has no keys, and no key confirmation happens. What follows depends on what the
  replayer sends next. A replay of message 1 alone (the replayer then sends nothing and stays connected) holds the
  gateway in NEGOTIATING, and its single connection slot, until the negotiate timeout (15 s since EV-B04-BG-3 F12, 5 s
  before); the gateway then goes to
  RECONNECTING with its jittered reconnect back-off (6 attempts, 500 ms doubling to 16 s, ±25 %, then discovery again at
  once), not to its idle pause (an earlier reading said the idle pause). Any further record, replayed (such as the
  recorded companion's sealed Hello) or forged, fails to open in the new session (`LinkDriver.onSessionRecord`): a
  definitive NEGOTIATE failure (`protocol failure: record failed authentication`), so the gateway sends the sealed
  Close(PROTOCOL_ERROR), drops the central and starts its idle pause (`waiting for a new connection in …`), as for any
  record that fails to open in NEGOTIATING (section 5.2, "Failure"). Among a replayer's options after message 1,
  staying silent therefore holds the slot longest (15 s since EV-B04-BG-3 F12, 5 s before). Holds that need no
  recorded traffic are as long or longer: a central that subscribes and sends no message 1 at all holds the gateway
  in AUTHENTICATING up to the authenticate timeout (15 s, as long as the silent replay since F12, longer before it),
  also followed by the reconnect back-off rather than the idle pause (AUTHENTICATING + Timeout → RECONNECTING; read
  from `LinkDriver.armStateTimer` and `LinkStateMachine`, no test checks the gateway's side of it), and a central that
  connects and never subscribes holds it up to `gatt_setup` (20 s since F12, 10 s before; 5.1 "Transport guards for
  the same case"), the longest of the three. A replayed message 1 therefore adds no slot holding beyond R23's "anyone
  in range can occupy the single GATT link". Tests: `aReplayedReconnectMessage1CompletesTheResponderButNothingOpens`
  (`NoiseLinkAuthenticatorTest`, real library: a recorded record does not open in the replayed session) and
  `silentPeerTimesOutIntoReconnect` (Kotlin, Swift, the silent case only: RECONNECTING at exactly `negotiate`,
  15 000 ms since F12 and 5 000 ms before, one `closeConnection`, no `waiting for a new connection` line). No driver
  test replays a record in NEGOTIATING. Not run on
  the phones (device check D11 of the amendment).
- Closing from the iPhone: `cancelPeripheralConnection` does not wait for queued writes without response, and at a
  session renewal the gateway never received the iPhone's Close(SHUTDOWN) (TEST_RESULTS #137, P4). The iPhone's
  `close()` therefore writes the units still queued, then reads the discovery-info characteristic once as a barrier
  (ATT answers requests in order, after the earlier writes), and disconnects on its answer, on a disconnect or service
  change, or after 1 000 ms at most. On the phones the gateway then logged the Close at each of three renewals
  (TEST_RESULTS #140, P4).
- Writes are accepted only from the connected central, only on the companion→gateway
  characteristic, only as single non-prepared writes at offset 0; prepared (long) writes are
  refused because every LF1 unit fits one attribute value.
- The gateway's own Bluetooth adapter going off and on: a GATT server ended by the adapter never calls back, so the
  gateway transport listens to `BluetoothAdapter.ACTION_STATE_CHANGED` while it runs (registered before `start` reads
  the adapter's state, so a change during `start` is not missed). At TURNING_OFF/OFF it forgets the central (the driver
  is told of a disconnect at once and goes to RECONNECTING), clears its advertising state and closes the server (logged
  `adapter off: link lost, GATT server closed (central=yes|no)`); at ON it opens a new server (`adapter on: GATT server
  opened again`) and advertises once the service is registered, if the driver wants discovery. A server refused at ON
  (openGattServer null, addService refused, or its service refused later in the server's first onServiceAdded, reason
  `onServiceAdded status N`) is closed and tried again after 1 s, 2 s and 4 s (`adapter on: GATT server not opened
  (<reason>; attempt N of 4), next attempt in M ms`, then `adapter on: GATT server opened again (attempt N of 4)`);
  after the 4th refusal the error `adapter on: GATT server not opened (<reason>; attempt 4 of 4): Stop/Start is the
  manual recovery`, and no further try until the next off/on. A service refused later at Start (not at ON), or when it
  is registered again for a dropped central, stays the error `onServiceAdded status N`, with no retry (Stop/Start), as
  before. Each server has its own callback, and an event of a closed server (a late connection or onServiceAdded) is
  dropped. While the adapter is not ON (OFF, TURNING_ON or TURNING_OFF), advertising is not attempted (`advertising not
  started: Bluetooth is TURNING_OFF`, e.g. when the old server reports the central's disconnect before the broadcast),
  and an IllegalStateException from `startAdvertising` is logged as a note, not thrown. Before this the gateway never
  advertised again until Stop/Start (device run 20261205-125741 B4). Starting while Bluetooth is off still fails as
  before; a Start refused by openGattServer or addService closes its server and does not follow the adapter.
- Advertising registration (review of eff2ab9): the framework's `BluetoothLeAdvertiser` (API 36) keeps the advertising
  callback registered until `stopAdvertising`, also after it reported a failed start (its legacy wrapper only posts
  `onStartFailure`) and when its start throws after registering; a start with a registered callback is refused with
  ADVERTISE_FAILED_ALREADY_STARTED (3). So one failed start kept the gateway dark: every later start (the driver's next
  discovery, a central leaving, even the next Bluetooth off/on, unless the Bluetooth service went away entirely) was
  refused until Stop/Start. The transport now releases the registration after every failed start (after the error
  `advertising failed: code N`, the note `advertising failed N: platform registration released`), after an
  IllegalStateException, and whenever advertising stops, adapter off included, whatever its own flag says. A refusal as
  already started while it was not advertising (it never starts twice) means a registration left behind: it is
  released and the start tried once more (`advertising refused as already started: platform registration released,
  starting once more`), never twice in a row; a second refusal is reported as above. The refusal is posted, so the
  start is tried once more only if advertising is still wanted when it arrives: discovery still on (the driver may have
  turned it off), no central connected, and the service of the current server registered (after an off/on, not
  before its onServiceAdded); otherwise it is reported as above. Each new start has its own one more start: once one
  succeeded, a registration left behind later is again released and started once more, not reported. **Status of this
  bullet and the previous one: host-tested only (Robolectric, `GattServerTransportAdapterPowerTest`, 31 tests, on the
  framework's own `BluetoothLeAdvertiser` start and stop; a failed start is reported through the framework's own legacy
  wrapper; mutation smoke KB8-KB20), not yet run on the phones**; to be checked in the B4 re-run: off with a central
  connected, off while advertising with no central, the LT1 echo mode, and Stop while off.

## 7. Tests (host)

- Kotlin `LinkStateMachineTest` (12 tests) and Swift `LinkStateMachineTests` (12 tests): the happy
  path to READY; the stale-epoch guard; reconnect→re-authenticate with a fresh epoch; reconnect
  exhaustion; definitive vs transient failures; degraded grace and recovery; discovery timeout;
  revoke reachable everywhere and terminal until Stop; Stop semantics; and a totality check that
  every (state, event) pair is defined and rejections never change state, epoch, actions or
  indication.
- Constants parity: `ConstantsTest.link` (Kotlin) and `ConstantsTests` (Swift) assert the state and
  phase names and every timeout, reconnect and rejection back-off value, and the not-answered hint's threshold
  (`unanswered_hint`), equal `constants.json → link`.
- Data plane: Kotlin `RecordLinkTest` (8 tests) and Swift `RecordLinkTests` (8 tests) over an
  in-memory loopback `UnitTransport`: a small record in one unit; a 5 000-byte record fragmented at a
  32-byte MTU (every unit ≤ MTU) and reassembled; 50 sequential records in order; all three channels;
  both directions independently; the per-channel sequence wrapping past 0xFFFF (65 539 records, no
  desync); a rejected record (empty / too large) that leaves the sequence untouched; and a malformed
  unit surfacing `UNSUPPORTED_VERSION`.
- `BoundedUnitQueue` (5 tests per language): FIFO order and byte accounting; the unit and byte
  limits reject without changing the queue; order survives 2 000 interleaved rounds; `clear`.
- `LinkDriver` pending work of the central (section 5.1 "Pending work"; host only, no device run yet): the nineteen
  tests named there in both languages, the six rejection back-off tests, the eleven unanswered-handshake tests
  (section 5.1, "Unanswered handshakes and the not-answered hint": ten new, plus `aGatewayWithOtherKeysIsNoRejection`,
  which is also one of the six, so sixteen distinct tests for the two), over the same world with a gateway that can leave a connect pending or fail
  every connect, a link that comes up before service discovery, a port that connects by itself, a scan that reports
  a peer once, a delayed connect, and a gateway clock that runs while the iPhone's is frozen; Swift also the three
  `CentralLinkRules` tests.
- `LinkDriver`: Kotlin `LinkDriverTest` (28 tests + 10 Noise tests) and Swift `LinkDriverTests` +
  `LinkDriverNegotiationTests` (28 tests) + `NoiseLinkDriverTests` (11) with a virtual clock and an in-memory link between a
  gateway (peripheral) driver and a companion (central) driver: both reach READY through NV1 with
  capabilities exchanged and the session flagged unauthenticated; Ping/Pong and app envelopes;
  BULK bodies refused per message; radio loss → reconnect → a fresh session; user disconnect from
  either side; six attempts then exhaustion while the gateway keeps advertising; discovery timeouts;
  a stale loss from an older connection ignored; revoke; and, against a scripted raw peer, Hello
  first, the agreed send limit enforced locally, NV1 rejection → Close(PROTOCOL_ERROR), Ready or an
  app message before Hello / Ready, an EV1 session mismatch, the negotiate timeout, a per-message
  EV1 rejection after READY ignored, a malformed record after READY, and a failed handshake. The
  Noise tests run `NoiseLinkAuthenticator` over a stand-in engine (not cryptography): READY
  authenticated, a record right behind the last handshake message, definitive failure, RECONNECT
  after a radio loss, an envelope that cannot be sealed, the gateway waiting for a fresh connection
  after failures with a doubling pause (and `stop()` cancelling it), `ReportingNoiseKeyring`, a wrong
  PSK seen only by the gateway (the companion never pins and pairs again; with the right PSK it pins
  and then reconnects with RECONNECT), and key confirmation once per session on the first record that
  opens. The stand-in carries a PSK in message 3 only, as XKpsk3 does. Kotlin
  `NoiseLinkAuthenticatorTest` (:securesession) runs the same rules over the real library.

## 8. LT1 — link test (diagnostics only)

LT1 checks that LF1 records cross a real transport intact, in order, in both directions, at every
fragmentation boundary. It is **not** a session: it runs without the ADR-0005 handshake, carries
only synthetic bytes, and is enabled only in development builds (Android `development` flavor,
`BuildConfig.LINK_TEST_ENABLED`; iOS `DEBUG`). Its results are transport evidence, never G1 evidence.

- **Roles.** The companion (iOS central) runs `LinkProbe` (Swift); the gateway (Android peripheral)
  runs `LinkEchoResponder` (Kotlin), which sends every record back unchanged on the channel it
  arrived on and interprets nothing.
- **Payload.** Record `j` of step `i` is `payload(size, seed = i << 32 | j)`: one byte per
  SplitMix64 output (the low byte), so the prober can verify an echo from its size and seed alone.
- **Plan** (`LinkProbePlan.standard`, 13 steps): control 1, 10, 11, 100, 172, 173, 500, 1 000;
  bulk 4 096; media 1 024; a control burst of 16 × 64; bulk 16 384; bulk 65 536 (the largest
  logical payload). 10/11 straddle the first-unit boundary at the default MTU (20-byte units) and
  172/173 at a 182-byte unit.
- **Verdict.** A step passes when all its echoes arrive in order, on the same channel, byte-equal.
  A mismatch, wrong channel, unexpected record, LF1 error, transport failure or the driver's
  per-step timeout (10 s + 1 s per KB sent) ends the whole probe: after a lost or corrupted
  record the link is not trustworthy. The probe reports per-step elapsed time (first send → last
  echo) from an injected clock.
- **Logging.** The iOS model logs `LT1 …` lines (public, no personal data); the Android side logs
  under the tag `SCLinkTest`. Neither logs the peer's address or name.
- **Not on a paired gateway.** A gateway with a stored pairing (PAIRED) refuses to start the echo
  responder (`LT1 echo not started: …`) unless a debug build was launched with
  `--ez sc_link_unauthenticated true`, and its screen disables the echo test's Start; an unpaired
  gateway runs it as before (`LinkTestController.startRefusal`, EV-B04-BG-2 F8). The opt-in, like
  every launch extra of the gateway's activity (the start, the noise fixture, the pairing extras,
  `sc_synthetic_event`), is applied once per launch (a fresh start or an `am start` into the
  running activity), not again when the activity is recreated (configuration change, restore after
  process death) or relaunched from Recents with an old intent; `sc_pairing_allow_screenshot` is a
  setting kept in the saved state. Host tests only, not run on a phone: the gate
  (`LinkStartGateTest`), its use in `start()` (`LinkTestControllerStartTest`), the disabled Start
  (`LinkTestButtonsTest`), each with the pairing state given rather than read from the
  Keystore-sealed record, and the launch extras (`MainActivityLinkExtrasTest`,
  `MainActivityLaunchCommandsTest`, `MainActivityLaunchSettingsTest`). The iPhone's LT1 tab exists
  only with a debug launch argument. A launch's `sc_link_test` start and its noise fixture act only
  in debug builds (`LaunchExtras`, PRIVACY_DATA_MAP RG6): a release build starts the echo test only
  from its button, under the same gate (host-tested only; no release build was run).
- **Host tests.** Swift `LinkProbeTests` (9): the standard plan over a synchronous (re-entrant)
  loopback at MTU 20/182/512 and over a deferred loopback; injected-clock timing; corrupted echo;
  wrong channel; dropped echo → timeout, stale timers ignored; malformed unit; transport failure;
  payload determinism with a SplitMix64 golden prefix. Kotlin `LinkEchoResponderTest` (3): echoes
  every size up to 65 536 at MTU 20 on all channels; overflow fails once and stops; an LF1 error
  fails once and later records are ignored.
