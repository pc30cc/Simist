# LK1 — Link lifecycle (version negotiation's host, the transport's manager)

Status: **DOCUMENTED + host-implemented** (2026-12-04). The pure state machine and its constants
(control plane), and the `UnitTransport` / `RecordLink` data plane, are implemented and host-tested
in Kotlin (`:protocol`) and Swift (`SimCompanionProtocol`). No real BLE transport is wired yet
(B03 device work; blocked on the iOS app reaching the iPhone, D14).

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
| CONNECTING | a peer was found; opening the transport | yes — CONNECT |
| AUTHENTICATING | transport open; running the ADR-0005 handshake | yes — AUTHENTICATE |
| NEGOTIATING | handshake done; running NV1 version negotiation | yes — NEGOTIATE |
| READY | authenticated, negotiated; records may flow | no (app traffic) |
| DEGRADED | READY but link quality dropped; grace timer running | yes — degraded_grace |
| RECONNECTING | link lost mid-session; backing off then retrying | no (driver paces backoff) |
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
state's phase; `degraded_grace` for DEGRADED.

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
  leaving, and feed `Timeout` tagged with the epoch recorded on entry.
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
  upward. A `RecordLink` is created when the link reaches READY and discarded when the session ends,
  so per-channel record sequence numbers restart at 0 with every session. A record the encoder
  rejects (empty or too large) sends nothing and does not advance the sequence.
- **Not yet modelled:** readiness/backpressure. The in-memory loopback needs none; each device
  adapter adds flow control its platform requires (GATT write-without-response readiness, L2CAP
  stream partial writes), with bounded queues, before it carries real traffic.

The device transports (Android GATT server, iOS CoreBluetooth central, then L2CAP CoC) implement
`UnitTransport` and follow once the iOS app can deploy (D14).

## 6. Mapping to the transports (design, not yet built)

- **Carrier**: LF1 units (`FRAMING.md`) are the bounded records the transport carries. Each LF1 unit
  is sized to the effective MTU and becomes one GATT write/notification (or one L2CAP CoC segment).
  Reassembly to a logical record is LF1's `LinkReassembler`, above the transport.
- **GATT first** (spec §10): Android advertises `ble.service_uuid` and serves three characteristics
  — `characteristic_discovery_info_uuid` (unauthenticated discovery/capability metadata only),
  `characteristic_companion_to_gateway_uuid` (iOS→Android writes) and
  `characteristic_gateway_to_companion_uuid` (Android→iOS notifications). Authenticated application
  traffic is kept off the discovery characteristic.
- **L2CAP CoC**: evaluated only after GATT control works; the PSM is exchanged over the authenticated
  GATT control path, and each channel is bound to the current authenticated pair/session.
- Discovery identity is untrusted: a peer is authorized only by the ADR-0005 handshake, never by BLE
  address, name or proximity (spec §11).

## 7. Tests (host)

- Kotlin `LinkStateMachineTest` (12 tests) and Swift `LinkStateMachineTests` (12 tests): the happy
  path to READY; the stale-epoch guard; reconnect→re-authenticate with a fresh epoch; reconnect
  exhaustion; definitive vs transient failures; degraded grace and recovery; discovery timeout;
  revoke reachable everywhere and terminal until Stop; Stop semantics; and a totality check that
  every (state, event) pair is defined and rejections never change state, epoch, actions or
  indication.
- Constants parity: `ConstantsTest.link` (Kotlin) and `ConstantsTests` (Swift) assert the state and
  phase names and every timeout/reconnect value equal `constants.json → link`.
- Data plane: Kotlin `RecordLinkTest` (8 tests) and Swift `RecordLinkTests` (8 tests) over an
  in-memory loopback `UnitTransport`: a small record in one unit; a 5 000-byte record fragmented at a
  32-byte MTU (every unit ≤ MTU) and reassembled; 50 sequential records in order; all three channels;
  both directions independently; the per-channel sequence wrapping past 0xFFFF (65 539 records, no
  desync); a rejected record (empty / too large) that leaves the sequence untouched; and a malformed
  unit surfacing `UNSUPPORTED_VERSION`.
