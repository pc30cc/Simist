# CLAUDE.md — SIM Companion (codename `sim-companion`)

Android phone (SIM) = **gateway**; iPhone = **companion**; authenticated **local** link.
Full requirements: `docs/MASTER_SPEC.txt` (v1.0, 2026-12-03, sha256 in docs/STATE.md).
Never copy the master spec into this file. Resume work with Prompt P10 (spec §37).

## Start of every session
1. Read `docs/STATE.md` (phase, gates, next actions) and `docs/BACKLOG.md`.
2. Read the master-spec sections relevant to the task, plus recent `docs/adr/`.
3. Run `scripts/doctor.sh`; never assume tools/devices from an earlier session.
4. `git status` — preserve unrelated/uncommitted work.

## Non-negotiable rules (summary of spec §01, §07)
- Status words: PROPOSED, DOCUMENTED, IMPLEMENTED, BUILD_VERIFIED,
  AUTOMATED_TEST_VERIFIED, DEVICE_VERIFIED, CONDITIONAL, BLOCKED, UNSUPPORTED,
  UNKNOWN, DEFERRED. Keep implementation and verification state separate.
- Never claim a build, test, device result, store approval or integration that was not
  actually executed. Record real commands and outputs in `docs/TEST_RESULTS.md`.
- Simulators, mocks, loopback, synthetic tones, speakerphone-next-to-phone are never
  evidence for G1/G2. G2-MEDIA needs the 3-device procedure (spec §19).
- Do not start commercial backend, billing, website or final UI before their gates
  (spec §07 Phase F prerequisites). No full-calling sales copy while G2-MEDIA is open.
- No custom cryptographic handshake; use the library chosen in ADR-0005 once accepted.
- No root/exploits/private iOS APIs/accessibility or notification scraping/keepalive
  tricks (silent audio, fake calls, PushKit abuse, location).
- Never touch WebYar, Respok, or any other project's repos, DNS, DBs, or accounts.
- No secrets, private messages, real phone numbers, OTPs or call audio in the repo,
  logs, fixtures or reports. Synthetic data only.
- Ask the owner only for genuinely blocking inputs (devices, licenses/agreements,
  signing identity, brand, money, publication, third-party contact).
- Report to the owner in **Persian**; code, ADRs and contracts in English.

## Layout
- `packages/protocol/` — `constants.json` (single source of truth), `FRAMING.md` (LF1),
  `ENVELOPE.md` (EV1 validation), `NEGOTIATION.md` (NV1 version negotiation),
  `LINK.md` (LK1 link lifecycle state machine), `proto/simcompanion/v1/envelope.proto`.
- `packages/test-vectors/` — Python reference generator + generated vectors (do not hand-edit).
- `packages/secure-session/` — Rust spike: thin wrapper over `snow` (ADR-0005 candidate A, PROPOSED), UniFFI 0.33.0
  bindings; `swift/` = SwiftPM package `SimCompanionSecure` over the xcframework built on the Mac.
- `apps/android/` — Gradle: `:protocol`, `:core` (pure JVM), `:securesession` (Kotlin binding + JNA; JVM tests
  build the host library with cargo), `:app` (needs Android SDK; packs `build/rustJniLibs`).
- `apps/ios/` — SwiftPM `SimCompanionKit` (Linux-testable) + `App/` + `project.yml` (Xcode).
- `scripts/` — exit codes: 0 ok, 1 fail, 2 usage, 3 BLOCKED, 4 needs owner.
- `docs/` — control documents; `evidence/` — sanitized evidence records only.

## Commands
- `scripts/doctor.sh` — host/toolchain/device report.
- `scripts/test-protocol.sh` — vector freshness + Kotlin JVM + Swift package + differential tests.
- `scripts/differential-test.sh` — official Python protobuf vs Kotlin vs Swift on the EV1 corpus.
- `scripts/mutation-smoke.sh` — planted bugs in a temporary worktree; main tree never touched. Run it from a clean
  clone (`git clone . /tmp/x`) when editing the main tree meanwhile: its "main tree unchanged" check sees any edit.
