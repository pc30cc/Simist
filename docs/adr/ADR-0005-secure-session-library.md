# ADR-0005 — Secure session implementation (WP-B02)

Status: **PROPOSED — candidate under evaluation** (revision 3, 2026-12-04). Nothing is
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
| Rust `snow` via UniFFI | one Rust core, Kotlin (JNA) + Swift bindings | Trail of Bits audit (2024-01, ~4 engineer-weeks, crypto domain; client AgileBits/1Password): 10 findings (1 medium nonce-handling, 1 low, 8 informational) plus a DoS panic on an invalid PSK index; medium + 7 others remediated and re-validated. Advisories: RUSTSEC-2024-0011 / CVE-2024-58265 (stateful-transport nonce DoS, fixed 0.9.5) and RUSTSEC-2026-0626 / GHSA-hxgq-9wwm-g797 (medium 4.8: handshake error rollback does not restore CipherState → unauthenticated DoS + possible encrypted-public-key leak, fixed **≥ 0.10.2**, backport ^0.9.7). UniFFI is pre-1.0 (0.33.0). **Lock target: snow ≥ 0.10.2** | **candidate A (recommended)** |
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
| 1 | Exact versions and dependency locks | `Cargo.lock` (or platform equivalents) committed; cargo-deny/RustSec (or equivalent advisory scan) in CI; versions recorded in toolchain-lock | **PARTLY (spike, 2026-12-04)**: `packages/secure-session/Cargo.lock` committed with `snow = "=0.10.3"` (35 crates in the normal build); `cargo deny --locked check` passes (advisories with RustSec advisory-db commit `5cbfe494` of 2026-12-04, licences, bans, sources; `deny.toml`); toolchain-lock entry added. Still open: the check as a CI job, and the Android/iOS build locks (item 4). Note: rustsec.org and api.osv.dev are not reachable from the container, but the advisory database is fetched from GitHub (TEST_RESULTS #90) |
| 2 | Audit scope and advisories | audit report read; which versions, modules and patterns it covered; all advisories for the locked versions reviewed with disposition | **PARTLY**: audit scope and headline findings recorded (2024-01 Trail of Bits, ~4 engineer-weeks, crypto domain; 10 findings, remediated and re-validated — from the Trail of Bits library page and 1Password's write-up, secondary sources). Both known advisories reviewed with disposition (lock ≥ 0.10.2 clears both). Residual: the full Trail of Bits report text has not been read directly (its host was unreachable here); read it before ACCEPTED |
| 3 | Authenticated handshake and peer verification | chosen patterns justified against the threat model (THREAT_MODEL T1–T4); QR binding, PSK single use and expiry, pinned-key storage, unpair/rotation, and the behaviour on every handshake error (discard state, no retry with the same state) | **STARTED**: the wrapper fixes the patterns (`Noise_XKpsk3_25519_ChaChaPoly_SHA256` first pairing, `Noise_KK_25519_ChaChaPoly_SHA256` reconnect) and discards a handshake or session after any error (no retry with the same state; tested). Open: threat-model justification, which side shows the QR, PSK single use and expiry, prologue contents, pinned-key storage, unpair/rotation flow |
| 4 | Android and iOS build and packaging | reproducible builds for arm64-v8a (+ x86_64 for emulators) and an iOS xcframework (device + simulator); 16 KB page-size compatibility; APK and IPA size impact measured; Xcode version from toolchain-lock | OPEN |
| 5 | FFI lifetime, errors and concurrency | object ownership and destruction across Kotlin/Swift; explicit zeroization where supported; error mapping without panics crossing the FFI; thread-safety contract (one session object per connection, no shared mutable state); tests for use-after-close | OPEN |
| 6 | Key-storage integration | static key generated and kept in Android Keystore-protected storage and the iOS Keychain (accessibility class decided); export and backup policy; behaviour after reinstall and after restore | OPEN |
| 7 | Interoperability and negative tests | published Noise test vectors (e.g. cacophony) replayed **through the Kotlin and Swift bindings**; live Kotlin↔Swift handshakes; negative tests: wrong PSK, wrong pinned key, bit flips at every offset, truncation, replayed message 1, retry after error, old key after unpair | **PARTLY (Rust only)**: the two published cacophony vectors for our patterns replay byte-exactly **through the Rust wrapper**; live pairing + reconnect; wrong PSK, wrong pinned key (QR and after unpair), prologue mismatch, a bit flip at every bit of all three handshake messages (1 440 cases), truncation, replayed message 1, retry after error, out-of-order/replayed/short/tampered records (11 tests, mutation check 5/5; TEST_RESULTS #90). Open: the same **through the Kotlin and Swift bindings** and live Kotlin↔Swift handshakes |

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
`packages/secure-session` is a thin Rust wrapper over `snow` =0.10.3 with host tests only
(`scripts/test-secure-session.sh`). It is not linked into either app, no FFI exists yet, and this
ADR stays PROPOSED.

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
