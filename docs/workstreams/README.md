# Parallel workstreams (D18, 2026-12-04)

The owner asked to split the work over several sessions. Each workstream runs in its own cloud session, on its own
branch, and owns a fixed set of files. The coordinating session (the one with the Mac and the phones) reviews,
merges into `main`, runs the Mac builds and the device runs, and moves results into `docs/TEST_RESULTS.md`.

| Id | Scope | Branch | Owns | Must not touch |
|---|---|---|---|---|
| WS-P | Application message catalogue (SMS, calls, contacts, call log, status, USSD, L2CAP offer) on EV1 | `claude/ws-p-catalogue` | `packages/protocol/**` except `LINK.md`; `packages/test-vectors/**`; generated code; the catalogue codecs in `apps/android/protocol` and `apps/ios/Sources/SimCompanionProtocol` | the link driver, the apps, the shared docs |
| WS-T | Android gateway telephony adapters (calls, SMS, contacts, call log, SIM status, USSD) | `claude/ws-t-telephony` | `apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/**`, its tests, this round's `AndroidManifest.xml` and `app/build.gradle.kts` changes, `res/values*/strings.xml` entries prefixed `telephony_` | `packages/**`, the link and pairing code, iOS, the shared docs |
| WS-L | Host side of ADR-0008: LS1 stream framing, channel prologue, offer book, channel authenticator (vectors, Kotlin, Swift), the L2CAP adapters compiled only | `claude/ws-l-l2cap` | `constants.json` `l2cap` section, FRAMING.md §5, LINK.md §5.3/§6, the new stream/channel files and generators, `gateway/link/L2cap*`, iOS `L2CAPChannelTransport.swift` | `packages/secure-session`, `LinkDriver`, the authenticator, pairing, GATT transports, the shared docs |
| WS-C | Catalogue commands wired to the gateway's SIM adapters, the iPhone's command client and development screen, the SIM device-test script and procedure (not run) | `claude/ws-c-commands` | `gateway/command/**`, the small hook in `GatewayLinkSession.kt`, `protocol.minor` and new `CapabilityId` values, `SimCompanionKit/Commands/**`, the development screen, `scripts/mac/sim-control-*`, `docs/lab/SIM-CONTROL-1.md` | the secure session, authenticator, pairing, GATT transports, `LinkDriver` internals, L2CAP files, the shared docs |
| WS-I | iPhone calls and messages like 2tell-old: CallKit controller, local notifications, messages, dialer/recents, in-call and USSD screens over the WS-C command client; pure phone helpers (adopted) | `claude/ws-i-calls-messages` (**merged** 8872a74 and c63f9a0, TR #145, #149) | `apps/ios/App/SimCompanion/Calls/**`, `Messages/**`, a new SwiftPM phone-helpers target and its tests, `calls.`/`messages.` strings, the minimal `project.yml`/root-view changes | Android, `packages/**`, the link driver, authenticator, pairing, transports, `Audio/**`, the shared docs |
| WS-M | LAB-001 call-audio helper (lab only, D04): `:labhelper` module run as the shell uid, the `lab` flavor (`.lab`) with the helper bridge (no self-ADB), synthetic phrase detector, isolation check, Mac scripts for H2–H5 (not run) | `claude/ws-m-lab-helper` (**merged** b0ecb17, TR #147) | `apps/android/labhelper/**`, `apps/android/app/src/lab/**`, the `lab` flavor block, `include(":labhelper")`, `scripts/check-lab-isolation.sh`, `scripts/mac/lab-*`, `docs/lab/LAB-001-procedure.md` | `src/main/**`, the link, pairing and secure session, `packages/**`, iOS, the shared docs |
| WS-A | Call media path: MF1 media frames on the L2CAP media channel (vectors, Kotlin, Swift), Opus (libopus, Concentus, MediaCodec), jitter buffer with loss concealment, iPhone audio engine, gateway media pump (host-tested only; not G2-MEDIA evidence) | `claude/ws-a-media` (**merged** eaf76a6, TR #148) | the MF1 parts of `packages/protocol` and test vectors, `core/**/media/**`, `gateway/media/**`, the new SwiftPM media targets, `apps/ios/App/SimCompanion/Audio/**` | `Calls/**`, `Messages/**`, the lab module and flavor, the link driver, secure session, pairing, transports, the shared docs |
| WS-W | L2CAP channels wired into both apps (ADR-0008): host-tested channel managers, `l2cap_*` handling, `didOpen` forwarding, channel API for media, debug bulk probe, Mac run/report scripts (not run) | `claude/ws-w-l2cap-wiring` (**merged** 052449d, TR #152) | the channel manager files and tests, `gateway/link/L2cap*`, the `l2cap_*` handling in `GatewayLinkSession.kt`, the L2CAP parts of `App/SimCompanion/Link/**` and `L2CAPChannelTransport.swift`, `scripts/mac/lk1-l2cap-*` | secure session, pairing, key storage, GATT transport behaviour, media, lab, calls/messages, the shared docs |
| coordinator | L2CAP and background BLE (device side), key lifetime, CI, merges, Mac builds, device runs with the owner | `main` | everything else | — |

Rules for every workstream:
- Read `CLAUDE.md`, `docs/STATE.md`, `docs/BACKLOG.md`, `docs/DECISIONS.md` (D15–D18) and
  `docs/product/2tell-old-comparison.md` first.
- Push only to the workstream's branch. Do not push to `main`, force-push or rewrite history.
- No Mac and no phones: nothing is installed or run on a device. The coordinator does that with the owner (D15).
- Do not edit `docs/STATE.md`, `docs/BACKLOG.md`, `docs/TEST_RESULTS.md` or `CLAUDE.md`. Record commands, real outputs
  and status words in `docs/workstreams/<Id>.md`; the coordinator moves them.
- Code reuse from 2tell-old only where the comparison says ADOPT CODE for the workstream. Each adapted file starts with
  `// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): <original path>`. Never take what section 3 of the
  comparison lists.
- Synthetic data only: no real phone numbers, message text, contacts or keys in code, tests, fixtures or logs.
