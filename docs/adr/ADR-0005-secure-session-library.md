# ADR-0005 — Secure session implementation (WP-B02)

Status: **ACCEPTED as the design by the owner (2026-12-04, DECISIONS D15)**: candidate A, `snow`, with the PAIRING
(XKpsk3) and RECONNECT (KK) patterns below. The owner's conditions: the exact `snow` version locked; the full audit
review, the dependency security items and zeroization finished; G1 approved only when every remaining technical
condition and test is complete. The checklist below tracks what is still open. Revision 3 text follows, unchanged
except for status notes: it was written while the status was PROPOSED.

Checklist state on 2026-12-04 (f68ade2): item 1 the lock and the advisory review **done** for the Rust core (CI job
open); item 2 **done** (the Trail of Bits report and its fix review read directly); item 5 **done where our code
reaches** (zeroization of the wrapper's and the apps' own copies, explicit close of a session), with the residuals
it cannot reach stated (snow's internal key state, TOB-SNOW-8; UniFFI buffers; runtime copies): **accepted by the owner as
a limited exception for development and internal testing (D19 item 3, RA-001), not resolved**. Item 1's CI job: the
workflow `.github/workflows/ci.yml` (D19 item 2, docs/CI.md). Items 3, 4, 6 and 7 keep their open points below.

**Amendment 2026-12-06 (PROPOSED, coordinator; implemented so far: steps 2, 3, 5 and 6 of its implementation
sequence, all host-tested only: today's refusal contract before READY locked by tests with no behaviour change, the
unanswered-handshake count in both drivers with no UI, the gateway's bounded drain before it drops a central, and the
gateway's idle pause ended early only from its own UI; steps 4 and 7, the iPhone's not-answered hint and the
authenticated Revoke on Unpair, are built only on the held branch `ws-r/refusal-owner`, host-tested only, not merged):**
item 3's open points "the companion's fallback from RECONNECT to PAIRING when the gateway lost its pin" and "a refusal
signal (R23)" get a design: no refusal signal on the wire, no automatic fallback (pairing stays QR only), a local hint
after unanswered handshakes, and an authenticated Revoke for a planned unpair. See the section "Amendment 2026-12-06"
at the end. Its Revoke part and its reading of REPAIR_REQUIRED need the owner's acceptance of the PROPOSED amendments
to ADR-0007 decisions 8 and 10 (DECISIONS D20). The accepted text and the checklist states above and below are
unchanged by it.

Revision 3 status line: **PROPOSED — candidate under evaluation** (2026-12-04). Nothing is
chosen. `snow` + UniFFI is a **candidate**, not a decision. It becomes a decision only when
every item of the acceptance checklist below is answered with evidence, and the owner has
no objection. No session code exists yet. Reversibility: medium before first release, low after.

Revision 3 records a **recommendation with reasoning** (see "Decision direction" below):
candidate A (`snow` locked to ≥ 0.10.2), because the external-PSK path that candidate B needs
is not dependably available under TLS 1.3 on both platforms. The status stays PROPOSED: the
recommendation is reversible and the owner may object. The heavy FFI / xcframework / interop
work (checklist items 3–7) is **sequenced after B03** (prove the BLE link first) so that no
Rust/NDK toolchain is added while transport feasibility is still open.

## Requirement (spec §11)
- A maintained, reviewed, authenticated key exchange and record protection.
- Available on Android (Kotlin, minSdk 33) and iOS (Swift, iOS 17).
- Interoperable, forward secret, mutually authenticated, bootstrapped from a QR code.
- No custom handshake.

## Options considered (research snapshot; sources SOURCES.md X06–X08, S30)

| Option | Shape | Review evidence found so far | Status |
|---|---|---|---|
| Rust `snow` via UniFFI | one Rust core, Kotlin (JNA) + Swift bindings | Trail of Bits audit (2024-01, ~4 engineer-weeks, crypto domain; client AgileBits/1Password): 10 findings (1 medium nonce-handling, 1 low: a panic on an invalid PSK index, 8 informational); the fix review of 2024-03-29 resolved 8, 2 unresolved (TOB-SNOW-2, TOB-SNOW-8; item 2) [corrected 2026-12-04 after reading the report: the panic is the low finding, not an extra one]. Advisories: RUSTSEC-2024-0011 / CVE-2024-58265 (stateful-transport nonce DoS, fixed 0.9.5) and RUSTSEC-2026-0626 / GHSA-hxgq-9wwm-g797 (medium 4.8: handshake error rollback does not restore CipherState → unauthenticated DoS + possible encrypted-public-key leak, fixed **≥ 0.10.2**, backport ^0.9.7). UniFFI is pre-1.0 (0.33.0). **Lock target: snow ≥ 0.10.2** | **candidate A (recommended)** |
| TLS 1.3 with mutual auth and pinned self-generated keys (platform TLS: Conscrypt/BoringSSL on Android, Network.framework/BoringSSL-based stacks on iOS) | platform libraries, no Rust | widely deployed and reviewed implementations. QR-secret binding, BLE handshake size and certificate handling are extra design work. **External-PSK finding (2026-12-04):** Conscrypt (Android) does not expose external PSKs for TLS 1.3 (its 1.3 cipher suites are fixed and the API offers no external-PSK hook); Apple's Network.framework supports TLS-PSK but reports indicate only under TLS 1.2, not 1.3. So the QR-secret→PSK binding cannot ride TLS 1.3 PSK across both platforms. A certificate-pinned mutual-auth TLS 1.3 is possible, but binding the QR secret to it needs an extra mechanism that drifts toward custom design (forbidden) | **candidate B** (kept open, not recommended) |
| Native Noise libraries for Java/Kotlin and Swift | two implementations | no public audit found **in our limited search**; one Swift library needs iOS 18 | not pursued now |
| flynn/noise + gomobile | Go core | gomobile is experimental; large size | not pursued now |
| HPKE (CryptoKit/Tink), libsodium kx + secretstream | building blocks | reviewed primitives, but a session protocol would have to be designed by us | excluded (custom handshake) |
| ukey2, libsignal, vodozemac | — | Swift support missing, AGPL licence, or asynchronous-messaging design | not suitable |

This table does **not** claim that snow is the only audited option. Platform TLS stacks have
extensive review histories. The search for audits of the other Noise libraries was limited.

## Candidate A sketch (to be validated, not adopted)
- Handshake patterns:
  - First pairing: `Noise_XKpsk3_25519_ChaChaPoly_SHA256`.
  - Reconnect: `Noise_KK_25519_ChaChaPoly_SHA256`.
- QR payload: the gateway static public key, a one-time 32-byte PSK, an expiry and a nonce.
- Prologue: binds the protocol version, the transport and the QR nonce.
- Noise transport messages (≤ 65 535 B) become LF1 records.
- Scope boundary: Rust is limited to the handshake and record protection behind a minimal
  FFI. No business logic, protocol parsing, storage or UI moves to Rust. The native apps are
  not rewritten.

## Acceptance checklist (all required before ACCEPTED, for whichever candidate is chosen)

| # | Item | Evidence required | State |
|---|---|---|---|
| 1 | Exact versions and dependency locks | `Cargo.lock` (or platform equivalents) committed; cargo-deny/RustSec (or equivalent advisory scan) in CI; versions recorded in toolchain-lock | **PARTLY (spike, 2026-12-04)**: `packages/secure-session/Cargo.lock` committed with `snow = "=0.10.3"` (35 crates in the normal build); `cargo deny --locked check` passes (advisories with RustSec advisory-db commit `5cbfe494` of 2026-12-04, licences, bans, sources; `deny.toml`); toolchain-lock entry added. Still open: the check as a CI job, and the Android/iOS build locks (item 4). Note: rustsec.org and api.osv.dev are not reachable from the container, but the advisory database is fetched from GitHub (TEST_RESULTS #90). **Rechecked 2026-12-04 (56f0aa2, TEST_RESULTS #118):** `snow =0.10.3` is still the newest release (v0.10.3 is the newest tag of the snow repository); `zeroize =1.9.2` (Apache-2.0 OR MIT, `alloc` feature only) added for the wrapper's own copies (item 5) and pinned the same way; `cargo deny --locked check` passes with RustSec advisory-db commit `8dd68b7` (2026-12-04): the two advisories it lists for snow are fixed before 0.10.3; none is listed for zeroize or the UniFFI crates. State: lock and advisory review **done** for the Rust core; open: the scan as a CI job (no CI exists yet) and the Android/iOS build locks (item 4) |
| 2 | Audit scope and advisories | audit report read; which versions, modules and patterns it covered; all advisories for the locked versions reviewed with disposition | **DONE (2026-12-04, TEST_RESULTS #118)**: the report itself read in full: Trail of Bits, *Snow Security Assessment* for AgileBits, delivered 2024-01-23, and its edition with the fix review, 2024-03-29 (both PDFs from the `trailofbits/publications` repository). **Scope:** snow at commit `009411d2` (v0.9.0 + 24 commits); two consultants, 2024-01-08 to 01-22, four engineer-weeks; manual review of the Noise specification and of snow's source and documentation, static linting; goals: correct use of the primitives, API safety, compliance with the specification. **Not covered** (the report's coverage limitations): the cryptographic dependencies (ring, sodiumoxide, RustCrypto). Our build uses snow's default resolver with the RustCrypto ChaCha20-Poly1305 and SHA-256 crates and curve25519-dalek, so those crates rest on their own reviews and the advisory scan (item 1). **Findings:** 10: 1 medium (TOB-SNOW-7: `decrypt_ad` advanced the nonce after a failed decryption, so an attacker on the network could break a channel for good), 1 low (TOB-SNOW-5: the builder panicked on an invalid PSK index), 8 informational. **Fix review (2024-03-04 to 03-06):** 8 resolved; all eight fix commits are ancestors of v0.10.3 (checked in a clone of the snow repository). Unresolved: TOB-SNOW-2 (pre-message ephemeral keys not mixed into the encryption key): not applicable here, XKpsk3 and KK have only static pre-messages; TOB-SNOW-8 (ephemeral keys not cleared from memory): still true in 0.10.3 (its source has no wiping), handled as a residual under item 5. **After the audit:** 91 commits between `009411d2` and v0.10.3 (`src`: 17 files, +1 339/−899 lines), not re-audited apart from the eight fixes; the two advisories published since (RUSTSEC-2024-0011, RUSTSEC-2026-0626) are fixed before 0.10.3. Disposition: 0.10.3 accepted with these limits stated; the advisories are re-checked at every dependency change |
| 3 | Authenticated handshake and peer verification | chosen patterns justified against the threat model (THREAT_MODEL T1–T4); QR binding, PSK single use and expiry, pinned-key storage, unpair/rotation, and the behaviour on every handshake error (discard state, no retry with the same state) | **STARTED**: the wrapper fixes the patterns (`Noise_XKpsk3_25519_ChaChaPoly_SHA256` first pairing, `Noise_KK_25519_ChaChaPoly_SHA256` reconnect) and discards a handshake or session after any error (no retry with the same state; tested). **Key confirmation before pinning** (LINK.md 5.2, TEST_RESULTS #100): the XKpsk3 responder pins when message 3 opens; the initiator, which writes message 3 itself and so cannot tell whether the PSK was accepted, pins only when the gateway's first transport record opens. The phones showed why (EV-B02-LK1N-2 N5: after one wrong-PSK pairing the companion had pinned and only tried RECONNECT) and that the fix holds (EV-B02-LK1N-3 N5, TEST_RESULTS #101: six wrong-PSK attempts, all PAIRING, no `confirmed` line, no pin). **Pairing bootstrap PB1** (ADR-0007, PROPOSED; `packages/protocol/PAIRING.md`, TEST_RESULTS #102): the gateway shows the QR (74-byte payload: attempt id, gateway static key, PSK from the CSPRNG); the PSK is single use (consumed when message 3 opens), lives 120 s and dies after five failed PAIRINGs; the attempt id is bound into the PAIRING prologue; both phones derive a six-digit confirmation code from the handshake hash. Implemented in Kotlin and Swift with Python reference vectors and host tests over the real library; the phones' run with a fixture QR is TEST_RESULTS #103. The phones' run with a fixture QR after the code-timing fix (the code is shown only at READY, 250b3ec) passed all seven cases (TEST_RESULTS #105, EV-B02-PAIR-2). **Product pairing flow** (ADR-0007; development UI): the gateway shows the QR (`FLAG_SECURE` while shown), the iPhone scans it with the camera, both phones show the six-digit code and store the peer only when the user confirms it (`PairingFlow`, PAIRING.md section 8); unpair on both; the stored trust record survives app restarts (item 6). Exercised on the phones by `lk1-pairing-qa-run.sh` with the QR read from the gateway's screen and the code confirmed by a debug extra (#105, #106, #109, #110). Unpair and a rejected code end the session at once on the gateway (`closeSession`: Close(SHUTDOWN), session keys dropped; #106 found the gateway answering for 41 s after both, fixed in 3fb2653), and neither app offers a session without authentication once it has a pairing (742d3db); both held on the phones (#109 9/9, #110 10/10); a phone that never paired runs it only in a debug build with an opt-in (522d534, #112). **A person paired the phones** (TEST_RESULTS #114, EV-B02-PAIRHUMAN-1): the iPhone's camera read the gateway's QR, the person compared the code (the same on both phones) and confirmed it on both, both stored the peer, and after a restart both reconnected with KK from the stored trust; no debug switch, no QR text from the Mac. Open: threat-model justification (ADR-0007 states it; review before ACCEPTED), key rotation other than unpair and pair again, the companion's fallback from RECONNECT to PAIRING when the gateway lost its pin, a refusal signal (R23). **Design for these two PROPOSED 2026-12-06** (section "Amendment 2026-12-06" below; implemented so far: its steps 2, 3, 5 and 6, all host-tested only: today's refusal contract before READY locked by tests with no behaviour change, the unanswered-handshake count in both drivers with no UI, the gateway's bounded drain (at most 250 ms) before it drops a central, and the gateway's idle pause ended early only when its own Pair opens a window; steps 4 and 7, the iPhone's not-answered hint and the authenticated Revoke on Unpair, built only on the held branch `ws-r/refusal-owner`, host-tested only, not merged; awaiting the owner where it amends ADR-0007): no refusal signal on the wire; no automatic RECONNECT → PAIRING fallback, because pairing is QR only; a local hint on the iPhone after unanswered handshakes; an authenticated Revoke for a planned unpair |
| 4 | Android and iOS build and packaging | reproducible builds for arm64-v8a (+ x86_64 for emulators) and an iOS xcframework (device + simulator); 16 KB page-size compatibility; APK and IPA size impact measured; Xcode version from toolchain-lock | **PARTLY (spike, 2026-12-04, TEST_RESULTS #93, #95)**: built on the owner's Intel Mac with an isolated Rust 1.97.0 and NDK r30 (no admin rights). Android arm64-v8a `.so` (API 33 clang, `-z max-page-size=16384`): 812 752 B stripped, every LOAD segment aligned to 16 KB, NEEDED only libc/libdl; APK +824 kB for the library and +1.37 MB for JNA (its aar carries `libjnidispatch.so` for seven ABIs; trimming open); `zipalign -c -P 16` OK. xcframework `ios-arm64` + `ios-x86_64-simulator` (+ `macos-x86_64` with vector-testing, tests only); the static libraries and the `.so` of three builds from different source trees were byte-identical (same machine and toolchain; #95, #98, #101); signed Debug iOS app +2.1 MB. Open: an `arm64` simulator slice (needs an Apple silicon Mac), Android x86_64 for emulators, the builds as CI jobs, Release/IPA size, JNA ABI trimming, R8 keep rules for JNA (release not built), Xcode 27.2 (built with 26.4) |
| 5 | FFI lifetime, errors and concurrency | object ownership and destruction across Kotlin/Swift; explicit zeroization where supported; error mapping without panics crossing the FFI; thread-safety contract (one session object per connection, no shared mutable state); tests for use-after-close | **DONE where our code reaches; residuals stated (2026-12-04, 56f0aa2 and f68ade2, TEST_RESULTS #118, #119)**: contract in `src/ffi.rs` (one object per connection, internal mutex, poisoned after any error, `into_session` consumes the handshake); errors cross as `SecureException` / `SecureError`, no panic crosses (tested through both bindings); use-after-close refused (tested in Kotlin and Swift; TEST_RESULTS #91, #93). **Zeroization:** the wrapper keeps every private key and PSK it copies in `Zeroizing` buffers (`zeroize =1.9.2`) and wipes the generated key pair's private half once copied out (test `secret_copies_are_exact_and_wiped_on_drop`); Kotlin zeroes its own copies with `fill(0)`: the QR payload after encoding, the decode buffers on every path, the window's random PSK bytes once the bootstrap holds its copy, the trust record replaced on unpair or by a new pairing; Swift zeroes its `[UInt8]` / `Data` copies in place: the payload, the Base32 failure paths, the generated key pair, the Keychain write buffer. Mutants K13, S14 and K18 check three of these. **Explicit close:** when a link session ends (link loss, error, stop, unpair) the LK1 driver calls the session's `close()` exactly once; it frees the UniFFI object at once (Kotlin `close()`; Swift drops the last reference) instead of at garbage collection or ARC (tests `eachSessionIsClosedOnceWhenItEnds` in both languages; mutants K19, S22). **Not wiped (residual):** snow's own key state: handshake ephemeral and static keys, the PSK, the transport keys after the split (TOB-SNOW-8, unresolved upstream; 0.10.3 has no wiping); the buffers UniFFI frees without wiping; copies made by the JVM and Swift runtimes (immutable strings such as the QR text, objects moved by the garbage collector, copy-on-write, the `CFData` returned by the Keychain). **Risk (corrected 2026-12-04, D19):** the earlier sentence here (an attacker who reads the app's memory "can also read the stored static key from the running app") was too broad. The residual matters to an attacker with *limited or momentary* memory access, who can then find leftovers in freed memory (earlier sessions' transport and ephemeral keys, the copy of the static private key `snow` makes for each handshake); an attacker in *full and continuous control* of the process needs no leftovers and is not stopped by wiping; keys kept inside the Keystore / Secure Enclave (the gateway's wrapping key, the iPhone's Data Protection keys) are not affected at all; a used pairing PSK is worthless. Full analysis, versions, lifetimes, mitigations, exit condition and fallback: `docs/security/RA-001-snow-key-state.md`. **Owner decision (D19 item 3): accepted, limited, for development and internal testing only, review 2027-01-04 and before any test with outside users; not resolved** (upstream mcginty/snow#203 open) |
| 6 | Key-storage integration | static key generated and kept in Android Keystore-protected storage and the iOS Keychain (accessibility class decided); export and backup policy; behaviour after reinstall and after restore | **PARTLY (2026-12-04, PAIRING.md section 8)**: each phone makes its static key pair on first use and keeps it with the pinned peer key in one record (TR1, fail-closed decode: an unreadable record means REPAIR_REQUIRED, a new key pair and a new pairing, never silent "unpaired"). Android: AES-256-GCM under a non-exportable Keystore key (StrongBox when the phone has it; the SM-A185N reports TRUSTED_ENVIRONMENT), file in the no-backup directory, `allowBackup=false` and data-extraction rules that exclude all app data from cloud backup and device transfer. iOS: Keychain, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (no backup, no migration), **bound to the install by the app itself** (D15; b0993fb): a random install id in the app container, excluded from backups, stored in the item's attributes; once per launch the app deletes an item that is not this install's (earlier: a UserDefaults marker). Host tests (record codec, flow, sealing with a stand-in) and device runs: the gateway reloaded its record after each force-stop, the iPhone made its key once and later processes loaded it from the Keychain (#105–#107). **Gateway on the phone (TEST_RESULTS #113, EV-B02-KEYSTORE-1, 5/5):** the installed package has no ALLOW_BACKUP flag and names its data-extraction rules; the record is `no_backup/trust-v1.bin`; a restart loads it; a reinstall removes it and the next pairing makes a new key; the old sealed record written back after the reinstall does not open (the uninstall took its Keystore key), so the app clears it and asks for a new pairing (REPAIR_REQUIRED). **iPhone on the phone (TEST_RESULTS #121, EV-B02-IOSREINSTALL-2, 7/7, f68ade2, with the owner):** after `devicectl` uninstall and install the app's own install check logged that it found the old Keychain item with no install id and deleted it, wrote a new id, and started no session; a second launch found no item at all; the owner then paired again by the QR alone and both phones reconnected from their stored trust after a restart. (EV-B02-IOSREINSTALL-1, #115, on a revision-1 build could not show who removed the item.) Open: a real cloud backup, same-phone restore or device transfer (not run; both apps exclude their data by design); the residual of item 5 |
| 7 | Interoperability and negative tests | published Noise test vectors (e.g. cacophony) replayed **through the Kotlin and Swift bindings**; live Kotlin↔Swift handshakes; negative tests: wrong PSK, wrong pinned key, bit flips at every offset, truncation, replayed message 1, retry after error, old key after unpair | **PARTLY**: Rust: the two published cacophony vectors replay byte-exactly through the wrapper, with the negative set (wrong PSK, wrong pinned key, prologue mismatch, 1 440 bit flips, truncation, replayed message 1, retry after error, bad records; 11 tests, mutation check 5/5; TEST_RESULTS #90). **Kotlin and Swift bindings**: both vectors replay byte-exactly through each binding, with pairing/reconnect, error mapping, fail-closed records and 568 bit flips of message 3 (#91, #93). **LK1 authenticator over the real library** (Kotlin): 1 288 bit flips of all three handshake records, wrong PSK, wrong gateway key, changed mode byte, refused modes (#94). **Live Kotlin↔Swift handshakes on the two phones** over the GATT link with synthetic fixture keys (#96, #98, #101; `evidence/EV-B02-LK1N-1.json`, `-2.json`, `-3.json`): pairing, KK reconnect, refused RECONNECT and **wrong PSK on the phones** (run 3: refused by the gateway every time, never a session, the companion never pinned). Open: a Swift run of the authenticator negative set over the real library (the Swift driver tests use a stand-in engine), truncation and replay through the LK1 path |

## Decision direction (revision 3, 2026-12-04)

**Recommendation: candidate A (`snow`), locked to ≥ 0.10.2.** Reasoning:

- It satisfies spec §11 (maintained, reviewed, authenticated KE + record protection; mutual
  auth; forward secrecy; QR bootstrap) from a **single audited core**, with standard Noise
  patterns (`XKpsk3` first pairing, `KK` reconnect) — no custom handshake.
- The QR one-time PSK binds naturally into the Noise prologue/PSK. This is the exact mechanism
  our pairing needs.
- **Candidate B is held open but not recommended**: the external-PSK path it would use to bind
  the QR secret is not dependably available under TLS 1.3 (Conscrypt exposes no external-PSK
  hook; Apple's Network.framework PSK is reported as TLS 1.2 only). The cert-pinned 1.3
  alternative needs an extra QR-binding step that drifts toward custom crypto, which the spec
  forbids.

**What this decision does NOT do yet:**

- It does **not** add any Rust/NDK/UniFFI/JNA dependency to the tree now. Per the standing rule
  (don't expand frameworks while fundamental mobile feasibility is unresolved), the FFI core,
  the Android `.so`/iOS xcframework packaging, key-storage integration and the Kotlin↔Swift
  interop + negative tests (checklist items 3–7) are done in a bounded spike **after B03**
  proves the BLE link carries LF1 records.
- It does **not** mark the ADR ACCEPTED. Items 3–7 and the direct read of the Trail of Bits
  report remain before acceptance, and the owner may still choose B.

**Spike started (2026-12-04, after B03 proved the GATT link on the phones, TEST_RESULTS #66–#89):**
`packages/secure-session` is a thin Rust wrapper over `snow` =0.10.3 (`scripts/test-secure-session.sh`).
Since then: UniFFI 0.33.0 bindings for Kotlin (JNA) and Swift (#91–#93), the Android `.so` and the iOS
xcframework built on the Mac (#93, #95), and the LK1 AUTHENTICATE phase over Noise in both apps
(`NoiseLinkAuthenticator`, LINK.md 5.2; #94, #95), run on the phones with **debug fixture keys** (#96, #98, #101; run 3 passed all six cases). The
product's pairing (QR, single-use PSK, item 3) and key storage (item 6) do not exist yet, so the device run is
evidence for the library, the bindings and the LK1 integration only, **not G1 evidence**, and this ADR stays
PROPOSED.

**Owner awareness (not blocking):** the recommendation is A. Say so if you disagree; otherwise
work proceeds on A when the crypto spike begins after B03.

## Licences (to record in THIRD_PARTY_NOTICES when a dependency is added)
- snow: Apache-2.0/MIT.
- UniFFI: MPL-2.0.
- JNA: LGPL-2.1/Apache-2.0.

Platform TLS libraries ship with the OS.

## Costs and risks of candidate A
- CI needs the Rust toolchain, the NDK and cargo-ndk.
- iOS needs a macOS/Xcode CI to build the xcframework.
- UniFFI is pre-1.0 and its API changes.
- Android needs a JNA dependency.
- Two FFI surfaces must be maintained.

## Amendment 2026-12-06: item 3, refusals and a gateway that lost its pin (PROPOSED)

- **Status:** PROPOSED (coordinator, 2026-12-06; branch `ws-r/refusal`). Implemented so far: steps 2, 3, 5 and 6 of
  the implementation sequence below, all host-tested only: step 2 locks today's refusal contract before READY with
  tests and LINK.md text, with no behaviour change; step 3 adds the unanswered-handshake count in both drivers, with no
  UI; step 5 adds the gateway's bounded drain (at most 250 ms) before it drops a central; step 6 lets the gateway's own
  Pair, and nothing else, end its idle pause early. Steps 4 and 7 are built only on the held branch
  `ws-r/refusal-owner` and not merged until the owner answers (DECISIONS D20 (2) to (4)): step 4 adds the iPhone's
  not-answered hint (its gate and bookkeeping host-tested only, the app's wiring not built on the Mac yet, the wording
  a proposal); step 7 adds the authenticated Revoke on Unpair (the flows, the drivers, `PeerRevokeGate` and the
  gateway app's routing of the Revoke host-tested only, the iPhone app's wiring not built on the Mac yet, device check
  D9 not run). Nothing of it is built into an app or measured on a phone. What is later built under it stays
  host-tested only until the device checks below run with the owner.
  Decisions 1, 2, 3 and 5 change no wire format. Decision 4, and the reading of REPAIR_REQUIRED in decision 3, need
  the owner's acceptance of the PROPOSED amendments to ADR-0007 decisions 8 and 10 (DECISIONS D20). The accepted
  text above is unchanged.
- **Problem.** When the gateway no longer holds the iPhone's key (its app reinstalled, unpaired while the iPhone was
  away, or paired with another iPhone), the companion's KK message 1 fails there. Today the gateway sends nothing
  (`LinkDriver.sendCloseIfOpen` needs a session) and drops the central (`cancelConnection` plus the GATT service
  re-registration of ab6f0c7). The companion sees a lost link in AUTHENTICATING or its 15 s authenticate timeout,
  both transient, and reconnects for as long as it runs: about 225 connections and handshakes an hour in the review
  model of LINK.md 5.1, bounded only by the gateway's idle pause (at most 16 s). Nothing tells the user. This is
  item 3's open "fallback from RECONNECT to PAIRING" and "refusal signal (R23)", and the "another key or pairing"
  part of EV-B04-BG-2 F7 (LINK.md 5.1, then "Not covered (open)", now "Unanswered handshakes and the not-answered
  hint").

### Decisions (PROPOSED)
1. **No refusal signal on the wire.** No new unauthenticated record of any kind: no LF1 record type, channel, flag or
   version nibble; no Noise mode byte, prologue or pattern change; no discovery-info key; no new envelope field or
   `ErrorCode` value. The protocol stays 1.1, and the LF1, EV1 and NV1 vectors stay byte-identical. On every
   definitive failure before a session exists (AUTHENTICATING) the gateway sends no record in answer (no refusal, no
   reason, no Close: `sendCloseIfOpen` needs a session) and drops the central in the same driver turn. Every refusal
   of the companion's message 1 (no pin, other keys, no pairing window, an unknown mode, an unexpected first record
   or channel) gives the same records and BLE events: no record after message 1, then a disconnect request and a
   service change. Their timing may differ by cause, an open residual (below, "Also recorded"). The companion
   treats that drop only as a lost link (on iOS `didModifyServices` becomes `linkLost`), never as
   authenticated and never as a rejection. Where an authenticated session exists (NEGOTIATING: an NV1 rejection, or
   a protocol failure such as a Revoke or another body before READY), the sealed Close(PROTOCOL_ERROR) stays as
   today, and the companion handles it as today: Failed(NEGOTIATE), a rejection counted by the rejection back-off
   (LINK.md 5.1). Reasons for sending nothing before a session:
   - an unauthenticated notice can be forged and replayed by anyone in range;
   - it turns an ambiguous drop into a positive "refused" for a prober, and split codes (for example "try later"
     against "refused") would leak whether the gateway holds a pin or has an open window, because its keyring checks
     the pin or the window first (`GatewayNoiseKeyring.newHandshake`);
   - a notice would end AUTHENTICATING no sooner than the service change does where iOS delivers it (expected from
     the READY case, TEST_RESULTS #140; not yet measured in AUTHENTICATING). Where iOS delivers neither the service
     change nor a disconnect, the 15 s authenticate timeout still bounds AUTHENTICATING, as today.

   LINK.md will state this as a contract, with the rules any future notice must follow: one merged code; recognised
   by an exact length shorter than any handshake or transport message; fed into the hint of decision 3, never into
   trust.
2. **No automatic fallback from RECONNECT to PAIRING.** Pairing stays QR only (ADR-0007 revision 2, D19 item 1): a
   PAIRING needs the fresh PSK of a QR the gateway shows on its own screen while a window is open. The companion keeps
   no scanned payload beyond 120 s, never reuses one after it expired or was consumed (it holds a payload at most
   120 s, for every PAIRING attempt within that time, and erases its PSK at key confirmation: PAIRING.md section 4) and
   never moves from KK to XKpsk3 by itself. On no
   unauthenticated signal (a drop, a service change, a timeout, a record before authentication, discovery info,
   scan reports, or the hint of decision 3) does it unpin, delete or rewrite a Keychain item or change its
   protection, change the pairing state, start, offer or schedule a PAIRING, persist anything, post a notification
   or alert, or send anything extra. This design adds no pacing, no pass-over and no timeout driven by an
   unauthenticated signal: the unanswered count and the hint of decision 3 never change a timeout or the pacing and
   never stop or slow the stored pairing's search. The paces that exist today stay as they are, and unauthenticated
   events do drive them:
   - the reconnect back-off after a lost link or a timeout (transient, RECONNECTING);
   - the rejection back-off (LINK.md 5.1, EV-B04-BG-2 F7): a handshake that fails on a record from the peer
     (Failed(AUTHENTICATE)) delays the next connect by 2 s doubling to 300 s, and from that peer's 12th such failure
     in a row the peer is passed over for 300 s while the scan goes on. A stray responder, or a device posing as the
     gateway, that answers message 1 with a record failing the handshake is paced that way (a malformed LF1 unit
     drops the link instead: transient); neither is counted as unanswered;
   - on the gateway, the idle pause after failed handshakes (500 ms doubling to 16 s, reset at READY), which a
     hostile central can stretch: an open R23 residual, unchanged here.

   A person recovers: Unpair on the iPhone (with its existing confirmation), then scan the gateway's new QR.
3. **A local hint after unanswered handshakes.** Both drivers, in the central role only, count in memory the
   handshakes left unanswered since the last authenticated READY: the link ended, by the transport's loss or by the
   authenticate timeout, after this side's first handshake record was sent and before any record from the peer.
   Nothing else counts: not an LF1 error from the peer, a local close, NEGOTIATING, a loss before the first record, or
   this side's own missing keys. The count is never a rejection, never passes a peer over, never paces anything and is
   never persisted. Only an authenticated READY clears it. A new driver starts at zero: Stop/Start, an Unpair (its
   CLOSE_SESSION stops the session), or a pairing scanned while the session runs with another keyring
   (`LinkSessionModel.pair(with:)` stops it). A pairing scanned while the session already runs with that pairing's
   keyring keeps the driver and its count (`resetRejectionBackoff("new pairing")` does not clear it); that pairing's
   authenticated READY, which is also where it becomes PAIRED, clears the count before the hint could show. When at
   least `after_in_a_row` = 6 are counted and the first is at least `min_span_ms` = 120 000 ms old (a new
   `link.unanswered_hint` in constants.json: local UI policy, never on the air), the iPhone shows one conditional
   footnote under "Paired". It shows only while PAIRED and only for the stored pairing's own session. It says that the
   Android phone, or a device posing as it, has not answered, that nothing was changed, and that only if the Android
   phone was unpaired, reset or reinstalled should the user Unpair here and scan its new QR (wording for the owner).
   The state label stays "Paired" and the hint gates nothing. REPAIR_REQUIRED stays for local key loss only (ADR-0007
   decision 8 amendment, PROPOSED). Anyone in range can raise the hint, by posing as the gateway or by jamming after
   message 1. That is accepted as a residual for the owner: a nudge towards an unneeded Unpair, whose cost is a QR
   re-pair and the iPhone's synced data. The conditional wording, the 6-in-120 s threshold and the existing Unpair
   confirmation limit it.
4. **An authenticated Revoke for a planned unpair** (needs the owner: ADR-0007 decision 10 amendment). Unpair on a
   phone that is PAIRED while its link is READY or DEGRADED in an authenticated session first sends the existing EV1
   body Revoke (field 25, defined since 1.0) sealed in that session, then the existing Close; in any other state it
   sends nothing extra. A companion acts on Revoke only in READY or DEGRADED of an authenticated session of its stored
   pairing: it forgets its pin and stops reconnecting, and keeps the gateway's data held on the iPhone unless the
   owner decides otherwise. A Revoke before READY stays a protocol failure. The gateway only logs a Revoke from the
   iPhone and changes no trust (a follow-up). An unpair while the iPhone is away still relies on decision 3. A
   recorded Revoke cannot be replayed: the Noise nonce refuses it within its session, and it does not open under
   another session's keys. Residual: a stolen or compromised paired gateway can end the iPhone's pairing, a link-level
   denial of service only (no data deleted, nothing unlocked, no pairing started); it could already stop serving the
   iPhone by staying silent.
5. **Gateway changes with no wire change.**
   - Before it drops a central, the gateway waits at most 250 ms for the units it already handed to the transport for
     that central, queued or in flight, to be sent, so that they leave before the service change: normally sealed
     records such as Close or Revoke. The transport cannot tell those from handshake units, so a handshake message
     still queued or in flight is drained too (PAIRING message 2 when a central wrote message 3 before all of message 2
     had left; step 5 below). With nothing queued or in flight, the case of every refused message 1 and normally of a
     refused message 3, it drops at once. After a failure in NEGOTIATING its Close(PROTOCOL_ERROR) may still be queued
     or in flight, and the drop waits for it (at most 250 ms).
   - The idle pause (500 ms doubling to 16 s, no jitter, reset at READY) still ends at its own timer, and it now also
     ends early when the gateway's own UI opens a pairing window (`resumeDiscoveryNow`, called only from that UI). No
     peer event, other timer or transport callback ends it early.
   - Discovery info stays as it is: no "paired" key, which would tell anyone in range whether a pairing exists.
   - A refused RECONNECT still never counts against the pairing window; failed PAIRINGs still do.

**Recorded with it, not changed (item 7, R23).** A replayed, recorded KK message 1 completes the gateway's KK
responder. Nothing opens, because the replayer has no keys. If the replayer then sends nothing, the gateway holds
NEGOTIATING until the 5 s negotiate timeout and goes to RECONNECTING with its jittered reconnect back-off, not to its
idle pause (an earlier reading said the idle pause). Any further record it replays or forges fails to open: a
definitive NEGOTIATE failure, so the gateway sends the sealed Close(PROTOCOL_ERROR), drops the central and starts its
idle pause. This is pre-existing; host tests pin the responder part and the silent case, and it stays open on the
phones.

**Also recorded, not changed (R23): the refusal drop's timing may differ by cause.** With a pin (RECONNECT) or an open
pairing window (PAIRING) the gateway reads its sealed stored private key (a file read and an Android Keystore AES-GCM
decrypt, StrongBox when the phone has it: `GatewayNoiseKeyring.newHandshake` → `TrustStore.localPrivateKey` →
`KeystoreSealer.open`) before the handshake fails; with no pin or no window it fails before that. A prober in range
that times the drop after its message 1 may therefore learn whether the gateway is paired or has an open window. Not
measured (device check D13). Equalising it, for example by reading the stored key on every refusal path, would be a
behaviour change, for a later step with the owner. Decision 1 claims the same records and BLE events for every cause,
not the same timing.

### Rejected
- A pre-authentication refusal record (any new unauthenticated wire record): forgeable, replayable, a positive answer
  for a prober, no faster than the service change where iOS delivers it, and counted as a rejection by older
  companions. Kept as a possible follow-up only if device check D1 shows that iOS does not leave AUTHENTICATING on the
  gateway's service change, or the battery run shows that about 225 attempts an hour matter; then under the rules of
  decision 1.
- Split refusal codes, counting an unanswered handshake as a rejection, or pacing the companion on that count: each
  leaks pairing state or lets anyone in range slow recovery to a healthy gateway.
- Lowering the gateway's 16 s idle-pause cap: it weakens the gateway's only rate limit against hostile centrals.
- Re-pairing in place without Unpair, or dropping "already paired: unpair first": it amends ADR-0007 revision 2 and
  lets a nearby attacker cue the owner into showing a QR.
- A hint after fewer failures with no time span, or with a primary "pair again" button: easy to raise and it drives a
  pairing action.
- A count of refused RECONNECTs on the gateway's QR screen: an unauthenticated, forgeable number (deferred).
- Handling a remote Revoke through the local Unpair path, which deletes the iPhone's copy of the gateway's data: a
  remote message would delete data without a tap.
- The gateway forgetting its pin on the iPhone's Revoke: a trust change from a remote message, not needed here
  (deferred).

### Owner decisions needed (DECISIONS D20)
1. ADR-0007 decision 8 amendment: REPAIR_REQUIRED for local key loss only; a remote refusal gives a non-persistent
   hint while PAIRED.
2. ADR-0007 decision 10 amendment: Unpair while READY or DEGRADED in an authenticated session sends the
   authenticated Revoke first; the receiving companion forgets its pin and stops reconnecting.
3. The iPhone's copy of the gateway's data after a remote Revoke: kept until the user deletes it or a new pairing
   commits (recommended), or cleared at once as a local Unpair does.
4. The wording in English and Persian of the hint (including its "since": a time on the day the iPhone first saw an
   unanswered handshake, a date and time on any later day) and of the removed-by-gateway text shown after a remote
   Revoke (step 7), and the residual that anyone in range can raise the hint.
5. About 225 connection attempts an hour against a gateway that lost its pin, bounded by the gateway's idle pause and
   with the battery cost unmeasured, until the battery run, instead of companion pacing or a wire notice now.
6. The refusal drop's timing residual ("Also recorded" above): a prober in range may tell from the drop's timing after
   its message 1 whether the gateway is paired or has an open window (not measured, device check D13); whether to
   equalise it later, a behaviour change, or accept it.

### Implementation sequence (branch `ws-r/refusal`)
1. This record (docs only).
2. Lock today's refusal contract before READY with tests, no behaviour change (LINK.md 5.2 and 6): no record before a
   session exists, the sealed Close(PROTOCOL_ERROR) where one exists (NEGOTIATING). Done, host-tested only, no
   behaviour change (LINK.md 5.2 "Failure", section 6 "the refusal drop" and the replayed KK message 1; the doc comment
   on `GattServerTransport.disconnectCentral`). Tests: `everyPreReadyRefusalLooksTheSameOnTheWire` (the causes it runs:
   LINK.md 5.2 "Failure"; a message 1 with a payload and the two refusals at PAIRING message 3 added with the review
   fixes), and `silentPeerTimesOutIntoReconnect` and `aWrongPskIsSeenOnlyByTheGatewaySoTheCompanionNeverPinsAndPairsAgain`
   extended (Kotlin and Swift); `aRefusedReconnectSendsNothing` and
   `aReplayedReconnectMessage1CompletesTheResponderButNothingOpens` (`NoiseLinkAuthenticatorTest`, real library);
   `aRefusedReconnectDoesNotCountAgainstTheWindow` extended (`PairingKeyringTest`);
   `aDroppedCentralSeesTheServiceChangeAtOnce` and, added with the review fixes,
   `aRefusedHandshakeDropsTheCentralThroughTheSession` (`GattServerTransportAdapterPowerTest`: the drop through
   `GatewayLinkSession`'s port, over a keyring stub with no keys). Mutations KB21, KB36, KP39/SP50,
   KP40/SP51, KP57/SP72, K52 and K53, with the new `secure_suite` of `scripts/mutation-smoke.sh` (needs cargo). The Close in
   NEGOTIATING is today's code, not re-tested by this step: only the earlier
   `incompatibleMajorIsClosedWithProtocolError` and `readyBeforeHelloIsAProtocolFailure` check it, on the development
   path without a sealed session.
3. Unanswered-handshake counting in both drivers, no UI (constants first, then LINK.md, Kotlin and Swift). Done,
   host-tested only (LINK.md 5.1 "Unanswered handshakes and the not-answered hint"; mutations KP41–KP50, SP52–SP61,
   and KP58/SP73 from the review fixes: the due line logged again for a run after the reset).
4. The iPhone's hint (a pure gate in `SimCompanionProtocol`, the app's footnote and strings). Built on branch
   `ws-r/refusal-owner` and held there: not merged until the owner accepts its wording and the residual that anyone
   in range can raise it (owner decision 4 above, DECISIONS D20 question 4). The gate and the app's bookkeeping are
   host-tested only (`UnansweredHint.shows`, `UnansweredHint.Tracker`, `UnansweredHint.Shown.sinceNeedsDate`;
   `UnansweredHintTests`, mutations SP62, SP70, SP71). The app's wiring (`LinkSessionModel.notAnsweredHint`,
   refreshed after each driver status, when the app comes to the front and at Stop; the footnote in `LinkSessionView`
   above the unchanged Unpair, whose "since" is a time on its first day and a date and time on any later day; the
   lines `LK1 hint shown (K unanswered handshakes)` and `LK1 hint cleared`) is not built on the Mac yet and has not
   run on the phones (device checks D1–D5, D8). The English and Persian strings carry the proposed text, marked as
   awaiting the owner's wording.
5. The gateway's bounded drain before it drops a central. Done, host-tested only (`GattServerTransport`,
   `DRAIN_BEFORE_DISCONNECT_MS` = 250, not a wire value; LINK.md section 6 "The bounded drain before the drop"). The
   transport cannot tell an authenticated unit from a handshake unit, so it waits for whatever the gateway already
   queued (item 5 above names Close and Revoke; a unit of a sent handshake message can be one too: a central that
   writes PAIRING message 3 without waiting for message 2 can make that refusal wait for message 2's units, at most
   250 ms, which tells it nothing message 2 did not). It also ends at once with the drop when a notification fails or
   when the central turns notifications off (added with the review fixes), and with no drop
   at the central's disconnect, at Bluetooth off and at Stop; a drop asked after a unit was lost does not wait (a
   notification failed or was refused, or the transport could not queue a unit: the drop `GatewayLinkSession` asks
   for after `LK1 send failed`, with the connection still attached). Tests in `GattServerTransportAdapterPowerTest`:
   `disconnectWaitsForQueuedNotificationsAtMost250Ms`, `aDropWaitsForTheOneUnitInFlight`,
   `disconnectWithAnEmptyQueueIsImmediate`,
   `aDrainEndsAtTheCentralsDisconnect`, `aDrainEndsAtANotificationFailure`,
   `aDrainEndsWhenTheCentralTurnsNotificationsOff`,
   `aDropAskedAtANotificationFailureIsImmediate`, `aDropAskedAfterAUnitCouldNotBeQueuedIsImmediate`,
   `closeDuringADrainCancelsIt`, `adapterOffDuringADrainEndsItWithNoServiceChange`; mutations KB22–KB31 and KB35
   (KB21's target still occurs once).
6. The idle pause ended early only from the gateway's own UI. Done, host-tested only (LINK.md 5.1 "Idle restart",
   "Ending the pause from the gateway's own UI"). `LinkDriver.resumeDiscoveryNow(why)` in Kotlin and Swift: in a
   pending pause it cancels the pause, resets the failure count, logs `idle pause ended (<why>) after n failure(s) in a
   row` and starts discovery; anywhere else it does nothing, the count included. The only caller is the gateway's Pair
   once its window is open (`MainActivity.beginPairing` → `GatewayPairing.begin`'s callback, which runs only when the
   window opened → `LinkTestController.resumeDiscoveryNow` → `GatewayLinkSession.resumeDiscoveryNow`); no peer event,
   timer or transport callback reaches it. Tests: `theGatewayEndsItsIdlePauseWhenAPairingWindowOpens`,
   `resumeDiscoveryNowOutsideAPauseDoesNothing`, `aPeerCannotEndTheIdlePause` (Kotlin and Swift);
   `onlyTheGatewaysOwnUiEndsTheSessionsIdlePauseEarly` (`GattServerTransportAdapterPowerTest`, through the test's copy
   of the controller's listener) and, added with the review fixes,
   `onlyTheControllersResumeEndsTheRunningSessionsIdlePause` (the real `LinkTestController`: its listener and its
   `resumeDiscoveryNow`); also added with the review fixes, the Pair itself over the app's `KeystoreSealer` with a
   test-only in-memory stand-in for the Keystore provider (`FakeAndroidKeyStore`) and a synthetic stored record:
   `GatewayPairingBeginTest` (`GatewayPairing.begin` runs its callback once the window opened, never when the flow
   ignores Begin) and `MainActivityPairTest` (`MainActivity`'s Pair, through the `sc_pairing_open` extra, ends the
   running session's pause once the window is open, and a Pair the flow ignores does not). The Pair button's own wiring
   to `beginPairing` is not host-tested. Mutations KP51/SP63, KP52/SP64, KP56/SP69, KB32–KB34, KB37–KB43. Not run on
   the phones (device check D14:
   Pair tapped while a running session's pause is pending, after the gateway's Unpair with the iPhone away; the first
   Pair after a reinstall, D6, starts a new session with no pause, so it does not reach this code).
7. The authenticated Revoke on Unpair: merged only after the owner accepts owner decisions 2 and 3 of "Owner decisions
   needed" above (DECISIONS D20 (2) and (3): the ADR-0007 decision 10 amendment, and the iPhone's copy of the
   gateway's data after a remote Revoke), not decisions 2 and 3 of "Decisions (PROPOSED)". Implemented on the held
   branch `ws-r/refusal-owner` only, not merged (ADR-0007 decision 10 amendment, PROPOSED; host-tested only).
   PairingFlow (Kotlin, Swift): PAIRED + Unpair → REVOKED [`SEND_REVOKE`, `FORGET_PEER`, `CLOSE_SESSION`],
   REPAIR_REQUIRED + Unpair sends no Revoke, `PeerRevoked` only from PAIRED → REVOKED [`FORGET_PEER`,
   `CLOSE_SESSION`], never `CLEAR_TRUST`. `LinkDriver.sendRevokeIfOpen()` sends Revoke sealed only in READY or
   DEGRADED of an authenticated session, before the Close the caller queues next; a received Revoke reaches the app
   (`onPeerRevoked` / `linkPeerRevoked`) only over an authenticated session and changes no link state by itself;
   before READY it stays a protocol failure. Both apps send it only on the stored pairing's own session; the gateway
   only logs an iPhone's Revoke; the iPhone acts on the gateway's only through `PeerRevokeGate` (authenticated,
   PAIRED, the stored pairing's session): pin forgotten, session stopped, data kept (never `phone.clear()` from a
   remote message), a footnote under "Unpaired" (wording PROPOSED). No delete-data button: that is owner
   decision 3 above. Tests: `pairedUnpairSendsRevokeFirst`, `repairRequiredUnpairSendsNoRevoke`,
   `peerRevokedFromPairedForgetsThePeerAndClosesTheSession`, `peerRevokedIsRefusedOutsidePaired`,
   `eventsThatDoNotApplyChangeNothing` (totality); `revokeIsSentOnlyInReadyOfAnAuthenticatedSession`,
   `revokeGoesOutBeforeTheCloseThatFollowsIt`, `aRevokeIsReportedOnlyForAnAuthenticatedSession`,
   `aRevokeBeforeReadyIsAProtocolFailure`, `aReportedRevokeChangesNoLinkStateByItself` (Kotlin and Swift);
   `PeerRevokeGateTests`; the gateway app's half through the real `GatewayPairing` and `LinkTestController` over the
   test-only Keystore stand-in (`LinkTestControllerRevokeTest`: Unpair while PAIRED hands the Revoke to the stored
   pairing's session ahead of the close, never to a session on debug fixture keys; no session there reaches READY).
   Mutations K54/S59, K55/S60, K56/S61, KP53–KP55/SP65–SP67, SP68, KB44–KB46. The run reports' reading of the new
   lines has self-tests over synthetic lines: `lk1-qronly-report.py --self-test` (R8 on the Revoke path and the older
   path, R2's own Unpair with and without `SEND_REVOKE`; mutations PQ1–PQ4) and `lk1-ios-reinstall-report.py
   --self-test` (J1/J5; PJ1). Not host-tested: the gateway's Unpair button up to `GatewayPairing.unpair`, and the
   iPhone's wiring (not built on Linux); device checks D9 and D12 not run.
8. Close-out: RISKS R23, THREAT_MODEL, TEST_PLAN, TRACEABILITY, test results.

Merge note for steps 4 and 7 (held on `ws-r/refusal-owner`): their branch and hold status is written only here (the
amendment line at the top of this ADR, checklist item 3, this amendment's Status, steps 4 and 7), in BACKLOG rows 4
and 7, in DECISIONS D20, in ADR-0007 (its header, decision 10's amendment note and the amendment's Status) and in
PRIVACY_DATA_MAP "After the gateway's Revoke". The merge of a step rewrites those as merged, in the
merge itself. The contracts (LINK.md, PAIRING.md, ENVELOPE.md) and the code comments carry no branch status: they
describe the behaviour, marked PROPOSED and awaiting the owner, and change only with the owner's decision, like every
PROPOSED text.

Device checks, none run yet (with the owner): the gateway's drop seen by the iPhone in AUTHENTICATING and its latency
(D1); time to the hint in front and in the background (D2); recovery by Unpair and a new QR (D3); no false hint over an
hour of normal use and at the edge of range (D4, D5); a gateway reinstall (D6); a wrong-PSK PAIRING ending on the
service change (D7); a synthetic silent peripheral raising the hint with nothing else changed (D8); an unpair while
READY delivering Revoke (D9); the drain's timing (D10); a replayed KK message 1 (D11); the report scripts reading the
new log lines (D12); the drop's timing after a refused message 1 with and without a pin, and with and without an open
pairing window (D13); the gateway's Pair ending a running session's pending idle pause (D14: the gateway's Unpair
with the iPhone away, its refused handshakes until a 16 s pause, Pair within it; LINK.md 5.1 "Idle restart"). D6
does not check step 6: on its first Pair no session runs yet, so Pair starts one, with no pause to end.
