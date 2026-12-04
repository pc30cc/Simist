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