- `scripts/test-secure-session.sh` — Rust spike: `cargo test` (Noise vectors, negative tests) + `cargo deny check`.
- `scripts/generate-secure-bindings.sh [--check]` — regenerate/verify the UniFFI Kotlin + Swift bindings.
- `scripts/mac/build-secure-xcframework.sh [--test]` and `scripts/mac/build-secure-android.sh` — Mac only: the iOS
  xcframework and the Android arm64-v8a `.so` (16 KB aligned); Rust/NDK in `~/simist-work` (exit 3 if missing).
  `scripts/mac/lk1-noise-run.sh` — the authenticated LK1 device run over fresh synthetic fixture keys.
  `scripts/mac/lk1-pair-run.sh` — the PB1 pairing device run (fixture QR text, cases P1–P7); check it with
  `scripts/mac/lk1-pair-report.py LOG_DIR STAMP`. `scripts/mac/lk1-pairing-qa-run.sh` — QA-001/QA-002 through the
  apps' own pairing (stored keys, the QR read from the gateway's screen by `qr-decode.swift`, cases Q0–Q9); check it
  with `scripts/mac/lk1-pairing-qa-report.py LOG_DIR STAMP` (revision 1 builds, code comparison). For ADR-0007
  revision 2 (QR only, 0b507cf and later): `scripts/mac/lk1-qronly-run.sh` (cases R0–R8, no confirm switch exists),
  check with `scripts/mac/lk1-qronly-report.py LOG_DIR STAMP`. `scripts/mac/lk1-pairing-human-run.sh` — prepares the
  phones for a pairing by a person (camera scan, code comparison) and checks the stored pairing after a restart.
  `scripts/mac/lk1-ios-reinstall-run.sh APP APK` — iPhone reinstall run 2 (J0–J6: update, a person pairs by QR,
  uninstall/reinstall, the app's own install check; needs the owner), check with
  `scripts/mac/lk1-ios-reinstall-report.py LOG_DIR STAMP`.
  `scripts/mac/lk1-g1-run.sh` — the G1 device run with the owner (P0–P5: a person pairs by QR, restart on keys read
  per handshake, replay probe, session renewal with a 60 s debug lifetime); check with
  `scripts/mac/lk1-g1-report.py LOG_DIR STAMP`. Needs builds with `replayLastRecordForTest` (after 6c7285f).
  `scripts/mac/lk1-auth-gate-run.sh` — no session without authentication unless a debug argument asks for it, and
  never on a phone with a pairing (cases U1–U4); check it with `scripts/mac/lk1-auth-gate-report.py LOG_DIR STAMP`.
  The gateway's LT1 echo test (never authenticated) is refused on a paired gateway unless a debug build gets the same
  opt-in (`--ez sc_link_unauthenticated true`); its screen then disables the echo Start (EV-B04-BG-2 F8; not in U1–U4,
  not run on a phone). The opt-in lasts until the next `sc_link_test` launch or the end of the process. Every launch
  extra of the gateway's MainActivity (the opt-in and the start, the noise fixture, `sc_pairing_open`/`_cancel`/
  `_unpair`, `sc_synthetic_event`) acts once per launch (a fresh start or an `am start` into the running activity),
  never again when the activity is recreated (configuration change, restore after process death) or relaunched from
  Recents with an old intent; `sc_pairing_allow_screenshot` is a setting kept in the saved state. Host tests: the gate
  (`LinkStartGateTest`), its use in `start()` (`LinkTestControllerStartTest`), the buttons (`LinkTestButtonsTest`), the
  launch extras (`MainActivityLinkExtrasTest`, `MainActivityLaunchCommandsTest`, `MainActivityLaunchSettingsTest`); the
  pairing state is given there, not read from the Keystore-sealed record.
  `scripts/mac/lk1-keystore-run.sh APK` — the gateway's stored record across a restart, a reinstall and a restore of an
  old copy (cases K1–K5; it uninstalls the app: not while a person uses the phones); check it with
  `scripts/mac/lk1-keystore-report.py LOG_DIR STAMP`.
  `scripts/mac/lk1-background-start.sh COMMIT TAG MINUTES` — with the owner only: updates both apps in place to the Mac
  build of COMMIT (nothing uninstalled, pairing kept), starts a capture and the gateway's LK1 session, and sends the start
  again (at most 3 times) until the gateway logs its session start line (EV-B04-BG-2 F10); then
  `scripts/mac/lk1-background-run.sh` (ADR-0009 states), checked with `scripts/mac/lk1-background-report.py`.
  `scripts/mac/lk1-battery-start.sh TAG [default|d0|PLAN]` — BAT-1 with the owner: checks, bracket, arms the series.
- `scripts/mac/sim-control-run.sh` / `sim-control-report.py` — SIM-CONTROL-1 (real SIM, consenting participant);
  `scripts/mac/sim-control-preflight.sh` / `sim-control-preflight-report.py` — SIM-CONTROL-0, the same command path
  without a SIM (stops unless every slot reads ABSENT; refusals only, nothing sent or dialled).
- `scripts/host-evidence.sh <dir>` — machine-readable host results (JUnit/xunit XML, summary.json).
- `scripts/generate-vectors.sh [--check]` — regenerate/verify LF1 + EV1 + NV1 vectors.
- `scripts/generate-swift-proto.sh [--check]` — regenerate/verify Swift protobuf code.
- `scripts/build-android.sh development debug` — needs Android SDK (else exit 3).
- `scripts/build-ios.sh simulator debug` — needs macOS + Xcode (27.2 pinned, 26.0 min) + XcodeGen (else exit 3).
- `scripts/mac/sc-ios-install.c` — Mac-only tool: install a signed .ipa on the USB iPhone without the developer disk
  image (Xcode 26.4 lacks it for iPhone19,7, R19). `scripts/mac/capture-lt1.sh` — capture LT1/DIAG1 log lines
  (self-healing). `scripts/mac/lt1-gateway-matrix.sh` — drive the gateway through background/screen-off/foreground
  during an iPhone soak; `scripts/mac/lt1-soak-report.py LOG_DIR STAMP` summarises a soak per scheduled and per
  sampled gateway state. Start the gateway link test from adb with
  `am start --activity-single-top -n …/…MainActivity --ez sc_link_test true` (plain `am start` misses a running app):
  that is the LT1 echo test; a paired gateway refuses it (`LT1 echo not started: …`) unless a debug build also gets
  `--ez sc_link_unauthenticated true`. Add `--es sc_link_mode session` for the LK1 session.
- Protobuf bytes are never canonical: compare parsed values (SF1), never re-serialized bytes.

## Conventions
- UI / domain / transport / storage / provider adapters stay separate; state machines over
  boolean flags; inject clock/randomness/storage/transport for tests.
- Protocol changes: update `constants.json` → FRAMING/ENVELOPE/proto → generators → Swift
  codegen → both languages; the parity tests must stay green. Deleted proto fields go to `reserved`.
- Placeholder ids `com.example.simcompanion.*` until owner decision D01 (ADR-0003).
- Focused commits; no history rewrites, force-pushes, or remote changes.

## End of every session (spec §01)
Update `docs/STATE.md`, `docs/BACKLOG.md`, `docs/TEST_RESULTS.md`; report in Persian:
changes, commits, commands+results (incl. not run), device evidence, risks/blocked gates,
next task, exact owner actions.
