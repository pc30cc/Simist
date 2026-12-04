# Threat model (spec §23; MASVS mapping pending — S33 not yet read)

Status: DOCUMENTED (initial). No control below is verified on a device. The pairing and
record-protection controls depend on ADR-0005 (PROPOSED).

## Assets
Communication content (SMS bodies, numbers, call metadata, call audio), pairing keys and
peer identities, command intents (send SMS, place/answer/end call), entitlement tokens
(Phase F), diagnostics bundles.

## Trust boundaries
```
[iPhone companion app] --(BLE / later local IP; LF1 frames, Noise records)--> [Android gateway app]
        |                                                                         |
   iOS keychain / app sandbox                                     Android Keystore / app sandbox
                                                                  Telephony / Telecom / SMS OS APIs
(no cloud relay of content — spec §03 exclusion; backend only for commerce in Phase F)
```
- TB1 radio link: anyone nearby can observe/inject BLE traffic → treat as hostile.
- TB2 authenticated peer: a paired peer may still be malicious or stolen.
- TB3 OS APIs: Android telephony/SMS permissions are powerful; least privilege.
- TB4 local storage/backups on both phones.
- TB5 build/supply chain (Gradle, SwiftPM, Rust crates later).

## Threats → controls → tests
| # | Threat | Control (planned/implemented) | Test | State |
|---|--------|-------------------------------|------|-------|
| T1 | Unauthorized pairing / nearby impersonation | Explicit QR pairing with out-of-band secret (Noise psk), user confirmation, pairing rate limit. PB1 (ADR-0007, PAIRING.md): the gateway shows a QR with a fresh 32-byte PSK and an attempt id bound into the handshake prologue; the window is single use, 120 s, closed after five failed PAIRINGs; both phones show a six-digit confirmation code | QA-001, QA-002; PairingBootstrapTest, PairingKeyringTest (real library), driver tests; device run TEST_RESULTS #103 | IMPLEMENTED (host tests); UI (QR display, scan, code comparison) not built; PROPOSED (ADR-0005, ADR-0007) |
| T2 | Replay / downgrade | Noise transport nonces, version negotiation bound into handshake prologue; EV1 strictly increasing envelope sequence | QA-003 | record layer PROPOSED (ADR-0005); EV1 sequence rule AUTOMATED_TEST_VERIFIED (host) |
| T3 | Malformed frames / parser DoS | LF1 bounded framing: fixed header checks, 66 560 B record cap, 256 KiB reassembly budget, max 4 incomplete records, fail-closed | QA-004 | **IMPLEMENTED + AUTOMATED_TEST_VERIFIED** (host, both languages) for LF1 and EV1 envelope validation (ENVELOPE.md: size cap before parse, strict session/direction/channel binding, strictly increasing sequence, bounded strings/collections, stable-key charsets) |
| T4 | Malicious authenticated peer (command abuse) | Sensitive-command authorization at execution time; emergency/service-code guards; rate limits | QA-011, QA-032 | not started |
| T5 | Queued-command abuse after revocation | Journal checks pairing/role/permission at execution; revocation drops queue | QA-009, QA-020 | not started |
| T6 | SIM substitution | Opaque sim_ref bound to subscription; SIM change invalidates pending commands | QA-008 | contract only (`SimStatus.sim_ref`) |
| T7 | Sensitive data in logs/backups/exports | Allowlisted structured logs, `allowBackup=false`, previewable opt-in support bundle | QA-019, QA-021 | partial: `allowBackup=false` in manifest (unverified on device) |
| T8 | Stolen unlocked phone | Revocation from the other device; no perfect-protection promise | QA-020 | not started |
| T9 | Dependency compromise | Pinned versions, wrapper sha256, toolchain signature check, THIRD_PARTY_NOTICES | review | partial (pins + wrapper checksum + Swift GPG check done) |
| T10 | Malicious remote config | Signed compatibility data with last-known-good fallback | later | not started |
| T11 | Purchase-token replay / account takeover / admin compromise | Server verification, strong admin auth | QA-022..026 | Phase F (forbidden now) |
| T12 | Debug-lab privilege route (if ever authorized) | Isolated test flavor, never in store builds, documented attack surface | QA-030 | not started; needs D04 |

## Out of scope / not promised
Compromised, rooted or jailbroken devices; an attacker with the unlocked phone and the user's
passcode; OS-level telephony vulnerabilities.
