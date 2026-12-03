# ADR-0005 — Secure session implementation (WP-B02)

Status: **PROPOSED** (2026-12-03) — not accepted until the acceptance checks below pass and
the owner has no objection. Reversibility: medium before first release, low after.

## Requirement (spec §11)
Maintained, reviewed authenticated key exchange + record protection available on Android
(Kotlin, minSdk 33) and iOS (Swift, iOS 17), demonstrably interoperable, forward secret,
mutually authenticated, QR-bootstrapped, no custom handshake.

## Research summary (sources: SOURCES.md X06–X08, S30)
| Option | Platforms | Review status | Verdict |
|--------|-----------|---------------|---------|
| Rust `snow` ≥ 0.10.3 via UniFFI 0.33 | one Rust core, Kotlin (JNA) + Swift bindings | Trail of Bits audit (Jan 2024); advisories RUSTSEC-2024-0011 and RUSTSEC-2026-0626 fixed in ≥ 0.10.2/0.9.7; runs cacophony vectors | **Preferred** |
| TLS 1.3 mutual auth, pinned self-signed certs (swift-nio-ssl/BoringSSL; Conscrypt SSLEngine) | both | very mature libraries | Fallback: larger BLE handshake, cert generation, QR-secret binding via exporter is extra design, no TLS 1.3 PSK on either side |
| Java/Swift native Noise libs (noise-java forks, noise-kotlin, swift-noise, torann) | split | unaudited; torann needs iOS 18 | Rejected for now |
| flynn/noise + gomobile | both | gomobile experimental; 4.5× size | Rejected |
| HPKE (CryptoKit/Tink), libsodium kx+secretstream | both | building blocks | Rejected: would require our own protocol |
| ukey2, libsignal, vodozemac | — | Swift missing / AGPL / async messaging | Rejected |

## Proposed decision
- Library: `snow` (pin ≥ 0.10.3, cargo-deny + RustSec in CI) wrapped by a minimal UniFFI
  interface; same Rust crate compiled for Android ABIs and an iOS xcframework.
- First pairing: `Noise_XKpsk3_25519_ChaChaPoly_SHA256`. The QR shown on the gateway carries
  the gateway static public key, a 32-byte one-time PSK, expiry and a nonce; prologue binds
  protocol version, transport and QR nonce. PSK destroyed after one success or expiry.
- Reconnect: `Noise_KK_25519_ChaChaPoly_SHA256` (or `IK` if the responder must choose among
  several pinned peers). No sensitive payload in handshake message 1; discard handshake
  state on any error (RUSTSEC-2026-0626 lesson); tear down session on any decrypt failure.
- Noise transport messages (≤ 65 535 B) become LF1 records.

## Acceptance checks before ACCEPTED
1. Replay cacophony/snow vectors for the chosen patterns **through the Kotlin and Swift
   bindings**, byte-for-byte (fixed-ephemeral hook only in a test-only crate feature).
2. Live cross-language handshakes Kotlin↔Swift↔Rust in CI (macOS runner for Swift-on-Apple).
3. Negative tests: wrong PSK, wrong pinned key, bit flips at every offset, truncation,
   replayed message 1, retry after error, old key after unpair.
4. Android 16 KB page-size compatibility and APK size impact measured (≈ 0.45 MB/ABI on
   x86_64 measured by the research agent — re-measure for arm64).
5. License review: snow Apache-2.0/MIT, UniFFI MPL-2.0, JNA (LGPL-2.1/Apache-2.0 dual) —
   record obligations in THIRD_PARTY_NOTICES.

## Costs / risks
Rust toolchain + NDK + cargo-ndk on Android CI, Xcode/xcframework on macOS CI; UniFFI
pre-1.0 churn; JNA dependency on Android.
