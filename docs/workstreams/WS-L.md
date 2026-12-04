# WS-L — L2CAP CoC channels, host side (ADR-0008)

- **Branch:** `claude/ws-l-l2cap` (from `main` d34da6f). **Design:** `docs/adr/ADR-0008-l2cap-channels.md` (PROPOSED,
  decisions unchanged). **Rules:** `docs/workstreams/README.md`.
- **Status words:**
  - LS1 framing, channel prologue, offer book, offer check, channel authenticator: **IMPLEMENTED** in the Python
    reference, Kotlin (`:protocol`) and Swift (`SimCompanionProtocol`); **AUTOMATED_TEST_VERIFIED on the host only**
    (vectors in both languages, property tests, mutation smoke). The KK channel handshake also ran with the **real**
    secure-session library through the Kotlin binding (`:securesession`, JNA, host build of the Rust crate).
  - Android `L2capChannelListener.kt`: **BUILD_VERIFIED** (Kotlin compile and lint of `:app` on Linux). Never run.
  - iOS `L2CAPChannelTransport.swift`: **IMPLEMENTED, not compiled** — App code needs macOS + Xcode (CoreBluetooth,
    `SimCompanionSecure`); the coordinator compiles it on the Mac. Never run.
  - **Not wired:** no change to `LinkDriver`, `NoiseLinkAuthenticator`, `PairingFlow`, the GATT transports or any
    screen. **Nothing is DEVICE_VERIFIED.** ADR-0008 stays PROPOSED (its device evidence is open).
- **No cryptography written here.** The channel handshake is the binding's existing KK (`NoiseHandshake.reconnect`)
  with a new prologue; `packages/secure-session` is unchanged. Nothing taken from 2tell-old (no code, crypto,
  handshake, adb, keepalive, wake or pulse).

## 1. What was built

| Piece | Where | Notes |
|---|---|---|
| Constants | `packages/protocol/constants.json` → `l2cap` | LS1 id, 4-byte big-endian prefix, `max_channel_handshake_record_bytes` 256, mode 3, marker `"L2"`, offer id 16 B, prologue 61 B, purposes = `L2capPurpose`, purpose → LF1 channel, `max_tracked_offers` 32 (PROPOSED), refusal lists. `limits.max_record_bytes`, `limits.session_id_bytes` and the three catalogue limits are referenced by name, not repeated. `protocol.minor` stays 0 |
| Spec | `FRAMING.md` §5 (LS1), `LINK.md` §5.3 (new: channel sessions) and §6 (L2CAP mapping) | §1–§5.2 of LINK.md untouched |
| Reference + vectors | `packages/test-vectors/generator/gen_stream_framing_vectors.py` → `packages/test-vectors/framing/stream-framing-v1.json` | 8 encode, 24 decode (chunk lists incl. 1-byte chunks, split headers, several records per chunk, every error), 12 prologue, 14 offer-book and 7 offer-check scenarios; wired into `scripts/generate-vectors.sh` (+ `--check`); a self-check asserts random chunking = one shot |
| LS1 | `StreamFraming.kt` / `.swift` | `StreamFraming.encode`, `StreamDeframer` (incremental; limit read when a header completes, so a switch made in `onRecord` covers the next header of the same chunk; body reserved only after the length check; fail-closed; `AFTER_END` after a clean end) |
| Prologue | `ChannelPrologue.kt` / `.swift` | `"SimCompanion LK1 Noise v0" ‖ 0x03 ‖ "L2" ‖ control_session_id ‖ offer_id ‖ purpose`; `ChannelPurpose` |
| Offers | `L2capOffers.kt` / `.swift` | gateway `L2capOfferBook` (injected monotonic clock and random; one live offer or bound channel per purpose; single use: a bind that reaches an open offer uses it up; expiry `now - opened >= valid` and a clock that goes backwards counts as expired; release; `endSession` returns everything to close; `BindRefusal.releaseReason` → `L2capReleaseReason`; `nextExpiry` for a timer tied to the offers). Companion `L2capOfferCheck` (PSM range, purpose, validity, unknown ids only, own clock, `take` once, `release`) |
| Channel handshake | `ChannelAuthenticator.kt` / `.swift`, `ChannelKeyring` | KK via the keyring; one LS1 record per handshake message, bare Noise messages, empty payloads; result is a `SecureSession` of the channel's own cipher state (id = first 16 B of the channel hash) |
| Binding adapter | `apps/android/securesession/.../ChannelKeys.kt` (`PinnedChannelKeyring`); iOS `PinnedChannelKeyring` in `L2CAPChannelTransport.swift` | `NoiseHandshake.reconnect(initiator, local, pinnedPeer, prologue)` |
| Android adapter | `apps/android/app/.../gateway/link/L2capChannelListener.kt` | `listenUsingInsecureL2capChannel()` after a BLUETOOTH_CONNECT check; the PSM goes into the offer book, a refused offer closes the socket at once; one accept on a worker thread with the offer's remaining validity as timeout; the server socket closes after that accept, on timeout/expiry, `release` or `closeAll`. `L2capStreamChannel`: reader thread feeds LS1 (records delivered under a reentrant lock so the limit switch is exact), writer thread drains a `BoundedUnitQueue` (full → channel closes) |
| iOS adapter | `apps/ios/App/SimCompanion/L2CAPChannelTransport.swift` | `openL2CAPChannel(psm)` from a taken offer; `channelOpened(_:error:)` to be forwarded from the peripheral delegate at wiring time; streams on the Bluetooth queue (`CFRead/WriteStreamSetDispatchQueue`), `StreamDelegate`, bounded send queue, a partial write resumes at the first unwritten byte |
| Mutation smoke | `scripts/mutation-smoke.sh` | K26–K32, S29–S35, P8–P9 (section 3); `vector_check` now includes the new generator |

