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
| 3 | Authenticated handshake and peer verification | chosen patterns justified against the threat model (THREAT_MODEL T1–T4); QR binding, PSK single use and expiry, pinned-key storage, unpair/rotation, and the behaviour on every handshake error (discard state, no retry with the same state) | **STARTED**: the wrapper fixes the patterns (`Noise_XKpsk3_25519_ChaChaPoly_SHA256` first pairing, `Noise_KK_25519_ChaChaPoly_SHA256` reconnect) and discards a handshake or session after any error (no retry with the same state; tested). **Key confirmation before pinning** (LINK.md 5.2, TEST_RESULTS #100): the XKpsk3 responder pins when message 3 opens; the initiator, which writes message 3 itself and so cannot tell whether the PSK was accepted, pins only when the gateway's first transport record opens. The phones showed why (EV-B02-LK1N-2 N5: after one wrong-PSK pairing the companion had pinned and only tried RECONNECT) and that the fix holds (EV-B02-LK1N-3 N5, TEST_RESULTS #101: six wrong-PSK attempts, all PAIRING, no `confirmed` line, no pin). **Pairing bootstrap PB1** (ADR-0007, PROPOSED; `packages/protocol/PAIRING.md`, TEST_RESULTS #102): the gateway shows the QR (74-byte payload: attempt id, gateway static key, PSK from the CSPRNG); the PSK is single use (consumed when message 3 opens), lives 120 s and dies after five failed PAIRINGs; the attempt id is bound into the PAIRING prologue; both phones derive a six-digit confirmation code from the handshake hash. Implemented in Kotlin and Swift with Python reference vectors and host tests over the real library; the phones' run with a fixture QR is TEST_RESULTS #103. The phones' run with a fixture QR after the code-timing fix (the code is shown only at READY, 250b3ec) passed all seven cases (TEST_RESULTS #105, EV-B02-PAIR-2). **Product pairing flow** (ADR-0007; development UI): the gateway shows the QR (`FLAG_SECURE` while shown), the iPhone scans it with the camera, both phones show the six-digit code and store the peer only when the user confirms it (`PairingFlow`, PAIRING.md section 8); unpair on both; the stored trust record survives app restarts (item 6). Exercised on the phones by `lk1-pairing-qa-run.sh` with the QR read from the gateway's screen and the code confirmed by a debug extra (#105, #106, #109, #110). Unpair and a rejected code end the session at once on the gateway (`closeSession`: Close(SHUTDOWN), session keys dropped; #106 found the gateway answering for 41 s after both, fixed in 3fb2653), and neither app offers a session without authentication once it has a pairing (742d3db); both held on the phones (#109 9/9, #110 10/10); a phone that never paired runs it only in a debug build with an opt-in (522d534, #112). **A person paired the phones** (TEST_RESULTS #114, EV-B02-PAIRHUMAN-1): the iPhone's camera read the gateway's QR, the person compared the code (the same on both phones) and confirmed it on both, both stored the peer, and after a restart both reconnected with KK from the stored trust; no debug switch, no QR text from the Mac. Open: threat-model justification (ADR-0007 states it; review before ACCEPTED), key rotation other than unpair and pair again, the companion's fallback from RECONNECT to PAIRING when the gateway lost its pin, a refusal signal (R23) |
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
