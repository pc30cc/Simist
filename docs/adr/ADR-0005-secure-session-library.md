# ADR-0005 — Secure session implementation (WP-B02)

Status: **PROPOSED — candidate under evaluation** (revision 2, 2026-12-03). Nothing is
chosen. `snow` + UniFFI is a **candidate**, not a decision. It becomes a decision only when
every item of the acceptance checklist below is answered with evidence, and the owner has
no objection. No session code exists yet. Reversibility: medium before first release, low after.

## Requirement (spec §11)
- A maintained, reviewed, authenticated key exchange and record protection.
- Available on Android (Kotlin, minSdk 33) and iOS (Swift, iOS 17).
- Interoperable, forward secret, mutually authenticated, bootstrapped from a QR code.
- No custom handshake.

## Options considered (research snapshot; sources SOURCES.md X06–X08, S30)

| Option | Shape | Review evidence found so far | Status |
|---|---|---|---|
| Rust `snow` via UniFFI | one Rust core, Kotlin (JNA) + Swift bindings | Trail of Bits audit (Jan 2024; **scope not yet read**). Advisories RUSTSEC-2024-0011 (fixed 0.9.5) and RUSTSEC-2026-0626 / GHSA-hxgq-9wwm-g797 (fixed 0.10.2 / 0.9.7). UniFFI is pre-1.0 (0.33.0) | **candidate A** |
| TLS 1.3 with mutual auth and pinned self-generated keys (platform TLS: Conscrypt/BoringSSL on Android, Network.framework/BoringSSL-based stacks on iOS) | platform libraries, no Rust | widely deployed and reviewed implementations. QR-secret binding, BLE handshake size and certificate handling are extra design work. TLS 1.3 PSK availability on both platforms **not verified** | **candidate B** (kept open) |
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
| 1 | Exact versions and dependency locks | `Cargo.lock` (or platform equivalents) committed; cargo-deny/RustSec (or equivalent advisory scan) in CI; versions recorded in toolchain-lock | OPEN |
| 2 | Audit scope and advisories | audit report read; which versions, modules and patterns it covered; all advisories for the locked versions reviewed with disposition | OPEN |
| 3 | Authenticated handshake and peer verification | chosen patterns justified against the threat model (THREAT_MODEL T1–T4); QR binding, PSK single use and expiry, pinned-key storage, unpair/rotation, and the behaviour on every handshake error (discard state, no retry with the same state) | OPEN |
| 4 | Android and iOS build and packaging | reproducible builds for arm64-v8a (+ x86_64 for emulators) and an iOS xcframework (device + simulator); 16 KB page-size compatibility; APK and IPA size impact measured; Xcode version from toolchain-lock | OPEN |
| 5 | FFI lifetime, errors and concurrency | object ownership and destruction across Kotlin/Swift; explicit zeroization where supported; error mapping without panics crossing the FFI; thread-safety contract (one session object per connection, no shared mutable state); tests for use-after-close | OPEN |
| 6 | Key-storage integration | static key generated and kept in Android Keystore-protected storage and the iOS Keychain (accessibility class decided); export and backup policy; behaviour after reinstall and after restore | OPEN |
| 7 | Interoperability and negative tests | published Noise test vectors (e.g. cacophony) replayed **through the Kotlin and Swift bindings**; live Kotlin↔Swift handshakes; negative tests: wrong PSK, wrong pinned key, bit flips at every offset, truncation, replayed message 1, retry after error, old key after unpair | OPEN |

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