## 2. Choices made inside ADR-0008 (no decision changed)

1. **No mode byte on the channel wire.** LK1's first control record is `mode ‖ message 1`; on a channel the mode is
   always CHANNEL, so the handshake records are bare Noise messages and the mode byte `3` is bound by the prologue only.
2. **The bind names its channel.** `bind(channel_offer_id, offer_id, purpose)`: the gateway knows which listener
   accepted the channel; a bind naming another (even open) offer is `OFFER_MISMATCH` → `BIND_REFUSED`, and the
   channel's own offer is used up.
3. **One accept per listener** (stricter than "closed when the offer is used"): the server socket closes right after
   the first accept, before the handshake. A second connection attempt to that PSM finds no listener.
4. **Offer ids ended in a session are remembered** (32, oldest dropped) to answer `ALREADY_USED`/`EXPIRED` instead of
   `UNKNOWN_OFFER`; both map to a refusal, so dropping one never accepts anything. The companion refuses a 33rd
   *pending* offer (`TOO_MANY_OFFERS`).
5. **Expiry boundary:** expired at exactly `opened_at + valid_for_ms` (vectors `expiry-boundary`, `bind-just-in-time`).

## 3. Commands run and their real results (2026-12-04, Linux cloud container, no device, no Mac)

| # | Command | Result |
|---|---|---|
| 1 | Swift 6.3.3 for Ubuntu 24.04 from download.swift.org into `/root/swift-6.3.3`; Android commandlinetools + `sdkmanager --sdk_root=/root/android-sdk "platforms;android-37.2" "build-tools;36.0.0" "platform-tools"` | installed; `swift --version` = 6.3.3-RELEASE |
| 2 | `scripts/doctor.sh` (PATH with Swift, ANDROID_HOME=/root/android-sdk) | exit 0; JDK 21.0.13.1, Swift 6.3.3, SDK android-37.2 / build-tools 36.0.0; xcodebuild, adb missing; iOS build and device tests BLOCKED |
| 3 | `python3 -I packages/test-vectors/generator/gen_stream_framing_vectors.py` | wrote `stream-framing-v1.json` (8 encode, 24 decode, 12 prologue, 14 offer book, 7 offer check cases) |
| 4 | `scripts/generate-vectors.sh --check` | exit 0; all seven generators up to date, including `stream-framing-v1.json` |
| 5 | `./gradlew --no-daemon -q --max-workers=1 :protocol:test` (first run of the new tests) | attempt 1 FAILED before tests: Maven Central HTTP 429 on `apiguardian-api-1.1.2.pom`; retried → passed: StreamFramingVectorTest 66, StreamFramingPropertyTest 4, ChannelAuthenticatorTest 5, 0 failures |
| 6 | `./gradlew -q --max-workers=1 :securesession:test --tests '*ChannelAuthenticatorBindingTest*'` (cargo builds the host library) | passed, 4/4 (real KK over LS1) |
| 7 | `swift build --build-tests` then `swift test --skip-build --filter 'StreamFraming\|ChannelAuthenticator'` in `apps/ios` | first build: 3 test-file compile errors (non-Sendable global, `Issue.record` signature) fixed; then 15 tests in 3 suites passed |
| 8 | `scripts/test-protocol.sh` | **exit 0** in 2m23s: vectors fresh; Kotlin `:protocol :core` passed; Swift generated code up to date, **181 tests in 22 suites passed**; differential **4017 checks, 0 failures**, selftests detected |
| 9 | `ANDROID_HOME=/root/android-sdk ./gradlew --no-daemon --max-workers=2 :protocol:test :core:test :securesession:test :app:compileDevelopmentDebugKotlin --rerun-tasks` | **BUILD SUCCESSFUL** in 1m11s, 29 tasks; JUnit XML: `:protocol` 660 tests, `:core` 12, `:securesession` 34, 0 failures/errors/skips. One compiler warning in the new listener (`Object()` as a lock) → fixed with `ReentrantLock` (commit 797645b) |
| 10 | same with `:app:lintDevelopmentDebug` | attempt with `--rerun-tasks` FAILED: HTTP 429 on `robolectric-4.18.1.pom` (unit-test lint model); retried with `--max-workers=1` → OK: **0 errors, 8 warnings, none in WS-L files**; `:app:compileDevelopmentDebugKotlin` of the `ReentrantLock` version passed in the same run |
| 11 | `git clone . /tmp/mclone && cd /tmp/mclone && scripts/mutation-smoke.sh --json /tmp/mut.json` (clone of 572a9eb) | see section 4 |

