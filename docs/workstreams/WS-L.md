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
| Binding adapter | `apps/android/securesession/.../ChannelKeys.kt` (`PinnedChannelKeyring`); iOS `PinnedChannelKeyring` in `L2CAPChannelTransport.swift` | `NoiseHandshake.reconnect(initiator, local, pinnedPeer, prologue)`. Since the merge of main 6347b04 (DECISIONS D19 item 4): the private key comes from a **source** (`() -> ByteArray?` / `() -> Data?`), read once per channel handshake, and that copy is zeroed as soon as the handshake object exists (Kotlin reuses `withLocalKey`, now `internal`); an unreadable key refuses the channel (`no keys for CHANNEL`). This is **our own copy only**; the copies inside the binding and `snow` are outside it (RA-001 unchanged) |
| Android adapter | `apps/android/app/.../gateway/link/L2capChannelListener.kt` | `listenUsingInsecureL2capChannel()` after a BLUETOOTH_CONNECT check; the PSM goes into the offer book, a refused offer closes the socket at once; one accept on a worker thread with the offer's remaining validity as timeout; the server socket closes after that accept, on timeout/expiry, `release` or `closeAll`. `L2capStreamChannel`: reader thread feeds LS1 (records delivered under a reentrant lock so the limit switch is exact), writer thread drains a `BoundedUnitQueue` (full → channel closes) |
| iOS adapter | `apps/ios/App/SimCompanion/L2CAPChannelTransport.swift` | `openL2CAPChannel(psm)` from a taken offer; `channelOpened(_:error:)` to be forwarded from the peripheral delegate at wiring time; streams on the Bluetooth queue (`CFRead/WriteStreamSetDispatchQueue`), `StreamDelegate`, bounded send queue, a partial write resumes at the first unwritten byte |
| Renewal hook | `L2capOfferBook.inUse()` (a BOUND channel), `L2capOfferCheck.inUse()` (a taken offer's channel until `release`) in Python, Kotlin, Swift; `in_use` ops in the scenarios | for the control session's `SessionRenewalPolicy` (LINK.md 5.3) |
| Mutation smoke | `scripts/mutation-smoke.sh` | K28–K34, S31–S37, P8–P9 (renumbered after the merge: main owns K26/K27, S29/S30); `vector_check` now includes the new generator |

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

Round 1 (on base d34da6f; hashes are after the cleanup in row 12):

| # | Command | Result |
|---|---|---|
| 1 | Swift 6.3.3 for Ubuntu 24.04 from download.swift.org into `/root/swift-6.3.3`; Android commandlinetools + `sdkmanager --sdk_root=/root/android-sdk "platforms;android-37.2" "build-tools;36.0.0" "platform-tools"` | installed; `swift --version` = 6.3.3-RELEASE |
| 2 | `scripts/doctor.sh` (PATH with Swift, ANDROID_HOME=/root/android-sdk) | exit 0; JDK 21.0.13.1, Swift 6.3.3, SDK android-37.2 / build-tools 36.0.0; xcodebuild, adb missing; iOS build and device tests BLOCKED |
| 3 | `python3 -I packages/test-vectors/generator/gen_stream_framing_vectors.py` | wrote `stream-framing-v1.json` (8 encode, 24 decode, 12 prologue, 14 offer book, 7 offer check cases) |
| 4 | `scripts/generate-vectors.sh --check` | exit 0; all seven generators up to date |
| 5 | `./gradlew --no-daemon -q --max-workers=1 :protocol:test` (first run of the new tests) | attempt 1 FAILED before tests: Maven Central HTTP 429 on `apiguardian-api-1.1.2.pom`; retried → passed: StreamFramingVectorTest 66, StreamFramingPropertyTest 4, ChannelAuthenticatorTest 5, 0 failures |
| 6 | `./gradlew -q --max-workers=1 :securesession:test --tests '*ChannelAuthenticatorBindingTest*'` (cargo builds the host library) | passed, 4/4 (real KK over LS1) |
| 7 | `swift build --build-tests`, `swift test --skip-build --filter 'StreamFraming\|ChannelAuthenticator'` in `apps/ios` | first build: 3 test-file compile errors (non-Sendable global, `Issue.record` signature), fixed; then 15 tests in 3 suites passed |
| 8 | `scripts/test-protocol.sh` | exit 0 in 2m23s: vectors fresh; Kotlin passed; Swift 181 tests in 22 suites passed; differential 4017 checks, 0 failures |
| 9 | `./gradlew --no-daemon --max-workers=2 :protocol:test :core:test :securesession:test :app:compileDevelopmentDebugKotlin --rerun-tasks` | BUILD SUCCESSFUL in 1m11s; `:protocol` 660, `:core` 12, `:securesession` 34 tests, 0 failures. One compiler warning in the new listener (`Object()` as a lock) → fixed with `ReentrantLock` |
| 10 | same plus `:app:lintDevelopmentDebug` | first attempt FAILED: HTTP 429 on `robolectric-4.18.1.pom`; retried → OK: 0 errors, 8 warnings, none in WS-L files |
| 11 | `git clone . /tmp/mclone && scripts/mutation-smoke.sh --json /tmp/mut.json` (clone of 572a9eb = 8c97225 after row 12) | exit 0 in 18m27s; baseline kotlin/swift/vector pass; **76/76 caught**, all reverted, main tree unchanged (the WS-L entries then had ids K26–K32, S29–S35, P8–P9) |
| 12 | first `git push` | **refused by GitHub**: the first local commit had picked up `cmdtools.zip` (157 MB, the Android commandlinetools download, written into the repo root by a background command) and its `sdk.log`. Nothing had been pushed; the two files were removed from the seven unpushed local commits (`git filter-branch --index-filter 'git rm --cached …' d34da6f..HEAD`), then pushed (bb04898). No other content changed |

Round 2 (coordinator review of bb04898: merge main 6347b04, renumber, D19 key source, decisions):

| # | Command | Result |
|---|---|---|
| 13 | `git fetch origin main && git merge FETCH_HEAD` | one conflict, `scripts/mutation-smoke.sh` (both sides appended entries after P7); kept both, WS-L entries renumbered K28–K34, S31–S37; merge commit 1d2b355 |
| 14 | `python3 -I …/gen_stream_framing_vectors.py` after adding `in_use` | regenerated (same case counts; offer scenarios gained `in_use` ops) |
| 15 | `swift build --build-tests && swift test --skip-build` in `apps/ios` | 185 tests in 23 suites passed |
| 16 | `./gradlew -q --max-workers=1 :protocol:test :securesession:test` | passed on attempt 1; `ChannelAuthenticatorBindingTest` 6/6 incl. `eachHandshakeReadsThePrivateKeyOnceAndTheKeyringZeroesThatCopy` and `aPrivateKeyThatCannotBeReadRefusesTheChannel` |
| 17 | `scripts/test-protocol.sh` (head 01b64dc) | **exit 0** in 1m44s: all vectors fresh (incl. `generate-vectors.sh --check`); Kotlin `:protocol :core` passed; Swift **185 tests in 23 suites passed**; differential **4017 checks, 0 failures**, selftests detected |
| 18 | `ANDROID_HOME=/root/android-sdk ./gradlew --no-daemon -q --max-workers=1 :protocol:test :core:test :securesession:test :app:compileDevelopmentDebugKotlin :app:lintDevelopmentDebug` (head 01b64dc) | **OK on attempt 1**; JUnit XML: `:protocol` **666**, `:core` **12**, `:securesession` **38** tests, 0 failures/errors/skips; lint **0 errors, 8 warnings, none in WS-L files** |
| 19 | `git clone . /tmp/mclone2 && scripts/mutation-smoke.sh --json /tmp/mut2.json` (fresh clone of 01b64dc) | see section 4 |

## 4. Mutation smoke

Run 2, the one that counts: `git clone . /tmp/mclone2 && cd /tmp/mclone2 && scripts/mutation-smoke.sh --json
/tmp/mut2.json` on a fresh clone of the merged head **01b64dc** → **exit 0** in 18m26s. Baseline: kotlin_suite,
swift_suite, vector_check pass. **80/80 mutations caught**, all reverted, main tree status unchanged
(`main_tree_status_unchanged: true`). (Run 1 on 572a9eb, before the merge: 76/76 caught, row 11.)

WS-L entries (all caught in run 2):

| Id | Target | Planted bug |
|---|---|---|
| K28 / S31 | `StreamFraming.kt` / `.swift` | the limit never switches after the channel handshake |
| K29 / S32 / P8 | `StreamFraming` / generator | length 0 delivered as an empty record |
| K30 / S33 | `StreamFraming` | the stream ending inside a record counts as a clean end |
| K31 / S34 | `L2capOffers` | a bound offer can be bound again (not single use) |
| K32 / S35 / P9 | `L2capOffers` / generator | an offer lives one tick past `valid_for_ms` |
| K33 / S36 | `L2capOffers` | a bind for another purpose is accepted |
| K34 / S37 | `ChannelPrologue` | the prologue does not bind the offer id (zeros instead) |

Main's renewal entries K26, K27, S29, S30 were also caught in this run.

## 5. Not run / not verified, and why
- **iOS app compile** of `L2CAPChannelTransport.swift` (incl. its `PinnedChannelKeyring`): needs macOS + Xcode
  (CoreBluetooth, the `SimCompanionSecure` xcframework). Kept small; the coordinator compiles it. The Swift
  **package** code (LS1, prologue, offers, authenticator) is compiled and tested on Linux.
- **Real-crypto channel handshake in Swift** and the Swift key-copy zeroing: not run (the Swift binding needs the
  xcframework, Mac only); the Swift side is tested with the toy engine, the real KK and the zeroing with Kotlin.
- **Any device run** (offer, bind, bulk transfer, stale offer refused, release, control unaffected by a channel
  failure, background observation): not possible here (no phones, D15). Needed for ADR-0008 ACCEPTED.
- **Wiring** (driver, `l2cap_*` handlers, envelopes on the channel, renewal policy reading `inUse()`, fallback of
  bulk to GATT, forwarding `didOpen`): coordinator, later.
- `:app:testDevelopmentDebugUnitTest`: not run — no app test was added or changed.

## 6. Decisions (coordinator review, 2026-12-04) and what is still open
Decided and written into LINK.md 5.3 as PROPOSED:
1. Envelopes on a channel carry the **control** session's id, sequence numbers per LF1 channel as on control.
2. The coordinator wires `peripheral(_:didOpen:error:)` later; `BLECentralTransport` stays unchanged.
3. On expiry the gateway sends `l2cap_release{EXPIRED}` best-effort; the companion expires by its own clock too.
4. `max_tracked_offers` = 32 stays PROPOSED.
5. LE CoC MTU/credits and background behaviour: measured on the phones with the owner.
6. A bound channel counts as "in use" for the control session's `SessionRenewalPolicy` (renewal deferred while a
   transfer runs, D19); when the control session ends (renewal `Close(SHUTDOWN)`, error, unpair) `endSession` closes
   every channel and its cipher state.

Still open: ADR-0008's own open questions (iOS background behaviour of a channel, MTU/credits, media over L2CAP).
