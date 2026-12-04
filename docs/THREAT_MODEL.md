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
| T1 | Unauthorized pairing / nearby impersonation | Explicit QR pairing with out-of-band secret (Noise psk), pairing rate limit. PB1 (ADR-0007, PAIRING.md): the gateway shows a QR with a fresh 32-byte PSK and an attempt id bound into the handshake prologue; the window is single use, 120 s, closed after five failed PAIRINGs. **Since ADR-0007 revision 2 (owner, D16) no person compares a code:** trust is stored only when the PAIRING session reached READY (key confirmation on both sides), and a message 3 that opens after the window closed (consumed by a concurrent PAIRING, expired, cancelled) is refused atomically and pins nothing; the 6-digit value is a logged handshake check only. **Residual risk accepted by the owner:** someone who sees or photographs the QR during its two minutes and is within Bluetooth range can pair before the user's iPhone (noticed afterwards: the user's iPhone fails with the QR used up), and a QR substituted on the Android screen pairs the iPhone with another device; revision 1's code comparison stopped both before storage (ADR-0007, "What revision 2 gives up"). The iPhone's stored trust is bound to its install by the app itself (install id file excluded from backups; PAIRING.md 8). The gateway's window is `FLAG_SECURE` while the QR is shown (a debug-only extra lifts it for the QA runs; case Q0 checks it) | QA-001, QA-002; PairingBootstrapTest, PairingKeyringTest (real library), TrustAndPairingFlowTest(s), driver tests; device runs TEST_RESULTS #103 (fixture QR; P5 defect, fixed), #105, #106, #109, #110 (the apps' own pairing UI, QR read from the gateway's screen; #106 found that the gateway's unpair and 'Codes differ' left the session answering, fixed in 3fb2653: Close(SHUTDOWN) and the session dropped at once; #108 found the unpaired iPhone offering an unauthenticated session, which the gateway refused, changed in 742d3db; #109 (9/9) and #110 (10/10) passed with both changes: Close at once, no Pong after it, a revoked iPhone starts no session, and Q0: FLAG_SECURE; since 522d534 a phone that never paired runs the development session without authentication only in a debug build with an explicit opt-in, #112: auth gate run U1–U4 4/4, QA run 5 10/10; #114: **a person scanned the QR with the camera and compared and confirmed the code on both phones**, EV-B02-PAIRHUMAN-1) | IMPLEMENTED (host tests; development pairing UI on both phones). Revision 1 (code compared): the automated runs auto-confirmed the code in debug builds and are not G1 evidence; the person-run pairing (#114) passed on debug builds. Revision 2 (no comparison, #116): host tests only, the device run with the owner is pending. Design ACCEPTED (D15/D16) |
| T2 | Replay / downgrade | Noise transport nonces, version negotiation bound into handshake prologue; EV1 strictly increasing envelope sequence | QA-003; replay probe (`LinkDriver.replayLastRecordForTest`, debug builds) | EV1 sequence rule AUTOMATED_TEST_VERIFIED (host). A replayed sealed record refused and the session dropped: AUTOMATED_TEST_VERIFIED on the host with a counter-checking test cipher (TR #131); **on the phones (TR #137 P3, real keys, the owner's pairing): refused** ("record failed authentication" 31 ms after the replay; nothing delivered twice). The session was dropped, but the iPhone noticed only 35.7 s later, by its silence timer; fixed in ab6f0c7 (the gateway re-registers its GATT service): **re-run on the phones (TR #140 P3): refused again, a new authenticated session 2.6 s later** |
| T3 | Malformed frames / parser DoS | LF1 bounded framing: fixed header checks, 66 560 B record cap, 256 KiB reassembly budget, max 4 incomplete records, fail-closed | QA-004 | **IMPLEMENTED + AUTOMATED_TEST_VERIFIED** (host, both languages) for LF1 and EV1 envelope validation (ENVELOPE.md: size cap before parse, strict session/direction/channel binding, strictly increasing sequence, bounded strings/collections, stable-key charsets) |
| T4 | Malicious authenticated peer (command abuse) | Sensitive-command authorization at execution time; emergency/service-code guards; rate limits | QA-011, QA-032 | not started |
| T5 | Queued-command abuse after revocation | Journal checks pairing/role/permission at execution; revocation drops queue | QA-009, QA-020 | not started |
| T6 | SIM substitution | Opaque sim_ref bound to subscription; SIM change invalidates pending commands | QA-008 | contract only (`SimStatus.sim_ref`) |
| T7 | Sensitive data in logs/backups/exports | Allowlisted structured logs, `allowBackup=false` plus data-extraction rules that exclude all app data from cloud backup and device transfer (Android 12+), previewable opt-in support bundle. Pairing keys: the gateway's trust record sealed with AES-256-GCM under a non-exportable Keystore key in the no-backup directory; the iPhone's in the Keychain with `AfterFirstUnlockThisDeviceOnly` (no backup or migration) and deleted on the first launch after a reinstall; PSKs, QR texts and keys never logged (device runs' leak checks) | QA-019, QA-021 | partial: `allowBackup=false` and the data-extraction rules in the manifest (packed in the APK, #109; backup behaviour unverified on device); trust storage IMPLEMENTED and exercised on the phones (TEST_RESULTS #105, #106, #109, #110); gateway on the phone (#113, EV-B02-KEYSTORE-1): no ALLOW_BACKUP in the installed package, record in `no_backup/`, removed by a reinstall, an old sealed record written back does not open (REPAIR_REQUIRED); not run: a real cloud backup or device transfer, the iPhone's reinstall check |
| T8 | Stolen unlocked phone | Revocation from the other device; no perfect-protection promise | QA-020 | not started |
| T9 | Dependency compromise | Pinned versions, wrapper sha256, toolchain signature check, THIRD_PARTY_NOTICES | review | partial (pins + wrapper checksum + Swift GPG check done) |
| T10 | Malicious remote config | Signed compatibility data with last-known-good fallback | later | not started |
| T11 | Purchase-token replay / account takeover / admin compromise | Server verification, strong admin auth | QA-022..026 | Phase F (forbidden now) |
| T12 | Debug-lab privilege route (if ever authorized) | Isolated test flavor, never in store builds, documented attack surface | QA-030 | not started; needs D04 |
| T13 | Another app on the gateway phone forges a system broadcast or launch (fake missed call; debug launch extras) | Exported components need a system-held permission of their sender: SMS_RECEIVED `BROADCAST_SMS`, InCallService `BIND_INCALL_SERVICE`, screening `BIND_SCREENING_SERVICE`, missed calls `MODIFY_PHONE_STATE` (Telecom runs as the system uid). The launcher activity's `sc_*` extras (link test, pairing window, unpair, fixture keys) act only in debug builds (`BuildConfig.DEBUG`, `LINK_TEST_ENABLED`); in a debug build any app on the gateway phone can send them, so debug builds are for development phones only | `TelephonyManifestTest` (Robolectric, merged manifest) | receivers AUTOMATED_TEST_VERIFIED (host); **open:** a test that a release build ignores every `sc_*` extra, and removing the extras from release builds entirely before any store build |

## Out of scope / not promised
Compromised, rooted or jailbroken devices; an attacker with the unlocked phone and the user's
passcode; OS-level telephony vulnerabilities.
