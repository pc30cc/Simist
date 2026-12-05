# WS-W — L2CAP channels wired into both apps (ADR-0008)

- **Branch:** `claude/ws-w-l2cap-wiring` (from `main` 1a291fa = ab6ae03 + TR #146). **Design:**
  `docs/adr/ADR-0008-l2cap-channels.md` (PROPOSED, decisions unchanged), `packages/protocol/LINK.md` 5.3 and 6.
  **Rules:** `docs/workstreams/README.md`. Host pieces from WS-L (TEST_RESULTS #139) are used as they are.
- **Status words:**
  - Channel managers `L2capGatewayChannels` / `L2capCompanionChannels` and `ControlChannelKeyring` (Kotlin `:protocol`,
    Swift `SimCompanionProtocol`): **IMPLEMENTED, AUTOMATED_TEST_VERIFIED on the host only** (33 scenario tests in each
    language, the same cases by name; 10 new mutation entries).
  - Android gateway wiring (`GatewayLinkSession`, `L2capChannelListener.kt` ports, `L2capBulkProbe`): **IMPLEMENTED,
    BUILD_VERIFIED** (Kotlin compile, debug APK, unit tests, lint on Linux and in CI). Never run.
  - iPhone wiring (`BLECentralTransport` didOpen forwarding, `CentralLinkPort`, `L2capLink.swift`,
    `L2CAPChannelTransport.swift`, `LinkSessionModel`): **IMPLEMENTED; compiled by the branch CI's simulator build
    only** (App code needs Xcode). Never run.
  - **Nothing is DEVICE_VERIFIED.** `scripts/mac/lk1-l2cap-run.sh` / `lk1-l2cap-report.py`: written, **not run**
    (no phones here, D15); the report was checked against synthetic log lines only. ADR-0008 stays PROPOSED.
  - *Coordinator, 2026-12-05 (added after the merge; the record above is the workstream's own, unchanged):* the scripts
    ran on the phones with the owner (TEST_RESULTS #158–#161, `evidence/EV-B03-L2CAP-1.json`). Run 1 found a race in
    `lk1-l2cap-run.sh` (fixed 5912709), run 2 an Android LE link drop after the last channel (fixed 4e06dac), run 3
    PASS with BULK and debug users. ADR-0008 stays PROPOSED (background observation and MEDIA open).
- **No cryptography written here.** A channel handshake is the session keyring's existing RECONNECT (Noise KK through
  the binding) over WS-L's channel prologue. `packages/secure-session`, PB1 pairing, key storage, the GATT transports'
  behaviour, media, lab, calls and messages are untouched.

## 1. What was built

| Piece | Where | Notes |
|---|---|---|
| Gateway manager | `apps/android/protocol/.../L2capChannels.kt` `L2capGatewayChannels`; Swift twin in `apps/ios/Sources/SimCompanionProtocol/L2capChannels.swift` | `startSession(controlSessionId, minor)` at an authenticated READY, `endSession()` when control leaves READY/DEGRADED. `open(purpose, validForMs, handler)`: listener (port) → `L2capOfferBook.open` with its PSM (a refused offer closes the listener at once) → `acceptOne(validity)` → `l2cap_offer` on control (not sent → listener closed, `Failed`). One accept: KK responder over `ChannelPrologue`; then the first record must open with the channel's cipher state, pass EV1 (`EnvelopeReceiver` with the **control** session id, arrival channel = purpose's LF1 channel) and be `l2cap_bind`; `L2capOfferBook.bind` decides. Expiry timer on `nextExpiry()` covers accept, handshake and bind. `l2cap_release` from the companion ends the channel; `l2cap_bind`/`l2cap_offer` on control are ignored. Requires catalogue minor ≥ 1 |
| Companion manager | same files, `L2capCompanionChannels` | `setAcceptor(purpose) { offer -> handler? }`; an offer goes through `L2capOfferCheck.receive`; declined (`l2cap_release{NOT_NEEDED}`) when the app is in the background, the purpose already has a channel, there is no acceptor or it returns null. Else `take` → `connect(psm)` → KK initiator → `l2cap_bind` sealed as the first record (EV1, control session id, purpose channel, sequence 1) → bound. A deadline timer (`ReceivedOffer.deadline`, own clock) ends a channel not bound in time (`EXPIRED`). `setForeground(false)` releases every channel |
| Common API (for WS-A and later bulk sync) | `L2capChannel` (`purpose`, `offerId`, `bound`, `send(record)`, `release()`), `ChannelHandler` (`onBound`, `onRecord`, `onClosed(ChannelEnd)`), `ChannelEnd(reason: L2capReleaseReason, byPeer, detail)` | `send` seals with the channel's own cipher state and queues one LS1 frame; records are opaque to the manager (MF1 frames for MEDIA, EV1 envelopes for BULK). Gateway: `GatewayLinkSession.channels?.open(...)` on the link Handler. iPhone: `LinkSessionModel.channels?.setAcceptor(...)` on the main queue |
| Ports | Kotlin/Swift `ChannelStream`, `L2capServerPort`/`L2capServer`, `L2capConnectPort`/`ConnectAttempt`, `ControlSender` | injected; every callback on the manager's serialized context |
| Channel keyring | `ControlChannelKeyring(noiseKeyring)` (both languages) | `newChannelHandshake = keyring.newHandshake(RECONNECT, initiator, channelPrologue)`. Both apps' keyrings read the private key per such handshake and zero their copy (D19 item 4); a RECONNECT has no pairing-window side effect, and the manager never calls `handshakeFailed`, so a failed channel is not counted against a window and changes no pin. Chosen over `PinnedChannelKeyring` because the key sources are private to the pairing code, which WS-W must not touch |
| Driver getter | `LinkDriver.currentSessionId` (Kotlin) / `currentSessionID` (Swift) | additive, read-only: the control session id for the prologue. No behaviour change |
| Android ports | `gateway/link/L2capChannelListener.kt`: `AndroidL2capServers` (BLUETOOTH_CONNECT check, `listenUsingInsecureL2capChannel`), `AndroidL2capServer` (one accept on a worker thread, server socket closed after it), `HandlerChannelStream` over WS-L's `L2capStreamChannel` (records and the end posted to the link Handler; `describe()` = LE CoC `maxTransmitPacketSize`/`maxReceivePacketSize`) | replaces WS-L's unwired `L2capChannelListener` class (the offer book now lives in the manager) |
| Gateway wiring | `GatewayLinkSession` (new params `channelKeyring`, `l2capServers`; `channels` property): `l2cap_*` envelopes go to the manager before WS-C's router; `startSession` at an authenticated READY, `endSession` on any state other than READY/DEGRADED. `LinkTestController` passes `ControlChannelKeyring(keyring)` and the Android port only when the session authenticates | the GATT session is unchanged when no channel is opened (no offer is ever sent unless something calls `open`) |
| iPhone wiring | `BLECentralTransport`: `openL2CAPChannel(psm:)` and `peripheral(_:didOpen:error:)` → `onL2CAPChannel` (additive; GATT paths unchanged). `CentralLinkPort` hands the ready transport to `CentralL2capConnector` (`Link/L2capLink.swift`; opens matched by PSM; pending opens fail when the link goes). `L2CAPChannelTransport` is now a `ChannelStream` (`attach`, `start`, `describe`). `LinkSessionModel`: manager per authenticated `start()`, `l2cap_*` routed first, `startSession`/`endSession` with READY, renewal policy also waits for `channels.inUse()`, `didEnterBackground`/`willEnterForeground` → `setForeground` | ADR-0008 decision 7: no channel opened or kept while the app is in the background; the GATT link's own background behaviour is not changed here |
| Debug probe | gateway `L2capBulkProbe` (debug builds, `--es sc_l2cap_probe "count=N,sizes=a:b,stale=0|1[,delay_ms=D]"`); iPhone `L2capProbeEcho` (`#if DEBUG`, `-sc_l2cap_probe_echo YES`, `-sc_l2cap_probe_stale YES`) | after the first authenticated READY: BULK channel, N synthetic records ("SCL2" header + counter pattern, at most two in flight) echoed and compared byte for byte, sizes, RTTs, throughput and LE CoC packet sizes logged; release; with stale=1 a second channel opened by the iPhone with the first offer's id (must be refused at message 1); then one more channel echoes one record. Never logs record bytes, keys or QR text |
| Device run | `scripts/mac/lk1-l2cap-run.sh`, `scripts/mac/lk1-l2cap-report.py` | L0 control as before (no offer), L1 probe (offer, bind, 20 records, release, stale refused, works again, control READY throughout with Pongs after the refusal), L2 iPhone without a BULK user declines, L3 back to normal; leak check. Needs phones paired by a person; never pairs, never locks a screen |

### Design choices inside ADR-0008 (no decision changed)
1. **Who asks for a channel.** The catalogue has no companion → gateway request, so the gateway offers and the
   companion accepts through a per-purpose acceptor. WS-A's iPhone audio registers a MEDIA acceptor; the gateway's
   media pump calls `open(MEDIA, …)`. No protocol change.
2. **Records after the bind are opaque** to the managers: one `send` = one sealed LS1 record. MF1 frames (WS-A) go
   as they are; future BULK users send EV1 envelopes (control session id, own sequence per channel, LINK.md 5.3).
3. **A channel failure sends `l2cap_release` best effort** (`OPEN_FAILED` for a failed handshake, a stream error or a
   record that fails authentication; `BIND_REFUSED`/`EXPIRED` from the bind check). A stream that ends without a
   release is `OPEN_FAILED` (ADR-0008 decision 6). When the peer sends its release and closes the stream, the
   stream's end may arrive first: the local reason then reads `OPEN_FAILED`; the releasing side's own line is exact.
   Nothing is sent once the control session has ended (`SESSION_ENDED`, no release).
4. **The LS1 limit switch on Android happens on the link thread**, not inside the reader's `feed` (records are posted).
   Exact enough: the gateway is the KK responder and switches in the same Handler task that queues message 2, before
   the companion can answer, and the bind (< 256 B) fits the handshake limit anyway.
5. **The bind is checked against the control session**: a first record sealed with another session id, on another
   LF1 channel, with another body or not opening is `BIND_REFUSED`, and the offer is used up (single use).

## 2. Commands run and their real results (2026-12-04, Linux cloud container, no device, no Mac)

| # | Command | Result |
|---|---|---|
| 1 | Swift 6.3.3 (Ubuntu 24.04) from download.swift.org into `/root/swift-6.3.3`; Android commandlinetools + `sdkmanager --sdk_root=/root/android-sdk "platforms;android-37.2" "build-tools;36.0.0" "platform-tools"` | installed. The download's `sdk.log` was first written into `apps/android/` (a background command's working directory); deleted before any commit, nothing of it committed |
| 2 | `./gradlew :protocol:test --tests '*L2capChannelsTest*'` (first run) | 23/32 passed; the 9 failures were all the test's hand-written companion (the managed companion declined the offer first); harness fixed → **32/32** |
| 3 | `swift build --build-tests && swift test --filter L2capChannelsTests` (first run) | build error (`serializedBytes` generic inference) fixed; then 31/32: the stale-offer case was refused at the bind check (`OFFER_MISMATCH`) instead of message 1, because the Swift toy engine binds the prologue with an 8-bit tag that two offer ids shared. The test keyring now carries a 64-bit prologue digest (still not cryptography) → **32/32** |
| 4 | both suites after `ControlChannelKeyring` (+1 test each) | Kotlin **33/33**, Swift **33/33** |
| 5 | `./gradlew :app:compileDevelopmentDebugKotlin` after the gateway wiring | first: 3 errors (recursive type inference on `driver`; fixed with an explicit type) → compiles |
| 6 | `./gradlew :app:testDevelopmentDebugUnitTest --tests '*L2capBulkProbePlanTest*'` (pre-merge) | FAILED before tests: Maven Central HTTP 429 (`snakeyaml-2.7.pom`); passed later in row 9 |
| 7 | `lk1-l2cap-report.py` on synthetic log lines (scratchpad) | one passing run → PASS (after fixing a greedy regex for the release suffix); the same with "stale NOT refused" → FAIL with the two expected checks. Synthetic lines only, not evidence |
| 8 | `git merge origin/main` (babd703: WS-M, WS-A) | one conflict, `scripts/mutation-smoke.sh` (main had taken S42–S48 for WS-I); WS-W's Swift entries renumbered **S49–S53**, K41–K45 kept; merge commit 82a64c1 |
| 9 | on 82a64c1: `scripts/test-protocol.sh` | **exit 0** in 3m03s: vectors fresh, Kotlin passed, Swift **323 tests in 40 suites** passed, differential **4017 checks, 0 failures**, selftests detected |
| 10 | on 82a64c1: `scripts/generate-vectors.sh --check` | **exit 0**, all generators up to date (incl. stream framing and media) |
| 11 | on 82a64c1: `ANDROID_HOME=/root/android-sdk ./gradlew --no-daemon -q --max-workers=2 :protocol:test :core:test :app:testDevelopmentDebugUnitTest :app:assembleDevelopmentDebug :app:assembleLabDebug` | **OK on attempt 1**; JUnit XML: `:protocol` **699**, `:core` **86**, `:app` **170** (incl. `L2capBulkProbePlanTest` 2) tests, 0 failures/errors; both debug APKs built |
| 12 | on 82a64c1: `ANDROID_HOME=/root/android-sdk scripts/check-lab-isolation.sh` | **exit 0**: `LAB ISOLATION: OK` (developmentDebug, developmentRelease) |
| 13 | branch CI `gh api repos/pc30cc/Simist/actions/runs?branch=claude/ws-w-l2cap-wiring` | run 47425548035 (7a49973) cancelled by the next push; run **47426046131 (1597440): 3/3 jobs success**; run **47427608959 (82a64c1): 3/3 jobs success** — host tests, Android build/unit tests/lint, iOS xcframework + Swift tests on macOS + **simulator build, which compiles the App wiring** |
| 14 | `git clone . <scratch>/mclone && scripts/mutation-smoke.sh --json …` on a fresh clone of **82a64c1** | finished in 28m13s, main tree unchanged: true; **107 mutations, 105 caught**. WS-W's K41–K44 and S49–S52 caught; **K45 and S53 (gateway expiry timer off) not caught** (section 3) |
| 15 | after the test fix cfad5e5: `swift test --filter L2capChannelsTests`, `./gradlew :protocol:test --tests '*L2capChannelsTest*'`, then the same with the K45 and S53 mutations applied by hand | unmutated: Swift 33/33, Kotlin pass; mutated: Swift fails (2 issues), Kotlin fails: both mutations now caught. The full mutation smoke was not re-run after cfad5e5 |

## 3. Results

- **Host:** the channel managers are AUTOMATED_TEST_VERIFIED in both languages (33 scenario tests each), and the full
  host suite passes on the merged head 82a64c1 (rows 9–12). CI is green on 82a64c1 (row 13), including the iOS app
  compile; that is build evidence only.
- **Mutation smoke:** 105 of 107 caught on 82a64c1. **K45/S53** survived: in
  `anOfferThatExpiresDuringTheHandshakeEndsTheChannel` the companion's own deadline also fires and sends
  `l2cap_release{EXPIRED}`, so the gateway still ended with EXPIRED, but "by peer". The test only checked the reason.
  The code was right; the test was weak. **cfad5e5** (test-only) adds two checks in both languages: the gateway's end
  is not by peer, and the gateway sent `l2cap_release{EXPIRED}`. With them both mutations are caught (row 15).
- **Device:** nothing run; `lk1-l2cap-run.sh` is for the coordinator with the owner.

## 4. Not run / not verified, and why
- **Any device run** (ADR-0008 evidence: offer, bind, bulk transfer, refused stale offer, release, control unaffected,
  background observation, LE CoC MTU/credits): no phones here (D15). `lk1-l2cap-run.sh` is for the coordinator with
  the owner. The background observation is not in the script (it would need the iPhone app sent to the background by
  a person).
- **iOS app compile on a Mac**: not here; the branch CI's simulator build compiles the App code (see section 3).
- **Real-crypto channel handshake in the managers**: the host tests use the toy engine; the real KK over the channel
  prologue is WS-L's `ChannelAuthenticatorBindingTest` (`:securesession`), unchanged.
- `LINK.md` 5.3 still says "Not wired into the link driver or the apps" and "Wiring (coordinator, later)": LINK.md is
  not WS-W's file; the coordinator updates it with the merge (suggested text: the wiring row of section 1 above).

## 5. Open questions for the coordinator
1. `MainActivity.kt` got one debug extra (`sc_l2cap_probe`, 3 lines) and `LinkTestController.kt` the channel
   parameters and the probe hook: both outside the listed files, needed to reach the wiring. Please review.
2. Should a companion → gateway "please offer" message exist (protocol change, WS-P)? Not needed for media (the
   gateway knows when a call starts) nor for the probe.
3. LE CoC MTU: Android shows `maxTransmitPacketSize`/`maxReceivePacketSize` (logged at accept); CoreBluetooth shows
   none, so the iPhone side logs only the PSM.