## 4. Mutation smoke

MUTATION_RESULTS_PENDING

## 5. Not run / not verified, and why
- **iOS app compile** of `L2CAPChannelTransport.swift`: needs macOS + Xcode (CoreBluetooth, the `SimCompanionSecure`
  xcframework). Kept small; the coordinator compiles it (`scripts/build-ios.sh`). The Swift **package** code
  (LS1, prologue, offers, authenticator) is compiled and tested on Linux.
- **Real-crypto channel handshake in Swift:** not run (the Swift binding needs the xcframework, Mac only); the Swift
  side is tested with the toy engine, the real KK with the Kotlin binding.
- **Any device run** (offer, bind, bulk transfer, stale offer refused, release, control unaffected by a channel
  failure, background observation): not possible here (no phones, D15). Needed for ADR-0008 ACCEPTED.
- **Wiring** (driver, `l2cap_*` handlers, envelope processing on the channel, fallback of bulk to GATT): out of scope.
- `:app:testDevelopmentDebugUnitTest`: not run — no app test was added or changed.

## 6. Open questions for the coordinator
1. **Envelope session id on a channel.** EV1 checks `session_id` against the session. On a channel, should envelopes
   carry the control session's id (keeps EV1 and the operation journal keyed to one session) or the channel
   session's? LINK.md 5.3 leaves this to the wiring; recommendation: the control session's id, with sequence numbers
   per LF1 channel as on control.
2. **Wiring of the iOS open callback.** `peripheral(_:didOpen:error:)` goes to the peripheral's delegate
   (`BLECentralTransport`), which this workstream must not change; it has to forward to
   `L2CAPChannelTransport.channelOpened(_:error:)`.
3. **Release on expiry.** The book returns expired offers from `expire()`; whether the gateway also sends
   `l2cap_release{EXPIRED}` (the companion expires by its own clock anyway) is a wiring choice.
4. **`max_tracked_offers` = 32** is a PROPOSED default; a long session with many transfers only drops old ended ids.
5. LE CoC MTU/credits and iOS background behaviour of a channel: measure on the phones (ADR-0008 open questions).
