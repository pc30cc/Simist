#!/usr/bin/env bash
# Mutation smoke test: plants deliberate bugs in a TEMPORARY git worktree of HEAD and requires
# the relevant suite to fail for each. The main working tree is never modified; its
# `git status --porcelain` is recorded before and after and must be identical. Each mutation
# is reverted in the worktree (git checkout) and the revert is verified before the next one.
# A caught mutation shows the suite is sensitive to that bug; it does not prove correctness.
# Usage: scripts/mutation-smoke.sh [--json <path>]   (default build/mutation/result.json)
source "$(dirname "$0")/lib.sh"
OUT="$ROOT/build/mutation/result.json"
if [[ "${1:-}" == "--json" ]]; then OUT="$(realpath -m "${2:?--json needs a path}")"; fi
mkdir -p "$(dirname "$OUT")"
SW=$(find_swift) || blocked "no Swift toolchain"

before=$(git -C "$ROOT" status --porcelain=v1 | sha256sum | cut -d' ' -f1)
head=$(git -C "$ROOT" rev-parse HEAD)
WT=$(mktemp -d "${TMPDIR:-/tmp}/sc-mutation.XXXXXX")
cleanup() { git -C "$ROOT" worktree remove --force "$WT" >/dev/null 2>&1 || rm -rf "$WT"; git -C "$ROOT" worktree prune; }
trap cleanup EXIT
git -C "$ROOT" worktree add --detach "$WT" "$head" >/dev/null 2>&1

SWIFT_SCRATCH="$ROOT/build/mutation/swift-scratch"   # outside the worktree, reused between runs
kotlin_suite() { ( cd "$WT/apps/android" && env -u ANDROID_HOME -u ANDROID_SDK_ROOT ./gradlew --no-daemon -q :protocol:test >/dev/null 2>&1 ); }
swift_suite()  { ( cd "$WT/apps/ios" && "$SW" test --scratch-path "$SWIFT_SCRATCH" >/dev/null 2>&1 ); }
# The gateway router's JVM tests (WS-C) need the Android SDK (`:app`); without it the K35-K40 entries are BLOCKED.
SDK=$(android_sdk_dir || true)
app_suite() {
  [[ -n "$SDK" ]] || return 3
  ( cd "$WT/apps/android" && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q :app:testDevelopmentDebugUnitTest \
      --tests '*CommandRouterTest*' >/dev/null 2>&1 )
}
# The gateway's call media glue (WS-G) and, since audio r2 U5, its media pump's stats, also `:app`: BLOCKED without
# the Android SDK like app_suite.
media_suite() {
  [[ -n "$SDK" ]] || return 3
  ( cd "$WT/apps/android" && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q :app:testDevelopmentDebugUnitTest \
      --tests '*CallMediaControllerTest*' --tests '*GatewayMediaPumpTest*' --tests '*MediaWarmupThreadTest*' >/dev/null 2>&1 )
}
# The shared media core (`:core`, pure JVM: MF1, jitter buffer, Opus, the send queue of FRAMING.md 7.7); the
# kotlin_suite runs only `:protocol`.
core_media_suite() {
  ( cd "$WT/apps/android" && env -u ANDROID_HOME -u ANDROID_SDK_ROOT ./gradlew --no-daemon -q :core:test \
      --tests '*media*' >/dev/null 2>&1 )
}
# The media reference (audio r2 U6): media-v1.json and the pinned r1/r2 trace output fresh, and the r1/r2 playout
# trace check (the detector self-check, the r2 invariant, the output equal to the pinned table, verdict and failed
# bounds); the existing vector_check omits gen_media_vectors.py.
media_vector_suite() {
  ( cd "$WT" && python3 -I packages/test-vectors/generator/gen_media_vectors.py --check >/dev/null 2>&1 \
      && python3 -I packages/test-vectors/generator/gen_media_vectors.py --trace-check >/dev/null 2>&1 )
}
# The gateway's GATT transport across its own Bluetooth off/on (WS-B, B4), its drop and drain, its subscribe guard, the
# gateway app's LK1 session over it (its idle pause), the gateway's Pair ending that pause once its window opened
# (GatewayPairing.begin, MainActivity), and the session's link-up bookkeeping per central connection, its mapping to the
# driver and the link test controller's forwarding to it (EV-B04-BG-3 F12), also `:app` (Robolectric for all but
# CentralLinkUpTest): BLOCKED without the Android SDK like app_suite.
link_suite() {
  [[ -n "$SDK" ]] || return 3
  ( cd "$WT/apps/android" && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q :app:testDevelopmentDebugUnitTest \
      --tests '*GattServerTransportAdapterPowerTest*' --tests '*GatewayPairingBeginTest*' \
      --tests '*MainActivityPairTest*' --tests '*CentralLinkUpTest*' --tests '*GatewayLinkSessionTest*' \
      --tests '*LinkTestControllerLinkUpTest*' --tests '*BootReceiverTest*' >/dev/null 2>&1 )
}
# The sync window inside the gateway's provider reads (WS-T readers, `AndroidGatewayData`) and the contacts reader's
# ids, revisions and version (D22), also `:app`: BLOCKED without the Android SDK like app_suite.
reader_suite() {
  [[ -n "$SDK" ]] || return 3
  ( cd "$WT/apps/android" && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q :app:testDevelopmentDebugUnitTest \
      --tests '*SmsProviderTest*' --tests '*CallLogReaderTest*' --tests '*ProviderSelectionTest*' \
      --tests '*AndroidGatewayDataTest*' --tests '*ContactsReaderTest*' >/dev/null 2>&1 )
}
# The gateway's privacy fixes outside the router and readers (PRIVACY_DATA_MAP RG3, RG6, RG8, RG18; Robolectric): Unpair
# cleanup, the debug-only launch extras, the foreground notification's text. Also `:app`: BLOCKED without the Android SDK
# like app_suite.
privacy_suite() {
  [[ -n "$SDK" ]] || return 3
  ( cd "$WT/apps/android" && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q :app:testDevelopmentDebugUnitTest \
      --tests '*UnpairCleanupTest*' --tests '*LaunchExtrasTest*' --tests '*LinkNotificationTextTest*' >/dev/null 2>&1 )
}
# The gateway link test's start gate (LinkTestController.startRefusal, EV-B04-BG-2 F8), its use in start(), the start
# buttons, and every launch extra acting once per launch (not again at a recreation or a relaunch from Recents), also
# `:app` (Robolectric for all but the first): BLOCKED without the Android SDK like app_suite.
gate_suite() {
  [[ -n "$SDK" ]] || return 3
  ( cd "$WT/apps/android" && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q :app:testDevelopmentDebugUnitTest \
      --tests '*LinkStartGateTest*' --tests '*LinkTestControllerStartTest*' --tests '*LinkTestButtonsTest*' \
      --tests '*MainActivityLinkExtrasTest*' --tests '*MainActivityLaunchCommandsTest*' \
      --tests '*MainActivityLaunchSettingsTest*' >/dev/null 2>&1 )
}
vector_check() { ( cd "$WT" && for g in gen_envelope_vectors.py gen_negotiation_vectors.py gen_pairing_vectors.py gen_catalogue_vectors.py gen_stream_framing_vectors.py; do python3 -I "packages/test-vectors/generator/$g" --check >/dev/null 2>&1 || exit 1; done ); }
# The ADR-0009 device-run report (lk1-background-report.py, pure Python): its own --self-test over synthetic lines.
report_suite() { ( cd "$WT" && python3 -I scripts/mac/lk1-background-report.py --self-test >/dev/null 2>&1 ); }
# D17 UI guard rails (D21; docs/product/DEV-UI-CONTRACT.md). The development-UI contract (pure Python): the quoted
# labels with their en/fa values, the verbatim debug literals, structure and log anchors, ids, the QR constants, the
# launch keys and script launch forms, every mutation target exactly once, and the protected files' sha256.
contract_suite() { python3 -I "$WT/scripts/check-dev-ui-contract.py" --root "$WT" >/dev/null 2>&1; }
# The shell's string tables (pure Python, scripts/check-l10n.py): keys, placeholders, plural categories, escaping, draft
# headers against docs/l10n/REVIEW.md, letter variants, English left in a translation, the English deny-list.
l10n_suite() { python3 -I "$WT/scripts/check-l10n.py" --root "$WT" >/dev/null 2>&1; }
# The shell-UI lint (D17, scripts/check-shell-ui.sh; pure Python inside bash): literal texts, colour tokens, mirrored
# codes, case changes, the sample banner over covering views.
shell_ui_suite() { bash "$WT/scripts/check-shell-ui.sh" --root "$WT" >/dev/null 2>&1; }
# The gateway's pairing QR as PairingCard.qrBitmap draws it, decoded back by zxing (Robolectric, QrBitmapDecodeTest):
# the same text, ECC M, a 4-module quiet zone; and the shell's QR card (ShellQrCardTest, step U6): FLAG_SECURE and
# keep-screen-on only while a code is shown, no payload in accessibility text, never mirrored, at least 280 dp. Also
# `:app`: BLOCKED without the Android SDK like app_suite.
ui_suite() {
  [[ -n "$SDK" ]] || return 3
  ( cd "$WT/apps/android" && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q :app:testDevelopmentDebugUnitTest \
      --tests '*QrBitmapDecodeTest*' --tests '*ShellQrCardTest*' >/dev/null 2>&1 )
}
# The gateway shell's models and strings (D17 preview, D21, step U5): GatewayStatus, ServedFeatures against the real
# CommandRouter, PermissionChecklist, DeviceCardPresenter, ShellAvailability and the setup flow (JVM), and every shell_
# string in the seven locales (ShellStringsTest, Robolectric); since step U6 also the shell's activity, screens and
# navigation and the shell's Pair sequence (PairingLauncherTest). Also `:app`: BLOCKED without the Android SDK like
# app_suite.
shell_suite() {
  [[ -n "$SDK" ]] || return 3
  ( cd "$WT/apps/android" && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q :app:testDevelopmentDebugUnitTest \
      --tests 'com.example.simcompanion.gateway.shell.*' >/dev/null 2>&1 )
}
# The SIM-CONTROL-1 / SIM-CONTROL-0 reports (pure Python): their --self-tests over synthetic logcat/idevicesyslog lines.
sim_report_suite() {
  ( cd "$WT" && python3 -I scripts/mac/sim-control-report.py --self-test && \
      python3 -I scripts/mac/sim-control-preflight-report.py --self-test ) >/dev/null 2>&1
}
# The SIM-CONTROL run scripts' case lists and the run script's keyed line tag under zsh, and the evidence check
# scripts/check-line-tag-withheld.sh (all in scripts/check-sim-control-cases.sh): BLOCKED without zsh.
ZSH_BIN=$(command -v zsh 2>/dev/null || true)
sim_cases_suite() {
  [[ -n "$ZSH_BIN" ]] || return 3
  ( cd "$WT" && ZSH_BIN="$ZSH_BIN" scripts/check-sim-control-cases.sh >/dev/null 2>&1 )
}
# The gateway's Noise keyring and the authenticator over the real Rust library (`:securesession`, JNA): the pairing
# window's failure count and its refusal at message 3, a refused RECONNECT sending nothing. Its tests build the host
# library with cargo (or $CARGO); without cargo the entries are BLOCKED, like the SDK suites without the Android SDK.
CARGO_BIN=$(command -v "${CARGO:-cargo}" 2>/dev/null || true)
secure_suite() {
  [[ -n "$CARGO_BIN" ]] || return 3
  ( cd "$WT/apps/android" && env -u ANDROID_HOME -u ANDROID_SDK_ROOT CARGO="$CARGO_BIN" ./gradlew --no-daemon -q \
      :securesession:test --tests '*PairingKeyringTest*' --tests '*NoiseLinkAuthenticatorTest*' >/dev/null 2>&1 )
}
# The LAB-001 lab module and the lab flavor's media glue (audio r2 U2): `:labhelper` (StartReport) and the lab variant's
# gateway.lab.* and gateway.media.* tests. Android SDK (`:app`, and `:labhelper` is an Android library): BLOCKED
# without it like app_suite.
lab_suite() {
  [[ -n "$SDK" ]] || return 3
  ( cd "$WT/apps/android" && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q :labhelper:test :app:testLabDebugUnitTest \
      --tests 'com.example.simcompanion.gateway.lab.*' --tests 'com.example.simcompanion.gateway.media.*' \
      --tests 'com.example.simcompanion.gateway.shell.ShellLauncherTest' >/dev/null 2>&1 )
}
# The LAB-001 report (audio r2 U8, pure Python): its --self-test over synthetic lines (the media cases and their
# verdict checks, the scrubber, the capture filters, the word lists, the H2-H5 table).
lab_report_suite() { ( cd "$WT" && python3 -I scripts/mac/lab-001-report.py --self-test >/dev/null 2>&1 ); }
lab_phrase_suite() { ( cd "$WT" && python3 -I scripts/mac/lab-phrase-wav.py --self-test >/dev/null 2>&1 ); }
# The ADR-0009 run scripts' zsh behaviours (scripts/mac/zsh-self-test.zsh: MINUTES checks, the capture's filter guard and
# the filter it keeps in memory, lk1-background-run.sh's capture check), on the host with stubs, about 15 s: BLOCKED
# without zsh (the PC entries; PC1-PC9 were PZ1-PZ9 on their branch, renumbered at the merge with main's
# sim_cases_suite PZ1-PZ3). The zsh found for sim_cases_suite above (ZSH_BIN).
zsh_suite() {
  [[ -n "$ZSH_BIN" ]] || return 3
  ( cd "$WT" && "$ZSH_BIN" scripts/mac/zsh-self-test.zsh >/dev/null 2>&1 )
}
# BAT-1 (docs/lab/BAT-1-design.md 10): the gateway's debug history in `:synthrun` (pure JVM: the whitelist, the record
# encoder and its caps, the recorder's power record) and the timed series (SeriesPlan, SyntheticSeries: the plan's
# bounds, arm, fire, next, end, stale, the wake and its guard; owner decision D26), no Android SDK needed.
synthrun_suite() {
  ( cd "$WT/apps/android" && env -u ANDROID_HOME -u ANDROID_SDK_ROOT ./gradlew --no-daemon -q :synthrun:test >/dev/null 2>&1 )
}
# BAT-1: the controller's tap into the history and the debug build's history (src/debug: the file, the power facts, the
# `sc_synthetic_history_new` extra), and the timed series in the app (the exact allow-while-idle alarm, the receiver
# and its goAsync wake, the arm and stop extras once per launch, SyntheticEventSender.sendOne), also `:app`
# (Robolectric): BLOCKED without the Android SDK like app_suite.
battery_app_suite() {
  [[ -n "$SDK" ]] || return 3
  ( cd "$WT/apps/android" && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q :app:testDevelopmentDebugUnitTest \
      --tests '*DebugSyntheticRunTest*' --tests '*SeriesAlarmReceiverTest*' --tests '*MainActivitySeriesExtrasTest*' \
      --tests '*SyntheticEventSenderTest*' --tests '*LinkTestControllerTapTest*' >/dev/null 2>&1 )
}
# BAT-1: the battery report's --self-test over synthetic records and lines (pure Python).
battery_report_suite() { ( cd "$WT" && python3 -I scripts/mac/lk1-battery-report.py --self-test >/dev/null 2>&1 ); }
# ADR-0014 S1: the brand validator (scripts/brand/validate.py, pure Python): its --self-test (the synthetic repository of
# tests/fixtures/brands/base and one bad brand per rule in tests/fixtures/brands/cases, each with the exact exit code
# and issue codes it must give) and --all on the tree's own brands/ (the placeholder equals today's ids).
brand_suite() {
  ( cd "$WT" && python3 -I scripts/brand/validate.py --self-test && python3 -I scripts/brand/validate.py --all ) \
    >/dev/null 2>&1
}
# WS-SELFADB S2: the gateway's own ADB pairing + connect client (`:selfadb`, pure JVM). The interop with the real adb is
# a separate task (`:selfadb:interopTest`) and is not part of this smoke.
selfadb_suite() {
  ( cd "$WT/apps/android" && env -u ANDROID_HOME -u ANDROID_SDK_ROOT ./gradlew --no-daemon -q :selfadb:test >/dev/null 2>&1 )
}
# WS-SELFADB S5-b: the Android side of the route (`:callaudio`: the sealed adb identity + connect pin, the own-service
# pick, the pair/connect decisions, the Settings facts; Robolectric for the last). BLOCKED without the Android SDK.
callaudio_suite() {
  [[ -n "$SDK" ]] || return 3
  ( cd "$WT/apps/android" && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q :callaudio:testDebugUnitTest >/dev/null 2>&1 )
}
# WS-SELFADB S5-c/S5-d/S6: the product channels' port over the route, the route's setup screens and pairing
# notification (`src/productSelfadb`), and the shell as the product app (src/product manifest, the shell's rule, no
# Developer row), and the Keystore sealer that opens the Keystore on first use (the shell builds the route on the
# main thread); their host tests in the direct channel's unit tests. BLOCKED without the SDK.
product_suite() {
  [[ -n "$SDK" ]] || return 3
  ( cd "$WT/apps/android" && ANDROID_HOME="$SDK" ./gradlew --no-daemon -q :app:testDirectDebugUnitTest --tests '*HelperMediaPortTest*' --tests '*CallAudio*' \
      --tests '*ShellLauncherTest*' --tests '*ShellPagesSemanticsTest*' --tests '*ShellSystemBarsTest*' --tests '*KeystoreSealerTest*' >/dev/null 2>&1 )
}
# A suite that cannot run on this host: the reason it is BLOCKED, or nothing.
blocked_reason() {
  case "$1" in
    lab_suite) [[ -n "$SDK" ]] || echo "no Android SDK" ;;
    app_suite|media_suite|link_suite|reader_suite|privacy_suite|gate_suite|ui_suite|shell_suite|battery_app_suite|callaudio_suite|product_suite) [[ -n "$SDK" ]] || echo "no Android SDK" ;;
    secure_suite) [[ -n "$CARGO_BIN" ]] || echo "no cargo" ;;
    sim_cases_suite|zsh_suite) [[ -n "$ZSH_BIN" ]] || echo "no zsh" ;;
  esac
}

# id | file | exact text | replacement | suite
MUTATIONS=(
  "K1|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/EnvelopeReceiver.kt|sequence <= lastSequence|sequence < lastSequence|kotlin_suite"
  "K2|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/EnvelopeReceiver.kt|if (e.close.reasonValue == 0) \"close.reason\" else null|null|kotlin_suite"
  "K3|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/EnvelopeReceiver.kt|if (e.sessionId != sessionId) return fatal(EnvelopeRejection.SESSION_MISMATCH)||kotlin_suite"
  "S1|apps/ios/Sources/SimCompanionProtocol/EnvelopeReceiver.swift|e.sequence <= lastSequence|e.sequence < lastSequence|swift_suite"
  "S2|apps/ios/Sources/SimCompanionProtocol/EnvelopeReceiver.swift|return c.reason.rawValue == 0 ? \"close.reason\" : nil|return nil|swift_suite"
  "S3|apps/ios/Sources/SimCompanionProtocol/EnvelopeReceiver.swift|if e.sessionID != sessionID { return fatal(.sessionMismatch) }||swift_suite"
  "P1|packages/test-vectors/generator/gen_envelope_vectors.py|seq == 0 or seq <= self.last_sequence|seq == 0 or seq < self.last_sequence|vector_check"
  "P2|packages/test-vectors/generator/gen_envelope_vectors.py|if b[\"reason\"] == 0:|if False:|vector_check"
  "K4|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/VersionNegotiation.kt|listOf(local, peer).filter { it.maxProtocolMajor == hi }.minOf|listOf(local, peer).minOf|kotlin_suite"
  "S4|apps/ios/Sources/SimCompanionProtocol/VersionNegotiation.swift|[local, peer].filter { \$0.maxProtocolMajor == hi }.map|[local, peer].map|swift_suite"
  "P3|packages/test-vectors/generator/gen_negotiation_vectors.py|for o in (local, peer) if o[\"max_protocol_major\"] == hi)|for o in (local, peer))|vector_check"
  # RecordLink: advancing the sequence before encode validates the record desyncs the link after a rejected record.
  "K5|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/RecordLink.kt|val units = LinkFraming.encode(channel, seq, record, transport.maxUnitBytes)|nextSeq[channel.wire] = (seq + 1) and 0xFFFF; val units = LinkFraming.encode(channel, seq, record, transport.maxUnitBytes)|kotlin_suite"
  "S5|apps/ios/Sources/SimCompanionProtocol/RecordLink.swift|let units = try LinkFraming.encode(|nextSeq[channel] = (seq + 1) & 0xFFFF; let units = try LinkFraming.encode(|swift_suite"
  # LT1 probe: an echo is accepted without comparing its bytes.
  "S6|apps/ios/Sources/SimCompanionProtocol/LinkProbe.swift|guard bytes == expected[received] else { return fail(.mismatch(record: received)) }||swift_suite"
  # BoundedUnitQueue: the byte limit is not enforced (unbounded buffering).
  "S7|apps/ios/Sources/SimCompanionProtocol/BoundedUnitQueue.swift|if queuedBytes + unit.count > maxBytes { throw Overflow.tooManyBytes(limit: maxBytes) }||swift_suite"
  "K6|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/BoundedUnitQueue.kt|if (queuedBytes + unit.size > maxBytes) throw TransportOverflowException(\"more than \$maxBytes queued bytes\")||kotlin_suite"
  # Noise key confirmation (EV-B02-LK1N-2 N5): the session counts as confirmed when the handshake ends, before any
  # record from the peer opened (the pairing initiator then pins a gateway that refused its PSK) ...
  "K7|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/NoiseLinkAuthenticator.kt|var confirmed = false|var confirmed = true; keyring.sessionConfirmed(m, initiator)|kotlin_suite"
  "S8|apps/ios/Sources/SimCompanionProtocol/NoiseLinkAuthenticator.swift|var confirmed = false|var confirmed = true; keyring.sessionConfirmed(mode: m, initiator: initiator)|swift_suite"
  # ... or a record that does not open confirms it.
  "K8|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/NoiseLinkAuthenticator.kt|if (p != null && !confirmed) {|if (!confirmed) {|kotlin_suite"
  "S9|apps/ios/Sources/SimCompanionProtocol/NoiseLinkAuthenticator.swift|guard let p = try? t.open(\$0) else { return nil }|let p = try? t.open(\$0)|swift_suite"
  # PB1 pairing (PAIRING.md): the PAIRING prologue does not carry the attempt id's binding (a QR of another attempt
  # would pair) ...
  "K9|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/NoiseLinkAuthenticator.kt|?.let { prologue(mode, it) }|?.let { prologue(mode) }|kotlin_suite"
  "S10|apps/ios/Sources/SimCompanionProtocol/NoiseLinkAuthenticator.swift|return NoiseLinkAuthenticator.prologue(mode, binding: b)|return NoiseLinkAuthenticator.prologue(mode)|swift_suite"
  # ... the window is not used up by a pairing (the PSK is not single-use) ...
  "K10|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/PairingBootstrap.kt|close(State.CONSUMED)||kotlin_suite"
  "S11|apps/ios/Sources/SimCompanionProtocol/PairingBootstrap.swift|        close(.consumed)||swift_suite"
  # ... the window outlives window_ms by one tick ...
  "K11|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/PairingBootstrap.kt|if (current != null && now() >= expiresAt) close(State.EXPIRED)|if (current != null && now() > expiresAt) close(State.EXPIRED)|kotlin_suite"
  "S12|apps/ios/Sources/SimCompanionProtocol/PairingBootstrap.swift|if current != nil && now() >= expiresAt { close(.expired) }|if current != nil && now() > expiresAt { close(.expired) }|swift_suite"
  # ... allows one failure more than max_failures ...
  "K12|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/PairingBootstrap.kt|if (++failures >= PairingConstants.MAX_FAILURES)|if (++failures > PairingConstants.MAX_FAILURES)|kotlin_suite"
  "S13|apps/ios/Sources/SimCompanionProtocol/PairingBootstrap.swift|if failures >= PairingConstants.maxFailures {|if failures > PairingConstants.maxFailures {|swift_suite"
  # ... base32 decoding accepts non-zero unused bits (two texts for one payload) ...
  "K13|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/PairingBootstrap.kt|if (value != 0) return null.also { out.fill(0) }||kotlin_suite"
  "S14|apps/ios/Sources/SimCompanionProtocol/PairingBootstrap.swift|        if value != 0 {|        if false {|swift_suite"
  # ... or the reference derives the confirmation code from other bytes of the handshake hash.
  "P4|packages/test-vectors/generator/gen_pairing_vectors.py|handshake_hash[16:20]|handshake_hash[12:16]|vector_check"
  # The driver logs a confirmation code at the handshake's end, before key confirmation (device run on d2b9f07, P5) ...
  "K14|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|                pendingCode = result.session.confirmationCode|                pendingCode = result.session.confirmationCode; result.session.confirmationCode?.let { diag(\"pairing confirmation code \$it\") }|kotlin_suite"
  "S15|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|            pendingCode = s.confirmationCode|            pendingCode = s.confirmationCode; if let c = s.confirmationCode { diag(\"pairing confirmation code \\(c)\") }|swift_suite"
  # ... the pairing state machine stores a peer from a key confirmation that came after the attempt expired
  # (ADR-0007 rev 2: key confirmation inside the attempt is the only commit point) ...
  "K15|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/PairingFlow.kt|PairingState.PENDING_LOCAL_CONSENT -> PairingState.PAIRED to listOf(|PairingState.PENDING_LOCAL_CONSENT, PairingState.EXPIRED_PAIRING_ATTEMPT -> PairingState.PAIRED to listOf(|kotlin_suite"
  "S16|apps/ios/Sources/SimCompanionProtocol/TrustRecord.swift|case (.keyConfirmed, .pendingLocalConsent): return|case (.keyConfirmed, .pendingLocalConsent), (.keyConfirmed, .expiredPairingAttempt): return|swift_suite"
  # ... a PAIRING whose message 3 opens after its window closed (consumed by a concurrent PAIRING, expired,
  # cancelled) still counts as consuming it, so the keyring would pin its peer ...
  "K17|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/PairingBootstrap.kt|if (bootstrap() == null) return false|if (bootstrap() == null) return true|kotlin_suite"
  "S18|apps/ios/Sources/SimCompanionProtocol/PairingBootstrap.swift|guard current != nil else { return false }|guard current != nil else { return true }|swift_suite"
  # The iPhone keeps a stored pairing written before the install binding existed (no binding) ...
  "S19|apps/ios/Sources/SimCompanionProtocol/InstallBinding.swift|guard let bound else { return .clear(.unbound, newInstallId: false) }|guard let bound else { return .keep }|swift_suite"
  # ... keeps a pairing bound to another install (a restored Keychain item, DECISIONS D15) ...
  "S20|apps/ios/Sources/SimCompanionProtocol/InstallBinding.swift|return equal(bound, mine) ? .keep : .clear(.otherInstall, newInstallId: false)|return .keep|swift_suite"
  # ... or compares only the last byte of the install ids.
  "S21|apps/ios/Sources/SimCompanionProtocol/InstallBinding.swift|for i in a.indices {|for i in a.indices.suffix(1) {|swift_suite"
  # ... or a stored trust record with unknown flag bits is accepted (decoding must be fail-closed).
  "K16|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/TrustRecord.kt|if (flags and FLAG_PEER.inv() != 0) return null||kotlin_suite"
  "S17|apps/ios/Sources/SimCompanionProtocol/TrustRecord.swift|let role = Role(rawValue: b[1]), b[2] & ~flagPeer == 0 else|let role = Role(rawValue: b[1]) else|swift_suite"
  # Zeroization (ADR-0005 item 5): the window keeps the random array it copied the PSK from ...
  "K18|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/PairingBootstrap.kt|            psk.fill(0) // the bootstrap holds its own copy||kotlin_suite"
  # ... or the driver leaves an ended session's keys to garbage collection (Kotlin) or to the last reference (Swift).
  "K19|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|                s.close()||kotlin_suite"
  "S22|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|            s.close()||swift_suite"
  # Catalogue (MESSAGES.md): a sensitive command without an operation id is accepted ...
  "K20|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/CatalogueValidator.kt|if (e.bodyCase in OPERATION_BODIES && e.operationId.size() != ProtocolLimits.OPERATION_ID_BYTES) return \"\$name.operation_id\"||kotlin_suite"
  "S23|apps/ios/Sources/SimCompanionProtocol/CatalogueValidator.swift|if operationBodies.contains(name) && e.operationID.count != ProtocolLimits.operationIdBytes { return \"\\(name).operation_id\" }||swift_suite"
  "P5|packages/test-vectors/generator/catalogue_reference.py|if name in OPERATION_BODIES and not op_ok(e[\"operation_id\"]):|if False:|vector_check"
  # ... an unknown command action (binding enum) is accepted instead of rejected ...
  "K21|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/CatalogueValidator.kt|actionValue !in KNOWN_CALL_ACTION -> \"call_command.action\"|actionValue == 0 -> \"call_command.action\"|kotlin_suite"
  "S24|apps/ios/Sources/SimCompanionProtocol/CatalogueValidator.swift|if !knownCallAction.contains(b.action.rawValue) { return \"call_command.action\" }|if b.action.rawValue == 0 { return \"call_command.action\" }|swift_suite"
  # ... a catalogue body is admitted in an envelope of minor 0 ...
  "K22|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/CatalogueValidator.kt| && e.protocolMinor.toUInt() >= CatalogueLimits.PROTOCOL_MINOR.toUInt()||kotlin_suite"
  "S25|apps/ios/Sources/SimCompanionProtocol/CatalogueValidator.swift| && e.protocolMinor >= UInt32(CatalogueLimits.protocolMinor)||swift_suite"
  "P6|packages/test-vectors/generator/catalogue_reference.py|and minor >= CAT[\"protocol_minor\"])|and True)|vector_check"
  # ... a cursor one byte over max_cursor_bytes is accepted ...
  "K23|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/CatalogueValidator.kt|(if (required) 1 else 0)..CatalogueLimits.MAX_CURSOR_BYTES|(if (required) 1 else 0)..CatalogueLimits.MAX_CURSOR_BYTES + 1|kotlin_suite"
  "S26|apps/ios/Sources/SimCompanionProtocol/CatalogueValidator.swift|((required ? 1 : 0)...CatalogueLimits.maxCursorBytes).contains(d.count)|((required ? 1 : 0)...CatalogueLimits.maxCursorBytes + 1).contains(d.count)|swift_suite"
  # ... id ranges need not be ascending (reconciliation would drop or keep the wrong ids) ...
  "K24|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/CatalogueValidator.kt|if (prev != null && a <= prev) return false||kotlin_suite"
  "S27|apps/ios/Sources/SimCompanionProtocol/CatalogueValidator.swift|if let prev, r.first <= prev { return false }||swift_suite"
  # ... or a withheld (non-ALLOWED) caller's number is carried.
  "K25|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/CatalogueValidator.kt|c.number.isNotEmpty() && c.presentationValue != PRESENTATION_ALLOWED -> \"\$p.number\"|false -> \"\$p.number\"|kotlin_suite"
  "S28|apps/ios/Sources/SimCompanionProtocol/CatalogueValidator.swift|if !c.number.isEmpty && c.presentation.rawValue != presentationAllowed { return \"\\(p).number\" }||swift_suite"
  "P7|packages/test-vectors/generator/catalogue_reference.py|if c[\"number\"] and c[\"presentation\"] != PRESENTATION_ALLOWED:|if False:|vector_check"
  # Session lifetime (LINK.md 5.1, D19 item 4): a session is renewed while the link is in use (a call or an operation
  # would be cut) ...
  "K26|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|        if (!policy.renewNow()) {|        if (false) {|kotlin_suite"
  "S29|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|        guard policy.renewNow() else {|        guard true else {|swift_suite"
  # ... or before it reaches its maximum age (WS-B: the renewal timer armed at READY is the only age check).
  "K27|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|sessionRenewal?.let { armRenewal(it.maxSessionAgeMs) }|sessionRenewal?.let { armRenewal(0L) }|kotlin_suite"
  "S30|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|if let policy = sessionRenewal { armRenewal(afterMs: policy.maxSessionAgeMs) }|if sessionRenewal != nil { armRenewal(afterMs: 0) }|swift_suite"
  # LS1 stream framing (FRAMING.md section 5): the limit never switches after the channel handshake ...
  "K28|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/StreamFraming.kt|        switched = true|        switched = false|kotlin_suite"
  "S31|apps/ios/Sources/SimCompanionProtocol/StreamFraming.swift|public func handshakeFinished() { switched = true }|public func handshakeFinished() { switched = false }|swift_suite"
  # ... a zero length is delivered as an empty record ...
  "K29|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/StreamFraming.kt|if (n < L2capConstants.MIN_RECORD_BYTES) return fail(StreamFramingError.ZERO_LENGTH)||kotlin_suite"
  "S32|apps/ios/Sources/SimCompanionProtocol/StreamFraming.swift|if n < UInt64(L2capConstants.minRecordBytes) { return fail(.zeroLength) }||swift_suite"
  "P8|packages/test-vectors/generator/gen_stream_framing_vectors.py|                if length < MIN_RECORD:|                if False:|vector_check"
  # ... the stream ending inside a record counts as a clean end.
  "K30|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/StreamFraming.kt|body != null -> fail(StreamFramingError.TRUNCATED_RECORD)|body != null -> null|kotlin_suite"
  "S33|apps/ios/Sources/SimCompanionProtocol/StreamFraming.swift|if body != nil { return fail(.truncatedRecord) }|if body != nil { state = .ended; return nil }|swift_suite"
  # L2CAP offers (LINK.md 5.3): a bound offer can be bound again (not single use) ...
  "K31|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/L2capOffers.kt|if (e.bound) return BindResult.Refused(BindRefusal.ALREADY_USED)||kotlin_suite"
  "S34|apps/ios/Sources/SimCompanionProtocol/L2capOffers.swift|if e.bound { return .failure(.alreadyUsed) }||swift_suite"
  # ... an offer lives one tick past valid_for_ms ...
  "K32|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/L2capOffers.kt|now - start >= validForMs|now - start > validForMs|kotlin_suite"
  "S35|apps/ios/Sources/SimCompanionProtocol/L2capOffers.swift|now - start >= Int64(validForMs)|now - start > Int64(validForMs)|swift_suite"
  "P9|packages/test-vectors/generator/gen_stream_framing_vectors.py|now - start >= valid_for|now - start > valid_for|vector_check"
  # ... a bind for another purpose is accepted ...
  "K33|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/L2capOffers.kt|purpose != e.offer.purpose.wire -> BindRefusal.PURPOSE_MISMATCH|false -> BindRefusal.PURPOSE_MISMATCH|kotlin_suite"
  "S36|apps/ios/Sources/SimCompanionProtocol/L2capOffers.swift|} else if purpose != Int(e.offer.purpose.rawValue) {|} else if false {|swift_suite"
  # ... or the channel prologue does not bind the offer id (a channel to a stale offer would authenticate).
  "K34|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/ChannelPrologue.kt|controlSessionId + offerId + byteArrayOf(purpose.toByte())|controlSessionId + ByteArray(16) + byteArrayOf(purpose.toByte())|kotlin_suite"
  "S37|apps/ios/Sources/SimCompanionProtocol/ChannelPrologue.swift|+ controlSessionId + offerId + [UInt8(purpose)]|+ controlSessionId + [UInt8](repeating: 0, count: 16) + [UInt8(purpose)]|swift_suite"
  # WS-C gateway command router (gateway/command): freshness on the session clock ...
  "K35|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandSupport.kt|return nowSessionMs <= sentSessionMs + ttl + toleranceMs|return true|app_suite"
  "K36|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandSupport.kt|if (sentSessionMs > nowSessionMs + toleranceMs) return false||app_suite"
  # ... authorization: commands without an authenticated session, without a pairing, or in the old epoch ...
  "K37|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|this.authenticated = authenticated|this.authenticated = true|app_suite"
  "K38|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|if (a == PairingAuthorization.None) epochs.revoke()|if (a == PairingAuthorization.None) return epochs.current(\"no-pairing\")|app_suite"
  "K39|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|pairingConfirmedPending = true|pairingConfirmedPending = false|app_suite"
  "K40|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|(it.key.peerId != ctx.peerId |(false |app_suite"
  # WS-C iPhone client: an operation is never sent again by itself (after a deadline, after a reconnect).
  "S38|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|operations[id]?.phase = .noAnswer|operations[id]?.phase = .noAnswer; if let b = bodies[id] { _ = send?({ e in e.operationID = id; e.body = b.body }) }|swift_suite"
  "S39|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|if connected { needsSync = [.sms, .callLog, .contacts] }|if connected { needsSync = [.sms, .callLog, .contacts]; for id in order { if let b = bodies[id] { _ = send { e in e.operationID = id; e.body = b.body } } } }|swift_suite"
  # WS-C: the client's use of the session (renewal must wait for pending commands and live calls).
  "S40|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|return calls.count + ops|return ops|swift_suite"
  "S41|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|case .sending, .accepted, .submitted, .sentReported: return true|case .sending: return true|swift_suite"
  # WS-I: notices only from the authenticated session and once per message; CallKit never rings for an emergency call
  # or a call that is already up; DTMF keys checked; an unknown outcome never shown as sent; no blank SMS.
  "S42|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard authenticated else { return [] }||swift_suite"
  "S43|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if ev.kind == .received, isNew, ev.message.box == .inbox, !ev.message.read {|if ev.kind == .received, ev.message.box == .inbox, !ev.message.read {|swift_suite"
  "S44|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|guard !c.emergency, c.status|guard c.status|swift_suite"
  "S45|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|guard !c.emergency, c.status == .ringingIn, c.direction == .incoming,|guard !c.emergency, c.status != .ringingOut,|swift_suite"
  "S46|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|digits.allSatisfy({ \"0123456789*#\".contains(\$0) })|true|swift_suite"
  "S47|apps/ios/Sources/SimCompanionPhone/DeliveryStatus.swift|case .outcomeUnknown: return .unknown(.outcomeUnknown)|case .outcomeUnknown: return .sent|swift_suite"
  "S48|apps/ios/Sources/SimCompanionPhone/MessageText.swift|guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,|guard true,|swift_suite"
  # WS-W L2CAP channel managers (ADR-0008, LINK.md 5.3): a first record that is not l2cap_bind is taken as the bind ...
  "K41|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/L2capChannels.kt|if (e.bodyCase != Envelope.BodyCase.L2CAP_BIND) return refuseBind(|if (false) return refuseBind(|kotlin_suite"
  "S49|apps/ios/Sources/SimCompanionProtocol/L2capChannels.swift|guard case .l2CapBind(let b)? = e.body else {|guard case let b = e.l2CapBind, true else {|swift_suite"
  # ... the end of the control session leaves channels open ...
  "K42|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/L2capChannels.kt|for (c in all) c.finish(|for (c in all.take(0)) c.finish(|kotlin_suite"
  "S50|apps/ios/Sources/SimCompanionProtocol/L2capChannels.swift|for c in all { c.finish(|for c in all.prefix(0) { c.finish(|swift_suite"
  # ... the iPhone keeps its channels in the background (ADR-0008 decision 7) ...
  "K43|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/L2capChannels.kt|        if (inFront) return|        return|kotlin_suite"
  "S51|apps/ios/Sources/SimCompanionProtocol/L2capChannels.swift|        guard !inFront else { return }|        return|swift_suite"
  # ... a taken channel does not count as in use (renewal would cut a transfer) ...
  "K44|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/L2capChannels.kt|fun inUse(): Boolean = check.inUse()|fun inUse(): Boolean = false|kotlin_suite"
  "S52|apps/ios/Sources/SimCompanionProtocol/L2capChannels.swift|public func inUse() -> Bool { check.inUse() }|public func inUse() -> Bool { false }|swift_suite"
  # ... or an offer that expires during the channel handshake keeps its channel.
  "K45|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/L2capChannels.kt|for (o in book.expire()) {|for (o in book.expire().take(0)) {|kotlin_suite"
  "S53|apps/ios/Sources/SimCompanionProtocol/L2capChannels.swift|for o in book.expire() {|for o in book.expire().prefix(0) {|swift_suite"
  # WS-G, ADR-0008 decision 7 amendment: the kept MEDIA channel is released in the background anyway ...
  "K46|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/L2capChannels.kt|            if (c.purpose in keptInBackground) continue|            if (false) continue|kotlin_suite"
  "S54|apps/ios/Sources/SimCompanionProtocol/L2capChannels.swift|for c in Array(channels.values) where !keptInBackgroundPurposes.contains(c.purpose) {|for c in Array(channels.values) where true {|swift_suite"
  # ... any purpose (BULK) can be kept in the background ...
  "K47|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/L2capChannels.kt|if (purpose != ChannelPurpose.MEDIA) return false||kotlin_suite"
  "S55|apps/ios/Sources/SimCompanionProtocol/L2capChannels.swift|guard purpose == .media else { return false }||swift_suite"
  # ... or a kept MEDIA offer is still declined in the background.
  "K48|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/L2capChannels.kt|!foreground && offer.purpose !in keptInBackground ->|!foreground ->|kotlin_suite"
  "S56|apps/ios/Sources/SimCompanionProtocol/L2capChannels.swift|if !foreground && !keptInBackgroundPurposes.contains(offer.purpose) {|if !foreground {|swift_suite"
  # WS-G gateway glue: offers loop past one retry per call ...
  "K49|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|if (offers >= MAX_OFFERS_PER_CALL) return|if (false) return|media_suite"
  # ... the end of the call keeps the channel ...
  "K50|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|if (release) a.channel?.release()||media_suite"
  # ... or the channel's records never reach the pump.
  "K51|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|if (current === this) pump?.onMediaRecord(record)||media_suite"
  # WS-G iPhone coordinator: the engine starts before CallKit activated the audio session ...
  "S57|apps/ios/Sources/SimCompanionMedia/MediaCallCoordinator.swift|let want = callUp && channelBound && audioActive|let want = callUp && channelBound|swift_suite"
  # ... or a MEDIA offer is accepted without a CallKit call.
  "S58|apps/ios/Sources/SimCompanionMedia/MediaCallCoordinator.swift|public var acceptsMediaOffer: Bool { callUp }|public var acceptsMediaOffer: Bool { true }|swift_suite"
  # Audio r2 U1 (FRAMING.md 7.7), the media send queue: stale records are sent instead of dropped ...
  "KM1|apps/android/core/src/main/kotlin/com/example/simcompanion/core/media/MediaSendQueue.kt|while (entries.isNotEmpty() && nowMs - entries.first().atMs > maxAgeMs) {|while (false) {|core_media_suite"
  "SM1|apps/ios/Sources/SimCompanionMedia/MediaSendQueue.swift|while let head = entries.first, nowMs - head.atMs > maxAgeMs {|while let head = entries.first, nowMs - head.atMs > maxAgeMs, false {|swift_suite"
  # ... records are sent whatever the channel's backlog (a hold-up fills the transport, which closes the channel) ...
  "KM2|apps/android/core/src/main/kotlin/com/example/simcompanion/core/media/MediaSendQueue.kt|if (b >= maxBacklogFrames) {|if (false) {|core_media_suite"
  "SM2|apps/ios/Sources/SimCompanionMedia/MediaSendQueue.swift|if b >= maxBacklogFrames {|if false {|swift_suite"
  # ... the gateway sends its downlink without the queue ...
  "KM3|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|if (!sendQueue.offer(record, clock.nowMs())) return false|post { channel?.send(record) }; return true|media_suite"
  # ... or a dropped record's DISCONTINUITY is lost (a restarted sender then reads as a backward jump).
  "KM4|apps/android/core/src/main/kotlin/com/example/simcompanion/core/media/MediaSendQueue.kt|if (record.size > 2 && (record[2].toInt() and MediaConstants.FLAG_DISCONTINUITY) != 0) carry = true||core_media_suite"
  "SM3|apps/ios/Sources/SimCompanionMedia/MediaSendQueue.swift|if record.count > 2, record[2] & MediaConstants.flagDiscontinuity != 0 { carry = true }||swift_suite"
  # Audio r2 U3, the iPhone engine's lifecycle: voice processing's channel counts read as new formats, so a running
  # engine in the same rates is rebuilt (the rebuild loop) ...
  "SM4|apps/ios/Sources/SimCompanionMedia/EngineDecision.swift|public func sameGraph(_ o: EngineFormat) -> Bool { inputRate == o.inputRate && outputRate == o.outputRate }|public func sameGraph(_ o: EngineFormat) -> Bool { self == o }|swift_suite"
  # ... the engine's recovery never gives up ...
  "SM5|apps/ios/Sources/SimCompanionMedia/EngineRecovery.swift|if retriesUsed < Self.maxRetries {|if true {|swift_suite"
  # ... or a failed start leaves engineRunning set (never retried).
  "SM6|apps/ios/Sources/SimCompanionMedia/MediaCallCoordinator.swift|engineRunning = false // the start failed: only a scheduled retry or a condition change starts it again||swift_suite"
  # Audio r2 U4, iPhone capture and playout: local mute is ignored (the uplink keeps the microphone) ...
  "SM7|apps/ios/Sources/SimCompanionMedia/CallMediaPipeline.swift|public func setUplinkMuted(_ m: Bool) { lock.with { muted = m } }|public func setUplinkMuted(_ m: Bool) {}|swift_suite"
  # ... the sink node's ring ignores the stride (an interleaved input mixes channels into the uplink) ...
  "SM8|apps/ios/Sources/SimCompanionMedia/CallMediaPipeline.swift|                j += step|                j += 1|swift_suite"
  # ... or the microphone silence check never fires.
  "SM9|apps/ios/Sources/SimCompanionMedia/CaptureSilenceCheck.swift|if !silentReported && captured >= Int64(rate) * Int64(Self.silentAfterSeconds) {|if false {|swift_suite"
  # Audio r2 U6, the playout rules r2 prototyped in the reference: r2 drains a head without the QUIET hint outside a
  # forced drop (speech cut by the quiet drain).
  "PM1|packages/test-vectors/generator/gen_media_vectors.py|and self.quiet.get(self.next, False) and len(self.buf) > self.target + slack):|and len(self.buf) > self.target + slack):|media_vector_suite"
  # Audio r2 review round 1 (ids after the plan's U7 names SM10-SM13, KM8-KM11 and PM2, which stay reserved, and
  # after audio r2 lab's PM3-PM12, KM5, KM6): a new pipeline ignores the call's mute state until it is set again
  # (the first frames after a start or retry unmuted) ...
  "SM14|apps/ios/Sources/SimCompanionMedia/CallMediaPipeline.swift|muted = uplinkMuted // the state before any capture|muted = false // the state before any capture|swift_suite"
  # ... the low-water mark never forgets a large render request, nor after a downlink reset or a rebuild ...
  "SM15|apps/ios/Sources/SimCompanionMedia/CallMediaPipeline.swift|if windowRead >= readWindow { previousWindowMax = windowMax; windowMax = 0; windowRead = 0 }|if windowRead >= readWindow { windowRead = 0 }|swift_suite"
  "SM16|apps/ios/Sources/SimCompanionMedia/CallMediaPipeline.swift|public func clear() { lock.with { r = 0; w = 0; count = 0; forgetReadSizes() } }|public func clear() { lock.with { r = 0; w = 0; count = 0 } }|swift_suite"
  "SM17|apps/ios/Sources/SimCompanionMedia/CallMediaPipeline.swift|public func resetRenderSize() { ring.resetReadSizes() }|public func resetRenderSize() {}|swift_suite"
  # ... the iPhone's uplink sender posts a drain per record (the main queue's backlog grows while it stalls) ...
  "SM18|apps/ios/Sources/SimCompanionMedia/QueuedRecordSender.swift|if drainPosted { return false } // one drain waits already: it takes this record too|// one drain waits already: it takes this record too|swift_suite"
  # ... an engine restart or rebuild costs no recovery budget, or any run refills it (a start-then-stop loop forever) ...
  "SM19|apps/ios/Sources/SimCompanionMedia/EngineRecovery.swift|guard take() else { return .gaveUp } // a restart or rebuild uses the budget too|// a restart or rebuild uses the budget too|swift_suite"
  "SM20|apps/ios/Sources/SimCompanionMedia/EngineRecovery.swift|if let since = runningSinceMs, nowMs - since >= Self.stableMs { retriesUsed = 0 }|if runningSinceMs != nil { retriesUsed = 0 }|swift_suite"
  # ... the DISCONTINUITY carry flags the caller's own array (the gateway pump's record) instead of a copy ...
  "KM12|apps/android/core/src/main/kotlin/com/example/simcompanion/core/media/MediaSendQueue.kt|r = r.copyOf() // the caller's array stays as it was offered|// the caller's array is flagged in place|media_suite"
  # ... or the r2 reference drifts without the gate check noticing: the quiet drain without the depth condition, or
  # the concealment bound loosened to r1 + 2000 (both left the exit status alone before the pinned output).
  "PM13|packages/test-vectors/generator/gen_media_vectors.py|False) and len(self.buf) > self.target + slack):|False)):|media_vector_suite"
  "PM14|packages/test-vectors/generator/gen_media_vectors.py|if b[\"concealed_ms_min\"] > a[\"concealed_ms_min\"] + 20:|if b[\"concealed_ms_min\"] > a[\"concealed_ms_min\"] + 2000:|media_vector_suite"
  # WS-B liveness (LINK.md 5.1, ADR-0009 decision 4): a missed probe deadline is not a failure ...
  "KB1|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|            feed(LinkEvent.QualityDropped, epoch)|            Unit|kotlin_suite"
  "SB1|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|            feed(.qualityDropped, epoch)|            _ = epoch|swift_suite"
  # ... an event that must be acknowledged is sent without its probe ...
  "KB2|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|        sendProbe(onOutcome) // the acknowledgement|        // the acknowledgement|kotlin_suite"
  "SB2|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|        sendProbe() // the acknowledgement|        // the acknowledgement|swift_suite"
  # ... the driver's probe Pongs (also late ones) reach the app ...
  "KB3|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (i < 0) return expiredProbes.remove(correlationId)|if (i < 0) return false|kotlin_suite"
  "SB3|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|else { return consumeExpiredProbe(correlationID) }|else { return false }|swift_suite"
  # ... suspended time counts as a failure: a late probe deadline, a late grace or discovery timer, a late attempt.
  "KB4|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|val probePaused = late > LinkPolicy.CHECK_INTERVAL_MS|val probePaused = false|kotlin_suite"
  "SB4|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|let probePaused = late > Int64(LinkPolicy.checkIntervalMs)|let probePaused = false|swift_suite"
  "KB5|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|                if (waitPaused) {|                if (false) {|kotlin_suite"
  "SB5|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|                if waitPaused {|                if waitPaused && false {|swift_suite"
  "KB6|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|val attemptPaused = late > LinkPolicy.CHECK_INTERVAL_MS|val attemptPaused = false|kotlin_suite"
  "SB6|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|let attemptPaused = late > Int64(LinkPolicy.checkIntervalMs)|let attemptPaused = false|swift_suite"
  # ... the debug synthetic event is accepted with sequence 0.
  "KB7|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/CatalogueValidator.kt|if (e.syntheticEvent.seq == 0) \"synthetic_event.seq\" else null|null|kotlin_suite"
  "SB7|apps/ios/Sources/SimCompanionProtocol/CatalogueValidator.swift|if b.seq == 0 { return \"synthetic_event.seq\" }||swift_suite"
  "PB1|packages/test-vectors/generator/catalogue_reference.py|        if b[\"seq\"] == 0:|        if False:|vector_check"
  # WS-I notices for SMS recovered by the cursor sync (MESSAGES.md 5.3 companion behaviour, EV-B04-BG-1 correction):
  # the first full sync notifies its unread history ...
  "SN1|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|m.syncedThrough = highest // the first page of a first full sync: history, silent|m.syncedThrough = highest; for msg in fresh where msg.box == .inbox && !msg.read { recovery.add(msg) }|swift_suite"
  # ... the mark is not kept, so a relaunch's sync is taken for a first one and stays silent ...
  "SN2|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if s.isEmpty { noticeMarks.clear() } else { noticeMarks.save(s) }|if s.isEmpty { noticeMarks.clear() }|swift_suite"
  # ... a message notified from its sms_event (also by the previous process) is notified again by a page ...
  "SN3|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|            && !m.wasNotified(msg.id, timestampMs: msg.timestampMs) {|            {|swift_suite"
  # ... a message already held (event, then page) is notified again ...
  "SN4|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|let fresh = p.messages.filter { (messages[\$0.id] == nil|let fresh = p.messages.filter { (true|swift_suite"
  # ... CURSOR_INVALID of the SMS sync keeps the old mark (the restart would notify) ...
  "SN5|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if r.code == .cursorInvalid, answers == .sms { forgetMark() }|_ = r|swift_suite"
  # ... one recovery posts a notice for every recovered message ...
  "SN6|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if newest.count > ConversationStore.maxRecoveredNotices {|if false {|swift_suite"
  # ... unpair (or a new pairing) keeps the stored mark ...
  "SN7|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|forgetMark() // the stored SMS notice mark goes with the pairing|// the stored SMS notice mark goes with the pairing|swift_suite"
  # ... no time floor: a first sync the gateway ended early (window applied after its row limit) opens old history ...
  "SN8|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|!msg.read && msg.timestampMs >= m.floorMs|!msg.read|swift_suite"
  # ... no gap fetch: a relaunch (B7) does not fetch the rows above the mark in that session ...
  "SN9|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard !gap.done, let through = mark.syncedThrough|guard gap.done, let through = mark.syncedThrough|swift_suite"
  # ... each page posts (the summary re-posted and re-alerting, the first page's messages taking the notices) ...
  "SN10|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|return !p.hasMore_p && !gapUnderWay ? postRecovery() : []|return postRecovery()|swift_suite"
  # ... a notified id hides a later message that reuses it (deleted newest row) ...
  "SN11|apps/ios/Sources/SimCompanionPhone/SmsNoticeMark.swift|notified.contains { \$0.id == id && \$0.timestampMs == timestampMs }|notified.contains { \$0.id == id }|swift_suite"
  # ... the stored mark passes a recovery not posted yet (a process that ends first loses it) ...
  "SN12|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if let low = recovery.lowestID, let t = s.syncedThrough { s.syncedThrough = min(t, low - 1) }||swift_suite"
  # ... an explicit fetch's page moves the SMS cursor and ends the cursor sync ...
  "SN13|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|guard !fetch else { return } // an explicit fetch: its caller pages it; the cursor sync is not touched||swift_suite"
  # ... a mark below history makes the gap fetch page through that history (no search for the floor) ...
  "SN14|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|gap.locate = Locate()|_ = Locate()|swift_suite"
  # ... a probe that finds history does not raise the mark (the search never ends; a search cut short is lost) ...
  "SN15|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|m.syncedThrough = max(through, row.id)|_ = row|swift_suite"
  # ... a probe's answer is taken for a gap page (its row listed and the mark moved past rows not fetched) ...
  "SN16|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if case .probe(let from)? = request { return probePage(p, from: from) }|_ = request|swift_suite"
  # ... the first full sync stores the mark only at its last page (a sync over several sessions or processes is silent) ...
  "SN17|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|m.syncedThrough = highest // the first page of a first full sync: history, silent|m.syncedThrough = p.hasMore_p ? nil : highest|swift_suite"
  # ... the gap fetch waits for a request that timed out and was asked again ...
  "SN18|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if let last = gap.lastSent, client.fetchDataset(answering: last) != nil {|if let last = gap.requests.keys.first, client.fetchDataset(answering: last) != nil {|swift_suite"
  # ... a floor set while the iPhone's clock was ahead stays ahead (recoveries silent until the clock reaches it) ...
  "SN19|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard m.syncedThrough != nil, m.floorMs > now else { return }|guard false else { return }|swift_suite"
  # ... the floor follows a clock reading behind it at any page, while the mark may be below history (history opened) ...
  "SN20|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|let highest = p.messages.map(\\.id).max() ?? 0|let highest = p.messages.map(\\.id).max() ?? 0; if m.syncedThrough != nil, m.floorMs > nowMs() { m.floorMs = nowMs() }|swift_suite"
  # ... a gap page lists history: the page that starts the search, or a second or late answer (8.13: Load older then
  # starts below rows never listed) ...
  "SN21|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|list(p.messages.filter { \$0.timestampMs >= listedFrom })|list(p.messages)|swift_suite"
  # ... a gap request is waited for until the wall clock, set back, catches up ...
  "SN22|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if now >= gap.sentMs, now - gap.sentMs < Self.gapFetchTimeoutMs { return [] } // in flight|if now < gap.sentMs + Self.gapFetchTimeoutMs { return [] } // in flight|swift_suite"
  # ... a CURSOR_INVALID gives the session a second gap fetch allowance ...
  "SN23|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|gap = GapFetch(session: gap.session, requests: gap.requests.mapValues { _ in .stale }, pages: gap.pages, probes: gap.probes)|gap = GapFetch(session: gap.session, requests: gap.requests.mapValues { _ in .stale })|swift_suite"
  # ... or a gap fetch that can ask nothing more never ends (a cursor sync's recovery held for the rest of the session).
  "SN24|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|return gapEnded() // its last request answered or timed out|return []|swift_suite"
  # WS-I §8.11: the SMS cursor sync keeps its 90-day window until a cursor page brings a row, and "Load older
  # messages" fetches the ids just below the oldest one held (never notified); fails if ...
  # ... a CURSOR_INVALID or a relaunch's empty cursor does not bring the window back ...
  "SW1|apps/ios/Sources/SimCompanionPhone/SyncWindow.swift|if absent { smsOpen = false } // a first sync, a relaunch, CURSOR_INVALID: windowed again|_ = absent|swift_suite"
  # ... the window is sent for ever, also after a page brought a row ...
  "SW2|apps/ios/Sources/SimCompanionPhone/SyncWindow.swift|smsOpen = true // the cursor moved past a row: the sync goes on from it without the window||swift_suite"
  # ... the SMS window only without a stored cursor (the rule before WS-I 8.11: an all-old history walked at every sync) ...
  "SW3|apps/ios/Sources/SimCompanionPhone/SyncWindow.swift|guard !smsOpen, since > 0 else {|guard !smsOpen, since > 0, absent else {|swift_suite"
  # ... a gateway built before 6c3e2c2 is never detected (its cursor sync never reaches the rows inside the window) ...
  "SW4|apps/ios/Sources/SimCompanionPhone/SyncWindow.swift|} else if armed, !smsOpen {|} else if false {|swift_suite"
  # ... any empty windowed page drops the window, also when no SMS inside it was seen ...
  "SW5|apps/ios/Sources/SimCompanionPhone/SyncWindow.swift|let armed = since > 0 && (newestSeenMs ?? 0) >= since|let armed = since > 0|swift_suite"
  # ... the sync is not asked again at once when the window is dropped ...
  "SW6|apps/ios/Sources/SimCompanionPhone/SyncWindow.swift|due.insert(.sms)||swift_suite"
  # ... rows of pages are not counted as seen (only events) ...
  "SW7|apps/ios/Sources/SimCompanionPhone/SyncWindow.swift|for m in p.messages { seen(m.timestampMs) }|_ = p|swift_suite"
  # ... an SMS event is not counted as seen ...
  "SW8|apps/ios/Sources/SimCompanionPhone/SyncWindow.swift|seen(ev.message.timestampMs)|_ = ev|swift_suite"
  # ... "Load older calls" keeps the call-log window ...
  "SW9|apps/ios/Sources/SimCompanionPhone/SyncWindow.swift|return absent && !everything.contains(d) ? since : 0|return absent ? since : 0|swift_suite"
  # ... a Load older range includes the oldest held id ...
  "SO1|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|let hi = min(top - 1, UInt64(Int64.max)) // the gateway reads ids as signed 64-bit|let hi = min(top, UInt64(Int64.max)) // the gateway reads ids as signed 64-bit|swift_suite"
  # ... a Load older page lists a row above the mark at or after the floor (a lost message taken for history) ...
  "SO2|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|list(rows.filter { !Self.leftForTheSync(\$0, mark: m) })|list(rows)|swift_suite"
  # ... an empty range ends the tap instead of widening below it ...
  "SO3|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|older.empties += 1|olderTapEnded()|swift_suite"
  # ... the widening of one tap is not capped at maxOlderWidenings ...
  "SO4|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|older.empties >= Self.maxOlderWidenings|false|swift_suite"
  # ... the rest of a range the gateway cut short is skipped ...
  "SO5|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if let rest = older.pending { return .ask(rest) }||swift_suite"
  # ... a page with rows does not end the tap (more than one page per tap) ...
  "SO6|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if rows.isEmpty, older.wanted, range.lowerBound > 1 {|if older.wanted, range.lowerBound > 1 {|swift_suite"
  # ... a second answer for the same range moves what is known again (a request sent twice) ...
  "SO7|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard current else { return [] } // another answer: listed only||swift_suite"
  # ... a CURSOR_INVALID of the SMS sync keeps what was learnt about the gateway's ids ...
  "SO8|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|older = OlderFetch(session: older.session, requests: older.requests, pending: older.pending)||swift_suite"
  # ... Load older requests outlive their session ...
  "SO9|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard older.session != client.sessionNumber else { return }|guard false else { return }|swift_suite"
  # ... unanswered Load older requests are not bounded per session ...
  "SO10|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|private var olderSlotFree: Bool { older.requests.count < Self.maxOlderUnanswered }|private var olderSlotFree: Bool { true }|swift_suite"
  # ... with no SMS held a tap asks a made-up range ...
  "SO11|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard let oldest = messages.keys.min() ?? aboveMark else { return .unknown }|guard let oldest = messages.keys.min() ?? Optional(UInt64(1_000)) else { return .unknown }|swift_suite"
  # ... a Load older request without an answer never ends its tap ...
  "SO12|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|now - older.sentMs >= Self.gapFetchTimeoutMs|false|swift_suite"
  # ... the page size is not capped by the room left in the list ...
  "SO13|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|let size = min(Self.olderPageSize, Self.maxMessages - messages.count)|let size = Self.olderPageSize|swift_suite"
  # ... a cut-short range's rest is forgotten ...
  "SO14|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|older.pending = last < range.upperBound ? (last + 1)...range.upperBound : nil|older.pending = nil|swift_suite"
  # ... a refused Load older request keeps its tap waiting ...
  "SO15|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if range == older.asked {|if false {|swift_suite"
  # ... a Load older page is not routed to the older fetch ...
  "SO16|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if request == nil, let range = answersOlderFetch(e.correlationID) { return olderPage(p, range: range) }||swift_suite"
  # Fourth review of WS-I 8.11 (8.12); fails if ...
  # ... an earlier SMS request's empty answer is judged as the armed one's (the window dropped, the old history walked) ...
  "SW10|apps/ios/Sources/SimCompanionPhone/SyncWindow.swift|let armed = e.correlationID == armedID|let armed = armedID != nil|swift_suite"
  # ... after a relaunch the row at the mark is never asked (an old gateway never lists the SMS inside the window) ...
  "SW11|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if gap.done, let through = mark.syncedThrough { askMarkRowIfDue(client, mark: through) }||swift_suite"
  # ... the row at the mark is listed (an old SMS outside the window shown after a relaunch) ...
  "SW12|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if request == .markRow { return markRowPage(p) }||swift_suite"
  # ... the row at the mark is asked in every session, also once rows were seen ...
  "SW13|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard markTopsHistory, smsCursorPaged, !seenSms, !gap.markRowAsked,|guard markTopsHistory, smsCursorPaged, !gap.markRowAsked,|swift_suite"
  # ... the row at the mark (or the ids below it) is asked again and again in one session when it was deleted ...
  "SW14|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard markTopsHistory, smsCursorPaged, !seenSms, !gap.markRowAsked,|guard markTopsHistory, smsCursorPaged, !seenSms,|swift_suite"
  # ... a page's rows do not count as seen (the row at the mark asked when rows were listed) ...
  "SW15|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if !p.messages.isEmpty { seenSms = true }||swift_suite"
  # ... with no SMS held Load older starts from a mark that may still be below history (rows above it never asked) ...
  "SO17|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard markTopsHistory, let through = mark.syncedThrough, through <= UInt64(Int64.max) else { return nil }|guard let through = mark.syncedThrough, through <= UInt64(Int64.max) else { return nil }|swift_suite"
  # ... a late answer of another range with has_more is listed (rows below the rest of its range, never asked) ...
  "SO18|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if !current, p.hasMore_p { return [] } // its rows come again with the taps that reach them||swift_suite"
  # ... an SMS CURSOR_INVALID drops the rest of a cut range (rows between never asked) ...
  "SO19|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|older = OlderFetch(session: older.session, requests: older.requests, pending: older.pending)|older = OlderFetch(session: older.session, requests: older.requests)|swift_suite"
  # ... the gap fetch's end never shows the mark at the newest row (an all-old phone never loads older SMS) ...
  "SO20|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|markTopsHistory = true||swift_suite"
  # ... a CURSOR_INVALID keeps the old mark's end of history (Load older from the new, lower mark) ...
  "SO21|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|markTopsHistory = false // a new first full sync sets a new mark; its gap fetch shows where history ends again||swift_suite"
  # ... or unpair and a new pairing keep the rest of a cut range of the old pairing.
  "SO22|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|older = OlderFetch(session: older.session, requests: older.requests) // and all|// and all|swift_suite"
  # Fifth review of WS-I 8.11 (8.13); fails if ...
  # ... a gap request in flight across an SMS CURSOR_INVALID is forgotten (its history row listed, Load older below it) ...
  "SN25|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|gap = GapFetch(session: gap.session, requests: gap.requests.mapValues { _ in .stale }, pages: gap.pages, probes: gap.probes)|gap = GapFetch(session: gap.session, pages: gap.pages, probes: gap.probes)|swift_suite"
  # ... the answer to such a request is taken for a gap page (listed) ...
  "SN26|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if request == .stale { return [] }||swift_suite"
  # ... an error answering such a request ends the new mark's gap fetch for the session ...
  "SN27|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|request == .stale ? [] : gapEnded()|false ? [] : gapEnded()|swift_suite"
  # ... the row at the mark is asked before any cursor page came back (on the fixed gateway at every relaunch) ...
  "SW16|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard markTopsHistory, smsCursorPaged, !seenSms, !gap.markRowAsked,|guard markTopsHistory, !seenSms, !gap.markRowAsked,|swift_suite"
  # ... an empty cursor page never lets it be asked (an old gateway never lists the SMS inside the window) ...
  "SW17|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if answers == .sms { smsCursorPaged = true }||swift_suite"
  # ... a deleted row at the mark is never followed by the ids just below it ...
  "SW18|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if p.messages.isEmpty, !markRowGone {|if false {|swift_suite"
  # ... or only that deleted id is asked again.
  "SW19|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|let range = markRowGone ? (through > below ? through - below : 1)...through : through...through|let range = through...through|swift_suite"
  # Sixth review of WS-I 8.11 (8.14); fails if ...
  # ... the gap fetch's last page lists no row older than the floor (a new message dated below it, clock skew, waits
  # for the cursor sync: on an old gateway its walk from id 1, sessions later) ...
  "SN28|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|let listedFrom = p.hasMore_p ? m.floorMs : min(m.floorMs, windowStart)|let listedFrom = m.floorMs|swift_suite"
  # ... that last page lists its rows older than the window too (an all-old phone's history listed) ...
  "SN29|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|min(m.floorMs, windowStart)|0|swift_suite"
  # ... a page with more above it lists its rows inside the window that are older than the floor ...
  "SN30|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|let listedFrom = p.hasMore_p ? m.floorMs :|let listedFrom = false ? m.floorMs :|swift_suite"
  # ... or the Load older tap is not offered at the cursor sync's cap when nothing is older than the oldest held.
  "SO23|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if syncCapped { return true } // the tap lifts the cursor sync's cap, whatever is older||swift_suite"
  # Privacy RG18, iPhone side (PRIVACY_DATA_MAP): backlog sms_events (in the session's opening, dated before its live
  # floor) are left to the sync's recovery; fails if ...
  # ... every backlog event is notified at once again (a week of backlog on the lock screen one by one) ...
  "PI1|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|        case .live:|        case .live, .backlog:|swift_suite"
  # ... a message held from a backlog event is not new to the recovery (never notified, not even in the summary) ...
  "PI2|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|backlog[\$0.id] != nil) && seen.insert(\$0.id).inserted }|false) && seen.insert(\$0.id).inserted }|swift_suite"
  # ... an SMS received during a short link drop is no longer live (no grace before the session's start) ...
  "PI3|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|start > Self.liveEventGraceMs ? start - Self.liveEventGraceMs : 0|start|swift_suite"
  # ... the grace reaches before the pairing (an SMS received just before it notified) ...
  "PI4|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|let pairing = m.syncedThrough != nil ? min(m.floorMs, start) : start|let pairing: UInt64 = 0|swift_suite"
  # ... or the session's start is not renewed for a new session (a later session's backlog taken for live).
  "PI5|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard client.connected, noticeSession?.number != client.sessionNumber else { return }|guard client.connected, noticeSession == nil else { return }|swift_suite"
  # Privacy RC3: the command client's records are capped (settled ones dropped first, never one in flight) and wiped at
  # Unpair and a new pairing; fails if ...
  # ... nothing is ever dropped (operations, texts and numbers grow for the life of the process) ...
  "PI6|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|dropSettled(keeping: Self.maxOperations - 1) // room for this one||swift_suite"
  # ... an operation still in flight is dropped (its delivery report or call result lost) ...
  "PI7|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|now >= op.finalDeadlineMs // past its final deadline|true // past its final deadline|swift_suite"
  # ... the store keeps the copies of dropped operations ...
  "PI8|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|            store.forget(id)||swift_suite"
  # ... a dropped operation's debug body is kept ...
  "PI9|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|            bodies[id] = nil||swift_suite"
  # ... Unpair keeps the store's copies ...
  "PI10|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|        store.forgetAll()||swift_suite"
  # ... or keeps the missed calls.
  "PI11|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|        missedCalls.removeAll()||swift_suite"
  # Privacy RC4: this iPhone's unlisted sends are capped; fails if they grow without limit.
  "PI12|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if outgoing.count > Self.maxOutgoing { outgoing.removeFirst(outgoing.count - Self.maxOutgoing) }||swift_suite"
  # Privacy repair round (WS-I §8.16): RG18 does not rest on the two phones' clocks alone, the recovery's bound is per
  # session, and RC3 keeps late answers and drops the earlier pairing's cursors and status; fails if ...
  # ... after the opening the date decides alone (a live SMS dated by a gateway clock behind waits for the next session) ...
  "PI13|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard opening else { return datedLive ? .live : .doubtful }|guard opening else { return datedLive ? .live : .backlog }|swift_suite"
  # ... in the opening a live date is trusted (a backlog dated by a gateway clock ahead notified one by one) ...
  "PI14|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|return datedLive && !pairingSession ? .doubtful : .backlog|return datedLive ? .live : .backlog|swift_suite"
  # ... Unpair or a new pairing keeps the sync cursors (the earlier gateway's epoch prefix and row ids sent to the next) ...
  "PI15|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|        cursors.removeAll()||swift_suite"
  # ... doubtful event notices have no cap (the rest of a large backlog one by one) ...
  "PI16|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|case .doubtful where s.doubtful < Self.maxDoubtfulEventNotices:|case .doubtful:|swift_suite"
  # ... the pairing session's opening is not all history (a backlog dated ahead notified, up to the cap) ...
  "PI17|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|let pairingSession = m.syncedThrough == nil|let pairingSession = false && m.syncedThrough == nil|swift_suite"
  # ... an answer does not end the opening (a live SMS early in the pairing session never notified) ...
  "PI18|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|            noticeSession?.answered = true||swift_suite"
  # ... the opening never ends without an answer ...
  "PI19|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|now - s.startMs < Self.openingMaxMs|true|swift_suite"
  # ... the recovery's bound is per recovery, not per session (eight notices after a big absence) ...
  "PI20|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|let room = max(0, Self.maxRecoveredNotices - s.recovered)|let room = Self.maxRecoveredNotices|swift_suite"
  # ... a later recovery of the session posts a second summary instead of the session's one ...
  "PI21|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|anchorID: s.summary?.anchorID ?? lowest, count: (s.summary?.count ?? 0) + more)|anchorID: lowest, count: more)|swift_suite"
  # ... an operation past its final deadline goes before final ones (its late delivery report lost) ...
  "PI22|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|for pass in 0..<2 {|for pass in [1, 0] {|swift_suite"
  # ... Unpair keeps the earlier phone's status (SIM labels, operator names) ...
  "PI23|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|        deviceStatus = nil||swift_suite"
  # ... or a late sync answer of the earlier pairing sets its cursor again.
  "PI24|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|        syncRequests = [:] // a late answer of the earlier pairing sets no cursor||swift_suite"
  # Repair round after the merge (verifier findings on cac1b9f). RG18: a live SMS beyond the session's 3 doubtful notices
  # that is dated before the pairing's floor (a gateway clock behind, near the pairing) is never notified ...
  "PI25|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|case .doubtful where mark.syncedThrough != nil && msg.timestampMs < mark.floorMs:|case .doubtful where false:|swift_suite"
  # ... or each such event replaces the session's summary with a count of one.
  "PI26|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|count: (s.summary?.count ?? 0) + 1)|count: 1)|swift_suite"
  # Gateway Bluetooth off/on (B4): adapter off leaves the advertising callback registered with the platform, so the
  # start at ON is refused (ADVERTISE_FAILED_ALREADY_STARTED) and the gateway stays dark until Stop/Start.
  "KB8|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|        runCatching { stopAdvertising() } // the platform may refuse once the adapter is no longer ON||link_suite"
  # Review of eff2ab9, finding A: the framework keeps the callback registered after a failed start, so a start failure
  # reported by the platform is not released (every later start refused as already started) ...
  "KB9|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|val released = releaseRegistration()|val released = true|link_suite"
  # ... adapter off (stopAdvertising) releases only while the flag says advertising ...
  "KB10|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|        releaseRegistration() // whatever the flag says|        if (wasAdvertising) releaseRegistration()|link_suite"
  # ... a start that threw after the framework registered the callback is not released ...
  "KB11|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|            releaseRegistration() // a start that threw may have registered the callback||link_suite"
  # ... or a refusal as already started is started again without limit (a loop, not one more start).
  "KB12|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|ADVERTISE_FAILED_ALREADY_STARTED && !wasStartAfterAlreadyStarted && released &&|ADVERTISE_FAILED_ALREADY_STARTED && released &&|link_suite"
  # Finding B: a service the platform refuses later (onServiceAdded) at adapter ON is only reported, never tried again.
  "KB13|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|                } else if (adapterOnTry > 0) {|                } else if (false) {|link_suite"
  # Finding C: a start refused by openGattServer or addService keeps following the adapter (it opens a server at the
  # next ON) ...
  "KB14|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|openServer()?.let { reason -> dropServer(); stopFollowingAdapter(); listener.onTransportError(reason); return false }|openServer()?.let { reason -> dropServer(); listener.onTransportError(reason); return false }|link_suite"
  # ... advertising is attempted while the adapter is OFF or TURNING_ON (the check narrowed to TURNING_OFF) ...
  "KB15|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|if (adapter != null && adapter.state != BluetoothAdapter.STATE_ON) {|if (adapter != null && adapter.state == BluetoothAdapter.STATE_TURNING_OFF) {|link_suite"
  # ... or the refused start keeps its half-open server (addService refused) open.
  "KB16|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|reason -> dropServer(); stopFollowingAdapter()|reason -> stopFollowingAdapter()|link_suite"
  # Review of 0b53efd: the one more start after a refusal as already started runs although discovery was turned off
  # before the posted refusal arrived ...
  "KB17|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|advertisingWanted && serviceReady && central == null && bluetoothOn && !closed|serviceReady && central == null && bluetoothOn && !closed|link_suite"
  # ... while a central is connected ...
  "KB18|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|serviceReady && central == null && bluetoothOn && !closed|serviceReady && bluetoothOn && !closed|link_suite"
  # ... only once per transport: a new start never resets the mark of the one more start (never again, not never twice
  # in a row) ...
  "KB19|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|        startAfterAlreadyStarted = afterAlreadyStarted|        if (afterAlreadyStarted) startAfterAlreadyStarted = true|link_suite"
  # ... or before the service of the server opened at ON is registered.
  "KB20|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|advertisingWanted && serviceReady && central == null|advertisingWanted && central == null|link_suite"
  # Gateway sync window (min_timestamp_ms, MESSAGES.md 5.3): the window applied after the page limit again (the
  # defect: an empty or short final page while rows inside the window remain), for SMS, call log after a cursor and
  # recent calls ...
  "KS1|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|else data.smsAfter(last, size + 1, minDateMs = minDate)|else data.smsAfter(last, size + 1, minDateMs = 0).filter { it.dateMillis >= minDate }|app_suite"
  "KS2|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|else data.callLogAfter(last, size + 1, minDateMs = minDate)|else data.callLogAfter(last, size + 1, minDateMs = 0).filter { it.dateMillis >= minDate }|app_suite"
  "KS3|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|data.callLogNewest(size, minDateMs = minDate, maxId = top)|data.callLogNewest(size, minDateMs = 0, maxId = top).filter { it.dateMillis >= minDate }|app_suite"
  # ... the window ignored ...
  "KS4|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|val minDate = if (r.minTimestampMs < 0) Long.MAX_VALUE else r.minTimestampMs|val minDate = 0L|app_suite"
  # ... an explicit fetch windowed, or a fetched range not cut to itself (ids sent twice across a gap) ...
  "KS5|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|data.smsAfter(a, n, minDateMs = 0)|data.smsAfter(a, n, minDateMs = minDate)|app_suite"
  "KS6|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|data.callLogAfter(a, n, minDateMs = 0)|data.callLogAfter(a, n, minDateMs = minDate)|app_suite"
  "KS7|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|out += after(first - 1, span).filter { id(it) in first..last }|out += after(first - 1, span)|app_suite"
  # ... the window dropped from the provider queries, from one reader, or from the glue to the readers ...
  "KS8|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/common/ProviderSelection.kt|if (minDateMs > 0) { sql +=|if (false) { sql +=|reader_suite"
  "KS9|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/sms/SmsProvider.kt|afterIdInWindow(id, minDateMs,|afterIdInWindow(id, 0,|reader_suite"
  "KS10|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/calllog/CallLogReader.kt|afterIdInWindow(afterId, minDateMs,|afterIdInWindow(afterId, 0,|reader_suite"
  "KS11|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandHost.kt|g.smsReader.after(afterId.coerceAtLeast(0), limit, minDateMs)|g.smsReader.after(afterId.coerceAtLeast(0), limit)|reader_suite"
  "KS12|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandHost.kt|g.callLog.since(0, limit, minDateMs, upToId = maxId)|g.callLog.since(0, limit, upToId = maxId)|reader_suite"
  # ... or the call log's read after id 0 is the newest rows again (a fetch from id 1 reads the wrong rows).
  "KS13|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/calllog/CallLogReader.kt|read(id.coerceAtLeast(0), newest = false,|read(id.coerceAtLeast(0), newest = true,|reader_suite"
  # Recent calls (empty call-log cursor, spec 18): the cursor at the page's last row again, so old-dated rows written
  # later are paged through as new calls (verifier finding); a page cut by the byte budget jumping past unsent calls;
  # the highest id read after the page (a call written in between passed); an empty page moving the cursor ...
  "KS14|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|recent && top != null && pageTop != null && !more0 -> maxOf(pageTop, top)|recent && top != null && pageTop != null && !more0 -> pageTop|app_suite"
  "KS15|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|pageTop != null && !more0 -> maxOf|pageTop != null -> maxOf|app_suite"
  "KS16|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|-> maxOf(pageTop, top)|-> maxOf(pageTop, data.callLogMaxId() ?: top)|app_suite"
  "KS17|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|recent && top != null && pageTop != null && !more0 -> maxOf(pageTop, top)|recent && top != null && !more0 -> maxOf(pageTop ?: top, top)|app_suite"
  # ... or the id bound / highest id lost in the builder, the reader or the glue.
  "KS18|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/common/ProviderSelection.kt|if (atMostId != null) { sql +=|if (false) { sql +=|reader_suite"
  "KS19|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/calllog/CallLogReader.kt|atMostId = upToId)|atMostId = null)|reader_suite"
  "KS20|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandHost.kt|g.callLog.since(0, limit, minDateMs, upToId = maxId)|g.callLog.since(0, limit, minDateMs)|reader_suite"
  "KS21|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/calllog/CallLogReader.kt|\${CallLog.Calls._ID} DESC\")|\${CallLog.Calls._ID} ASC\")|reader_suite"
  # D22 contacts (ADR-0010 B1; MESSAGES.md 5.3 "Contacts: identity, revision and changes"). KC: the gateway. The opaque
  # id unsalted (linkable across pairings), the raw lookup key sent as the id, a revision that never changes ...
  "KC1|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/contacts/Contacts.kt|update(salt())|update(ByteArray(0))|reader_suite"
  "KC2|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/contacts/Contacts.kt|ids.of(it.lookup, epoch)|it.lookup.orEmpty()|reader_suite"
  "KC3|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/contacts/Contacts.kt|ids.revision(revisions[it.id].orEmpty(), epoch)|0L|reader_suite"
  # ... (review n2, n3) the formula's domain tag, a separator byte or the pairing epoch dropped (the fixed outputs in
  # ContactsReaderTest catch each; without the epoch a salt written again by a read racing Unpair links two pairings) ...
  "KC15|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/contacts/Contacts.kt|update(domain)||reader_suite"
  "KC16|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/contacts/Contacts.kt|update(0) // ends the domain tag|// ends the domain tag|reader_suite"
  "KC17|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/contacts/Contacts.kt|update(epoch.toByteArray(Charsets.UTF_8))||reader_suite"
  # ... a refused read answered as an empty page (the iPhone must never delete on it) ...
  "KC4|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|val all = data.contacts(epoch)?.sortedBy { it.contactId } ?: return null|val all = (data.contacts(epoch) ?: emptyList()).sortedBy { it.contactId }|app_suite"
  # ... (review M1) a stable id two aggregates share sent twice (every validator rejects that page: sync stalls), or
  # compared as text so that one in upper case slips through ...
  "KC18|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|val id = c.stableId.lowercase()|val id = c.stableId.lowercase() + c.contactId|app_suite"
  "KC19|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|val id = c.stableId.lowercase()|val id = c.stableId|app_suite"
  # ... (review m7) one fetch series reading the whole book per page, or a kept read served after the book changed ...
  "KC20|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|if (version.isNotEmpty()) contactsRead = ContactsRead(epoch, version, now, unique)||app_suite"
  "KC21|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|r.epoch == epoch && r.version == version && now - r.atMs < CONTACTS_READ_KEEP_MS|true|app_suite"
  # ... provider noise reported (no version check), no upper bound on the debounce (a long sync never reported), no
  # quiet period (one report per change of a burst), the pairing's first session reporting, no check at activation
  # (an edit made while no session ran never reported) ...
  "KC5|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|if (seen == version) return||app_suite"
  "KC6|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|val delay = minOf(CONTACTS_QUIET_MS, (first + CONTACTS_MAX_DELAY_MS - now).coerceAtLeast(0))|val delay = CONTACTS_QUIET_MS|app_suite"
  "KC7|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|val delay = minOf(CONTACTS_QUIET_MS, (first + CONTACTS_MAX_DELAY_MS - now).coerceAtLeast(0))|val delay = (first + CONTACTS_MAX_DELAY_MS - now).coerceAtLeast(0)|app_suite"
  "KC8|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|if (seen != null && !sendDatasetChanged(SyncDataset.SYNC_DATASET_CONTACTS)) return|if (!sendDatasetChanged(SyncDataset.SYNC_DATASET_CONTACTS)) return|app_suite"
  # ... (review m1) the version recorded although its dataset_changed could not be sent (never sent again) ...
  "KC22|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|if (seen != null && !sendDatasetChanged(SyncDataset.SYNC_DATASET_CONTACTS)) return|if (seen != null) sendDatasetChanged(SyncDataset.SYNC_DATASET_CONTACTS)|app_suite"
  "KC9|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|checkContactsVersion() // contacts edited while no session ran|// contacts edited while no session ran|app_suite"
  # ... the pairing's contacts version kept at Unpair, the id salt kept at Unpair (PRIVACY_DATA_MAP G26), a malformed
  # id put on the wire ...
  "KC10|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandSupport.kt|store.keys(EventSequence.CONTACTS_KEY_PREFIX)) - kept|emptySet<String>()) - kept|app_suite"
  "KC11|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandHost.kt|runCatching { app.telephonyGraph().contactIdSalt.forget() }|runCatching { }|privacy_suite"
  "KC12|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/WireMapping.kt|?.takeIf { it.size == STABLE_ID_BYTES }||app_suite"
  # ... or the catalogue rule on Contact.stable_id (unique, empty or contact_stable_id_bytes) lost in either validator.
  "KC13|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/CatalogueValidator.kt|(!sid.isEmpty && !seenStable.add(sid))|(false)|kotlin_suite"
  "KC14|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/CatalogueValidator.kt|sid.size() != CatalogueLimits.CONTACT_STABLE_ID_BYTES)|false)|kotlin_suite"
  "SC1|apps/ios/Sources/SimCompanionProtocol/CatalogueValidator.swift|(!sid.isEmpty && !seenStable.insert(sid).inserted)|false|swift_suite"
  "SC2|apps/ios/Sources/SimCompanionProtocol/CatalogueValidator.swift|sid.count == CatalogueLimits.contactStableIdBytes|true|swift_suite"
  # SC: the iPhone's provided contacts (switch 3). An empty read emptying the stored list, two items with one id, ids
  # from the gateway's row id although a stable id came (a re-aggregated contact deleted and added again) ...
  "SC3|apps/ios/Sources/SimCompanionPhone/ProvidedContacts.swift|guard !items.isEmpty else { return .keep(.emptyRead) } // a stored list is never emptied by a read||swift_suite"
  "SC4|apps/ios/Sources/SimCompanionPhone/ProvidedContacts.swift|seen.insert(i.id).inserted else { continue }|true else { continue }|swift_suite"
  "SC5|apps/ios/Sources/SimCompanionPhone/ProvidedContacts.swift|let id = c.stableID.count == CatalogueLimits.contactStableIdBytes|let id = false|swift_suite"
  # ... the extension's change anchors of another list, or older than the log, taken as current; a content page of an
  # older generation served ...
  "SC6|apps/ios/Sources/SimCompanionPhone/ProvidedContacts.swift|m.scope == list.scope, m.base >= list.logBase,|m.base >= list.logBase,|swift_suite"
  "SC7|apps/ios/Sources/SimCompanionPhone/ProvidedContacts.swift|m.scope == list.scope, m.base >= list.logBase,|m.scope == list.scope,|swift_suite"
  "SC8|apps/ios/Sources/SimCompanionPhone/ProvidedContacts.swift|if let marker, Marker(marker) != current { return .expired }||swift_suite"
  # ... the re-read deaf to dataset_changed(CONTACTS), looping on a page below its start, handing over a refused read
  # as complete, not reading after the clock went back, a continuation not sent taken as nothing, no bound, a late
  # message id restarting a read the session end dropped.
  "SC9|apps/ios/Sources/SimCompanionPhone/ContactsReread.swift|if d.dataset == .contacts { wanted = true }||swift_suite"
  "SC10|apps/ios/Sources/SimCompanionPhone/ContactsReread.swift|max(), last >= from,|max(),|swift_suite"
  "SC11|apps/ios/Sources/SimCompanionPhone/ContactsReread.swift|return .finished(fail(.refused))|return .finished(.complete(collected))|swift_suite"
  "SC12|apps/ios/Sources/SimCompanionPhone/ContactsReread.swift|if nowMs < list.readAtMs { return true } // the clock went back|if nowMs < list.readAtMs { return false } // the clock went back|swift_suite"
  "SC13|apps/ios/Sources/SimCompanionPhone/ContactsReread.swift|return continuing ? fail(.interrupted, again: true) : nil|return nil|swift_suite"
  "SC14|apps/ios/Sources/SimCompanionPhone/ContactsReread.swift|collected.count >= ProvidedContactsPlanner.maxItems {|false {|swift_suite"
  "SC15|apps/ios/Sources/SimCompanionPhone/ContactsReread.swift|guard sending else { return nil } // the session ended meanwhile||swift_suite"
  # ... (review m6) a first fetch before the session's authorization (its own device_status), no request time-out
  # or one a millisecond late; (review m1) a gap in event_seq that does not ask for a read ...
  "SC16|apps/ios/Sources/SimCompanionPhone/ContactsReread.swift|guard wanted, !reading, authorizedSession == session, serves else { return nil }|guard wanted, !reading else { return nil }|swift_suite"
  "SC17|apps/ios/Sources/SimCompanionPhone/ContactsReread.swift|guard let deadline = deadlineMs, nowMs >= deadline else { return nil }|guard let deadline = deadlineMs, nowMs > deadline else { return nil }|swift_suite"
  "SC18|apps/ios/Sources/SimCompanionPhone/ContactsReread.swift|if seq != last + 1 { wanted = true }||swift_suite"
  # ... (review M2) switch 3 decided before the first unlock (UserDefaults reads nothing: a provider turned on is
  # disabled), a manager that fails taken as off, a failed disable() forgotten, an off decided but not recorded ...
  "SC19|apps/ios/Sources/SimCompanionPhone/ContactsProviderPolicy.swift|guard protectedDataAvailable, !callInFlight else { return nil }|guard !callInFlight else { return nil }|swift_suite"
  "SC20|apps/ios/Sources/SimCompanionPhone/ContactsProviderPolicy.swift|isEnabled != false {|isEnabled == true {|swift_suite"
  "SC21|apps/ios/Sources/SimCompanionPhone/ContactsProviderPolicy.swift|if ok && !settings.contactsProvider { settings.contactsProviderDisablePending = false }|settings.contactsProviderDisablePending = false|swift_suite"
  "SC22|apps/ios/Sources/SimCompanionPhone/ContactsProviderPolicy.swift|if disable { turningOff(settings) }||swift_suite"
  # ... (review m5) the good list file deleted when an atomic write fails.
  "SC23|apps/ios/Sources/SimCompanionPhone/ProvidedContacts.swift|do { try write() } catch { return false }|do { try write() } catch { remove(); return false }|swift_suite"
  # KP/SP: the central's pending work in the link drivers (ws-g/ios-connect-pending; named KB8-KB20 / SB8-SB26 on that
  # branch before its merge with main, whose KB8-KB20 above are the gateway's GATT transport).
  # Pending work of the central (LINK.md 5.1 "Pending work"; EV-B04-BG-1 B9): a deadline before link up; no GATT setup
  # limit after link up (CONNECTING, then in an attempt); the back-off with nothing pending; a discovery during the
  # back-off ignored; a stop that leaves the pending connect; a restored pending connect dropped; a pending connect
  # that a newer advertisement of another peripheral does not replace.
  "KP1|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|LinkPolicy.GATT_SETUP_TIMEOUT_MS else return armRefresh()|LinkPolicy.GATT_SETUP_TIMEOUT_MS else LinkPolicy.GATT_SETUP_TIMEOUT_MS|kotlin_suite"
  "SP1|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|if isCentral && !linkIsUp { return armRefresh() }||swift_suite"
  "KP2|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|        armStateTimer() // from link up: the GATT setup limit|        // from link up: the GATT setup limit|kotlin_suite"
  "SP2|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|        armStateTimer() // from link up: the GATT setup limit|        // from link up: the GATT setup limit|swift_suite"
  "KP3|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|endAttempt(\"service discovery and subscribing timed out\")|Unit|kotlin_suite"
  "SP3|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|self.endAttempt(\"service discovery and subscribing timed out\")||swift_suite"
  "KP4|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (isCentral) lookAgain()|Unit|kotlin_suite"
  "SP4|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|if isCentral { lookAgain() }||swift_suite"
  "KP5|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|machine.state == LinkState.RECONNECTING && isCentral && !attemptRunning -> peerFoundInBackoff()|machine.state == LinkState.RECONNECTING && isCentral && !attemptRunning && false -> peerFoundInBackoff()|kotlin_suite"
  "SP5|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|} else if self.machine.state == .reconnecting && self.isCentral && !self.attemptRunning {|} else if self.machine.state == .reconnecting && self.isCentral && !self.attemptRunning && false {|swift_suite"
  "KP6|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|// Nothing is left pending once the link stops: a pending connect (also one with a start delay) is cancelled|connectOpen = false|kotlin_suite"
  "SP6|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|// Nothing is left pending once the link stops: a pending connect (also one with a start delay) is cancelled|connectOpen = false|swift_suite"
  "SP7|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|case .connecting: return sessionWillRun ? .keepPendingConnect : .cancelPendingConnect|case .connecting: return .dropConnection|swift_suite"
  "SP8|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|case .connectPending: return samePeripheral ? .keep : .replacePendingConnect|case .connectPending: return .keep|swift_suite"
  # Review of ws-g/ios-connect-pending: connects to a peer that keeps failing them are not paced (after a failed
  # connection, then after a failed attempt); an attempt's scan window ends a pending connect; a pending connect that
  # stays pending is never re-issued (by its timer, or when the app comes to the front); the peripheral takes the
  # central's link-up path; a Bluetooth reset leaves a held gateway or pending connect; the session's transport
  # connects without the driver's ask, or never to the gateway it holds; a restored pending connect is kept with no
  # session (SP23, added in round 2); a restored scan is stopped while a transport scans.
  "KP7|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (failedAfterFound == 0) {|if (true) {|kotlin_suite"
  "SP9|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|if failedAfterFound == 0 {|if true {|swift_suite"
  "KP8|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|failedAfterFound++ // CONNECTING and later|Unit // CONNECTING and later|kotlin_suite"
  "SP10|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|failedAfterFound += 1 // CONNECTING and later|_ = from // CONNECTING and later|swift_suite"
  "KP9|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (isCentral && peerWasFound) failedAfterFound++|Unit|kotlin_suite"
  "SP11|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|if isCentral && peerWasFound { failedAfterFound += 1 }|_ = peerWasFound|swift_suite"
  "KP10|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|attemptStage != AttemptStage.LOOKING) return@post|!attemptRunning) return@post|kotlin_suite"
  "SP12|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|guard let self, self.machine.state == .reconnecting, self.attemptStage == .looking else { return }|guard let self, self.machine.state == .reconnecting, self.attemptRunning else { return }|swift_suite"
  "KP11|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (!connectIsPending) return@post|if (true) return@post|kotlin_suite"
  "SP13|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|guard let self, self.connectIsPending else { return }|guard let self, self.connectIsPending, false else { return }|swift_suite"
  "KP12|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|fun refreshPendingConnect() = post { if (connectIsPending) refresh(\"asked by the app\") }|fun refreshPendingConnect() = post { }|kotlin_suite"
  "SP14|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|post { if self.connectIsPending { self.refresh(\"asked by the app\") } }|post { }|swift_suite"
  "KP13|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (!isCentral) { // the peripheral: the central's connection, without the central's pending work|if (false) {|kotlin_suite"
  "SP15|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|guard self.isCentral else { // the peripheral: the central's connection, without the central's pending work|guard true else {|swift_suite"
  "SP16|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|case .found, .connectPending, .linkUp: return .endPendingWork|case .found, .connectPending, .linkUp: return .waitForBluetooth|swift_suite"
  "SP17|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|case .looking: return connectAsked ? .connect : .holdForConnect|case .looking: return .connect|swift_suite"
  "SP18|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|public static func connectsOnOpen(at stage: Stage?) -> Bool { stage == .found }|public static func connectsOnOpen(at stage: Stage?) -> Bool { false }|swift_suite"
  "SP19|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|return transportScanning|return false|swift_suite"
  # Review round 2: a discovery during a paced back-off connects without its start delay (no pacing), or is held with
  # no connect (nothing left that can wake a suspended app, the B9 symptom again), or the back-off's end is not
  # recorded (start delay 0); the no-session case of a restored pending connect (its own entry, finding 8).
  "KP14|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|attemptFoundPeer(rest)|attemptFoundPeer()|kotlin_suite"
  "SP20|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|attemptFoundPeer(startDelayMs: rest)|attemptFoundPeer()|swift_suite"
  "KP15|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|        attemptFoundPeer(rest)|        Unit|kotlin_suite"
  "SP21|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|        attemptFoundPeer(startDelayMs: rest)||swift_suite"
  "KP16|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|backoffEndsMs = clock.nowMs() + delay|backoffEndsMs = clock.nowMs()|kotlin_suite"
  "SP22|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|backoffEndsMs = clock.nowMs() + delay|backoffEndsMs = clock.nowMs()|swift_suite"
  "SP23|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|case .connecting: return sessionWillRun ? .keepPendingConnect : .cancelPendingConnect|case .connecting: return .keepPendingConnect|swift_suite"
  # Review round 3, retargeted in round 4: a refresh timer refreshes at once, ahead of a link up queued behind it (a
  # completed connection cancelled; round 4: also when the timer ran on time or at most check_interval_ms late), or its
  # grace is a new full window instead of one turn (no refresh in the wake that ran it).
  "KP17|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|refreshAfterATurn(late = clock.nowMs() - dueMs)|refresh(\"no link up\")|kotlin_suite"
  "SP24|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|self.refreshAfterATurn(late: self.clock.nowMs() - dueMs)|self.refresh(\"no link up\")|swift_suite"
  "KP18|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|refreshTimer = clock.schedule(0L) {|refreshTimer = clock.schedule(LinkPolicy.DISCOVERY_TIMEOUT_MS.toLong()) {|kotlin_suite"
  "SP25|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|refreshTimer = clock.schedule(afterMs: 0) { [weak self] in|refreshTimer = clock.schedule(afterMs: Int64(LinkPolicy.discoveryTimeoutMs)) { [weak self] in|swift_suite"
  # Review round 3: a connect that replaces a paced one starts at once (its pacing lost).
  "SP26|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|startsAtMs > nowMs ? startsAtMs - nowMs : 0|0|swift_suite"
  # Review round 4: the refresh window counts from the driver's ask, not from the connect the port issued (a scan report
  # late in the window, or one that wakes the app with the refresh timer overdue, starts a connect the refresh cancels),
  # or a connect issued with a start delay gets no more than one window.
  "KP19|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|fun onConnectStarted(startDelayMs: Long = 0L) = post { if (connectIsPending) armRefresh(maxOf(0L, startDelayMs)) }|fun onConnectStarted(startDelayMs: Long = 0L) = post { }|kotlin_suite"
  "SP27|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|post { if self.connectIsPending { self.armRefresh(startDelayMs: max(0, startDelayMs)) } }|post { }|swift_suite"
  "KP20|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (connectIsPending) armRefresh(maxOf(0L, startDelayMs)) }|if (connectIsPending) armRefresh() }|kotlin_suite"
  "SP28|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|self.armRefresh(startDelayMs: max(0, startDelayMs))|self.armRefresh()|swift_suite"
  # The central's rejection back-off (LINK.md 5.1 "Pending work", EV-B04-BG-2 F7): a definitive session-setup failure is not
  # counted, no peer is ever passed over (review round 6: this replaced the round-5 hold), a connect ignores the back-off,
  # the delay does not grow, the port is never told to pass the peer over (review round 7: for one back-off cap) ...
  "KP21|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|            noteSetupRejected() // before the listener: the app restarts discovery from its DISCONNECTED status|            Unit|kotlin_suite"
  "SP29|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|            noteSetupRejected() // before the listener: the app restarts discovery from its DISCONNECTED status|            _ = event|swift_suite"
  "KP22|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (ofPeer < LinkPolicy.REJECTION_EXCLUDE_AFTER_IN_A_ROW) {|if (true) {|kotlin_suite"
  "SP30|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|guard ofPeer >= LinkPolicy.rejectionExcludeAfterInARow else {|guard false else {|swift_suite"
  "KP23|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|val delay = maxOf(startDelayMs, rest)|val delay = startDelayMs|kotlin_suite"
  "SP31|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|let delay = max(startDelayMs, rest)|let delay = startDelayMs|swift_suite"
  "KP24|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|LinkPolicy.REJECTION_BACKOFF_BASE_MS.toLong() shl exp|LinkPolicy.REJECTION_BACKOFF_BASE_MS.toLong()|kotlin_suite"
  "SP32|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|Int64(LinkPolicy.rejectionBackoffBaseMs) << Int64(exp)|Int64(LinkPolicy.rejectionBackoffBaseMs)|swift_suite"
  "KP25|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|        port.excludeLastPeer(window)|        Unit|kotlin_suite"
  "SP33|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|        port.excludeLastPeer(forMs: window)|        _ = window|swift_suite"
  # ... the app's reset (front, new pairing), an authenticated READY or Stop resets nothing, or any return to DISCONNECTED
  # counts (a timeout's exhausted attempts too).
  "KP26|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|post { clearRejections(why) }|post { }|kotlin_suite"
  "SP34|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|post { self.clearRejections(why) }|post { _ = why }|swift_suite"
  "KP27|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (session?.authenticated == true) clearRejections(\"authenticated READY\")|Unit|kotlin_suite"
  "SP35|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|if session?.authenticated == true { clearRejections(\"authenticated READY\") }|_ = session|swift_suite"
  "KP28|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|        clearRejections(\"stop\")|        Unit|kotlin_suite"
  "SP36|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|            self.clearRejections(\"stop\")|            _ = self|swift_suite"
  "KP29|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|out.to == LinkState.DISCONNECTED && isSetupRejection(event)|out.to == LinkState.DISCONNECTED|kotlin_suite"
  "SP37|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|out.to == .disconnected && Self.isSetupRejection(event)|out.to == .disconnected|swift_suite"
  # ... what the app shows of it (review round 5): the count or the peers passed over read as none.
  "KP30|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|val rejectedHandshakesInARow: Int get() = rejectionsInARow|val rejectedHandshakesInARow: Int get() = 0|kotlin_suite"
  "SP38|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|public var rejectedHandshakesInARow: Int { rejectionsInARow }|public var rejectedHandshakesInARow: Int { 0 }|swift_suite"
  "KP31|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|val peersExcludedAfterRejections: Int get() = excludedPeers.size|val peersExcludedAfterRejections: Int get() = 0|kotlin_suite"
  "SP39|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|public var peersExcludedAfterRejections: Int { excludedPeers.count }|public var peersExcludedAfterRejections: Int { 0 }|swift_suite"
  # ... a reset does not readmit the peers passed over (the paired gateway, once passed over, stays so after the app came
  # to the front), or the iPhone's scan rule still holds or connects to a peripheral passed over (review round 6).
  "KP32|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (excludedPeers.isNotEmpty()) port.readmitExcludedPeers()|Unit|kotlin_suite"
  "SP40|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|if !excludedPeers.isEmpty { port.readmitExcludedPeers() }|_ = excludedPeers|swift_suite"
  "SP41|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|if excluded { return .ignore }|_ = excluded|swift_suite"
  # ... or a state update to unknown keeps the restored peripherals listed, while the transports fail on it (review
  # round 6, the behaviour before it).
  "SP42|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|public static func forgetsRestored(in state: ManagerState) -> Bool { state != .poweredOn }|public static func forgetsRestored(in state: ManagerState) -> Bool { state != .poweredOn && state != .unknown }|swift_suite"
  # ... per peer (review round 7): one count for every peer again (a stray's twelve pass the paired gateway over at the
  # gateway's first rejection), a failure of this side before the peer sent anything (its key read) is held against the
  # peer, or the flag that tells them apart is never set or kept from the last connection ...
  "SP43|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|let ofPeer = (rejectionsOfPeer[peer] ?? 0) + 1|let ofPeer = rejectionsInARow|swift_suite"
  "KP33|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|val ofPeer = (rejectionsOfPeer[peer] ?: 0) + 1|val ofPeer = rejectionsInARow|kotlin_suite"
  "SP44|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|guard peerSentRecord else {|guard true else {|swift_suite"
  "KP34|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (!peerSentRecord) {|if (false) {|kotlin_suite"
  "SP48|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|peerSentRecord = true|_ = channel|swift_suite"
  "KP37|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|peerSentRecord = true|Unit|kotlin_suite"
  "SP49|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|        peerSentRecord = false||swift_suite"
  "KP38|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|        peerSentRecord = false|        Unit|kotlin_suite"
  # ... only a peer's twelfth passes it over (a later rejection no longer starts its window again), a second peer passed
  # over makes the app forget the first, or a window never ends (the paired gateway stays passed over after a peer
  # advertised from its address, until a person acts).
  "SP45|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|guard ofPeer >= LinkPolicy.rejectionExcludeAfterInARow else {|guard ofPeer == LinkPolicy.rejectionExcludeAfterInARow else {|swift_suite"
  "KP35|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (ofPeer < LinkPolicy.REJECTION_EXCLUDE_AFTER_IN_A_ROW) {|if (ofPeer != LinkPolicy.REJECTION_EXCLUDE_AFTER_IN_A_ROW) {|kotlin_suite"
  "SP46|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|excludedPeers.insert(peer)|excludedPeers = [peer]|swift_suite"
  "KP36|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|excludedPeers += peer|run { excludedPeers.clear(); excludedPeers += peer }|kotlin_suite"
  "SP47|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|public mutating func passOver(_ id: ID, forMs: Int64, nowMs: Int64) { untilMs[id] = nowMs + max(0, forMs) }|public mutating func passOver(_ id: ID, forMs: Int64, nowMs: Int64) { untilMs[id] = .max }|swift_suite"
  # EV-B04-BG-3 F12 (options A to E): KB47-KB57, KP59-KP72, SP74-SP99 and PB90-PB91 (PB77-PB78 on their branch,
  # renumbered at the merge with the run tooling branch, whose second review round took PB77-PB89), numbered above the
  # ids of the refusal work (up to KB46, KP58, SP73: on main and ws-r/refusal-owner) and of the run tooling branch
  # (PB43-PB89). KB58/KB59 (F12's central connection must not end the gateway's idle pause either) were added after the
  # merge with the refusal work. The duplicate-id check after this list stops a run in which two entries share an id.
  # Option C: the GATT setup after link up is bounded by gatt_setup (20 s), no longer by connect
  # (10 s, now only an attempt's scan window); the bite: CONNECTING's timer from link up, or a reconnect attempt's
  # limit from its link up, back at 10 s ...
  "KP59|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|!isCentral) LinkPolicy.GATT_SETUP_TIMEOUT_MS else return armRefresh()|!isCentral) LinkPolicy.CONNECT_TIMEOUT_MS else return armRefresh()|kotlin_suite"
  "SP77|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|            ms = LinkPolicy.gattSetupTimeoutMs|            ms = LinkPolicy.connectTimeoutMs|swift_suite"
  "KP60|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|attemptTimer = clock.schedule(LinkPolicy.GATT_SETUP_TIMEOUT_MS.toLong()) {|attemptTimer = clock.schedule(LinkPolicy.CONNECT_TIMEOUT_MS.toLong()) {|kotlin_suite"
  "SP78|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|attemptTimer = clock.schedule(afterMs: Int64(LinkPolicy.gattSetupTimeoutMs)) { [weak self] in|attemptTimer = clock.schedule(afterMs: Int64(LinkPolicy.connectTimeoutMs)) { [weak self] in|swift_suite"
  # ... the mirrors drift from constants.json (negotiate back at 5 s) ...
  "KP61|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/ProtocolConstants.kt|const val NEGOTIATE_TIMEOUT_MS: Int = 15_000|const val NEGOTIATE_TIMEOUT_MS: Int = 5_000|kotlin_suite"
  "SP79|apps/ios/Sources/SimCompanionProtocol/ProtocolConstants.swift|public static let negotiateTimeoutMs = 15_000|public static let negotiateTimeoutMs = 5_000|swift_suite"
  # ... or the gateway's subscribe guard is a literal 10 s again, shorter than the iPhone's GATT setup limit.
  "KB52|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|const val SUBSCRIBE_TIMEOUT_MS = LinkPolicy.GATT_SETUP_TIMEOUT_MS.toLong()|const val SUBSCRIBE_TIMEOUT_MS = 10_000L|link_suite"
  # EV-B04-BG-3 F12, option B: the gateway reports link up at the central's connection (before it subscribes); the bite:
  # a central's connection during the back-off is closed at its subscription again ...
  "KP62|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (!attemptRunning) startAttemptNow(\"central connected\")|if (!attemptRunning) return|kotlin_suite"
  "SP80|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|if !attemptRunning { startAttemptNow(\"central connected\") }|if !attemptRunning { return }|swift_suite"
  # ... the gateway's attempt is bounded from its start again, not from the central's connection ...
  "KP63|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|        attemptLinkUp() // the attempt's limit counts from the central's connection|        Unit // the attempt's limit counts from the central's connection|kotlin_suite"
  "SP81|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|        attemptLinkUp() // the attempt's limit counts from the central's connection|        _ = attemptRunning // the attempt's limit counts from the central's connection|swift_suite"
  # ... a central gone before subscribing leaves the gateway's attempt waiting out its limit ...
  "KP64|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|endAttempt(\"the central disconnected before subscribing\")|Unit|kotlin_suite"
  "SP82|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|self.endAttempt(\"the central disconnected before subscribing\")||swift_suite"
  # ... a central that never subscribes holds the gateway's attempt without a limit ...
  "KP65|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|else endAttempt(\"the central did not subscribe in time\")|else Unit|kotlin_suite"
  "SP83|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|self.endAttempt(\"the central did not subscribe in time\")||swift_suite"
  # ... and the gateway session's bookkeeping (CentralLinkUp): a subscribed central's loss reported as a failed connect,
  # link up told twice for one connection (at its subscription, KB54; at a repeated connection report, KB47), a
  # connection the driver closed told anew at its subscription (KB55, the behaviour before the review of this change) or
  # its disconnect taken for a failed connect (KB48), or the subscribe time lost ...
  "KB53|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/CentralLinkUp.kt|val failedBeforeSubscribing = linkUpReported && !subscribed|val failedBeforeSubscribing = linkUpReported|link_suite"
  "KB54|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/CentralLinkUp.kt|if (linkUpReported) return false // told at the central's connection|if (false) return false // told at the central's connection|link_suite"
  "KB55|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/CentralLinkUp.kt|        if (linkUpReported) closedByDriver = true|        linkUpReported = false; subscribed = false|link_suite"
  "KB56|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/CentralLinkUp.kt|else -> \"notifications enabled (\${maxOf(0L, msAfterConnected)} ms after the central connected)\"|else -> \"notifications enabled\"|link_suite"
  "KB47|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/CentralLinkUp.kt|if (linkUpReported) return false // this connection was told already|if (false) return false // this connection was told already|link_suite"
  "KB48|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/CentralLinkUp.kt|        if (linkUpReported) closedByDriver = true|        Unit|link_suite"
  # ... or the session's mapping of the central's events (GatewayLinkSession, the review's T2): no link up at the central's
  # connection, link up told again at its subscription, or a central gone before subscribing taken for a lost link
  # (nothing told) instead of a failed connect. (Dropping the session's centralLinkUp.closed() call changes nothing the
  # driver can see: the closed connection's disconnect comes before any new connection, so no attempt is in its link up
  # then; KB48/KB55 cover the rule.)
  "KB49|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GatewayLinkSession.kt|        if (centralLinkUp.connected()) driver.onLinkUp()|        Unit|link_suite"
  "KB50|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GatewayLinkSession.kt|        if (centralLinkUp.subscribed()) driver.onLinkUp()|        centralLinkUp.subscribed(); driver.onLinkUp()|link_suite"
  "KB51|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GatewayLinkSession.kt|if (current != null) lost() else if (failedBeforeSubscribing) driver.onConnectFailed()|lost()|link_suite"
  # ... and LinkTestController's forwarding of the central's connection to the session (the review's T2-2,
  # LinkTestControllerLinkUpTest through the controller's real transport): without it link up is told only at the
  # subscription again.
  "KB57|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|                s.onCentralConnected() // the driver's link up (EV-B04-BG-3 F12)|                Unit // the driver's link up (EV-B04-BG-3 F12)|link_suite"
  # EV-B04-BG-3 F12, option A: a restored peripheral's pending connect that ends before link up is no failed connection
  # (the driver stays in CONNECTING and paces nothing). Bites: it counts again (SP84); a connect the driver asked for no
  # longer counts (SP85).
  "SP84|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|return anotherRestored ? .adoptNextRestored : .rescan|return .fail|swift_suite"
  "SP85|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|guard restored, !linkWasUp else { return .fail }|guard !linkWasUp else { return .fail }|swift_suite"
  # EV-B04-BG-3 F12, option E: a bounded exchange timer (CONNECTING after link up, AUTHENTICATING, NEGOTIATING, an
  # attempt's GATT setup limit) and the back-off timer say how late they fired, once per firing, from 1 s late on.
  "KP66|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|noteLate(\"\$armedIn limit\", late)|noteLate(\"\$armedIn limit\", 0L)|kotlin_suite"
  "KP67|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|noteLate(\"reconnect attempt \$attempt: back-off timer\", lateMs)|noteLate(\"reconnect attempt \$attempt: back-off timer\", 0L)|kotlin_suite"
  "KP68|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|noteLate(\"reconnect attempt \$attempt: GATT setup limit\", clock.nowMs() - dueMs)|noteLate(\"reconnect attempt \$attempt: GATT setup limit\", 0L)|kotlin_suite"
  "KP69|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (late >= LATE_NOTE_MS) diag|if (late > 0L) diag|kotlin_suite"
  "SP86|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|self.noteLate(\"\(armedIn.rawValue) limit\", late)|self.noteLate(\"\(armedIn.rawValue) limit\", 0)|swift_suite"
  "SP87|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|noteLate(\"reconnect attempt \(attempt): back-off timer\", lateMs)|noteLate(\"reconnect attempt \(attempt): back-off timer\", 0)|swift_suite"
  "SP88|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|self.noteLate(\"reconnect attempt \(self.attempt): GATT setup limit\", self.clock.nowMs() - dueMs)|self.noteLate(\"reconnect attempt \(self.attempt): GATT setup limit\", 0)|swift_suite"
  "SP89|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|if late >= Self.lateNoteMs {|if late > 0 {|swift_suite"
  # Option E: with a clock, the reporting keyring times each handshake's steps on a line of its own, once.
  "KP70|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/NoiseLinkAuthenticator.kt|inner.writeMessage(payload).also { steps.message(\"sent\") }|inner.writeMessage(payload)|kotlin_suite"
  "KP71|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/NoiseLinkAuthenticator.kt|steps.end(\"ended\")|Unit|kotlin_suite"
  "KP72|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/NoiseLinkAuthenticator.kt|steps.add(\"keys \${clock.nowMs() - startMs} ms\")|Unit|kotlin_suite"
  "SP90|apps/ios/Sources/SimCompanionProtocol/NoiseLinkAuthenticator.swift|steps.message(\"sent\")||swift_suite"
  "SP91|apps/ios/Sources/SimCompanionProtocol/NoiseLinkAuthenticator.swift|steps.end(\"ended\")||swift_suite"
  "SP92|apps/ios/Sources/SimCompanionProtocol/NoiseLinkAuthenticator.swift|steps.add(\"keys \(clock.nowMs() - startMs) ms\")||swift_suite"
  # Option E: one 'BLE send waiting' line per wait (at its end from 500 ms on, or at link end), and the restart summary
  # (yes or no only).
  "SP93|apps/ios/Sources/SimCompanionProtocol/SendWaitMeter.swift|return waited >= Self.reportFromMs ? |return true ? |swift_suite"
  "SP94|apps/ios/Sources/SimCompanionProtocol/SendWaitMeter.swift|if waitStartMs == nil { waitStartMs = nowMs }|waitStartMs = nowMs|swift_suite"
  "SP95|apps/ios/Sources/SimCompanionProtocol/SendWaitMeter.swift|mostQueued = max(mostQueued, queued)||swift_suite"
  "SP96|apps/ios/Sources/SimCompanionProtocol/CentralLinkRules.swift|readyOnRestored.map(yesNo) ?? \"unknown\"|readyOnRestored.map(yesNo) ?? \"no\"|swift_suite"
  # Option D step 2 (DEBUG builds only): the start-delay probe's plan (a control, whole and fractional values near 1, 2.5,
  # 5, 10 and 16 s), each connect bounded by its delay and a margin, and its two modes.
  "SP97|apps/ios/Sources/SimCompanionProtocol/StartDelayProbe.swift|[1, 1.25, 2, 2.5, 5, 5.47, 10, 10.25, 16, 16.5]|[1, 2, 5, 10, 16]|swift_suite"
  "SP98|apps/ios/Sources/SimCompanionProtocol/StartDelayProbe.swift|Int64(((seconds ?? 0) * 1_000).rounded()) + StartDelayProbe.marginMs|StartDelayProbe.marginMs|swift_suite"
  "SP99|apps/ios/Sources/SimCompanionProtocol/StartDelayProbe.swift|case \"background\": return .background|case \"background\": return .front|swift_suite"
  # The probe waits for a cancel's didDisconnect before the next step (review of option D step 2: a late disconnect was
  # taken for the next step's outcome): a didDisconnect cancelled again (SP74), a step without an outcome or a failed one
  # not awaited (SP75), or the wait unbounded or gone (SP76).
  "SP74|apps/ios/Sources/SimCompanionProtocol/StartDelayProbe.swift|if case .disconnected = outcome { return .next }||swift_suite"
  "SP75|apps/ios/Sources/SimCompanionProtocol/StartDelayProbe.swift|        return .cancelThenAwaitDisconnect|        return .next|swift_suite"
  "SP76|apps/ios/Sources/SimCompanionProtocol/StartDelayProbe.swift|public static let settleMs: Int64 = 5_000|public static let settleMs: Int64 = 0|swift_suite"
  # Background run report (ADR-0009 re-runs of B4 and B9): the last silence event takes the send of the trigger after
  # the restore ...
  "PB2|scripts/mac/lk1-background-report.py|starts = sorted([t for t, _ in triggers] + ([restore_trigger[0]] if restore_trigger else []))|starts = sorted([t for t, _ in triggers])|report_suite"
  # ... a repeated state (--states B9,B9,B9) is no longer kept apart ...
  "PB3|scripts/mac/lk1-background-report.py|key = sid if seen[sid] == 1 else f\"{sid}#{seen[sid]}\"|key = sid|report_suite"
  # ... the answer after the restore is read from the silence questions ...
  "PB4|scripts/mac/lk1-background-report.py|saw_restore = next((m.group(2) for t, x in mine if (m := OWNER_SAW_RESTORE.match(x))), None)|saw_restore = next((m.group(2) for t, x in mine if (m := OWNER_SAW.match(x))), None)|report_suite"
  # ... a stopped gateway that comes back by itself before Start (B12) passes ...
  "PB5|scripts/mac/lk1-background-report.py|stopped_gateway.append(not s[\"while_stopped\"])|stopped_gateway.append(True)|report_suite"
  # ... the adapter lines of the owner's setup step (B4: Bluetooth off before the state's start line) are missed ...
  "PB6|scripts/mac/lk1-background-report.py|row[\"gateway_adapter\"] = gateway_adapter(w0, t1, gw)|row[\"gateway_adapter\"] = gateway_adapter(t0, t1, gw)|report_suite"
  # ... a restart's times are measured from the lock screen instead of the first unlock (B9) ...
  "PB7|scripts/mac/lk1-background-report.py|\"after_first_unlock_s\": None if unlock is None else round(t - unlock, 1)|\"after_first_unlock_s\": None if unlock is None else round(t - lock, 1)|report_suite"
  # ... the app's place ignores DIAG1's app-active line (B9 of run 20261205-125741 had no "LK1 app front" line) ...
  "PB8|scripts/mac/lk1-background-report.py|                elif APP_ACTIVE.match(x):|                elif False:|report_suite"
  # ... an older log without "Bn restore step shown" gets no RESTORE step (the last silence answer before it) ...
  "PB9|scripts/mac/lk1-background-report.py|shown = max((t for t, x in mine if t < done and OWNER_ANSWER.match(x)), default=None)|shown = None|report_suite"
  # ... a READY after the owner was asked to open the app counts as before it (iOS's relaunch and the owner's
  # opening mixed up, finding F5) ...
  "PB10|scripts/mac/lk1-background-report.py|    if ready and ready[0] < shown:|    if ready:|report_suite"
  # ... the iPhone's "CONNECTING -> RECONNECTING on timeout" (lower case) is missed (a diagnostic since F5 was
  # corrected: in run 20261205-125741 the timeout ended nothing) ...
  "PB11|scripts/mac/lk1-background-report.py|m.group(1) == \"CONNECTING\" and m.group(3).lower() == \"timeout\"|m.group(1) == \"CONNECTING\" and m.group(3) == \"Timeout\"|report_suite"
  # ... a gateway READY after the restore trigger's line counts as recovered before it ...
  "PB12|scripts/mac/lk1-background-report.py|any(off < t < g and (m := READY.match(x))|any(off < t and (m := READY.match(x))|report_suite"
  # ... B13's iPhone READY is measured the wrong way from the gateway's first central ...
  "PB13|scripts/mac/lk1-background-report.py|\"iphone_ready_after_it_s\": None if not both else round(both[0] - c[0], 1)|\"iphone_ready_after_it_s\": None if not both else round(c[0] - both[0], 1)|report_suite"
  # ... or the adapter-on -> advertising time is measured from the setup step instead of the reopen (F1).
  "PB14|scripts/mac/lk1-background-report.py|out[\"adapter_on_to_advertising_s\"] = None if adv is None else round(adv - on, 1)|out[\"adapter_on_to_advertising_s\"] = None if adv is None else round(adv - w0, 1)|report_suite"
  # B9/B13's pass signal (merge of main into ws-g/ios-connect-pending; F5 as corrected in review): a RESTORE step shown
  # with no READY at all is not answered (null) instead of a fail ...
  "PB15|scripts/mac/lk1-background-report.py|return False, None  # the step was shown and no sign of a session came before it|return None, None|report_suite"
  # ... the per-occurrence summary keys B9, B9#2, B9#3 by the state alone (later occurrences overwrite the first) ...
  "PB16|scripts/mac/lk1-background-report.py|restart_pass[key] = row[\"iphone_restart\"][\"ready_before_restore_step\"]|restart_pass[sid] = row[\"iphone_restart\"][\"ready_before_restore_step\"]|report_suite"
  # ... a paced connect's start delay ("starts in N ms") is not read ...
  "PB17|scripts/mac/lk1-background-report.py|\"start_delay_ms\": None if not delay else int(delay.group(1))|\"start_delay_ms\": None|report_suite"
  # ... or a connect replaced by the next one counts as ended by a later link up (B9's first connect of run
  # 20261205-125741 would read as completed, the misreading the correction removed).
  "PB18|scripts/mac/lk1-background-report.py|(REFRESHED, \"refreshed\"), (CONNECT_ISSUED, \"replaced\"))|(REFRESHED, \"refreshed\"))|report_suite"
  # Review round 3: a READY that came after the owner opened the app before the RESTORE step counts as a pass ...
  "PB19|scripts/mac/lk1-background-report.py|front = next((t for t, x in io if front_from <= t <= ready[0] and front_line(x)), None)|front = None|report_suite"
  # ... or an iPhone READY line lost to a capture gap reads as a fail although the gateway's READY or an authenticated
  # event shows the session before the step.
  "PB20|scripts/mac/lk1-background-report.py|    if seen:|    if False:|report_suite"
  # Review round 4 (F6-F10, F12, F14): a first iPhone READY after the step makes a fail although a sign of a session
  # came before the step, or the gateway's SYNTH queued/acked lines are no sign ...
  "PB21|scripts/mac/lk1-background-report.py|    end = min(shown, t1)|    end = min(shown, t1) if not ready else after|report_suite"
  "PB22|scripts/mac/lk1-background-report.py|if after <= t < end and (SENT.match(x) or ACKED.match(x))]|if False]|report_suite"
  # ... the restart's process start, READY and front check start at the SETUP step (the owner's own READY there, or an
  # iOS relaunch before the restart, taken for the restart's), or in an older log without the lock-screen step the front
  # check starts before the last process start ...
  "PB23|scripts/mac/lk1-background-report.py|proc = first(io, PROCESS, lock, t1)|proc = first(io, PROCESS, w0, t1)|report_suite"
  "PB24|scripts/mac/lk1-background-report.py|        after = lock|        after = w0|report_suite"
  "PB25|scripts/mac/lk1-background-report.py|front_from = max([after] + [t for t, x in io if after <= t <= ready[0] and PROCESS.match(x)])|front_from = after|report_suite"
  # ... a captured 'LK1 app background' before the READY, or a relay gap after the first unlock, is ignored, or the
  # restart gap's tail (the seconds every restart loses) nulls a pass ...
  "PB26|scripts/mac/lk1-background-report.py|(m := APP.match(x)) and m.group(1) == \"background\"),|False),|report_suite"
  "PB27|scripts/mac/lk1-background-report.py|        if gap is not None:|        if False:|report_suite"
  "PB28|scripts/mac/lk1-background-report.py|    return ge > lo and gs <= hi and not (gs < unlock and ge <= unlock + RESTART_GAP_AFTER_UNLOCK_S)|    return ge > lo and gs <= hi|report_suite"
  # ... a pass read through the restart gap is not made, or is made with the app's background line or a receipt in front
  # after the gap ...
  "PB29|scripts/mac/lk1-background-report.py|    if basis:|    if False:|report_suite"
  "PB30|scripts/mac/lk1-background-report.py|    if any(ge <= t <= r[0] and (PROCESS.match(x) or APP.match(x) or front_line(x)) for t, x in io):|    if False:|report_suite"
  "PB31|scripts/mac/lk1-background-report.py|if g is None or r is None or r[1].group(4) == \"front\":|if g is None or r is None:|report_suite"
  # ... DIAG1's app-active line alone, or the refresh asked by the app alone, does not show the app on screen, or an
  # unauthenticated receipt counts as a sign of a session ...
  "PB32|scripts/mac/lk1-background-report.py|    if APP_ACTIVE.match(x):|    if False:|report_suite"
  "PB33|scripts/mac/lk1-background-report.py|return bool((m := REFRESHED.match(x)) and m.group(1) == \"asked by the app\")|return False|report_suite"
  "PB34|scripts/mac/lk1-background-report.py|if after <= t < end and (m := RECV.match(x)) and m.group(3) == \"true\"]|if after <= t < end and (m := RECV.match(x))]|report_suite"
  # ... a scan's first report is taken past the next scan, or a refreshed connect's CONNECTING (no FOUND line) is not
  # a report, or the gateway's advertising starts are not listed.
  "PB35|scripts/mac/lk1-background-report.py|        if SCANNING.match(x):|        if False:|report_suite"
  "PB36|scripts/mac/lk1-background-report.py|        if FOUND.match(x) or CONNECT_ISSUED.match(x):|        if FOUND.match(x):|report_suite"
  "PB37|scripts/mac/lk1-background-report.py|out[\"gateway_advertising\"] = [{\"at\": hms(t), **rel(t)} for t, x in gw if after <= t < t1 and ADVERTISING.match(x)]|out[\"gateway_advertising\"] = []|report_suite"
  # B12's READY times are measured from any start (an LT1 echo start tapped first) instead of the LK1 session start, or
  # the echo start is not reported apart, or a skipped boot start counts as B10's session start (EV-B04-BG-2 F11).
  "PB38|scripts/mac/lk1-background-report.py|    lk1 = first(gw, LK1_START, ts, t1)|    lk1 = first(gw, GW_START, ts, t1)|report_suite"
  "PB39|scripts/mac/lk1-background-report.py|        out[\"echo_start_after_stop\"] = {\"at\": hms(echo[0]), \"after_stop_s\": round(echo[0] - ts, 1)}|        pass|report_suite"
  "PB40|scripts/mac/lk1-background-report.py|BOOT_SESSION_START = re.compile(r\"^start: after boot(?! skipped)\")|BOOT_SESSION_START = BOOT|report_suite"
  # With the lock-screen step logged, the owner's opening in a process that ended before iOS's relaunch is passed over
  # (the front check from the last process start, as in round 4), or the reason does not say it was such a process
  # (review round 5).
  "PB41|scripts/mac/lk1-background-report.py|        if lock is None:|        if True:|report_suite"
  "PB42|scripts/mac/lk1-background-report.py|return \" in an earlier process after the restart\" if t < relaunch else \"\"|return \"\"|report_suite"
  # Report version 2 (EV-B04-BG-3 F13): an event the gateway's probe Pong acknowledged, its receipt not in the iPhone
  # capture, is a missed event (false) again ...
  "PB43|scripts/mac/lk1-background-report.py|            e[\"received\"] = None|            e[\"received\"] = False|report_suite"
  # ... events_capture_lost also counts the events that were not sent or not acknowledged ...
  "PB44|scripts/mac/lk1-background-report.py|\"events_capture_lost\": sum(1 for e in ev if e[\"received\"] is None)|\"events_capture_lost\": sum(1 for e in ev if not e[\"received\"])|report_suite"
  # ... first_event_acked shows the gateway's send instead of its Pong ...
  "PB45|scripts/mac/lk1-background-report.py|    ack = first(gw, ACKED, after, t1)|    ack = first(gw, SENT, after, t1)|report_suite"
  # ... capture_line_gaps: a Stop and Start in the same process ('LK1 start:') does not begin a new chain ...
  "PB46|scripts/mac/lk1-background-report.py|        if CHAIN_START.match(x):|        if x.startswith(\"LK1 process start\"):|report_suite"
  # ... a transition that does not start from the last captured state is not a gap ...
  "PB47|scripts/mac/lk1-background-report.py|            if pid in last and last[pid] != m.group(1):|            if False:|report_suite"
  # ... or a 'reconnect attempt' line outside RECONNECTING is not one either (and does not move the chain there) ...
  "PB48|scripts/mac/lk1-background-report.py|            if pid in last and last[pid] != \"RECONNECTING\":|            if False:|report_suite"
  # ... or the gaps decide the B9/B13 verdict (a diagnostic only: with gaps before the READY it is not judged).
  "PB49|scripts/mac/lk1-background-report.py|    out[\"ready_before_restore_step\"], out[\"ready_before_restore_step_reason\"] = restart_verdict(|    out[\"ready_before_restore_step\"], out[\"ready_before_restore_step_reason\"] = (None, \"capture line gaps\") if out[\"capture_line_gaps_before_ready\"][\"gaps\"] else restart_verdict(|report_suite"
  # F14: every iPhone READY counts as one the gateway also reached ...
  "PB50|scripts/mac/lk1-background-report.py|    return any(a - TWO_SIDED_TOLERANCE_S <= t <= b + TWO_SIDED_TOLERANCE_S for a, b in intervals)|    return True|report_suite"
  # ... the clock tolerance at a READY interval's end is lost (0.3 s outside) or too wide (1.5 s inside) ...
  "PB51|scripts/mac/lk1-background-report.py|TWO_SIDED_TOLERANCE_S = 1.0|TWO_SIDED_TOLERANCE_S = 0.0|report_suite"
  "PB52|scripts/mac/lk1-background-report.py|TWO_SIDED_TOLERANCE_S = 1.0|TWO_SIDED_TOLERANCE_S = 2.0|report_suite"
  # ... the timings use the first iPhone READY, one-sided or not, as in version 1 ...
  "PB53|scripts/mac/lk1-background-report.py|    both = next(((t, m) for t, m in readies if two_sided(t, intervals)), None) if known else ready|    both = ready|report_suite"
  # ... or the verdict judges the first two-sided READY instead of the first iPhone READY (its meaning changed).
  "PB54|scripts/mac/lk1-background-report.py|        shown, ready, after, front_from, unlock, t1, io, gw, gaps)|        shown, both, after, front_from, unlock, t1, io, gw, gaps)|report_suite"
  # --capture-check also speaks for an event that was not sent or not acknowledged (a missed event, not a capture loss).
  "PB55|scripts/mac/lk1-background-report.py|    if e is None or e.get(\"received\") is not None:|    if e is None or e.get(\"received\"):|report_suite"
  # Review of report version 2 (T1): each rule that ends a gateway READY interval, alone, is lost: 'disconnecting the
  # central' (older gateway builds log no 'central disconnected' after it), 'adapter off', a transition out of READY or
  # DEGRADED, the next 'central connected' (an iPhone READY 1.5 s after it then reads as two-sided) ...
  "PB56|scripts/mac/lk1-background-report.py|disconnecting the central)\")|disconnecting the central, never)\")|report_suite"
  "PB57|scripts/mac/lk1-background-report.py|    return bool(GW_LINK_ENDED.match(x) or ADAPTER_OFF.match(x))|    return bool(GW_LINK_ENDED.match(x))|report_suite"
  "PB58|scripts/mac/lk1-background-report.py|        return m.group(1) in TWO_SIDED_STATES and m.group(2) not in TWO_SIDED_STATES|        return False|report_suite"
  "PB59|scripts/mac/lk1-background-report.py|if te > t and (gateway_link_ended(xe) or GW_CENTRAL_CONNECTED.match(xe))|if te > t and gateway_link_ended(xe)|report_suite"
  # ... READY -> DEGRADED ends it (an iPhone READY in the gateway's DEGRADED reads as one-sided) ...
  "PB60|scripts/mac/lk1-background-report.py|TWO_SIDED_STATES = (\"READY\", \"DEGRADED\")|TWO_SIDED_STATES = (\"READY\",)|report_suite"
  # ... or it starts at the gateway's READY, not its 'central connected' (an iPhone READY 2 s earlier one-sided).
  "PB61|scripts/mac/lk1-background-report.py|start = max((tc for tc, xc in gw if tc <= t and GW_CENTRAL_CONNECTED.match(xc)), default=t)|start = t|report_suite"
  # T2 and R1-1: capture_line_gaps_before_ready starts at the logged first unlock again (the app's lines from the
  # lock-screen step on, which first_link_up, scans and connects count, left out) or at the SETUP step (the old
  # process's gaps counted) ...
  "PB62|scripts/mac/lk1-background-report.py|[g for s, t, g in line_gaps if overlaps(s, t, after, hi)]|[g for s, t, g in line_gaps if overlaps(s, t, unlock if unlock is not None else after, hi)]|report_suite"
  "PB63|scripts/mac/lk1-background-report.py|[g for s, t, g in line_gaps if overlaps(s, t, after, hi)]|[g for s, t, g in line_gaps if overlaps(s, t, w0, hi)]|report_suite"
  # ... ends at the occurrence's end instead of the RESTORE step (no READY of both phones) or that READY ...
  "PB64|scripts/mac/lk1-background-report.py|    hi = both[0] if both else min(t1, shown if shown is not None else t1)|    hi = both[0] if both else t1|report_suite"
  "PB65|scripts/mac/lk1-background-report.py|    hi = both[0] if both else min(t1, shown if shown is not None else t1)|    hi = t1|report_suite"
  # ... an occurrence without any gateway line is compared with other occurrences' gateway lines ...
  "PB66|scripts/mac/lk1-background-report.py|    known = any(after <= t < t1 and (GW_CENTRAL.match(x)|    known = any((GW_CENTRAL.match(x)|report_suite"
  # ... or a one-sided READY after the two-sided one is first_one_sided_ready.
  "PB67|scripts/mac/lk1-background-report.py|    one = next(((t, m) for t, m in readies if (both is None or t < both[0]) and not two_sided(t, intervals)),|    one = next(((t, m) for t, m in readies if not two_sided(t, intervals)),|report_suite"
  # T3: 'LK1 process start' in a pid seen before (pids repeat after a restart) does not start a new chain ...
  "PB68|scripts/mac/lk1-background-report.py|process start)\")|process started)\")|report_suite"
  # ... a line the capture holds twice is read twice (a false gap) ...
  "PB69|scripts/mac/lk1-background-report.py|            out.append((secs(*m.groups()[:3]), m.group(4), m.group(5)))|            out.append((secs(*m.groups()[:3]), m.group(4), m.group(5))); seen.discard(line)|report_suite"
  # ... an occurrence's gaps start at its start, not its SETUP step ...
  "PB70|scripts/mac/lk1-background-report.py|\"capture_line_gaps\": [g for s, t, g in line_gaps if overlaps(s, t, w0, t1)],|\"capture_line_gaps\": [g for s, t, g in line_gaps if overlaps(s, t, t0, t1)],|report_suite"
  # ... capture_checks lists another state's note ...
  "PB71|scripts/mac/lk1-background-report.py|                               and m.group(1) == sid],|                               ],|report_suite"
  # ... or --capture-check gives the time of another seq's Pong.
  "PB72|scripts/mac/lk1-background-report.py|                                      and int(m.group(1)) == send[1]), None)|                                      ), None)|report_suite"
  # R1-2: a whole attempt lost (its number skipped, EV-B04-BG-3 B9#3) is not a gap ...
  "PB73|scripts/mac/lk1-background-report.py|            elif pid in num and (n > num[pid] + 1 or n != num[pid] and not ATTEMPT_SCHEDULED.match(x)):|            elif False:|report_suite"
  # ... the number is not 0 again out of READY or DISCONNECTED (the line into it lost), or into them (the line out of
  # it lost) ...
  "PB74|scripts/mac/lk1-background-report.py|            if m.group(1) in ATTEMPT_RESET_STATES or m.group(2) in ATTEMPT_RESET_STATES:|            if m.group(2) in ATTEMPT_RESET_STATES:|report_suite"
  "PB75|scripts/mac/lk1-background-report.py|            if m.group(1) in ATTEMPT_RESET_STATES or m.group(2) in ATTEMPT_RESET_STATES:|            if m.group(1) in ATTEMPT_RESET_STATES:|report_suite"
  # ... or a chain start keeps the number of the pid's earlier process.
  "PB76|scripts/mac/lk1-background-report.py|            for d in (last, num, chain, held):|            for d in (last, chain, held):|report_suite"
  # Second review round of version 2 (T2-1): the gateway READY interval's edges: without a 'central connected' before
  # the READY it starts at 0 instead of the READY (an iPhone READY 5 s before it two-sided), without a later gateway
  # line it ends at the READY instead of staying open, the tolerance before its start is lost ...
  "PB77|scripts/mac/lk1-background-report.py|GW_CENTRAL_CONNECTED.match(xc)), default=t)|GW_CENTRAL_CONNECTED.match(xc)), default=0.0)|report_suite"
  "PB78|scripts/mac/lk1-background-report.py|default=float(\"inf\"))|default=t)|report_suite"
  "PB79|scripts/mac/lk1-background-report.py|    return any(a - TWO_SIDED_TOLERANCE_S <= t <= b + TWO_SIDED_TOLERANCE_S for a, b in intervals)|    return any(a <= t <= b + TWO_SIDED_TOLERANCE_S for a, b in intervals)|report_suite"
  # ... (T2-2) with no RESTORE step shown (the owner ended the state at the first unlock) the gaps before the READY end
  # at the lock-screen step instead of the state's end ...
  "PB80|scripts/mac/lk1-background-report.py|min(t1, shown if shown is not None else t1)|min(t1, shown if shown is not None else after)|report_suite"
  # ... (T2-3) the app's place at the READY of both phones is read up to the first iPhone READY (one-sided) instead ...
  "PB81|scripts/mac/lk1-background-report.py|            if after <= t <= both[0]:|            if after <= t <= ready[0]:|report_suite"
  # ... (R2-1) an attempt line without its 'N/6 in' back-off line before it is not a gap, or a back-off line is one
  # (every new attempt's first line would be a gap) ...
  "PB82|scripts/mac/lk1-background-report.py| or n != num[pid] and not ATTEMPT_SCHEDULED.match(x))|)|report_suite"
  "PB83|scripts/mac/lk1-background-report.py|n != num[pid] and not ATTEMPT_SCHEDULED.match(x)|n != num[pid]|report_suite"
  # ... (R2-2) 'since' does not move to the app's 'LK1 state S' line of the state still held, moves to another
  # state's line, or a lost attempt's 'since' is a later state line instead of the last chain line ...
  "PB84|scripts/mac/lk1-background-report.py|            held[pid] = t  # the state still held here|            pass  # the state still held here|report_suite"
  "PB85|scripts/mac/lk1-background-report.py| and last.get(pid) == m.group(1):|:|report_suite"
  "PB86|scripts/mac/lk1-background-report.py|gap(chain[pid], t,|gap(held[pid], t,|report_suite"
  # ... a gap is listed in a state, or before the READY, by its 'at' alone (a loss inside the window whose next line
  # came after it is left out) ...
  "PB87|scripts/mac/lk1-background-report.py|\"capture_line_gaps\": [g for s, t, g in line_gaps if overlaps(s, t, w0, t1)],|\"capture_line_gaps\": [g for s, t, g in line_gaps if w0 <= t < t1],|report_suite"
  "PB88|scripts/mac/lk1-background-report.py|if overlaps(s, t, after, hi)]|if after <= t <= hi]|report_suite"
  # ... or (R2-3) a gap outside every state is not reported.
  "PB89|scripts/mac/lk1-background-report.py|result[\"capture_line_gaps_outside_states\"] = [g for s, t, g in line_gaps|result[\"capture_line_gaps_outside_states\"] = [g for s, t, g in ()|report_suite"
  # The iPhone relay's awk filter (capture-lt1.sh, F13 option 3; the report's self-test runs it with the host's awk):
  # the bare main-binary form ("SimCompanion[pid]", the 1.4.0 relay's for the main binary) is dropped ...
  "PA1|scripts/mac/lt1-ios-filter.awk|(\.debug\.dylib)?\))?\[|(\.debug\.dylib)?\))\[|report_suite"
  # ... the image's name without the debug suffix ("SimCompanion(SimCompanion)", other versions, the reports' fixtures)
  # is dropped ...
  "PA2|scripts/mac/lt1-ios-filter.awk|(\.debug\.dylib)?\))|(\.debug\.dylib)\))|report_suite"
  # ... the debug build's form ("SimCompanion(SimCompanion.debug.dylib)") is dropped ...
  "PA3|scripts/mac/lt1-ios-filter.awk|(SimCompanion(\.debug\.dylib)?\)|(SimCompanion\)|report_suite"
  # ... other levels than Notice are kept ...
  "PA4|scripts/mac/lt1-ios-filter.awk|\$5 == \"<Notice>:\"|1|report_suite"
  # ... a line without a time (a continuation line, the relay's own lines) starts a minute ...
  "PA5|scripts/mac/lt1-ios-filter.awk|\$3 ~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]\./ && ||report_suite"
  # ... or the last minute's counts are not written when the relay ends.
  "PA6|scripts/mac/lt1-ios-filter.awk|END {|0 {|report_suite"
  # (T2-4) The heartbeat is not written at the relay's first line (a relay that gives one line leaves it stale).
  "PA7|scripts/mac/lt1-ios-filter.awk|NR % 100 == 1 {|NR % 100 == 2 {|report_suite"
  # (F17/F18) The lifecycle lines: a UUID is written as it is ...
  "PA8|scripts/mac/lt1-ios-filter.awk|gsub(UUIDRE, \"<uuid>\", t); ||report_suite"
  # ... an address-like group or a long hex run is ...
  "PA9|scripts/mac/lt1-ios-filter.awk|gsub(ADDRRE, \"<addr>\", t); ||report_suite"
  "PA10|scripts/mac/lt1-ios-filter.awk|gsub(HEXRE, \"<hex>\", t)|t = t|report_suite"
  # ... another process's line naming the app is kept ...
  "PA11|scripts/mac/lt1-ios-filter.awk|\$4 ~ /^runningboardd(|\$4 ~ /(|report_suite"
  # ... another app's runningboardd line is kept ...
  "PA12|scripts/mac/lt1-ios-filter.awk|index(\$0, \"simcompanion.companion\")|1|report_suite"
  # ... an assertion without bluetooth is kept, or one with it is dropped ...
  "PA13|scripts/mac/lt1-ios-filter.awk|(m ~ /assertion/ && m ~ /bluetooth/)|(m ~ /assertion/)|report_suite"
  "PA14|scripts/mac/lt1-ios-filter.awk|(m ~ /assertion/ && m ~ /bluetooth/)|0|report_suite"
  # ... the process field is written ...
  "PA15|scripts/mac/lt1-ios-filter.awk|    sub(/^[^>]*>: /, \"\", t)|    t = t|report_suite"
  # ... the message is not cut ...
  "PA16|scripts/mac/lt1-ios-filter.awk|substr(t, 1, 400)|t|report_suite"
  # ... or lines are written without sys.
  "PA17|scripts/mac/lt1-ios-filter.awk|sys != \"\" && \$4 ~|\$4 ~|report_suite"
  # The run scripts' zsh behaviours (T2-5, SH1; zsh-self-test.zsh): MINUTES 0 is taken by capture-lt1.sh or by
  # lk1-background-start.sh ...
  "PC1|scripts/mac/capture-lt1.sh|[[ \$MIN == <1-> ]]|[[ \$MIN == <-> ]]|zsh_suite"
  "PC2|scripts/mac/lk1-background-start.sh|[[ \$MIN == <1-> ]]|[[ \$MIN == <-> ]]|zsh_suite"
  # ... a missing or an empty filter does not stop capture-lt1.sh BLOCKED before it stops an earlier capture ...
  "PC3|scripts/mac/capture-lt1.sh|[[ -f \$FILTER ]]|[[ -n \$FILTER ]]|zsh_suite"
  "PC4|scripts/mac/capture-lt1.sh|[[ -n \$PROG ]]|[[ -n x ]]|zsh_suite"
  # ... (SH1) each relay restart reads the filter file again (a file removed during the capture: no line kept) ...
  "PC5|scripts/mac/capture-lt1.sh|-v sys=\"\$SYS_LOG\" \"\$PROG\" &|-v sys=\"\$SYS_LOG\" -f \"\$FILTER\" &|zsh_suite"
  # ... lk1-background-run.sh's capture check says nothing when the report fails, finds the report by ${0:A:h} inside
  # its function (the function's name: the run's directory, not the script's), logs a line the report does not read,
  # or logs and notes an empty result.
  "PC6|scripts/mac/lk1-background-run.sh|{ print '   (capture check unavailable)'; return 0; }|{ return 0; }|zsh_suite"
  "PC7|scripts/mac/lk1-background-run.sh|\$HERE/lk1-background-report.py --capture-check|\${0:A:h}/lk1-background-report.py --capture-check|zsh_suite"
  "PC8|scripts/mac/lk1-background-run.sh|act \"\$1 capture: \$r\"|act \"\$1 capture check: \$r\"|zsh_suite"
  "PC9|scripts/mac/lk1-background-run.sh|  [[ -n \$r ]]|  [[ -n x ]]|zsh_suite"
  # A restored peripheral's pending connect that ended before link up (EV-B04-BG-3 F12 option A; the iPhone logs it in
  # place of BLE FAILED or DISCONNECTED) is taken for "replaced" by the scan's connect after it again, or one of its two
  # endings is not read (PB90/PB91, PB77/PB78 on their branch; numbered apart from the run tooling branch's PB43-PB89).
  "PB90|scripts/mac/lk1-background-report.py|        elif RESTORED_ENDED.match(x):|        elif False:|report_suite"
  "PB91|scripts/mac/lk1-background-report.py|(the next restored peripheral|(the next restored device|report_suite"
  # SIM-CONTROL-1 report (first real run, 2026-12-06): the gateway pattern without the whitespace logcat puts between a
  # short tag and "(" (it read no gateway line of a real run) ...
  "PS1|scripts/mac/sim-control-report.py|SC-TEL)\s*\(\s*\d+\)|SC-TEL)\(\s*\d+\)|sim_report_suite"
  # ... the privacy scan counts the run's own capture stamp again, takes it out wherever it is in the run log (also
  # joined to other digits), in any file, or for any STAMP argument (not only one of the capture form, ASCII digits),
  # searches the rest of the begins line only phone-like (a number after "=" or a hex letter passes), looks for
  # SC_TEST_LINE's digits in the stamp-free text instead of the unmodified line, or counts only 8+ digit runs ...
  "PS2|scripts/mac/sim-control-report.py|text = text.replace(own, \" begins (capture ,\", 1)|text = text|sim_report_suite"
  "PS3|scripts/mac/sim-control-report.py|own = f\" begins (capture {stamp},\"|own = stamp|sim_report_suite"
  "PS4|scripts/mac/sim-control-report.py|if stamp and STAMP_FORM.fullmatch(stamp) else None|if stamp else None|sim_report_suite"
  "PS5|scripts/mac/sim-control-report.py|(tail and tail in line)|(tail and tail in text)|sim_report_suite"
  "PS9|scripts/mac/sim-control-report.py|found = DIGIT_RUN.search(text)|found = PHONE_LIKE.search(text)|sim_report_suite"
  "PS10|scripts/mac/sim-control-report.py|if own and run_log and own in text:|if own and own in text:|sim_report_suite"
  "PS11|scripts/mac/sim-control-report.py|STAMP_FORM = re.compile(r\"[0-9]{8}-[0-9]{6}\")|STAMP_FORM = re.compile(r\"\d{8}-\d{6}\")|sim_report_suite"
  "PS12|scripts/mac/sim-control-report.py|PHONE_LIKE = re.compile(r\"(?<![0-9a-fA-F=])\+?\d{7,}|PHONE_LIKE = re.compile(r\"(?<![0-9a-fA-F=])\+?\d{8,}|sim_report_suite"
  # ... the pre-flight passes no stamp, the attempts information stops counting, C3's CONDITIONAL rule widens to any
  # HOLD/UNHOLD not completed, S2 takes any sms_event, or a check is loosened to always hold (every check is the
  # failing one of some self-test variant) ...
  "PS6|scripts/mac/sim-control-preflight-report.py|R.privacy([act_path, gw_path, ios_path], stamp)|R.privacy([act_path, gw_path, ios_path], None)|sim_report_suite"
  "PS7|scripts/mac/sim-control-report.py|out[\"call_refs\"] = len({f.get(\"ref\") for f in gw(g, \"CALL\")})|out[\"call_refs\"] = 1|sim_report_suite"
  "PS13|scripts/mac/sim-control-report.py|out[\"stale_commands\"] = dict(sorted(kinds.items()))|out[\"stale_commands\"] = {}|sim_report_suite"
  "PS8|scripts/mac/sim-control-report.py|if \"ACTION_NOT_SUPPORTED\" in refusals(g, kind))|if True)|sim_report_suite"
  "PS17|scripts/mac/sim-control-report.py|any(e == \"sms_event\" and f.get(\"kind\") == \"received\" for _, _, e, f in i)|any(e == \"sms_event\" for _, _, e, f in i)|sim_report_suite"
  "PS14|scripts/mac/sim-control-report.py|\"gateway: nothing submitted (SC-TEL)\": not gw(g, \"SMS_SUBMIT\", replayed=\"false\"),|\"gateway: nothing submitted (SC-TEL)\": True,|sim_report_suite"
  "PS15|scripts/mac/sim-control-report.py|\"gateway: ANSWER completed\": \"COMPLETED\" in call_ops(g, \"CALL_ANSWER\"),|\"gateway: ANSWER completed\": True,|sim_report_suite"
  "PS16|scripts/mac/sim-control-preflight-report.py|\"iPhone: refused, command_expired\": any(|\"iPhone: refused, command_expired\": True or any(|sim_report_suite"
  # SIM-CONTROL run scripts under zsh (capture 20261206-192916): the default case list as one word again, or a case
  # dropped from it.
  "PZ1|scripts/mac/sim-control-run.sh|if (( \$# )); then CASES=(\"\$@\"); else CASES=(C0 S1 X1 X2 S2 C1 C2 C3 C4 C5 E1); fi|CASES=(\${@:-C0 S1 X1 X2 S2 C1 C2 C3 C4 C5 E1})|sim_cases_suite"
  "PZ2|scripts/mac/sim-control-preflight.sh|if (( \$# )); then CASES=(\"\$@\"); else CASES=(N0 N1 N2 N3 N4); fi|CASES=(\${@:-N0 N1 N2 N3 N4})|sim_cases_suite"
  "PZ3|scripts/mac/sim-control-run.sh|C4 C5 E1); fi|C4 C5); fi|sim_cases_suite"
  # The consenting line's tag (sim-control-run.sh before cb7f9ec logged a plain 8-hex sha256 prefix of the number, which
  # trying every number reverses): the plain hash planted again, the key file made readable by others (mode 644), a key
  # file that others can read accepted, the key ignored, the key or the number written to stderr, the tag as one run of
  # 8 hex digits (it can then read as 7+ digits in the report's privacy scan).
  "PZ4|scripts/mac/sim-control-run.sh|d = hmac.new(key, number.encode(), \"sha256\").hexdigest()|d = __import__(\"hashlib\").sha256(number.encode()).hexdigest()|sim_cases_suite"
  "PZ5|scripts/mac/sim-control-run.sh|os.O_EXCL, 0o600)|os.O_EXCL, 0o644)|sim_cases_suite"
  "PZ6|scripts/mac/sim-control-run.sh|if stat.S_IMODE(os.stat(path).st_mode) & 0o077:|if False:|sim_cases_suite"
  "PZ7|scripts/mac/sim-control-run.sh|d = hmac.new(key, number.encode(), \"sha256\")|d = hmac.new(b\"a fixed key\", number.encode(), \"sha256\")|sim_cases_suite"
  "PZ8|scripts/mac/sim-control-run.sh|print(d[:4] + \"-\" + d[4:8])|print(d[:4] + \"-\" + d[4:8]); print(text, file=sys.stderr)|sim_cases_suite"
  "PZ9|scripts/mac/sim-control-run.sh|print(d[:4] + \"-\" + d[4:8])|print(d[:4] + \"-\" + d[4:8]); print(number[-7:], file=sys.stderr)|sim_cases_suite"
  "PZ10|scripts/mac/sim-control-run.sh|print(d[:4] + \"-\" + d[4:8])|print(d[:8])|sim_cases_suite"
  # ... a "number" without 7 digits ("+") tagged, the number in the begins line or printed to the terminal, the tag's
  # Python not isolated (-I dropped), exit 0 without a tag, the new key's temporary file left behind, the short-key
  # message without the key file's name ...
  "PZ11|scripts/mac/sim-control-run.sh|if len(re.sub(r\"[^0-9]\", \"\", number)) < 7:|if not number:|sim_cases_suite"
  "PZ12|scripts/mac/sim-control-run.sh|consenting line tag (keyed) \$TAG, cases \${CASES[*]})|consenting line tag (keyed) \$TAG, cases \${SC_TEST_LINE} \${CASES[*]})|sim_cases_suite"
  "PZ13|scripts/mac/sim-control-run.sh|print -r -- \"SIM-CONTROL-1: the owner works|print -r -- \"\$SC_TEST_LINE\"; print -r -- \"SIM-CONTROL-1: the owner works|sim_cases_suite"
  "PZ14|scripts/mac/sim-control-run.sh|.sc-line-key python3 -I -c|.sc-line-key python3 -c|sim_cases_suite"
  "PZ15|scripts/mac/sim-control-run.sh|nothing was started\"; exit 3; }|nothing was started\"; exit 0; }|sim_cases_suite"
  "PZ16|scripts/mac/sim-control-run.sh|            os.unlink(new)|            pass|sim_cases_suite"
  "PZ17|scripts/mac/sim-control-run.sh|the line key file \" + where + \" does not hold 32 bytes|the line key file does not hold 32 bytes|sim_cases_suite"
  # ... and the evidence check (scripts/check-line-tag-withheld.sh) not looking at the index, not looking for the older
  # sha256 field, or printing the value it found.
  "PZ18|scripts/check-line-tag-withheld.sh|where \"index:\" --cached|true|sim_cases_suite"
  "PZ19|scripts/check-line-tag-withheld.sh|PAT='consenting line (sha256|PAT='consenting line (sha512|sim_cases_suite"
  "PZ20|scripts/check-line-tag-withheld.sh|    m=\${m%%:consenting line *}|    m=\$m|sim_cases_suite"
  # Gateway link test start gate (EV-B04-BG-2 F8): a paired gateway starts the LT1 echo test (never authenticated) on a
  # tap again ...
  "KE1|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|Mode.ECHO -> if (paired && !optIn) Refusal.ECHO_WHILE_PAIRED else null|Mode.ECHO -> null|gate_suite"
  # ... or because no state counts as paired ...
  "KE2|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|fun isPaired(state: PairingState?): Boolean = state == PairingState.PAIRED|fun isPaired(state: PairingState?): Boolean = false|gate_suite"
  # ... a release build honours the opt-in extra (echo on a paired gateway, a session without keys) ...
  "KE3|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|val optIn = debug && allowUnauthenticated|val optIn = allowUnauthenticated|gate_suite"
  # ... the opt-in no longer lets a paired debug gateway run the echo test ...
  "KE4|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|if (paired && !optIn) Refusal.ECHO_WHILE_PAIRED|if (paired) Refusal.ECHO_WHILE_PAIRED|gate_suite"
  # ... a session without keys starts without the opt-in (the TEST_RESULTS #111 rule) ...
  "KE5|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|Mode.SESSION -> if (!keyring && !optIn) Refusal.SESSION_WITHOUT_KEYS else null|Mode.SESSION -> null|gate_suite"
  # ... or the refusal line reads as an unauthenticated session to the device-run reports.
  "KE6|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|this phone is paired and the echo test has no authentication:|this phone is paired and the echo test is unauthenticated:|gate_suite"
  # ... start() does not ask the gate about the stored pairing (a tap on a paired gateway starts the echo again) ...
  "KE7|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|mode, paired = isPaired(pairingStateForStart()), keyring|mode, paired = false, keyring|gate_suite"
  # ... or takes every gateway for paired (an unpaired gateway's echo test refused) ...
  "KE8|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|mode, paired = isPaired(pairingStateForStart()), keyring|mode, paired = true, keyring|gate_suite"
  # ... the screen offers the echo Start on a paired phone again ...
  "KE9|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/ui/LinkTestScreen.kt|Button(onClick = onStart, enabled = hasPermissions && echoOffered)|Button(onClick = onStart, enabled = hasPermissions)|gate_suite"
  # ... or no longer says why it is off ...
  "KE10|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/ui/LinkTestScreen.kt|if (!echoOffered) {|if (false) {|gate_suite"
  # ... an activity recreation sets the launch's opt-in again (verifier finding on F8) ...
  "KE11|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt|if (controller != null && launch) applyLaunch(controller, intent)|if (controller != null && !launch) applyLinkExtras(controller, intent); if (controller != null && launch) applyLaunch(controller, intent)|gate_suite"
  # ... or starts the launch's test again ...
  "KE12|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt|if (controller != null && launch) applyLaunch(controller, intent)|if (controller != null && !launch && intent.getBooleanExtra(EXTRA_LINK_TEST, false) && controller.hasPermissions()) LinkTestService.start(this, modeOf(intent)); if (controller != null && launch) applyLaunch(controller, intent)|gate_suite"
  # ... or applies the launch's noise fixture again (a restore after process death: fixture keys, a PB1 window) ...
  "KE13|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt|if (controller != null && launch) applyLaunch(controller, intent)|if (controller != null && !launch) applyNoiseFixture(controller, intent); if (controller != null && launch) applyLaunch(controller, intent)|gate_suite"
  # ... or presses the launch's Pair, Cancel or Unpair again (the owner's pairing unpaired outside the agreed steps) ...
  "KE14|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt|if (controller != null && launch) applyLaunch(controller, intent)|if (controller != null && !launch) applyPairingExtras(controller, intent); if (controller != null && launch) applyLaunch(controller, intent)|gate_suite"
  # ... or sends the launch's synthetic events again (an event the background run did not trigger) ...
  "KE15|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt|if (controller != null && launch) applyLaunch(controller, intent)|if (controller != null && !launch) applySyntheticEvents(controller, intent); if (controller != null && launch) applyLaunch(controller, intent)|gate_suite"
  # ... a relaunch from Recents (no saved state; the task's base intent again, which can be the last am start) counts as a launch ...
  "KE16|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt|savedInstanceState == null && (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0|savedInstanceState == null|gate_suite"
  # ... an am start into the running activity no longer acts (the run scripts' gw helper) ...
  "KE17|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt|linkTest?.let { applyLaunch(it, intent) }||gate_suite"
  # ... the screenshot setting is not kept in the saved state (a recreation makes the QA run's QR secure again) ...
  "KE18|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt|outState.putBoolean(STATE_SECURE_QR, secureQr)||gate_suite"
  # ... or a recreation selects the launch's link test tab again over the one shown.
  "KE19|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt|if (controller != null && launch && opensLinkTab(intent)) 1|if (controller != null && opensLinkTab(intent)) 1|gate_suite"
  # Gateway privacy fixes (PRIVACY_DATA_MAP RG18, RG3, RG10, RG6, RG8). RG18, SMS received while no pairing existed
  # reach a new pairing as live events again: the router's boundary at a new epoch dropped ...
  "PG1|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|data.smsEventsFromNow()||app_suite"
  # ... or run at every session, so rows missed within one pairing are no longer reported at the next session ...
  "PG2|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|val epoch = (if (pairingConfirmedPending) null else epochs.matching(a.peerKeyHash)) ?: newEpoch(a.peerKeyHash)|val epoch = (if (pairingConfirmedPending) null else epochs.matching(a.peerKeyHash))?.also { data.smsEventsFromNow() } ?: newEpoch(a.peerKeyHash)|app_suite"
  # ... a row a poll read for an earlier subscription (posted late) is sent in a later session ...
  "PG3|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|post { if (s == subscription) onNewSms(message) }|post { onNewSms(message) }|app_suite"
  # ... the observer's boundary leaves the cursor where it was ...
  "PG4|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/sms/SmsProvider.kt|store.putLongs(mapOf(KEY_CURSOR to (newest ?: UNKNOWN), KEY_FLOOR to wallMs().coerceAtLeast(1)))|store.putLongs(mapOf(KEY_FLOOR to wallMs().coerceAtLeast(1)))|reader_suite"
  # ... or keeps the old cursor when the provider cannot be read at the boundary (not fail safe) ...
  "PG5|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/sms/SmsProvider.kt|store.putLongs(mapOf(KEY_CURSOR to (newest ?: UNKNOWN), KEY_FLOOR to wallMs().coerceAtLeast(1)))|store.putLongs(if (newest != null) mapOf(KEY_CURSOR to newest, KEY_FLOOR to wallMs().coerceAtLeast(1)) else mapOf(KEY_FLOOR to wallMs().coerceAtLeast(1)))|reader_suite"
  # ... a cursor of 0 or unknown (a soft-denied or failed read, a first start) reports by id, not by the boundary's time:
  # the history once reads work, the soft-denied read taken for an empty provider ...
  "PG6|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/sms/SmsProvider.kt|val window = reader.after(0, CAP, minDateMs = floor)|val window = reader.after(0, CAP)|reader_suite"
  # ... or the boundary keeps an older floor (what arrived while unpaired, after that floor, is reported) ...
  "PG7|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/sms/SmsProvider.kt|store.putLongs(mapOf(KEY_CURSOR to (newest ?: UNKNOWN), KEY_FLOOR to wallMs().coerceAtLeast(1)))|store.putLongs(mapOf(KEY_CURSOR to (newest ?: UNKNOWN)))|reader_suite"
  # ... or Unpair does not move the cursor.
  "PG8|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandHost.kt|runCatching { app.telephonyGraph().smsObserver.rebase() }|runCatching { }|privacy_suite"
  # RG3, pairing-linked data outlives Unpair: revoke keeps the SIM references and event sequences ...
  "PG9|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandSupport.kt|val removed = forgetEpochData(keep = null)|val removed = 0|app_suite"
  # ... or the epoch with the former iPhone key's hash ...
  "PG10|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandSupport.kt|if (had) store.remove(KEY)||app_suite"
  # ... a new epoch keeps what earlier epochs left ...
  "PG11|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandSupport.kt|val removed = forgetEpochData(keep = id)|val removed = 0|app_suite"
  # ... or Unpair does not revoke.
  "PG12|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandHost.kt|runCatching { AuthorizationEpochs(store(app), { bytes(16) }, AndroidCommandLog()).revoke() }|runCatching { }|privacy_suite"
  # RG10, a sent, outbox, draft, failed or queued row goes out as sms_event RECEIVED.
  "PG13|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|if (m.box != SmsBox.INBOX) return||app_suite"
  # RG6, outside debug builds a launch starts the link test ...
  "PG14|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/LaunchExtras.kt|if (debug && intent.getBooleanExtra(MainActivity.EXTRA_LINK_TEST, false))|if (intent.getBooleanExtra(MainActivity.EXTRA_LINK_TEST, false))|privacy_suite"
  # ... opens the link-test tab ...
  "PG15|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/LaunchExtras.kt|fun opensLinkTest(debug: Boolean, intent: Intent): Boolean = debug && (|fun opensLinkTest(debug: Boolean, intent: Intent): Boolean = (|privacy_suite"
  # ... reads the fixture keys ...
  "PG16|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/LaunchExtras.kt|if (!debug) {|if (false) {|privacy_suite"
  # ... or leaves them in the intent unread.
  "PG17|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/NoiseFixture.kt|fun discard(intent: Intent) = EXTRAS.forEach(intent::removeExtra)|fun discard(intent: Intent) = Unit|privacy_suite"
  # RG8, the paired session's notification says "not authenticated" again (mapping, English text, Persian text).
  "PG18|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestService.kt|if (pairing == PairingState.PAIRED) R.string.link_notification_text_paired else R.string.link_notification_text_unpaired|R.string.link_test_notification_text|privacy_suite"
  "PG19|apps/android/app/src/main/res/values/strings.xml|Authenticated, encrypted Bluetooth link for the paired iPhone.|Development Bluetooth test, not authenticated.|privacy_suite"
  "PG20|apps/android/app/src/main/res/values-fa/strings.xml|پیوند بلوتوث احراز هویت‌شده و رمزنگاری‌شده برای آیفون جفت‌شده.|آزمون توسعهٔ بلوتوث، بدون احراز هویت.|privacy_suite"
  # Repair round (verifier findings on the PG fixes). RG18: the new pairing's boundary is not wired to the observer ...
  "PG21|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandHost.kt|override fun smsEventsFromNow() = g.smsObserver.rebase()|override fun smsEventsFromNow() = Unit|privacy_suite"
  # ... or the new epoch is stored before the boundary runs (a process ending between them skips the boundary).
  "PG22|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|data.smsEventsFromNow()|epochs.beginPairing(peerKeyHash).also { data.smsEventsFromNow() }|app_suite"
  # RG3: an Unpair landing between the router's authorization read and its epoch lookup is not seen again (a command
  # runs and an epoch with the former key's hash is written) ...
  "PG23|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|if (authorization() != a) {|if (false) {|app_suite"
  # ... or a session change with no pairing (the close after Unpair, a REPAIR_REQUIRED start) does not revoke.
  "PG24|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|if (authorization() == PairingAuthorization.None) epochs.revoke()||app_suite"
  # RG8: the notification names the paired iPhone in every pairing state (text, title, English, Persian).
  "PG25|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestService.kt|if (pairing == PairingState.PAIRED) R.string.link_notification_text_paired else R.string.link_notification_text_unpaired|R.string.link_notification_text_paired|privacy_suite"
  "PG26|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestService.kt|pairing == PairingState.PAIRED -> R.string.link_notification_title_paired|true -> R.string.link_notification_title_paired|privacy_suite"
  "PG27|apps/android/app/src/main/res/values/strings.xml|No iPhone is paired; the Bluetooth link is waiting for a pairing.|Authenticated, encrypted Bluetooth link for the paired iPhone.|privacy_suite"
  "PG28|apps/android/app/src/main/res/values-fa/strings.xml|هیچ آیفونی جفت نشده است؛ پیوند بلوتوث در انتظار جفت کردن است.|پیوند بلوتوث احراز هویت‌شده و رمزنگاری‌شده برای آیفون جفت‌شده.|privacy_suite"
  # Repair round after the merge (verifier findings on cac1b9f). RG18, an untrusted cursor: history dated after the
  # floor although received before the boundary (a wall clock that ran fast) is reported ...
  "PG29|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/sms/SmsProvider.kt|val news = window.filter { it.dateMillis <= until }|val news = window|reader_suite"
  # ... or reported later, once the clock passes its date (the cursor moves only with a reported row) ...
  "PG30|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/sms/SmsProvider.kt|cursor = if (window.size >= CAP && window.last().providerId < newest) window.last().providerId else newest|news.lastOrNull()?.let { cursor = it.providerId }|reader_suite"
  # ... or SMS beyond one poll's 200 rows after such a boundary are passed unread ...
  "PG31|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/sms/SmsProvider.kt|window.size >= CAP && window.last().providerId < newest|false|reader_suite"
  # ... or the boundary is applied, not committed (a later write of the new epoch can reach the disk first).
  "PG32|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/common/Access.kt|prefs.edit(commit = true) { values.forEach|prefs.edit { values.forEach|reader_suite"
  # RG8: a start the controller refuses starts the foreground service (its notification names a test that never runs).
  "PG33|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestService.kt|if (controller.refuseStart(mode)) return||gate_suite"
  # RG18 (both sides): the activation poll's rows are posted, so a request handled after the Ready is answered first and
  # the iPhone's opening is over before the backlog arrives.
  "PG34|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/command/CommandRouter.kt|if (Thread.currentThread() === activating) {|if (false) {|app_suite"
  # D17 UI guard rails (D21, step U1). The development-UI contract check fails when a label the run texts quote changes
  # (iPhone "Keep pairing", gateway "Start LK1 session"), a debug button's text changes ("DTMF 1"), the iPhone root's
  # scenePhase hook stops writing trigger=app-active (APP_ACTIVE, B9), the gateway's pairing card leaves list position 3
  # (auto-scroll), or the iPhone's display name changes. The check does not count contract_suite targets itself, so
  # each entry is caught by a label, literal, anchor, order, project or hash check.
  "UC1|apps/ios/App/SimCompanion/en.lproj/Localizable.strings|\"Keep pairing\"|\"Keep the pairing\"|contract_suite"
  "UC2|apps/android/app/src/main/res/values/strings.xml|>Start LK1 session<|>Start session<|contract_suite"
  "UC3|apps/ios/App/SimCompanion/Link/CommandDevView.swift|Button(\"DTMF 1\")|Button(\"DTMF one\")|contract_suite"
  "UC4|apps/ios/App/SimCompanion/SimCompanionApp.swift|trigger: \"app-active\"|trigger: \"appear\"|contract_suite"
  "UC5|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/ui/LinkTestScreen.kt|private const val PAIRING_ITEM = 3|private const val PAIRING_ITEM = 4|contract_suite"
  "UC6|apps/ios/project.yml|INFOPLIST_KEY_CFBundleDisplayName: \"2Tell\"|INFOPLIST_KEY_CFBundleDisplayName: \"2Tell (debug)\"|contract_suite"
  # ... and the gateway's pairing QR as drawn loses its 4-module quiet zone or error correction M (the scripts read it
  # from a screenshot; the shell's QR card draws the same bitmap).
  "UQ1|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/ui/PairingCard.kt|EncodeHintType.MARGIN to 4|EncodeHintType.MARGIN to 1|ui_suite"
  "UQ2|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/ui/PairingCard.kt|ErrorCorrectionLevel.M|ErrorCorrectionLevel.L|ui_suite"
  # D17 shell (D21, step U5): the Home status says "Linked" for a READY session on debug fixture keys or without
  # authentication (the stored pairing's keys no longer required) ...
  "UA1|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/model/GatewayStatus.kt|link.auth == LinkTestController.Auth.NOISE_PAIRED_KEYS|true|shell_suite"
  # ... the shell's feature card lists answering and ending calls without the default phone app role (the router does
  # not) ...
  "UA2|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/model/ServedFeatures.kt|if (holdsDialer) {|if (true) {|shell_suite"
  # ... call audio through the iPhone is shown as available while G2-MEDIA is open ...
  "UA3|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/model/ShellAvailability.kt|val callAudio: Availability = Availability.NOT_YET|val callAudio: Availability = Availability.AVAILABLE|shell_suite"
  # ... or a language loses a string (Arabic "Roaming"; Urdu until owner decision D34 removed the language).
  "UL6|apps/android/app/src/main/res/values-ar/strings_shell.xml|<string name=\"shell_sim_roaming\">تجوال</string>||l10n_suite"
  # U5 review: a failed start (FAILED, link thread still held) shows "Link is off" with "Turn on link", which then
  # does nothing (U5-R3) ...
  "UA7|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/model/GatewayStatus.kt|link.phase == LinkTestController.Phase.FAILED -> LINK_FAILED|false -> LINK_FAILED|shell_suite"
  # ... the hero offers "Show the code" while the iPhone checks a code that is already gone (U5-R5) ...
  "UA8|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/model/GatewayStatus.kt|-> if (i.verifying) PAIRING_VERIFYING else PAIRING|-> PAIRING|shell_suite"
  # ... or a Persian sentence that starts with "iPhone" loses its right-to-left mark and is laid out left to right
  # (U5-R1).
  "UL7|apps/android/app/src/main/res/values-fa/strings_shell.xml|<string name=\"shell_access_messages_body\">&#x200F;|<string name=\"shell_access_messages_body\">|l10n_suite"
  # D17 shell activity (step U6): the shell acts on a MainActivity launch extra (sc_pairing_open opens a pairing window
  # from an intent; ShellActivityExtrasTest) ...
  "UA4|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellActivity.kt|setContent {|if (intent.getBooleanExtra(\"sc_pairing_open\", false)) PairingLauncher.begin(this, controller); setContent {|shell_suite"
  # ... the shell's QR card no longer makes the window secure, so a screenshot or recording shows the pairing code
  # (ShellQrCardTest) ...
  "UA5|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/screens/QrCard.kt|window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)||shell_suite"
  # ... or ShellActivity is exported, so any installed app can start it (ShellLauncherTest).
  "UA6|apps/android/app/src/developmentDebug/AndroidManifest.xml|android:exported=\"false\"|android:exported=\"true\"|shell_suite"
  # D17 shell, U6 review: the shell's Pair makes the pairing and starts the session but never opens the pairing window
  # (PairingLauncherTest) ...
  "UA9|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/PairingLauncher.kt|p.begin { controller.resumeDiscoveryNow(\"pairing window opened\") }||shell_suite"
  # ... the SIM card's Allow asks for Place calls' permissions, so showing the SIM cards also shares call placement
  # (ShellHomeSemanticsTest) ...
  "UA10|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/screens/HomeScreen.kt|PermissionChecklist.request(PermissionChecklist.SIM_CARDS, facts.permissions)|PermissionChecklist.request(PermissionChecklist.Item.PLACE_CALLS, facts.permissions)|shell_suite"
  # ... or Back from Settings always goes to Home, so an unpaired phone leaves the setup (ShellNavigationTest).
  "UA11|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellApp.kt|is ShellRoute.Settings -> go(r.from)|is ShellRoute.Settings -> go(GatewaySetupFlow.Step.HOME)|shell_suite"
  # D17 shell, merge of main (review R1-DEV-2 / A1): the shell's Pair opens the window but no longer ends a running LK1
  # session's idle pause, unlike MainActivity's Pair since main's a9515b7 (PairingLauncherTest) ...
  "UA12|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/PairingLauncher.kt|controller.resumeDiscoveryNow(\"pairing window opened\") }|}|shell_suite"
  # ... or the controller steps drop the window's callback, so the real session stays paused for up to 16 s while the
  # iPhone scans the shell's QR (PairingLauncherPauseTest).
  "UA13|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/PairingLauncher.kt|Window { opened -> pairing.begin(opened) }|Window { _ -> pairing.begin() }|shell_suite"
  # The shell marks a permission refused for good as soon as an answer comes back denied with no rationale, so Back
  # closing Android's question hides Allow behind 'Android won't ask again' (review A3; PermissionChecklistTest).
  "UA14|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/model/PermissionChecklist.kt|else -> once += name|else -> forGood += name|shell_suite"
  # The shell reaches the lab flavor's manifest (review A4; ShellLauncherTest.otherFlavorsHaveNoShell, run in labDebug).
  "UA15|apps/android/app/src/lab/AndroidManifest.xml|<!-- A separate launcher entry for the lab screen; MainActivity (src/main) stays the normal entry point. -->|<activity android:name=\"com.example.simcompanion.gateway.shell.ShellActivity\" android:exported=\"false\" />|lab_suite"
  # A development string loses its Persian copy, which lint no longer reports since app/lint.xml ignores
  # MissingTranslation for values/strings.xml (review R1-DEV-3; DevelopmentStringsPersianTest).
  "UA16|apps/android/app/src/main/res/values-fa/strings.xml|    <string name=\"tab_link_test\">آزمون لینک بلوتوث</string>||shell_suite"
  # D17 UI shell logic (D21, step U2; pure Swift, host-tested). The shell must not open on a launch that carries a
  # development argument (scripts and run texts keep the development screens), say "Linked" without an authenticated
  # command session, offer call audio on this iPhone, wait ten minutes before "Can't reach", or send an emergency number
  # to the gateway instead of this iPhone's own Phone app.
  "US1|apps/ios/Sources/SimCompanionShell/AppSurface.swift|\"sc_link_mode\", \"sc_lab_tools\",|\"sc_lab_tools\",|swift_suite"
  "US2|apps/ios/Sources/SimCompanionShell/LinkBadge.swift|commandsConnected && link == .ready|link == .ready|swift_suite"
  "US3|apps/ios/Sources/SimCompanionShell/ShellFeature.swift|if self == .callAudioOnIPhone { return .notYet }|if self == .callAudioOnIPhone { return .inTesting }|swift_suite"
  "US4|apps/ios/Sources/SimCompanionShell/CompanionStatus.swift|cannotReachAfterMs: Int64 = 60_000|cannotReachAfterMs: Int64 = 600_000|swift_suite"
  "US5|apps/ios/Sources/SimCompanionShell/EmergencyNumbers.swift|isEmergency(typed) ? .system : .gateway|isEmergency(typed) ? .gateway : .gateway|swift_suite"
  # D17 UI shell lists and sample phone (D21, step U3; pure Swift, host-tested). The made-up phone must keep every
  # number in the fictional 555-0100..0199 range, keep everything it shows flagged as sample (no real command path),
  # and the Calls list's Missed filter must keep only missed and declined calls.
  "US6|apps/ios/Sources/SimCompanionShell/DemoDataset.swift|(100...199).contains(line)|(100...999).contains(line)|swift_suite"
  "US7|apps/ios/Sources/SimCompanionShell/DemoShellSource.swift|public let isSample = true|public let isSample = false|swift_suite"
  "US8|apps/ios/Sources/SimCompanionShell/RecentsPresenter.swift|if filter == .missed { shown = shown.filter { CallKind.of(\$0.type).isMissed } }||swift_suite"
  # D17 Settings (D21, step U10; pure Swift, host-tested). "Delete copies from this iPhone" runs the unpair wipe, which
  # forgets the command client's operations: it must stay refused while a call is live on the Android phone, not only
  # while one is being dialled.
  "US9|apps/ios/Sources/SimCompanionShell/CopiedData.swift|if liveCalls > 0 |if liveCalls > 1 |swift_suite"
  # D17 shell string tables, iOS (D21, step U4; scripts/check-l10n.py, pure Python). A language loses a key (Arabic
  # "Next"), a translation drops a positional argument (Turkish sample code), a draft loses its NEEDS NATIVE REVIEW
  # header (Turkish; Urdu until owner decision D34 removed the language), the English source promises quality
  # ("HD"), or Arabic loses its dual plural form.
  "UL1|apps/ios/App/SimCompanion/ar.lproj/Shell.strings|\"tour.next\" = \"التالي\";||l10n_suite"
  "UL2|apps/ios/App/SimCompanion/tr.lproj/Shell.strings|Örnek kodunuz %1\$@.|Örnek kodunuz %@.|l10n_suite"
  "UL3|apps/ios/App/SimCompanion/tr.lproj/Shell.strings|DRAFT 2026-12-06, machine-drafted for D17, NEEDS NATIVE REVIEW (tr)|Draft (tr)|l10n_suite"
  "UL4|apps/ios/App/SimCompanion/en.lproj/Shell.strings|\"pill.works\" = \"Works\";|\"pill.works\" = \"Works in HD\";|l10n_suite"
  "UL5|apps/ios/App/SimCompanion/ar.lproj/Shell.stringsdict|<key>two</key><string>%1\$lld رسالتان غير مقروءتين</string>||l10n_suite"
  # D17 iPhone root switch (D21, step U7). With the product shell as a second root, the one scenePhase hook must still
  # run on the first activation of either surface (DIAG1 trigger=app-active and "LK1 app front" when the app opens in
  # front; APP_ACTIVE, B9): it loses `initial: true`. Caught by the contract's anchor on the hook. The surface choice
  # itself is US1 (AppSurface, host-tested).
  "UC7|apps/ios/App/SimCompanion/SimCompanionApp.swift|.onChange(of: scenePhase, initial: true)|.onChange(of: scenePhase)|contract_suite"
  # D17 merge of main's D22 (review R1-DEV-1): a call from the Phone app's Recents while the product shell is shown
  # leaves the confirmation unmounted (the shell has no development call presenter), so it pops up later on Leave.
  # Caught by the contract's order anchor on the D22 entry.
  "UC8|apps/ios/App/SimCompanion/SimCompanionApp.swift|surface = .development // the shell's root mounts no such confirmation||contract_suite"
  # D17 shell lists, review L10N-1 / L10N-5 (pure Swift, host-tested): an Arabic app names the folded ک group with
  # Persian keheh instead of Arabic ك, or a Turkish app puts İrem and Irmak (and Şule and Sena) in one section.
  "US10|apps/ios/Sources/SimCompanionShell/ContactsPresenter.swift|case \"\\u{06A9}\": return \"\\u{0643}\"||swift_suite"
  "US11|apps/ios/Sources/SimCompanionShell/ContactsPresenter.swift|if latin == .turkish, let letter = LatinSections.turkishCapitals[first] { return letter }||swift_suite"
  # D17 review round 2. R2-DEV-1: a script or lab launch (a development argument such as -sc_link_mode lt1soak) is
  # offered the Preview tab, whose shell would drop the LT1 test (AppSurface.offersPreview, host-tested), or the root
  # stops asking it before showing the tab (the contract's anchor). R2-IOS-3: a call from the Phone app's Recents that
  # the development screens refuse still switches the shell away (the contract's order group).
  "US12|apps/ios/Sources/SimCompanionShell/AppSurface.swift|!developmentKeys.contains(where: { argument(\$0) != nil })|true|swift_suite"
  "UC9|apps/ios/App/SimCompanion/SimCompanionApp.swift|if Self.previewOffered {|if true {|contract_suite"
  "UC10|apps/ios/App/SimCompanion/SimCompanionApp.swift|if CompanionLinkService.shared.session.phone.phoneAppCall != nil {|if true {|contract_suite"
  # R2-IOS-1: a placed call that ends without an answer reports an earlier call's refusal as its own.
  "US13|apps/ios/Sources/SimCompanionShell/PlacedCallWatch.swift|guard let dial = now.dial, dial.id != earlierDial else { return nil }|guard let dial = now.dial else { return nil }|swift_suite"
  # SEC-R2-1 / HC2-1 / HC2-3: with a D22 switch on, Copied data still says "only in this app's memory", the delete and
  # forget confirmations stop saying that calls stay in the Phone app's Recents, or the tour's copied-data step keeps
  # its memory-only text.
  "US14|apps/ios/Sources/SimCompanionShell/CopiedData.swift|[any ? .copiedNoteOutside : .copiedNote] + noteLines|[.copiedNote] + noteLines|swift_suite"
  "US15|apps/ios/Sources/SimCompanionShell/CopiedData.swift|(callsInPhoneApp ? [.outsideCallsStay] : [])|(false ? [.outsideCallsStay] : [])|swift_suite"
  "US16|apps/ios/Sources/SimCompanionShell/TourScript.swift|step.body == .tourCopiedDataBody ? outside.tourCopiedDataBody : step.body|step.body|swift_suite"
  # R2-AND-1: the gateway shell's "Development screens" starts a second MainActivity over a running one instead of
  # bringing it to the front (ShellLauncherTest).
  "UA17|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellActivity.kt|.addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)||shell_suite"
  # Owner handover 2026-12-08: the shell turns the paired link on by itself in a status other than LINK_OFF, e.g. over
  # a pairing or a failed start, or never (ShellLinkAutoStartTest) ...
  "UA26|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellActivity.kt|status == GatewayStatus.LINK_OFF|status != GatewayStatus.LINK_OFF|shell_suite"
  # ... or the launcher alias goes back to the development screens, so the app's icon opens MainActivity again
  # (ShellLauncherTest).
  "UA27|apps/android/app/src/developmentDebug/AndroidManifest.xml|<intent-filter tools:node=\"removeAll\" />||shell_suite"
  # HC2-4: the guided tour's spotlight covers the sample phone's banner (scripts/check-shell-ui.sh, class banner).
  "UI1|apps/ios/App/SimCompanion/Shell/Tour/TourOverlay.swift|.sheetSampleBanner(model) { model.skipTour() } // over the scrim too (HC2-4)||shell_ui_suite"
  # SEC-R2-2: the shells store state again (the tour's "seen" in UserDefaults, the permission refusals in
  # SharedPreferences) instead of keeping it in memory (scripts/check-shell-ui.sh, class stored).
  "UI2|apps/ios/App/SimCompanion/Shell/ShellModel.swift|Self.tourSeen = true|Self.tourSeen = true; UserDefaults.standard.set(true, forKey: TourScript.progress.rawValue)|shell_ui_suite"
  "UI3|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellActivity.kt|ShellRefusals.value = after|ShellRefusals.value = after; getSharedPreferences(packageName, MODE_PRIVATE)|shell_ui_suite"
  # D17 review round 3. R3-DEV-1: main's start-delay probe argument (merged at 257be67) no longer forces the
  # development screens, so a probe launch offers the Preview tab and the shell's pair step could start a link session
  # during the probe (AppSurfaceTests).
  "US17|apps/ios/Sources/SimCompanionShell/AppSurface.swift|        \"sc_start_delay_probe\",||swift_suite"
  # SEC-R3-2: VoiceOver reads a one-time code's digits again, in the bubble and the conversation row (the redaction
  # replaces nothing; ConversationReviewTests) ...
  "US18|apps/ios/Sources/SimCompanionShell/SpokenText.swift|guard !cuts.isEmpty else { return nil }|return nil|swift_suite"
  # ... SEC-R3-1: a code cut by the row's 80-character preview is read in part ...
  "US19|apps/ios/Sources/SimCompanionShell/SpokenText.swift|if !digits.isEmpty, wanted.contains(where: { \$0.hasPrefix(digits) }) {|if false {|swift_suite"
  # ... or the gateway QR card's accessibility text holds the pairing payload (ShellQrCardTest).
  "UA18|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/screens/QrCard.kt|contentDescription = description,|contentDescription = text,|shell_suite"
  # R3-COPY-3: the sample phone's Forget and Delete ask first again, with confirmations that promise a deletion and
  # tell the person to forget this iPhone on their real Android phone (DemoDatasetTests).
  "US20|apps/ios/Sources/SimCompanionShell/CopiedData.swift|public var asksBeforeForgetOrDelete: Bool { self == .live }|public var asksBeforeForgetOrDelete: Bool { true }|swift_suite"
  # AND-R3-1: a paired session whose transport lost its GATT service for good (the adapter-on tries ran out) says
  # "Waiting for your iPhone / The link is on" with no action: the hero ignores the flag, the controller stops mirroring
  # it, or the transport stops setting it after the last try (GatewayStatusTest, TransportDownRestartTest).
  "UA19|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/model/GatewayStatus.kt|running && link.transportDown -> LINK_FAILED|false -> LINK_FAILED|shell_suite"
  "UA20|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|if (state.value.transportDown != lost) set { it.copy(transportDown = lost) }||shell_suite"
  "UA21|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|serviceLost = true // the last try: dark until Stop/Start||shell_suite"
  # ShellActivity's buttons on the real activity and controller (review AND-R3-2; ShellActivityActionsTest): Turn on
  # link restarts the controller instead of queueing the SESSION service, Restart link only queues the service (a FAILED
  # start keeps its thread, so nothing starts again: U5-R3), Pair opens the window without PairingLauncher's session
  # start (A1), or the rationale before a request is no longer captured, so a second denial never counts for good (A3).
  "UA22|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellActivity.kt|turnOnLink = { LinkTestService.start(this, LinkTestController.Mode.SESSION) },|turnOnLink = { controller.restart(LinkTestController.Mode.SESSION) },|shell_suite"
  "UA23|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellActivity.kt|restartLink = { controller.restart(LinkTestController.Mode.SESSION) },|restartLink = { LinkTestService.start(this, LinkTestController.Mode.SESSION) },|shell_suite"
  "UA24|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellActivity.kt|pair = { PairingLauncher.begin(this, controller) },|pair = { controller.pairingForUse().begin() },|shell_suite"
  "UA25|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellActivity.kt|rationaleBeforeRequest = permissions.filter { shouldShowRequestPermissionRationale(it) }.toSet()||shell_suite"
  # Owner decision D36 (the iPhone shell as the iPhone's own apps, light or dark; ShellAppearanceTests, PresenterTests,
  # ConversationScreenTests): secondary words drawn in the tertiary grey, a status word in the light orange or green,
  # a week-old call shown by its weekday, a tap that calls while calling back is not offered, every call marked with a
  # direction symbol, Delete on an empty keypad, a reason listed once per number, a Call button for numbers that do not
  # offer Call, or a shell screen forced dark again (scripts/check-shell-ui.sh, class appearance).
  "US21|apps/ios/Sources/SimCompanionShell/ShellAppearance.swift|case .textSecondary: return .secondaryLabel|case .textSecondary: return .tertiaryLabel|swift_suite"
  "US22|apps/ios/Sources/SimCompanionShell/ShellAppearance.swift|tone == .danger ? .danger : .textPrimary|tone == .danger ? .danger : ShellRole.tone(tone)|swift_suite"
  "US23|apps/ios/Sources/SimCompanionShell/ListTime.swift|(2...6).contains(d)|(2...7).contains(d)|swift_suite"
  "US24|apps/ios/Sources/SimCompanionShell/RecentsPresenter.swift|return callBack.isAvailable ? .call : .details|return .call|swift_suite"
  "US25|apps/ios/Sources/SimCompanionShell/RecentsPresenter.swift|kind == .outgoing ? kind.symbol : nil|kind.symbol|swift_suite"
  "US26|apps/ios/Sources/SimCompanionShell/KeypadPresenter.swift|let showsDelete = !typed.isEmpty|let showsDelete = true|swift_suite"
  "US27|apps/ios/Sources/SimCompanionShell/ContactsPresenter.swift|if case .unavailable(let reason?) = state, !out.contains(reason) { out.append(reason) }|if case .unavailable(let reason?) = state { out.append(reason) }|swift_suite"
  "US28|apps/ios/Sources/SimCompanionShell/ContactsPresenter.swift|public var callTargets: [ContactNumberRow] { numbers.filter { \$0.call.isAvailable } }|public var callTargets: [ContactNumberRow] { numbers }|swift_suite"
  "UI4|apps/ios/App/SimCompanion/Shell/ShellRootView.swift|.id(mode)|.id(mode).preferredColorScheme(.dark)|shell_ui_suite"
  # D37 (the gateway shell is standard Material 3, docs/product/ANDROID-MATERIAL-SHELL.md): the shell draws the D21
  # preview's always-dark scheme on a light phone, a Persian page loses its taller lines (Arabic and Persian have them
  # since owner decision D34 removed Urdu), the tall lines are no taller, or one of the thirty styles is left at
  # Material's height (ShellMaterialThemeTest) ...
  "UM1|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/ui/theme/ShellTheme.kt|fun choose(dark: Boolean): Choice = if (dark) Choice.DYNAMIC_DARK else Choice.DYNAMIC_LIGHT|fun choose(dark: Boolean): Choice = Choice.DYNAMIC_DARK|shell_suite"
  "UM2|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/ui/theme/ShellType.kt|private val TALL_SCRIPTS = setOf(\"ar\", \"fa\")|private val TALL_SCRIPTS = setOf(\"ar\")|shell_suite"
  "UM3|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/ui/theme/ShellType.kt|fun TextStyle.tall() = copy(lineHeight = lineHeight * TALL_LINE_FACTOR)|fun TextStyle.tall() = copy(lineHeight = lineHeight)|shell_suite"
  "UM4|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/ui/theme/ShellType.kt|labelSmallEmphasized = t.labelSmallEmphasized.taller(),||shell_suite"
  # ... Persian is drawn in the system font again instead of the bundled Vazirmatn (owner 2026-12-08;
  # ShellMaterialThemeTest), or the app's language list names Persian with a region (ShellLanguageTest) ...
  "UM12|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/ui/theme/ShellType.kt|fun fontFor(language: String): FontFamily? = if (language == \"fa\") vazirmatn else null|fun fontFor(language: String): FontFamily? = null|shell_suite"
  "UM13|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellLanguage.kt|    PERSIAN(\"fa\", \"فارسی\"),|    PERSIAN(\"fa\", \"فارسی (ایران)\"),|shell_suite"
  # ... the system bar icons stay light over the light page, as the D21 call forced them (ShellSystemBarsTest) ...
  "UM5|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellActivity.kt|        enableEdgeToEdge()|        enableEdgeToEdge(androidx.activity.SystemBarStyle.dark(android.graphics.Color.TRANSPARENT), androidx.activity.SystemBarStyle.dark(android.graphics.Color.TRANSPARENT))|shell_suite"
  # ... a failed link is shown in the attention colour, or linked not in the colour of what works (StatusToneTest) ...
  "UM6|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/model/StatusTone.kt|GatewayStatus.LINK_FAILED -> ERROR|GatewayStatus.LINK_FAILED -> ATTENTION|shell_suite"
  "UM7|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/model/StatusTone.kt|GatewayStatus.LINKED -> POSITIVE|GatewayStatus.LINKED -> INFO|shell_suite"
  # ... the setup progress bar lags a step behind (GatewaySetupFlowTest) ...
  "UM8|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/model/GatewaySetupFlow.kt|if (number in 1..NUMBERED) number.toFloat() / NUMBERED else null|if (number in 1..NUMBERED) (number - 1).toFloat() / NUMBERED else null|shell_suite"
  # ... the pairing code's plate takes the theme's surface, so in the dark theme the code is no longer dark on light
  # (ShellQrCardTest) ...
  "UM9|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/screens/QrCard.kt|val plate = ShellColors.QrPlate|val plate = androidx.compose.material3.MaterialTheme.colorScheme.surface|shell_suite"
  # ... or a numbered step no longer says "Setup n of 5" as its state, or a clickable list row is not a button for
  # TalkBack (ShellPagesSemanticsTest).
  "UM10|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/screens/ShellPage.kt|modifier = Modifier.clearAndSetSemantics { stateDescription = label },|modifier = Modifier,|shell_suite"
  "UM11|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/ui/components/ShellList.kt|modifier = modifier.semantics { role = Role.Button },|modifier = modifier,|shell_suite"
  # The pre-READY refusal contract (LINK.md 5.2 "Failure" and section 6; ADR-0005 amendment 2026-12-06, decision 1).
  # The gateway's drop of a central leaves its LK1 service in place, so a connected iPhone sees no service change ...
  "KB21|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|            resetService()||link_suite"
  # ... or the gateway app's session does not pass the driver's closeConnection on to the transport, so a refused
  # central is neither cancelled nor sees the service change ...
  "KB36|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GatewayLinkSession.kt|server.disconnectCentral() // the drop of a refused central too|// no drop of a refused central|link_suite"
  # ... or the gateway's idle pause after a failed handshake is gone (it waits 500 ms after the first failure) ...
  "KP39|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|val delay = ReconnectBackoff.delayMs(minOf(idleFailures, 31), 0.5)|val delay = ReconnectBackoff.delayMs(1, 0.5) * 0|kotlin_suite"
  "SP50|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|let delay = ReconnectBackoff.delayMs(attempt: min(idleFailures, 31), unitRandom: 0.5)|let delay = ReconnectBackoff.delayMs(attempt: 1, unitRandom: 0.5) * 0|swift_suite"
  # ... or refused RECONNECTs (no pin, other keys) count against an open pairing window and close it ...
  "K52|apps/android/securesession/src/main/kotlin/com/example/simcompanion/securesession/NoiseKeys.kt|if (mode != NoiseMode.PAIRING) return|if (mode == null) return|secure_suite"
  # ... or a PAIRING whose window closed before its message 3 still pins its peer ...
  "K53|apps/android/securesession/src/main/kotlin/com/example/simcompanion/securesession/NoiseKeys.kt|if (!consumed) throw PairingRefused(|if (false) throw PairingRefused(|secure_suite"
  # ... or a refused handshake is answered by a record before any session exists (a planted refusal notice).
  "KP40|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/NoiseLinkAuthenticator.kt|            keyring.handshakeFailed(mode, initiator)|            keyring.handshakeFailed(mode, initiator); if (!initiator) send(LinkFraming.Channel.CONTROL, byteArrayOf(0))|kotlin_suite"
  "SP51|apps/ios/Sources/SimCompanionProtocol/NoiseLinkAuthenticator.swift|keyring.handshakeFailed(mode: mode, initiator: initiator)|keyring.handshakeFailed(mode: mode, initiator: initiator); if !initiator { send(.control, [0]) }|swift_suite"
  # ... or such a notice is planted on one cause only: a message 1 that decrypts to a payload.
  "KP57|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/NoiseLinkAuthenticator.kt|if (e.readMessage(message).isNotEmpty()) return@step fail(\"unexpected handshake payload\")|if (e.readMessage(message).isNotEmpty()) { if (!initiator) send(LinkFraming.Channel.CONTROL, byteArrayOf(0)); return@step fail(\"unexpected handshake payload\") }|kotlin_suite"
  "SP72|apps/ios/Sources/SimCompanionProtocol/NoiseLinkAuthenticator.swift|guard try e.readMessage(message).isEmpty else { return fail(\"unexpected handshake payload\") }|guard try e.readMessage(message).isEmpty else { if !initiator { send(.control, [0]) }; return fail(\"unexpected handshake payload\") }|swift_suite"
  # Unanswered handshakes (LINK.md 5.1 "Unanswered handshakes and the not-answered hint"; ADR-0005 amendment 2026-12-06,
  # decision 3): the central counts a handshake whose link ended before any record from the peer. A peer that answered
  # (the LT1 echo test, a handshake that then timed out or lost its link) is counted too ...
  "KP41|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|LinkState.AUTHENTICATING && !peerSentRecord))|LinkState.AUTHENTICATING))|kotlin_suite"
  "SP52|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|machine.state == .authenticating, !peerSentRecord else { return }|machine.state == .authenticating else { return }|swift_suite"
  # ... or a loss before this side's first handshake record was handed to the transport is counted ...
  "KP42|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|val sentAt = firstHandshakeRecordSentAtMs ?: return|val sentAt = firstHandshakeRecordSentAtMs ?: clock.nowMs()|kotlin_suite"
  "SP53|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|guard let sentAt = firstHandshakeRecordSentAtMs else { return }|let sentAt = firstHandshakeRecordSentAtMs ?? clock.nowMs()|swift_suite"
  # ... or an authenticated READY no longer resets the count ...
  "KP43|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (session?.authenticated == true) clearUnanswered(\"authenticated READY\")||kotlin_suite"
  "SP54|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|if session?.authenticated == true { clearUnanswered(\"authenticated READY\") }||swift_suite"
  # ... or every reset of the rejection back-off (the app in front, a new pairing) resets the count too ...
  "KP44|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (rejectionsInARow == 0) return|clearUnanswered(why); if (rejectionsInARow == 0) return|kotlin_suite"
  "SP55|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|guard rejectionsInARow > 0 else { return }|clearUnanswered(why); guard rejectionsInARow > 0 else { return }|swift_suite"
  # ... or the hint is due without its two-minute span ...
  "KP45|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|clock.nowMs() - firstUnansweredAtMs >= LinkPolicy.UNANSWERED_HINT_MIN_SPAN_MS|true|kotlin_suite"
  "SP56|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|clock.nowMs() - firstUnansweredAtMs >= Int64(LinkPolicy.unansweredHintMinSpanMs)|true|swift_suite"
  # ... or the "hint is due" line is not logged again for a later run after an authenticated READY reset the count ...
  "KP58|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|        hintDueLogged = false||kotlin_suite"
  "SP73|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|        hintDueLogged = false||swift_suite"
  # ... or the authenticate timeout (a drop that never reached the companion) is not counted ...
  "KP46|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (armedIn == LinkState.AUTHENTICATING) noteUnanswered(\"authenticate timeout\")||kotlin_suite"
  "SP57|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|if armedIn == .authenticating { self.noteUnanswered(\"authenticate timeout\") }||swift_suite"
  # ... or an unanswered handshake is counted as a rejection (paced, its peer held responsible) ...
  "KP47|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|unansweredSinceReady++|noteSetupRejected(); unansweredSinceReady++|kotlin_suite"
  "SP58|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|unansweredSinceReady += 1|noteSetupRejected(); unansweredSinceReady += 1|swift_suite"
  # ... or an LF1 error from the peer (it sent bytes) is counted ...
  "KP48|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|diag(\"LF1 error \$code: link dropped\")|diag(\"LF1 error \$code: link dropped\"); noteUnanswered(\"LF1 error\")|kotlin_suite"
  "SP59|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|diag(\"LF1 error \\(code): link dropped\")|diag(\"LF1 error \\(code): link dropped\"); noteUnanswered(\"LF1 error\")|swift_suite"
  # ... or a development READY (never authenticated) resets the count ...
  "KP49|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (session?.authenticated == true) clearUnanswered(|if (session != null) clearUnanswered(|kotlin_suite"
  "SP60|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|if session?.authenticated == true { clearUnanswered(|if session != nil { clearUnanswered(|swift_suite"
  # ... or the gateway (peripheral) counts its own unanswered handshakes.
  "KP50|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|if (!(isCentral && machine.state|if (!(machine.state|kotlin_suite"
  "SP61|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|guard isCentral, machine.state == .authenticating|guard machine.state == .authenticating|swift_suite"
  # The gateway's bounded drain before it drops a central (LINK.md section 6; ADR-0005 amendment 2026-12-06, item 5):
  # units already queued (a sealed Close) are cut off by the drop's service change ...
  "KB22|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|unsent == 0) return dropCentral(|true) return dropCentral(|link_suite"
  # ... or the drop waits for them without its 250 ms bound ...
  "KB23|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|        handler.postDelayed(drainBound, DRAIN_BEFORE_DISCONNECT_MS)||link_suite"
  # ... or a notification failure does not end the wait ...
  "KB24|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|        endDrain(\"a notification failed\")||link_suite"
  # ... or the last unit sent does not end it (the drop always waits the full bound) ...
  "KB25|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|if (draining && unsentUnits() == 0) endDrain(\"queued units sent\")||link_suite"
  # ... or its bound stays on the handler after close() ...
  "KB26|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|        stopDrain() // its bound never runs on the closed server||link_suite"
  # ... or after the central left (the bound then drops the next central) ...
  "KB27|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|stopDrain() // nothing left to drop|// nothing left to drop|link_suite"
  # ... or after adapter off ...
  "KB28|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|stopDrain() // the link is gone with the adapter|// the link is gone with the adapter|link_suite"
  # ... or a drop asked at a notification failure waits, although the units left can no longer arrive in order.
  "KB29|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|unitLostOnLink = true // a notification failed or was refused||link_suite"
  # ... or a unit the transport could not queue (queue full, unit too large) is not marked, so the drop that
  # GatewayLinkSession then asks for, with the connection still attached, waits while later units follow the gap.
  "KB30|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|unitLostOnLink = true // a unit not queued||link_suite"
  # ... or the drop counts only queued units, not the one in flight: a one-unit sealed Close (an ATT MTU of 517 on the
  # phones) is handed to the platform at once, so nothing is queued and the service change cuts it off again.
  "KB31|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|unsent == 0) return dropCentral(|queue.size == 0) return dropCentral(|link_suite"
  # ... or the central turning notifications off during the drain leaves the drop waiting for the bound, although
  # nothing more can leave (a drop asked of a central not subscribed is at once).
  "KB35|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GattServerTransport.kt|if (enable) pump() else endDrain(\"the central turned notifications off\")|if (enable) pump()|link_suite"
  # The gateway's idle pause ends early only from its own UI (LINK.md 5.1 "Idle restart"; ADR-0005 amendment 2026-12-06,
  # item 5): the failed handshake that starts a pause ends it at once (a peer event) ...
  "KP51|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|diag(\"waiting for a new connection in \$delay ms (failure \$idleFailures in a row)\")|diag(\"waiting for a new connection in \$delay ms (failure \$idleFailures in a row)\"); resumeDiscoveryNow(\"a failed handshake\")|kotlin_suite"
  "SP63|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|diag(\"waiting for a new connection in \\(delay) ms (failure \\(idleFailures) in a row)\")|diag(\"waiting for a new connection in \\(delay) ms (failure \\(idleFailures) in a row)\"); resumeDiscoveryNow(\"a failed handshake\")|swift_suite"
  # ... or the gateway's Pair ends the pause but keeps the failure count (the next failure pauses up to 16 s, not 500 ms) ...
  "KP52|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|idleFailures = 0 // a failure after this pauses 500 ms again|// a failure after this pauses 500 ms again|kotlin_suite"
  "SP64|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|self.idleFailures = 0 // a failure after this pauses 500 ms again|// a failure after this pauses 500 ms again|swift_suite"
  # ... or a central connecting during the pause (the driver closes that connection) ends it ...
  "KP56|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|diag(\"connection in \${machine.state}: closed\")|diag(\"connection in \${machine.state}: closed\"); resumeDiscoveryNow(\"a connection\")|kotlin_suite"
  "SP69|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|self.diag(\"connection in \\(self.machine.state.rawValue): closed\")|self.diag(\"connection in \\(self.machine.state.rawValue): closed\"); self.resumeDiscoveryNow(\"a connection\")|swift_suite"
  # ... or a transport callback that reaches the gateway app's session ends it: the central leaving, a central
  # subscribing, a transport error (the path of the transport's own timers too), a central connecting (F12's link up,
  # KB58; added after the merge with the F12 branch). KB32 retargeted at that merge, where onCentralDisconnected also
  # reports a central that went before subscribing (CentralLinkUp).
  "KB58|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GatewayLinkSession.kt|        if (centralLinkUp.connected()) driver.onLinkUp()|        if (centralLinkUp.connected()) driver.onLinkUp(); driver.resumeDiscoveryNow(\"central connected\")|link_suite"
  "KB32|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GatewayLinkSession.kt|val failedBeforeSubscribing = centralLinkUp.disconnected()|val failedBeforeSubscribing = centralLinkUp.disconnected(); driver.resumeDiscoveryNow(\"central disconnected\")|link_suite"
  "KB33|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GatewayLinkSession.kt|        driver.onConnected(u)|        driver.onConnected(u); driver.resumeDiscoveryNow(\"subscribed\")|link_suite"
  "KB34|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/GatewayLinkSession.kt|    fun onTransportError() {|    fun onTransportError() { driver.resumeDiscoveryNow(\"transport error\")|link_suite"
  # The same through LinkTestController, which real transport events pass through: its listener ends the pause on the
  # central leaving, a central subscribing, a transport error or a central connecting (KB59) ...
  "KB59|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|                s.onCentralConnected() // the driver's link up (EV-B04-BG-3 F12)|                s.onCentralConnected(); s.resumeDiscoveryNow(\"central connected\") // the driver's link up (EV-B04-BG-3 F12)|link_suite"
  "KB37|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|                it.onCentralDisconnected()|                it.onCentralDisconnected(); it.resumeDiscoveryNow(\"central disconnected\")|link_suite"
  "KB38|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|            session?.onSubscribed(enabled)|            session?.onSubscribed(enabled); session?.resumeDiscoveryNow(\"subscribed\")|link_suite"
  "KB39|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|if (s != null) s.onTransportError() else transport?.disconnectCentral()|if (s != null) { s.onTransportError(); s.resumeDiscoveryNow(\"transport error\") } else transport?.disconnectCentral()|link_suite"
  # ... or the controller's resumeDiscoveryNow, the gateway's Pair, no longer reaches the running session.
  "KB40|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|handler?.post { session?.resumeDiscoveryNow(why) }|handler?.post { }|link_suite"
  # ... or GatewayPairing.begin runs the Pair's callback also when the flow ignores Begin (no window opened: a paired
  # gateway, a window already open), or never; or MainActivity's Pair passes it no callback.
  "KB41|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/pairing/GatewayPairing.kt|if (apply(PairingEvent.Begin) == null) return@onMain|if (apply(PairingEvent.Begin) == null) return@onMain onOpened()|link_suite"
  "KB42|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/pairing/GatewayPairing.kt|        onOpened()||link_suite"
  "KB43|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt|p.begin { controller.resumeDiscoveryNow(\"pairing window opened\") }|p.begin()|link_suite"
  # D22 calls (ADR-0010 Recommendation A, Amendment 1). The switches: switch 2 counts without switch 1, can be stored
  # while switch 1 is off, or survives switch 1 going off; a missing value reads as on; the old Recents value stays ...
  "SD1|apps/ios/Sources/SimCompanionPhone/IntegrationSettings.swift|get { systemCallScreen && flag(Self.phoneRecentsKey) }|get { flag(Self.phoneRecentsKey) }|swift_suite"
  "SD2|apps/ios/Sources/SimCompanionPhone/IntegrationSettings.swift| systemCallScreen else { return }| true else { return }|swift_suite"
  "SD3|apps/ios/Sources/SimCompanionPhone/IntegrationSettings.swift|if !newValue { store.set(false, forKey: Self.phoneRecentsKey) }||swift_suite"
  "SD4|apps/ios/Sources/SimCompanionPhone/IntegrationSettings.swift|store.object(forKey: key) as? Bool ?? false|store.object(forKey: key) as? Bool ?? true|swift_suite"
  "SD5|apps/ios/Sources/SimCompanionPhone/IntegrationSettings.swift|store.removeObject(forKey: Self.legacyPhoneRecentsKey)||swift_suite"
  # ... the call plan: CallKit with switch 1 off; an answer on the Android phone keeps ringing here; a call answered
  # here stays in CallKit without a media route, without the honest-limit notice, after its audio never started or
  # stopped; dials through CallKit without a media route ...
  "SD6|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|            if ringsInCallKit {|            if true {|swift_suite"
  "SD7|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|if !e.started && !e.answered && Self.answeredStatuses.contains(c.status) {|if false {|swift_suite"
  "SD8|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|if policy.mediaRoute {|if true {|swift_suite"
  "SD9|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|post(e.started ? .connectedOnAndroid : .answeredOnAndroid, ref, handle: \"\")]|]|swift_suite"
  "SD10|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|nowMs >= since + Self.mediaStartWaitMs|nowMs >= since + Self.mediaStartWaitMs + 3_600_000|swift_suite"
  "SD11|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|            if running {|            if true {|swift_suite"
  "SD12|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|var dialsThroughCallKit: Bool { systemCallScreen && mediaRoute }|var dialsThroughCallKit: Bool { systemCallScreen }|swift_suite"
  # ... a ringing call gets a new UUID after a short drop (ended at the loss, or by the empty list before the session's
  # call_snapshot, or by the client never marking its list known); the grace never waits; a decline while the link
  # is down is sent; an ended call rings again ...
  "SD13|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|if ringing { continue }||swift_suite"
  "SD14|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|let known = snapshotDueUntilMs == nil|let known = true|swift_suite"
  "SD15|apps/ios/Sources/SimCompanionCommands/CommandClient.swift|callsKnown = true|callsKnown = false|swift_suite"
  "SD16|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|guard nowMs >= lost + Self.ringReconnectGraceMs else { return [] }||swift_suite"
  "SD17|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|if lostAtMs != nil, e.ref != nil {|if false, e.ref != nil {|swift_suite"
  "SD18|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|if done.contains(ref) { continue }||swift_suite"
  # ... Hold and the keypad offered whatever supported_actions says; the incoming notice stays after the answer or is
  # posted again on every update ...
  "SD19|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|holding = actions.contains(.hold)|holding = true|swift_suite"
  "SD20|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|dtmf = actions.contains(.dtmf)|dtmf = true|swift_suite"
  "SD21|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|if kinds.contains(.incoming), c?.status != .ringingIn {|if kinds.contains(.incoming), c == nil {|swift_suite"
  "SD22|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|!released.contains(ref), notices[ref] == nil else { continue }|!released.contains(ref) else { continue }|swift_suite"
  # ... a call from the Phone app: an emergency number dialled through the Android phone, a dial with the switches off.
  "SD23|apps/ios/Sources/SimCompanionPhone/StartCallIntent.swift|if isEmergency(number) { return .emergency(url: \"tel:\" + number) }||swift_suite"
  "SD24|apps/ios/Sources/SimCompanionPhone/StartCallIntent.swift|return enabled ? .dial(number) : .ignored(.switchesOff)|return .dial(number)|swift_suite"
  # NF-1 (SC1-F7, NATIVE-FEEL.md): a refused report rings nowhere (Focus, missing VoIP mode) or despite the person's
  # block list; missingVoIPBackgroundMode leaves CallKit in use for the calls that follow, for the ring or for dials ...
  "SF1|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|public var notifies: Bool { self != .blockList }|public var notifies: Bool { self == .other }|swift_suite"
  "SF2|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|public var notifies: Bool { self != .blockList }|public var notifies: Bool { true }|swift_suite"
  "SF3|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|if refusal == .missingVoIPBackgroundMode { callKitUnavailable = true }||swift_suite"
  "SF4|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|public var ringsInCallKit: Bool { policy.systemCallScreen && !callKitUnavailable }|public var ringsInCallKit: Bool { policy.systemCallScreen }|swift_suite"
  "SF5|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|public var dialsThroughCallKit: Bool { policy.dialsThroughCallKit && !callKitUnavailable }|public var dialsThroughCallKit: Bool { policy.dialsThroughCallKit }|swift_suite"
  # ... a tap on the app's call screen never goes through CallKit, is sent directly after CallKit performed it or twice
  # after one refusal, declines a ringing call with an end, or sends several keys at once.
  "SF6|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|if let uuid = byRef[callRef], entries[uuid]?.callKit == true {|if let uuid = byRef[callRef], false {|swift_suite"
  "SF7|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|if let i = screenTaps.firstIndex(where: { \$0.uuid == uuid && \$0.action == action }) { screenTaps.remove(at: i) }||swift_suite"
  "SF8|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|return screenTaps.remove(at: i)|return screenTaps[i]|swift_suite"
  "SF9|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|case .end: return status == .ringingIn ? .reject(callRef) : .end(callRef)|case .end: return .end(callRef)|swift_suite"
  "SF10|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|guard digits.count == 1, let d = digits.first,|guard let d = digits.first,|swift_suite"
  # Review of D22 (the reviewer's surviving mutants M1, M4, M6): a refused report posts the ring notice for a call that
  # no longer rings, a lost session keeps the calls it knew (a refused report then rings a call that ended), a dial
  # cancelled before it connected ends as remote ended ...
  "SR1|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|guard c.status == .ringingIn else { return [] }|guard true else { return [] }|swift_suite"
  "SR2|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|calls.removeAll()||swift_suite"
  "SR3|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|case .canceled? where entry.started && !entry.reportedConnected: return .failed||swift_suite"
  # ... finding 1: the pre-RC1 value removed before the first unlock, the switches read only once ...
  "SR4|apps/ios/Sources/SimCompanionPhone/IntegrationSettings.swift|if protectedDataAvailable && !legacyRemoved {|if !legacyRemoved {|swift_suite"
  "SR5|apps/ios/Sources/SimCompanionPhone/IntegrationSettings.swift|guard now != applied else { return nil }|guard applied == nil else { return nil }|swift_suite"
  # ... finding 2: the reconnect grace kept while the app is in the background (suspended, no tick) ...
  "SR6|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|if canWait {|if true {|swift_suite"
  # ... findings 4 to 7: a declined call answered on the Android phone kept as a CallKit call, a tap CallKit performs
  # after the plan let the call go lost, a refused tap's command computed from a later status, a failed answer kept
  # by the plan without its notice ...
  "SR7|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|if action == .end, ref != nil { release(uuid) }||swift_suite"
  "SR8|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|guard var e = entries[uuid] else { return .fail }|guard var e = entries[uuid] else { screenTaps.removeAll { \$0.uuid == uuid }; return .fail }|swift_suite"
  "SR9|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|addTap(ScreenTap(uuid: uuid, action: action, owed: req))|addTap(ScreenTap(uuid: uuid, action: action, owed: Self.directRequest(action, callRef: callRef, status: .active)))|swift_suite"
  "SR10|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|return [.reportEnded(uuid, .failed)] + ringAsNotice(ref)|return []|swift_suite"
  "SR11|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|noticeOwed.append(ref)||swift_suite"
  # ... finding 8 and the nits: call notices of an earlier process kept, a notice flashed for a call answered directly,
  # a cancelled CallKit dial not recorded as a tap, the honest-limit notices posted with the app in front, a refusal
  # code read in another domain, a CallKit action taken for a tap of the call screen.
  "SR12|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|} && !isLive(id)|} && true|swift_suite"
  "SR13|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|guard refusal.notifies, !e.answered, !answerSent.contains(ref) else { return [] }|guard refusal.notifies, !e.answered else { return [] }|swift_suite"
  "SR14|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|addTap(ScreenTap(uuid: uuid, action: .end, owed: nil))||swift_suite"
  "SR15|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|public var postsWhileAppInFront: Bool { self == .incoming }|public var postsWhileAppInFront: Bool { true }|swift_suite"
  "SR16|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|if domain == incomingCallDomain, code == blockList { return .blockList }|if code == blockList { return .blockList }|swift_suite"
  "SR17|apps/ios/Sources/SimCompanionPhone/CallKitPlanner.swift|let tapped = isScreenTap(action, uuid: uuid)|let tapped = false|swift_suite"
  # Audio r2 U2 (the lab bridge fails honestly): the helper's START says started although capture did not open ...
  "LM1|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/StartReport.kt|.put(\"started\", captureError == null)|.put(\"started\", true)|lab_suite"
  # ... a port that appears after the call is ACTIVE gets no MEDIA offer ...
  "KM5|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|        evaluate() // a port that appeared after ACTIVE|        // a port that appeared after ACTIVE|media_suite"
  # ... or a port that fails after its start does not release the MEDIA channel.
  "KM6|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|drop(release = true, why = \"call audio port failed\")|drop(release = false, why = \"call audio port failed\")|media_suite"
  # Audio r2 U8: the LAB-001 report accepts a media case without the people's verdict.
  "PM3|scripts/mac/lab-001-report.py|return \"FAIL\", [\"no verdict recorded\"]|return \"PASS\", []|lab_report_suite"
  # Audio r2 U8 review: the G2-MEDIA label without the phones' logs. A missing or empty phone log is not seen ...
  "PM4|scripts/mac/lab-001-report.py|    logs_ok = all(v == \"present\" for v in phone_logs.values())|    logs_ok = True|lab_report_suite"
  # ... a MEDIA channel end before the hang-up (M6, M9) counts as asked for ...
  "PM5|scripts/mac/lab-001-report.py|and (first_end is None or rel < first_end - CLOCK_SLACK_S)]|and False]|lab_report_suite"
  # ... M8 needs no new MEDIA offer after the link loss ...
  "PM6|scripts/mac/lab-001-report.py|reasons.append(\"gateway: MEDIA not offered again after the loss\")|pass|lab_report_suite"
  # ... M9's jitter depth and target may grow through the call ...
  "PM7|scripts/mac/lab-001-report.py|if growth > GROWTH_MAX:|if False:|lab_report_suite"
  # ... M9's losses are not bounded ...
  "PM8|scripts/mac/lab-001-report.py|if share > LOSS_MAX:|if False:|lab_report_suite"
  # ... M6 needs no media counters while B is locked ...
  "PM9|scripts/mac/lab-001-report.py|reasons.append(f\"{side}: media counters not logged throughout (MEDIA not shown flowing)\")|pass|lab_report_suite"
  # ... M6 accepts a link that left READY ...
  "PM10|scripts/mac/lab-001-report.py|reasons.append(f\"{side}: link left READY\")|pass|lab_report_suite"
  # ... or the label ignores the log facts.
  "PM11|scripts/mac/lab-001-report.py|if label_ok and criteria[\"log_facts_m6_m8_m9_both_calls\"]:|if label_ok:|lab_report_suite"
  # Audio r2 U8 review: the H run keeps the routed device's product name from an older helper.
  "PM12|scripts/mac/lab-001-report.py|text = rx.sub(to, text)|text = text|lab_report_suite"
  # LAB-001 run 20261208T135843Z: --helper-json scrubbed the H3 scores to <n> (the JSON broke) ...
  "PM16|scripts/mac/lab-001-report.py|return scrub(JSON_FRACTION.sub(short_fraction, text))|return scrub(text)|lab_report_suite"
  # ... and a selftest without any score is UNKNOWN, never a FAIL (or a PASS) of H3.
  "PM17|scripts/mac/lab-001-report.py|h3 = None if best is None else best[1] >= THRESHOLD|h3 = best is not None and best[1] >= THRESHOLD|lab_report_suite"
  # The phrase tool plays the codeword SynthPhrase looks for (pinned in both).
  "PM18|scripts/mac/lab-phrase-wav.py|            if idx != prev:|            if True:|lab_phrase_suite"
  # Audio r2 U2 review: a closed lab bridge stays the call audio port.
  "LM2|apps/android/app/src/lab/java/com/example/simcompanion/gateway/lab/HelperBridge.kt|LabBridgeHolder.clear(this)|LabBridgeHolder.clear(null)|lab_suite"
  # The merge of the refusal work and EV-B04-BG-3 F12 (claude/merge-f12-f13): the AUTHENTICATING timer's firing, where
  # both act, no longer says how late it fired (aLateAuthenticateTimeoutSaysHowLateAndIsStillAnUnansweredHandshake; F12's
  # own test covers only NEGOTIATING and an attempt's GATT setup limit).
  "KP73|apps/android/protocol/src/main/kotlin/com/example/simcompanion/protocol/LinkDriver.kt|noteLate(\"\$armedIn limit\", late) // a bounded exchange|if (armedIn != LinkState.AUTHENTICATING) noteLate(\"\$armedIn limit\", late) // a bounded exchange|kotlin_suite"
  "SP100|apps/ios/Sources/SimCompanionProtocol/LinkDriver.swift|self.noteLate(\"\(armedIn.rawValue) limit\", late) // a bounded exchange|if armedIn != .authenticating { self.noteLate(\"\(armedIn.rawValue) limit\", late) } // a bounded exchange|swift_suite"
  # Audio r2 U5 (gateway timing for the lab media path): the capture backlog guard trims on the instant backlog
  # instead of the window's minimum (it would cut far-end voice after a burst) ...
  "LM3|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/CaptureBacklogGuard.kt|val min = windowMin|val min = backlog|lab_suite"
  # ... a negative (unknown) backlog estimate counts in the window ...
  "LM4|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/CaptureBacklogGuard.kt|if (backlog < 0) {|if (false) {|lab_suite"
  # ... the non-blocking drain asks for a whole chunk however little is left (it discards more than asked) ...
  "LM5|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/CaptureBacklogGuard.kt|val n = readNonBlocking(buf, minOf(left, buf.size))|val n = readNonBlocking(buf, buf.size)|lab_suite"
  # ... the backlog estimate leaves out the time since the AudioRecord timestamp ...
  "LM6|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/CaptureBacklogGuard.kt|val estimate = unread + since|val estimate = unread|lab_suite"
  # ... the lab bridge's reader thread (it runs the Concentus encode of every downlink frame) keeps the default priority ...
  "LM7|apps/android/app/src/lab/java/com/example/simcompanion/gateway/lab/HelperBridge.kt|Thread({ urgentAudioPriority(); readLoop(input) }, RX_THREAD)|Thread({ readLoop(input) }, RX_THREAD)|lab_suite"
  # ... the codec warm-up runs on the calling thread (the link Handler) ...
  "KM7|apps/android/core/src/main/kotlin/com/example/simcompanion/core/media/MediaWarmup.kt|executor.execute(task)|task.run()|core_media_suite"
  # ... it runs at every request, not once ...
  "KM13|apps/android/core/src/main/kotlin/com/example/simcompanion/core/media/MediaWarmup.kt|if (!requested.compareAndSet(false, true)) return false|requested.set(true)|core_media_suite"
  # ... FrameTiming's deviation is signed, so early and late frames cancel out ...
  "KM14|apps/android/core/src/main/kotlin/com/example/simcompanion/core/media/FrameTiming.kt|sumDeviationMs += abs(gap - FRAME_MS)|sumDeviationMs += gap - FRAME_MS|core_media_suite"
  # ... the warm-up is asked for without a call audio port (a development build would warm up) ...
  "KM15|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|if (ports.current() == null) return // no port: never (development builds)|// no port check|media_suite"
  # ... the warm-up waits for ACTIVE instead of the first ringing or dialing call ...
  "KM16|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|setOf(CallState.RINGING_IN, CallState.DIALING, CallState.CONNECTING, CallState.ACTIVE)|setOf(CallState.ACTIVE)|media_suite"
  # ... a second with any all-zero frame counts as a zero-frame second ...
  "KM17|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/GatewayMediaPump.kt|if (zeroFramesThisSecond == FRAMES_PER_SECOND) {|if (zeroFramesThisSecond > 0) {|media_suite"
  # ... the encode maximum is the last encode's time ...
  "KM18|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/GatewayMediaPump.kt|if (dt > encodeMaxNanos) encodeMaxNanos = dt|encodeMaxNanos = dt|media_suite"
  # ... the pump's stats line gets no send-queue counters ...
  "KM19|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|override fun countsLine() = sendQueue.logLine()|override fun countsLine(): String? = null|media_suite"
  # ... or the downlink capture spacing is never measured.
  "KM20|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/GatewayMediaPump.kt|arrived(clock.nowMs())||media_suite"
  # Audio r2 U5 review round 1 (ids LM8-LM19, KM21-KM31). The capture backlog guard trims by default instead of only
  # measuring ...
  "LM8|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/CaptureBacklogGuard.kt|return if (trimming) ask else 0 // measure only: count it, drain nothing|return ask|lab_suite"
  # ... a START config without `trimBacklog` turns trimming on ...
  "LM9|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/CaptureBacklogGuard.kt|cfg.optBoolean(START_KEY_TRIM, false)|cfg.optBoolean(START_KEY_TRIM, true)|lab_suite"
  # ... a drain that removed nothing counts as a trim ...
  "LM10|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/CaptureBacklogGuard.kt|if (samples <= 0) return // nothing was buffered: no trim|// nothing was buffered|lab_suite"
  # ... a stale timestamp (or one from the future) gives a backlog ...
  "LM11|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/CaptureBacklogGuard.kt|if (abs(age) > MAX_TIMESTAMP_AGE_NANOS) return UNKNOWN // stale, or from the future|// stale check|lab_suite"
  # ... an estimate above two AudioRecord buffers counts as a backlog ...
  "LM12|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/CaptureBacklogGuard.kt|if (bufferFrames > 0 && estimate > MAX_BUFFERS.toLong() * bufferFrames) return UNKNOWN||lab_suite"
  # ... drained samples are not counted as read (every drain raises the estimate for good; reviewer's P2) ...
  "LM13|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/CaptureBacklogGuard.kt|readNonBlocking(b, n).also { if (it > 0) readSamples += it }|readNonBlocking(b, n)|lab_suite"
  # ... the backlog is measured before the blocking read (reviewer's P3) ...
  "LM14|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/HelperMain.kt|val n = c.read(frame); val backlog = if (n > 0) c.backlogFrames() else CaptureBacklogGuard.UNKNOWN|val backlog = c.backlogFrames(); val n = c.read(frame)|lab_suite"
  # ... the helper's downlink capture thread keeps the default priority ...
  "LM15|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/HelperMain.kt|Thread({ urgentAudio(name); body() }, name)|Thread({ body() }, name)|lab_suite"
  # ... the bridge logs any value of a guard key, not only numbers (reviewer's P10, first half) ...
  "LM16|apps/android/app/src/lab/java/com/example/simcompanion/gateway/lab/HelperBridge.kt|GUARD_KEYS.filter { o.opt(it) is Number }|GUARD_KEYS.filter { o.has(it) }|lab_suite"
  # ... a downlink-stopped INFO (maybe from an earlier START) replaces the last INFO ...
  "LM17|apps/android/app/src/lab/java/com/example/simcompanion/gateway/lab/HelperBridge.kt|if (stopped != null) {|lastInfo = o; if (stopped != null) {|lab_suite"
  # ... the bridge's lines lose the START sequence number ...
  "LM18|apps/android/app/src/lab/java/com/example/simcompanion/gateway/lab/HelperBridge.kt|(o.opt(\"startSeq\") as? Number)?.toLong() ?: -1|-1L|lab_suite"
  # ... the lab screen's trim switch never reaches the helper ...
  "LM19|apps/android/app/src/lab/java/com/example/simcompanion/gateway/lab/HelperBridge.kt|.put(CaptureBacklogGuard.START_KEY_TRIM, trimBacklog)|.put(CaptureBacklogGuard.START_KEY_TRIM, false)|lab_suite"
  # ... H3's whole-window search falls back to the first 400 ms (a looped far-end phrase is missed) ...
  "LM20|apps/android/labhelper/src/main/java/com/example/simcompanion/lab/helper/ToneDetector.kt|detect(phrase, buf, len, searchMs = (len.toLong() * 1000 / phrase.sampleRate).toInt())|detect(phrase, buf, len)|lab_suite"
  # ... the warm-up's executor runs the task on the calling thread (the link Handler; reviewer's plant) ...
  "KM21|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|override fun execute(command: Runnable) = newThread(command).start()|override fun execute(command: Runnable) = command.run()|media_suite"
  # ... the warm-up's thread keeps the default priority ...
  "KM22|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|Thread({ backgroundPriority(); command.run() }, NAME)|Thread({ command.run() }, NAME)|media_suite"
  # ... a port that appears after ACTIVE is offered without a warm-up first ...
  "KM23|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|warmUpIfWanted() // before any offer|// before any offer|media_suite"
  # ... the warm-up starts while a call's media runs ...
  "KM24|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/CallMediaController.kt|if (current != null) return // never while a call's media runs|// media check|media_suite"
  # ... an Error in the warm-up escapes its thread (it would end the process) ...
  "KM25|apps/android/core/src/main/kotlin/com/example/simcompanion/core/media/MediaWarmup.kt|} catch (t: Throwable) { // an Error too: the warm-up never ends the process|} catch (t: Exception) { // an Error too|core_media_suite"
  # ... a refused task uses up the request for good ...
  "KM26|apps/android/core/src/main/kotlin/com/example/simcompanion/core/media/MediaWarmup.kt|requested.set(false) // not started: a later request may try again|// not started|core_media_suite"
  # ... the count of zero frames is not reset each second (reviewer's P1) ...
  "KM27|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/GatewayMediaPump.kt|zeroFramesThisSecond = 0 // and has no zero frame yet|// and has no zero frame yet|media_suite"
  # ... the frame count is not reset each second (reviewer's P1b) ...
  "KM28|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/GatewayMediaPump.kt|framesThisSecond = 0 // the next second starts|// the next second starts|media_suite"
  # ... the periodic line starts no new interval (its figures become the call's so far) ...
  "KM29|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/GatewayMediaPump.kt|interval.also { interval = it.next() }|interval|media_suite"
  # ... the stop line carries the last interval's figures instead of the whole call's ...
  "KM30|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/media/GatewayMediaPump.kt| else call| else interval|media_suite"
  # ... or a new interval forgets the last arrival (a hold-up across the boundary is lost).
  "KM31|apps/android/core/src/main/kotlin/com/example/simcompanion/core/media/FrameTiming.kt|fun next(): FrameTiming = FrameTiming().also { it.last = last }|fun next(): FrameTiming = FrameTiming()|core_media_suite"
  # BAT-1 (docs/lab/BAT-1-design.md 10), the timed series (owner decision D26): a gap below one minute is allowed ...
  "KH1|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/SeriesPlan.kt|        const val GAP_MIN_S = 60|        const val GAP_MIN_S = 1|synthrun_suite"
  # ... the next alarm counts from the planned time, not the actual fire (a late fire shortens the silence) ...
  "KH2|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/SyntheticSeries.kt|        val at = t + gapMs|        val at = st.nextT + gapMs|synthrun_suite"
  # ... the next alarm waits for the hand-off to the link (the design's "set in the outcome callback") ...
  "KH3|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/SyntheticSeries.kt|        scheduleNext(st, index, t)|        if (hold.released) scheduleNext(st, index, t)|synthrun_suite"
  # ... an event with no link thread ends the fire: not recorded, and the series stops ...
  "KH4|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/SyntheticSeries.kt|        if (!posted) refuseNoSession(seq, hold)|        if (!posted) return|synthrun_suite"
  # ... the alarm is inexact (a window instead of the planned time) ...
  "KH5|apps/android/app/src/debug/kotlin/com/example/simcompanion/gateway/synthrun/SeriesAlarmReceiver.kt|        am.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, atElapsedMs, pi)|        am.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, atElapsedMs, pi)|battery_app_suite"
  # ... the wake is released before the link thread took the event ...
  "KH6|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/SyntheticSeries.kt|            send.sendOne(seq) { hold.release() }|            send.sendOne(seq.also { hold.release() }) { }|synthrun_suite"
  # ... an alarm of another series or index sends an event ...
  "KH7|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/SyntheticSeries.kt|        val st = states.load()?.takeIf { it.active && it.id == series && it.next == index }|        val st = states.load()|synthrun_suite"
  # ... a release build arms ...
  "KH12|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/SyntheticSeries.kt|                !debugBuild -> Refusal.RELEASE|                false -> Refusal.RELEASE|synthrun_suite"
  # ... the alarm's receiver starts the link test's service (a session the owner did not start) ...
  "KH14|apps/android/app/src/debug/kotlin/com/example/simcompanion/gateway/synthrun/SeriesAlarmReceiver.kt|        val run = LinkTestController.get(context).syntheticRun as? DebugSyntheticRun|        com.example.simcompanion.gateway.link.LinkTestService.start(context); val run = LinkTestController.get(context).syntheticRun as? DebugSyntheticRun|battery_app_suite"
  # ... the arm and stop extras act again when the activity is recreated ...
  "KH15|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/MainActivity.kt|if (controller != null && launch) applyLaunch(controller, intent)|if (controller != null && !launch) controller.syntheticRun?.onLaunch(intent); if (controller != null && launch) applyLaunch(controller, intent)|battery_app_suite"
  # ... sendOne starts an adb series of one event (superseding a running one, its seq lost) ...
  "KH16|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/SyntheticEventSender.kt|        return sendEvent(seq)|        return start(1)|battery_app_suite"
  # ... the arm goes on without exact alarms ...
  "KH22|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/SyntheticSeries.kt|                !exact -> Refusal.NOT_EXACT|                false -> Refusal.NOT_EXACT|synthrun_suite"
  # ... the next alarm is set although exact alarms were taken away (the system would make it inexact or refuse) ...
  "KH23|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/SyntheticSeries.kt|        val set = alarms.exactAllowed() && try {|        val set = try {|synthrun_suite"
  # ... no guard: a hand-off that never returns keeps the CPU awake ...
  "KH24|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/SyntheticSeries.kt|        guard.after(GUARD_MS) { onGuard(hold, seq) }||synthrun_suite"
  # ... the alarm's receiver is exported (any app could fire events) ...
  "KH25|apps/android/app/src/debug/AndroidManifest.xml|            android:exported=\"false\" />|            android:exported=\"true\" />|battery_app_suite"
  # ... the alarm's PendingIntent is mutable ...
  "KH26|apps/android/app/src/debug/kotlin/com/example/simcompanion/gateway/synthrun/SeriesAlarmReceiver.kt|            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,|            PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,|battery_app_suite"
  # The histories: KH17 and KH18 are new. The gateway's whitelist lets every LK1 line in (the pairing check code, CMD
  # lines) ...
  "KH8|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/GatewayLineTap.kt|if (line.startsWith(\"LK1 idle pause ended (\")) return linkRec(\"idle_pause_end\")|if (line.startsWith(\"LK1 \")) return linkRec(\"idle_pause_end\")|synthrun_suite"
  # ... F12's `limit fired` late-timer form is dropped ...
  "KH9|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/GatewayLineTap.kt|LIMIT_LATE.matchEntire(line)?.let { m -> return linkRec(\"limit_late\", \"what\" to m.groupValues[1], \"late_ms\" to m.long(2)) }||synthrun_suite"
  # ... a refusal's text (the line's tail) is kept in its field ...
  "KH10|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/GatewayLineTap.kt|val why = REASONS[text] ?: if (COUNT_OUT_OF_RANGE.matches(text)) \"count_out_of_range\" else \"other\"|val why = REASONS[text] ?: text|synthrun_suite"
  # ... link records ignore their soft cap ...
  "KH11|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/RunHistory.kt|if (rec.kind in Caps.SOFT_KINDS && |if (false && |synthrun_suite"
  # ... the power record's debugger fact is always false ...
  "KH13|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/Power.kt|\"dbg\" to dbg,|\"dbg\" to false,|synthrun_suite"
  # ... the controller's log() no longer feeds the history ...
  "KH17|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/LinkTestController.kt|        syntheticRun?.onLogLine(line)||battery_app_suite"
  # ... the debug build starts a new history at every launch, asked or not ...
  "KH18|apps/android/app/src/debug/kotlin/com/example/simcompanion/gateway/synthrun/DebugSyntheticRun.kt|if (intent.getBooleanExtra(EXTRA_HISTORY_NEW, false)) recorder.newHistory()|recorder.newHistory()|battery_app_suite"
  # ... the iPhone tap lets every LK1 line in ...
  "SH1|apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift|        if line == \"LK1 stopped\" { return link(\"session_stop\") }|        if line.hasPrefix(\"LK1 \") { return link(\"session_stop\") }|swift_suite"
  # ... iPhone records always wait in the queue, even when the store can be written ...
  "SH2|apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift|        if !queue.isEmpty { flush() }|        enqueue(p); return|swift_suite"
  # ... records past the queue limit are lost without a gap record ...
  "SH3|apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift|if queue.count < Self.queueLimit { queue.append(p) } else { lost += 1 }|if queue.count < Self.queueLimit { queue.append(p) }|swift_suite"
  # ... the dump's digest leaves out each record's newline ...
  "SH4|apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift|            h.add(CollectionOfOne(UInt8(0x0A)))||swift_suite"
  # ... the dump numbers records from 1 ...
  "SH5|apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift|out.append(\"LK1 HIST \\(k)/\\(records.count) |out.append(\"LK1 HIST \\(k + 1)/\\(records.count) |swift_suite"
  # ... the notification is asked for before the receipt is noted (invariant I1) ...
  "SH6|apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift|        note(line)|        defer { note(line) }|swift_suite"
  # ... the notification id loses the gateway's session_ms ...
  "SH7|apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift|\"\\(prefix)\\(seq)-\\(gwSessionMs)-\\(uptimeNs)\"|\"\\(prefix)\\(seq)-\\(uptimeNs)\"|swift_suite"
  # ... the report matches an event by seq only (a seq used again in a later session) ...
  "PH1|scripts/mac/lk1-battery-report.py|    return (seq, session_ms)|    return (seq, 0)|battery_report_suite"
  # ... check C7 (clock order) never fails ...
  "PH2|scripts/mac/lk1-battery-report.py|c7_bad = a_ms is not None|c7_bad = False|battery_report_suite"
  # ... a bracket is the union of the intervals, not their intersection ...
  "PH3|scripts/mac/lk1-battery-report.py|lo, hi = max(lo, l), min(hi, h)|lo, hi = min(lo, l), max(hi, h)|battery_report_suite"
  # ... a log line's date is dropped (a run across midnight) ...
  "PH4|scripts/mac/lk1-battery-report.py|d = dt.datetime(year, month, day, hh, mm, ss, us, tzinfo=tz)|d = dt.datetime(year, anchor.month, anchor.day, hh, mm, ss, us, tzinfo=tz)|battery_report_suite"
  # ... an acked event without a recv record reads as not received (invariant I1) ...
  "PH5|scripts/mac/lk1-battery-report.py|return \"unknown (acked at the gateway, no recv in the iPhone history)\"|return \"not received (no Pong by the deadline)\"|battery_report_suite"
  # ... check C8's hex rule lets ids shorter than 32 digits through ...
  "PH6|scripts/mac/lk1-battery-report.py|HEX_RUN = re.compile(r\"[0-9A-Fa-f]{12,}\")|HEX_RUN = re.compile(r\"[0-9A-Fa-f]{32,}\")|battery_report_suite"
  # ... Doze counts as observed without any idle record ...
  "PH7|scripts/mac/lk1-battery-report.py|observed = bool(deep) or any(r[\"k\"] == \"pw\" and r[\"deep\"] for r in win)|observed = True|battery_report_suite"
  # ... the second gateway copy need not begin with the first ...
  "PH8|scripts/mac/lk1-battery-report.py|prefix = b2.startswith(b1)|prefix = True|battery_report_suite"
  # ... check C10 ignores the debugger fact ...
  "PH9|scripts/mac/lk1-battery-report.py|if pw[\"dbg\"]:|if False:|battery_report_suite"
  # ... or an exchange across the gateway's sleep is never flagged.
  "PH10|scripts/mac/lk1-battery-report.py|if susp > SLEEP_IN_EXCHANGE_MS:|if False:|battery_report_suite"
  # BAT-1 review fixes. The gateway's debug history lets an exception into the controller's log() ...
  "KH19|apps/android/app/src/debug/kotlin/com/example/simcompanion/gateway/synthrun/DebugSyntheticRun.kt|Log.w(LinkTestController.TAG, \"SYNTH history: a record was not written (\${e.javaClass.simpleName})\")|throw e|battery_app_suite"
  # ... or into MainActivity's launch (a new history that throws) ...
  "KH20|apps/android/app/src/debug/kotlin/com/example/simcompanion/gateway/synthrun/DebugSyntheticRun.kt|Log.w(LinkTestController.TAG, \"SYNTH history: no new history (\${e.javaClass.simpleName})\")|throw e|battery_app_suite"
  # ... a failed rotation resets the current file's count (its next record is numbered 0 again) ...
  "KH21|apps/android/synthrun/src/main/kotlin/com/example/simcompanion/synthrun/RunHistory.kt|            return null // the current file goes on: no reset of its count, bytes or caps||synthrun_suite"
  # ... an iPhone append that fails before any write of the process (no file yet, before the first unlock) counts as a
  # write failure and drops the record instead of keeping it in memory ...
  "SH8|apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift|        if !confirmed { return .unavailable }||swift_suite"
  # ... the iPhone's failed rotation resets the current file's count ...
  "SH9|apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift|guard store.rotate() else { failed(); return previous }|if !store.rotate() { failed() }|swift_suite"
  # (F17) The iPhone history's diagnostics rows: "already running" is recorded as a first start ...
  "SH10|apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift|RunField(\"running\", .bool(!g[1].isEmpty))|RunField(\"running\", .bool(false))|swift_suite"
  # ... "unlimited" background time is recorded as 0 s, not -1 ...
  "SH11|apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift|.int(Int64(g[4]) ?? -1)|.int(Int64(g[4]) ?? 0)|swift_suite"
  # ... or the restore's scan flag is recorded as yes.
  "SH12|apps/ios/Sources/SimCompanionCore/SyntheticRunHistory.swift|RunField(\"scan\", .bool(g[3] == \"yes\"))|RunField(\"scan\", .bool(true))|swift_suite"
  # ... the merge takes a dump whose begin line has queued or lost above 0 as complete, or the report its merged file ...
  "PH11|scripts/mac/lk1-battery-report.py|    elif begin[\"queued\"] or begin[\"lost\"]:|    elif False:|battery_report_suite"
  "PH12|scripts/mac/lk1-battery-report.py|        held = dinfo[\"queued\"] != 0 or dinfo[\"lost\"] != 0|        held = False|battery_report_suite"
  # ... events after a gateway cap record are judged, or C3 does not say the history was capped ...
  "PH13|scripts/mac/lk1-battery-report.py|        if cap_rec is not None and gw_idx[id(f)] > gw_idx[id(cap_rec)]:|        if False:|battery_report_suite"
  "PH14|scripts/mac/lk1-battery-report.py|    if cap_rec is not None:|    if False:|battery_report_suite"
  # ... the ring filter keeps a SYNTH line's reason text, or C8 lets a ring line outside the filter's form through ...
  "PH15|scripts/mac/lk1-battery-report.py|            return line[:m.start(3)] + s.group(0)|            return line|battery_report_suite"
  "PH16|scripts/mac/lk1-battery-report.py|    if loose:|    if False:|battery_report_suite"
  # ... a record cut off in every one of 3 dumps still asks for another dump (exit 4, not 1) ...
  "PH17|scripts/mac/lk1-battery-report.py|    elif torn_left and dumps >= TORN_DUMPS:|    elif False:|battery_report_suite"
  # ... a record that does not validate is read anyway (the report stops with a KeyError) ...
  "PH18|scripts/mac/lk1-battery-report.py|            continue  # a record that does not validate fails C1 and is left out of the analysis|            pass|battery_report_suite"
  # ... no history at all is judged (exit 1) instead of BLOCKED, or the merge without its capture is not BLOCKED ...
  "PH19|scripts/mac/lk1-battery-report.py|    if r1 is None and r2 is None and not ios_lines:|    if False:|battery_report_suite"
  "PH20|scripts/mac/lk1-battery-report.py|        if lines is None:|        if False:|battery_report_suite"
  # ... a queued send without its session_ms validates ...
  "PH21|scripts/mac/lk1-battery-report.py|    if kind == \"send\" and rec.get(\"res\") == \"queued\":|    if False:|battery_report_suite"
  # ... or the read-back keeps run-as's error text as the gateway history (adb exec-out exits 0).
  "PH22|scripts/mac/lk1-battery-readback.sh|  if [[ \$first == \"{\" ]]; then|  if [[ -s \$1 ]]; then|zsh_suite"
  # NF-2 (host-tested only): a Reply that no longer asks for an unlock by default (owner decision D27, NATIVE-FEEL §9
  # Q1: a setting, off until the person turns it on), a repeated delivery of one response sent again, a second send
  # for one reply, a reply on a guessed SIM ...
  "NR1|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|public static let lockScreenReplyDefault = false|public static let lockScreenReplyDefault = true|swift_suite"
  "NR2|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|guard !claimed.contains(key) else { return false }||swift_suite"
  "NR3|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|state = .sending|state = .waiting(fetchAsked: true)|swift_suite"
  "NR4|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|return listed.count == 1 ? .use(listed[0]) : .unknown|return listed.first.map { ReplySim.use(\$0) } ?? .unknown|swift_suite"
  # ... a wait for the session without its bound, a reply to whoever now holds a reused gateway id, an unconfirmed
  # reply without a notice, a notice whose identifier and user info name different texts ...
  "NR5|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|            if nowMs >= deadline {|            if false {|swift_suite"
  "NR6|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|if token(address: m.address) == want, sender(address: m.address) == from { return .address(m.address) }|return .address(m.address)|swift_suite"
  "NR7|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|case .noAnswer, .outcomeUnknown, .notReported, .failedAfterSubmit, .expiredAfterSend: return .unconfirmed|case .noAnswer, .outcomeUnknown, .notReported, .failedAfterSubmit, .expiredAfterSend: return .none|swift_suite"
  "NR8|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|let id = NotificationRoutes.decimal(m), id == idFromIdentifier,|let id = NotificationRoutes.decimal(m),|swift_suite"
  # ... one thread for every conversation, or a token key replaced while it is there but cannot be read (before the first
  # unlock), which would cut every earlier notice from its conversation.
  "NR9|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|return threadPrefix + token|return sharedThread|swift_suite"
  "NR10|apps/ios/Sources/SimCompanionPhone/NoticeKeyFile.swift|if FileManager.default.fileExists(atPath: url.path) { return nil } // there, not readable now||swift_suite"
  # NF-2 review round 2: ACCEPTED or SUBMITTED taken for a sent reply, a failure after the submission called "not
  # sent", a send after iOS ended the background time, a reply dropped as a duplicate when Android reused the message
  # id, a reply to a look-alike number (same last ten digits) once the text's row is gone, a send after Unpair.
  "NR11|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|case .sentReported, .deliveryReported, .completed: return .sent|case .accepted, .submitted, .sentReported, .deliveryReported, .completed: return .sent|swift_suite"
  "NR12|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|return !progressed && Self.failedBeforeSubmission.contains(issue) ? .refused : .failedAfterSubmit|return .refused|swift_suite"
  "NR13|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|        state = .finished(o) // no send after the expiry||swift_suite"
  "NR14|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|delivered: delivered.timeIntervalSince1970,|delivered: 0,|swift_suite"
  "NR15|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|if sender(address: a) == from { return .address(a) } // exactly the sender, not the conversation's newest|return .address(a)|swift_suite"
  "NR16|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|        if facts.pairing != pairing { return finish(.forgotten) }||swift_suite"
  # NF-2 review round 3: a tapped draft's composer addressed to the conversation's newest address (a look-alike's), a
  # second tap that replaces a waiting draft, and a failure counted "not sent" though a segment was counted sent or the
  # operation was seen SUBMITTED.
  "NR17|apps/ios/Sources/SimCompanionPhone/ThreadTargets.swift|return conversation(route.conversation, in: conversations) == nil ? .waiting : .unmatched|return conversation(route.conversation, in: conversations).map { ThreadOpen.thread(conversationID: \$0.id, address: \$0.address) } ?? .waiting|swift_suite"
  "NR18|apps/ios/Sources/SimCompanionPhone/ThreadTargets.swift|targets.append(target)|targets = [target]|swift_suite"
  "NR19|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|facts.segmentsSent > 0) {|false) {|swift_suite"
  "NR20|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|segmentsSent > 0) ?? .expiredAfterSend|false) ?? .expiredAfterSend|swift_suite"
  "NR21|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|case .submitted, .sentReported, .deliveryReported, .completed, .outcomeUnknown: return true|case .sentReported, .deliveryReported, .completed, .outcomeUnknown: return true|swift_suite"
  # NF-2 review round 4: a fifth tap that evicts the sheet on screen (the head) instead of the oldest target not shown,
  # and a "Not confirmed" draft put in the exact-sender composer.
  "NR22|apps/ios/Sources/SimCompanionPhone/ThreadTargets.swift|guard let i = targets.firstIndex(where: { \$0.id != shown }) else { return target }|guard let i = targets.indices.first else { return target }|swift_suite"
  "NR23|apps/ios/Sources/SimCompanionPhone/ThreadTargets.swift|        if route.replyClass == .unconfirmed { return .unconfirmed } // it may have gone out: never in a composer||swift_suite"
  # NF-2, owner decision D27: the setting off and the Reply still asks no unlock (the mapping ignores the setting).
  "NR24|apps/ios/Sources/SimCompanionPhone/NotificationRoutes.swift|lockScreenReply ? [] : [.authenticationRequired]|[]|swift_suite"
  # ADR-0014 S1, the brand validator (brand_suite; BV6, the colour contrast threshold, stays reserved for step S6,
  # which adds colour overrides): two brands with one application id (or bundle id) pass ...
  "BV1|scripts/brand/validate.py|        if kinds == {\"id\"}:|        if False:|brand_suite"
  # ... a store-eligible brand keeps com.example. ids ...
  "BV2|scripts/brand/validate.py|    if d[\"store_eligible\"] and example:|    if False:|brand_suite"
  # ... an id equal to another brand's derived .dev (or .dev.contacts) id passes ...
  "BV3|scripts/brand/validate.py|        elif len(kinds) > 1:|        elif False:|brand_suite"
  # ... two link families share a UUID ...
  "BV4|scripts/brand/validate.py|        if len(fams) > 1:|        if False:|brand_suite"
  # ... brands of one family differ in their link section ...
  "BV5|scripts/brand/validate.py|            if link != first_link:|            if False:|brand_suite"
  # ... a brand ships another brand's icon file ...
  "BV7|scripts/brand/validate.py|    unique(icon_pool, \"icon_dup\", \"icon sha256\", issues)||brand_suite"
  # ... the placeholder is not compared with build.gradle.kts, project.yml, the entitlements, constants.json ...
  "BV8|scripts/brand/validate.py|    if DEFAULT_BRAND in valid and only in (None, DEFAULT_BRAND):|    if False:|brand_suite"
  # ... names are compared for equality only (a name inside another passes) ...
  "BV9|scripts/brand/validate.py|            if na in nb or nb in na:|            if na == nb:|brand_suite"
  # ... a name of 31 characters passes ...
  "BV10|scripts/brand/validate.py|NAME_MIN, NAME_MAX = 2, 30|NAME_MIN, NAME_MAX = 2, 31|brand_suite"
  # ... the store languages are D28's codes again instead of D34's four ...
  "BV11|scripts/brand/validate.py|LANGUAGES = (\"en\", \"ar\", \"fa\", \"tr\")|LANGUAGES = (\"en\", \"ar\", \"fa\", \"tr\", \"ar-EG\", \"ur\", \"zh-Hans\")|brand_suite"
  # ... a team id, a keystore password or a Team ID prefixed identifier inside a brand file passes ...
  "BV12|scripts/brand/validate.py|        if pat.search(text):|        if False:|brand_suite"
  # ... a signing file is found only by its content, not by its name ...
  "BV13|scripts/brand/validate.py|        if SIGNING_NAME.search(part):|        if False:|brand_suite"
  # ... a store-eligible brand lacking its owner items passes (no exit 4) ...
  "BV14|scripts/brand/validate.py|        if d[\"store_eligible\"] and not issues.failed(bid):|        if False:|brand_suite"
  # ... owner items missing count as ok (exit 0 instead of 4) ...
  "BV15|scripts/brand/validate.py|    if \"NEEDS OWNER\" in kinds:|    if False:|brand_suite"
  # ... an application id segment may start with a digit ...
  "BV16|scripts/brand/validate.py|ANDROID_ID = re.compile(r\"[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+\")|ANDROID_ID = re.compile(r\"[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+\")|brand_suite"
  # ... a brand other than the default gets the lab flavour ...
  "BV17|scripts/brand/validate.py|    if d[\"android\"][\"lab\"] and bid != DEFAULT_BRAND:|    if False:|brand_suite"
  # ... a brand other than the placeholder uses com.example. ids ...
  "BV18|scripts/brand/validate.py|    if example and bid != DEFAULT_BRAND:|    if False:|brand_suite"
  # ... an entitlements file may declare keychain-access-groups (shared Keychain items) ...
  "BV19|scripts/brand/validate.py|        if not isinstance(ent, dict) or \"keychain-access-groups\" in ent:|        if not isinstance(ent, dict):|brand_suite"
  # ... unknown keys in brand.json pass ...
  "BV20|scripts/brand/validate.py|        out += [f\"unknown key {path}{k}\" for k in value if k not in allowed]||brand_suite"
  # ... any file may sit in a brand folder ...
  "BV21|scripts/brand/validate.py|                issues.add(\"layout\", bid, f\"{rel}: not part of a brand folder|                pass  # \"|brand_suite"
  # ... a BLE UUID of any version passes ...
  "BV22|scripts/brand/validate.py|-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab]|-[0-9a-f]{4}-[0-9a-f]{4}-[89ab]|brand_suite"
  # ... the four UUIDs need not follow the 10/11/12/13 scheme ...
  "BV23|scripts/brand/validate.py|        if any(ble[k][6:8] != BLE_LOW_BYTE[k] for k in BLE_KEYS):|        if False:|brand_suite"
  # ... a QR prefix not derived from constants.json and the family id passes ...
  "BV24|scripts/brand/validate.py|    elif ctx.default_prefix is not None and link[\"qr_prefix\"] != family_prefix(ctx.default_prefix, fid):|    elif False:|brand_suite"
  # ... a brand in the default family may carry other UUIDs than constants.json's ...
  "BV25|scripts/brand/validate.py|                if bid != DEFAULT_BRAND and ctx.default_link is not None and link != ctx.default_link:|                if False:|brand_suite"
  # ... two brands share an admin domain ...
  "BV26|scripts/brand/validate.py|    unique(domain_pool, \"domain_dup\", \"admin domain\", issues)||brand_suite"
  # ... the default brand may be store-eligible ...
  "BV27|scripts/brand/validate.py|    if d[\"default\"] and d[\"store_eligible\"]:|    if False:|brand_suite"
  # ... a direction control (U+202E) in a name passes ...
  "BV28|scripts/brand/validate.py| or c in DIRECTION_CONTROLS]|]|brand_suite"
  # ... a key given twice in brand.json passes (the later value wins unseen) ...
  "BV29|scripts/brand/validate.py|                raise ValueError(f\"duplicate key {k!r}\")|                pass|brand_suite"
  # ... a store title of 31 characters passes ...
  "BV30|scripts/brand/validate.py|STORE_TEXT = {\"title\": 30,|STORE_TEXT = {\"title\": 31,|brand_suite"
  # ... the placeholder is held to the pre-D36 development name "<name> (dev)" again (D36: every build shows the name
  # itself) ...
  "BV31|scripts/brand/validate.py|APP_NAME = \"{}\"|APP_NAME = \"{} (dev)\"|brand_suite"
  # ... the Persian Android app name is not compared (its pre-D36 suffix "(توسعه)" passes) ...
  "BV32|scripts/brand/validate.py|        same(f\"{STRINGS_FA} app_name\", android_strings(root / STRINGS_FA, \"app_name\"), [APP_NAME.format(name)])||brand_suite"
  # ... or the iOS display name in project.yml is not compared ("<name> (dev)" passes).
  "BV33|scripts/brand/validate.py|    same(f\"{PROJECT} display name\", yaml_values(project, \"INFOPLIST_KEY_CFBundleDisplayName\"), [APP_NAME.format(name)])||brand_suite"
  # NF-3 (WS-NF3): the badge without the missed calls, a negative count, a missed call counted twice, a thread on
  # screen or opened that reads nothing, a mark that covers later texts, texts read that keep their notices, the
  # Android read flag ignored, the missed list that sees nothing.
  "NB1|apps/ios/Sources/SimCompanionPhone/ReadState.swift|unreadTexts.addingReportingOverflow(unseenMissedCalls)|unreadTexts.addingReportingOverflow(0)|swift_suite"
  "NB2|apps/ios/Sources/SimCompanionPhone/ReadState.swift|self.unreadTexts = max(0, unreadTexts)|self.unreadTexts = unreadTexts|swift_suite"
  "NB3|apps/ios/Sources/SimCompanionPhone/ReadState.swift|guard !ref.isEmpty, !unseenCalls.contains(ref) else { return false }|guard !ref.isEmpty else { return false }|swift_suite"
  "NB4|apps/ios/Sources/SimCompanionPhone/ReadState.swift|for id in visible.sorted() { read(conversation: id, in: messages) }||swift_suite"
  "NB5|apps/ios/Sources/SimCompanionPhone/ReadState.swift|return m.id <= through|return true|swift_suite"
  "NB6|apps/ios/Sources/SimCompanionPhone/ReadState.swift|if isUnread(m) { unread.insert(m.id) } else if counted.contains(m.id) { read.insert(m.id) }|if isUnread(m) { unread.insert(m.id) }|swift_suite"
  "NB7|apps/ios/Sources/SimCompanionPhone/ReadState.swift|m.box == .inbox && !m.read && !isReadHere(m)|m.box == .inbox && !isReadHere(m)|swift_suite"
  "NB8|apps/ios/Sources/SimCompanionPhone/ReadState.swift|let seen = missedLists.isEmpty ? [] : missedCallsSeen(in: missedLists)|let seen: [Data] = []|swift_suite"
  "NB9|apps/ios/Sources/SimCompanionPhone/ReadState.swift|marks.unseenCalls.removeAll { seen.contains(\$0) }||swift_suite"
  "NB10|apps/ios/Sources/SimCompanionPhone/ReadState.swift|if m.box == .inbox, !m.read, readHere.insert(m.id).inserted { changed = true }||swift_suite"
  # NF-3: Unpair that keeps the marks or counts the next pairing at once; a badge set before the texts can be
  # counted or set again unchanged; texts countable before the session is known.
  "NB11|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|readState.clear() // NF-3: the read marks and the unseen missed calls too||swift_suite"
  "NB12|apps/ios/Sources/SimCompanionPhone/ReadState.swift|        textsKnown = false||swift_suite"
  "NB13|apps/ios/Sources/SimCompanionPhone/ReadState.swift|guard loaded, textsKnown else { return nil }|guard loaded else { return nil }|swift_suite"
  "NB14|apps/ios/Sources/SimCompanionPhone/ReadState.swift|guard b != shown else { return nil }||swift_suite"
  "NB15|apps/ios/Sources/SimCompanionPhone/ReadState.swift|guard connected, statusKnown else { return false }||swift_suite"
  # NF-3: the stored marks: missed calls not written, a file that cannot be read taken as none (and so replaced),
  # a write while it cannot be read, the marks made meanwhile not merged, a mark lowered, no bound, a file beyond
  # its bounds read.
  "NB16|apps/ios/Sources/SimCompanionPhone/ReadState.swift|calls: marks.unseenCalls.map(NotificationRoutes.hex))|calls: [])|swift_suite"
  "NB17|apps/ios/Sources/SimCompanionPhone/ReadState.swift|return FileManager.default.fileExists(atPath: url.path) ? .unreadable : .none|return .none|swift_suite"
  "NB18|apps/ios/Sources/SimCompanionPhone/ReadState.swift|guard loaded else { return } // a file that cannot be read now is never replaced||swift_suite"
  "NB19|apps/ios/Sources/SimCompanionPhone/ReadState.swift|let all = stored.merged(with: marks)|let all = stored|swift_suite"
  "NB20|apps/ios/Sources/SimCompanionPhone/ReadState.swift|let raised = id > (old ?? 0)|let raised = true|swift_suite"
  "NB21|apps/ios/Sources/SimCompanionPhone/ReadState.swift|if order.count > Self.maxThreads { // the one just read is last: never among these|if false {|swift_suite"
  "NB22|apps/ios/Sources/SimCompanionPhone/ReadState.swift|s.threads.count <= ReadMarks.maxThreads, s.calls.count <= ReadMarks.maxUnseenCalls else { return .none }|true else { return .none }|swift_suite"
  # NF-3: which notices go: a draft or another conversation removed, the conversation's own thread or its texts in
  # the shared thread kept, the shared thread taken for a conversation, a seen missed call's notice kept, unread
  # texts or the summary swept.
  "NB23|apps/ios/Sources/SimCompanionPhone/ReadState.swift|guard case (.message, let id)? = NotificationRoutes.kind(ofIdentifier: d.identifier) else { return nil }|let id = UInt64(0)|swift_suite"
  "NB24|apps/ios/Sources/SimCompanionPhone/ReadState.swift|return held.contains(id) ? d.identifier : nil|return d.identifier|swift_suite"
  "NB25|apps/ios/Sources/SimCompanionPhone/ReadState.swift|return held.contains(id) ? d.identifier : nil|return nil|swift_suite"
  "NB26|apps/ios/Sources/SimCompanionPhone/ReadState.swift|let early = !textsKnown|let early = false|swift_suite"
  "NB27|apps/ios/Sources/SimCompanionPhone/ReadState.swift|refs.map { PhoneNotice.missedCall(ref:|refs.dropFirst().map { PhoneNotice.missedCall(ref:|swift_suite"
  "NB28|apps/ios/Sources/SimCompanionPhone/ReadState.swift|return isRead(id) ? d.identifier : nil|return d.identifier|swift_suite"
  "NB29|apps/ios/Sources/SimCompanionPhone/ReadState.swift|return noneUnread && d.identifier.hasPrefix(summaryPrefix) ? d.identifier : nil|return d.identifier.hasPrefix(summaryPrefix) ? d.identifier : nil|swift_suite"
  # NF-3: the store: a missed call never counted, the conversations list ignoring what was read here, a text that
  # came in late counted read, a sent text among a conversation's notices, a sent text taken as read (the sweep).
  "NB30|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|readState.noteMissedCall(m.callRef) // NF-3: counted until the missed-calls list is opened||swift_suite"
  "NB31|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|return readState.isUnread(m)|return m.box == .inbox && !m.read|swift_suite"
  "NB32|apps/ios/Sources/SimCompanionPhone/ReadState.swift|if m.box == .inbox, marks.covers(m) { late.insert(m.id) }||swift_suite"
  "NB33|apps/ios/Sources/SimCompanionPhone/ReadState.swift|if late.remove(m.id) != nil { changed = true }||swift_suite"
  "NB34|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if unheld.contains(msg.id) { readState.arrived(msg) }||swift_suite"
  "NB35|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|Set(messages.values.filter { \$0.box == .inbox && PhoneFormat.matchKey(\$0.address) == id }.map(\.id))|Set(messages.values.filter { PhoneFormat.matchKey(\$0.address) == id }.map(\.id))|swift_suite"
  "NB36|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|guard let m = messages[id], m.box == .inbox else { return false }|guard let m = messages[id] else { return false }|swift_suite"
  # NF-3 review round 1: CURSOR_INVALID dropping the marks; a Reply that reads nothing.
  "NB37|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if r.code == .cursorInvalid, answers == .sms { forgetMark() }|if r.code == .cursorInvalid, answers == .sms { forgetMark(); readState.clear() }|swift_suite"
  "NB38|apps/ios/Sources/SimCompanionPhone/ReadState.swift|if marks.read(thread: m.threadID, through: m.id) { save() }|if false { save() }|swift_suite"
  # NF-3 review round 1: missed calls seen before the call log's sync listed them (never listed, every call seen, a row
  # not written yet taken as read, the call log's change ignored, nothing seen without a call log, a call of an
  # earlier session waiting for a change its session lost).
  "NB39|apps/ios/Sources/SimCompanionPhone/ReadState.swift|listedCalls.formUnion(requestedCalls)||swift_suite"
  "NB40|apps/ios/Sources/SimCompanionPhone/ReadState.swift|(listed && listedCalls.contains(\$0))|listed|swift_suite"
  "NB41|apps/ios/Sources/SimCompanionPhone/ReadState.swift|requestedCalls.formUnion(marks.unseenCalls.filter { !unwritten.contains(\$0) })|requestedCalls.formUnion(marks.unseenCalls)|swift_suite"
  "NB42|apps/ios/Sources/SimCompanionPhone/ReadState.swift|unwritten = [] // the rows are written||swift_suite"
  "NB43|apps/ios/Sources/SimCompanionPhone/ReadState.swift|unwritten.insert(ref)||swift_suite"
  "NB56|apps/ios/Sources/SimCompanionPhone/ReadState.swift|unwritten = [] // noted in an earlier session||swift_suite"
  # NF-3 review round 1: a badge not shown never set again. Round 2 retargets NB46 and NB47 (the code they mutated is
  # gone): the marks of conversations read early raised over a text not shown (the fold's order), a text whose event
  # comes late never flagged; NB24 to NB26 and NB34 likewise (a not-held text's notice removed, none removed, an open
  # before the texts are known raising the mark, a recovered text never flagged); NB10 and NB38 follow the renames.
  "NB45|apps/ios/Sources/SimCompanionPhone/ReadState.swift|shown = nil||swift_suite"
  "NB46|apps/ios/Sources/SimCompanionPhone/ReadState.swift|.sorted(by: { \$0.id < \$1.id })|.sorted(by: { \$0.id > \$1.id })|swift_suite"
  "NB47|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if unknown { readState.arrived(ev.message) } else if notified { readState.arrived(ev.message) }||swift_suite"
  # NF-3 review round 1: a covered thread or Recents list counted as shown (a sheet over the list, the call screen over
  # a notice's sheet, the notice's sheet over Recents).
  "NB48|apps/ios/Sources/SimCompanionPhone/ReadState.swift|return covering == 0 ? Set(listThreads.keys) : []|return Set(listThreads.keys)|swift_suite"
  "NB49|apps/ios/Sources/SimCompanionPhone/ReadState.swift|return covering <= 1 ? Set(sheetThreads.keys) : []|return Set(sheetThreads.keys)|swift_suite"
  "NB50|apps/ios/Sources/SimCompanionPhone/ReadState.swift|guard covering == 0, sheetThreads.isEmpty else { return [] }|guard sheetThreads.isEmpty else { return [] }|swift_suite"
  # NF-3 review round 1: texts counted from while the SMS sync has pages left (the cap, a refusal).
  "NB51|apps/ios/Sources/SimCompanionPhone/ReadState.swift|smsSyncPending: client.needsSync.contains(.sms))|smsSyncPending: false)|swift_suite"
  # NF-3 review round 1: at the bound the conversation just read evicted, one read again not counted as read last, the
  # file losing the order; a late text replied to left unread.
  "NB52|apps/ios/Sources/SimCompanionPhone/ReadState.swift|order.append(thread)|order.insert(thread, at: 0)|swift_suite"
  "NB53|apps/ios/Sources/SimCompanionPhone/ReadState.swift|if !last {|if old == nil {|swift_suite"
  "NB54|apps/ios/Sources/SimCompanionPhone/ReadState.swift|threads: marks.order.map { Stored.Thread(t: \$0, to: marks.threads[\$0] ?? 0) }|threads: marks.threads.keys.sorted().map { Stored.Thread(t: \$0, to: marks.threads[\$0] ?? 0) }|swift_suite"
  "NB55|apps/ios/Sources/SimCompanionPhone/ReadState.swift|late.remove(m.id) // a text that came in late, replied to: read too||swift_suite"
  # NF-3 review round 2: a recovered text the store held before (a backlog event's, read in its thread) flagged late; a
  # text an earlier process knew (at or below the sync mark, or notified by it) flagged late when its event comes
  # again; a Reply or an open before the texts are known raising the mark (over texts not held yet); the marks of
  # conversations read before then never raised, or raised before the texts are known; a seen missed call, a read
  # text or a summary with nothing unread posted; an order-only change not written; a file with too many
  # conversations read.
  "NB57|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if unheld.contains(msg.id) { readState.arrived(msg) }|readState.arrived(msg)|swift_suite"
  "NB58|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|var unknown = ev.message.id > (mark.syncedThrough ?? 0)|var unknown = true|swift_suite"
  "NB59|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|if mark.wasNotified(ev.message.id, timestampMs: ev.message.timestampMs) { unknown = false }||swift_suite"
  "NB60|apps/ios/Sources/SimCompanionPhone/ReadState.swift|guard textsKnown, m.threadID != 0 else {|guard m.threadID != 0 else {|swift_suite"
  "NB61|apps/ios/Sources/SimCompanionPhone/ReadState.swift|foldEarlyReads(messages)||swift_suite"
  "NB62|apps/ios/Sources/SimCompanionPhone/ReadState.swift|guard textsKnown, !readEarly.isEmpty else { return }|guard !readEarly.isEmpty else { return }|swift_suite"
  "NB63|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|readState.isUnseen(ref)|true|swift_suite"
  "NB64|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|case .message(let id, _, _): return !receivedRead(id)|case .message: return true|swift_suite"
  "NB65|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|badgeCounts.unreadTexts > 0|true|swift_suite"
  "NB66|apps/ios/Sources/SimCompanionPhone/ReadState.swift|let reordered = all.order != stored.order|let reordered = false|swift_suite"
  "NB67|apps/ios/Sources/SimCompanionPhone/ReadState.swift|s.threads.count <= ReadMarks.maxThreads, s.calls.count|s.calls.count|swift_suite"
  # NF-3 re-review of round 2: a later SMS that reuses a deleted row's id, notified as new, not flagged (read by the
  # old mark); the fold of conversations read early never run again once stopped below a text not shown.
  "NB68|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|} else if notified { readState.arrived(ev.message) }|}|swift_suite"
  "NB69|apps/ios/Sources/SimCompanionPhone/ReadState.swift|if !pending { readEarly.remove(t) }|readEarly.remove(t)|swift_suite"
  # Owner decision D38 item 3 retires NB44 and NB70-NB72 (their code is gone: with no call log served the call log's
  # list no longer sees the calls noted when it appears; the shell's list of their own sees every call it shows) and
  # retargets NB8, NB9, NB40 and NB50 (ReadState.missedCallsSeen(in:), ShownScreens.visibleMissedLists).
  # NF-3 in the shell and D38 item 3 (WS-NF3 section 11): the list of their own that sees nothing, its earlier line
  # that counts none or the held calls twice, each list not counted apart or never released, a notice's sheet that
  # does not cover the lists, the development Recents (the call log's list) that sees every call with no call log.
  "NS1|apps/ios/Sources/SimCompanionPhone/ReadState.swift|let everyOne = lists.contains(.missedCalls)|let everyOne = false|swift_suite"
  "NS2|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|return readState.unseenCallRefs.filter { !held.contains(\$0) }.count|return 0|swift_suite"
  "NS3|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|return readState.unseenCallRefs.filter { !held.contains(\$0) }.count|return readState.unseenCallRefs.count|swift_suite"
  "NS4|apps/ios/Sources/SimCompanionPhone/ReadState.swift|lists[list, default: 0] += 1|lists[.callLog, default: 0] += 1|swift_suite"
  "NS5|apps/ios/Sources/SimCompanionPhone/ReadState.swift|Self.drop(list, from: &lists)||swift_suite"
  "NS6|apps/ios/Sources/SimCompanionPhone/ReadState.swift|guard covering == 0, sheetThreads.isEmpty else { return [] }|guard covering == 0 else { return [] }|swift_suite"
  "NS7|apps/ios/Sources/SimCompanionPhone/ReadState.swift|refresh(messages, visible: visible, missedLists: missedListOpened ? [.callLog] : [])|refresh(messages, visible: visible, missedLists: missedListOpened ? [.missedCalls] : [])|swift_suite"
  "NS8|apps/ios/Sources/SimCompanionPhone/ConversationStore.swift|refreshReadState(visible: visible, missedLists: missedListOpened ? [.callLog] : [])|refreshReadState(visible: visible, missedLists: missedListOpened ? [.missedCalls] : [])|swift_suite"
  # NF-3 in the shell (ShellReadScreens): a view's appearance told twice, a view gone that stays counted, a change told
  # for a view not on display, a second sheet that hides again, the last sheet but one that shows again, a view told
  # while a sheet covers it, a sheet that hides nothing or never shows again, the shell's thread not the messages
  # list's conversation. NS19 (the sample phone that reads its own texts) is retired: the sample phone now reads its
  # made-up store by the live phone's rule (NS28-NS35 below).
  "NS9|apps/ios/Sources/SimCompanionShell/ShellReadScreens.swift|guard old != screen else { return } // appeared again without disappearing: told once||swift_suite"
  "NS10|apps/ios/Sources/SimCompanionShell/ShellReadScreens.swift|if let i = screens.firstIndex(where: { \$0.token == token }) {|if let i = screens.firstIndex(where: { _ in false }) {|swift_suite"
  "NS11|apps/ios/Sources/SimCompanionShell/ShellReadScreens.swift|let old = screens.remove(at: i).screen|let old = screens[i].screen|swift_suite"
  "NS12|apps/ios/Sources/SimCompanionShell/ShellReadScreens.swift|guard screens.contains(where: { \$0.token == token }) else { return } // not on display: told when it appears||swift_suite"
  "NS13|apps/ios/Sources/SimCompanionShell/ShellReadScreens.swift|guard covers.count == 1 else { return } // already covered||swift_suite"
  "NS14|apps/ios/Sources/SimCompanionShell/ShellReadScreens.swift|guard covers.isEmpty else { return } // another one still covers them||swift_suite"
  "NS15|apps/ios/Sources/SimCompanionShell/ShellReadScreens.swift|if !covered { sink.readScreen(screen, shown: true) }|sink.readScreen(screen, shown: true)|swift_suite"
  "NS16|apps/ios/Sources/SimCompanionShell/ShellReadScreens.swift|for s in screens { sink.readScreen(s.screen, shown: false) }||swift_suite"
  "NS17|apps/ios/Sources/SimCompanionShell/ShellReadScreens.swift|for s in screens { sink.readScreen(s.screen, shown: true) }||swift_suite"
  "NS18|apps/ios/Sources/SimCompanionShell/ShellReadScreens.swift|.thread(PhoneFormat.matchKey(address), inNoticeSheet: false)|.thread(address, inNoticeSheet: false)|swift_suite"
  # D38 item 3 (RecentsMode, RecentsPresenter.missedList): the list of their own shown with the call log served or
  # before any status, the view telling the call log's list for it, the rows' order on a tie, the earlier line shown
  # while searching or never, no reason when no call events are served either, an empty state over the earlier line.
  "NS20|apps/ios/Sources/SimCompanionShell/RecentsPresenter.swift|!served.contains(.callLogSync) else { return .callLog }|served.isEmpty else { return .callLog }|swift_suite"
  "NS21|apps/ios/Sources/SimCompanionShell/RecentsPresenter.swift|guard case .live(_, let served?) = features, !served.contains(.callLogSync)|guard case .live(_, let served) = features, !(served ?? []).contains(.callLogSync)|swift_suite"
  "NS22|apps/ios/Sources/SimCompanionShell/RecentsPresenter.swift|public var screen: ReadScreen { .missedCalls(self == .missedCalls ? .missedCalls : .callLog) }|public var screen: ReadScreen { .missedCalls(.callLog) }|swift_suite"
  "NS23|apps/ios/Sources/SimCompanionShell/RecentsPresenter.swift|a.element.startedMs > b.element.startedMs : a.offset > b.offset|a.element.startedMs > b.element.startedMs : a.offset < b.offset|swift_suite"
  "NS24|apps/ios/Sources/SimCompanionShell/RecentsPresenter.swift|let line = query.isEmpty ? max(0, earlier) : 0|let line = max(0, earlier)|swift_suite"
  "NS25|apps/ios/Sources/SimCompanionShell/RecentsPresenter.swift|missedList(store.missedCalls, earlier: store.unseenMissedCallsNotHeld, context: context)|missedList(store.missedCalls, earlier: 0, context: context)|swift_suite"
  "NS26|apps/ios/Sources/SimCompanionShell/RecentsPresenter.swift|} else if case .live(_, let served?) = context.features, !served.contains(.callEvents) {|} else if false {|swift_suite"
  "NS27|apps/ios/Sources/SimCompanionShell/RecentsPresenter.swift|if rows.isEmpty && line == 0 {|if rows.isEmpty {|swift_suite"
  # The sample phone reads its made-up store by the live phone's rule, in memory only (DemoShellSource.readScreen,
  # DemoDataset.makeStore): a thread shown that reads nothing, a screen going that reads, a thread that reads every
  # conversation, Recents that sees no missed call, views never told of a change, a store read without its views
  # following it; the made-up missed call seen from the start, or never listed by the call log's sync.
  "NS28|apps/ios/Sources/SimCompanionShell/DemoShellSource.swift|case .thread(let id, _): after = madeUpStore.refreshReadState(visible: [id], missedLists: []).counts|case .thread: after = before|swift_suite"
  "NS29|apps/ios/Sources/SimCompanionShell/DemoShellSource.swift|guard shown else { return } // read as it appears, as the live phone reads||swift_suite"
  "NS30|apps/ios/Sources/SimCompanionShell/DemoShellSource.swift|madeUpStore.refreshReadState(visible: [id], missedLists: [])|madeUpStore.refreshReadState(visible: Set(madeUpStore.conversations.map(\.id)), missedLists: [])|swift_suite"
  "NS31|apps/ios/Sources/SimCompanionShell/DemoShellSource.swift|madeUpStore.refreshReadState(visible: [], missedLists: [list])|madeUpStore.refreshReadState(visible: [], missedLists: [])|swift_suite"
  "NS32|apps/ios/Sources/SimCompanionShell/DemoShellSource.swift|if after != before { changes?.changed() }|_ = after|swift_suite"
  "NS33|apps/ios/Sources/SimCompanionShell/DemoShellSource.swift|changes?.read()||swift_suite"
  "NS34|apps/ios/Sources/SimCompanionShell/DemoDataset.swift|for ref in missedCallRefs { read.noteMissedCall(ref) }||swift_suite"
  "NS35|apps/ios/Sources/SimCompanionShell/DemoDataset.swift|read.callLogSynced()||swift_suite"
  # WS-SELFADB S2 (CALL-AUDIO-2): the adb pairing protocol drifts from AOSP/BoringSSL — the SPAKE2 transcript without
  # the password hash, no cofactor clearing of our scalar, the password-scalar hack dropped (the pinned vector,
  # reproduced by scripts/selfadb/spake2_reference.py, catches all three) ...
  "SA1|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/crypto/Spake2.kt|        sha.updateWithLengthPrefix(passwordHash)||selfadb_suite"
  "SA2|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/crypto/Spake2.kt|        leftShift3(reduced)||selfadb_suite"
  "SA3|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/crypto/Spake2.kt|        applyPasswordScalarHack(w)||selfadb_suite"
  # ... the exporter label without adb's trailing NUL, the client named as the server ...
  "SA4|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/pair/PairingSession.kt|\"adb-label\\u0000\"|\"adb-label\"|selfadb_suite"
  "SA5|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/pair/PairingSession.kt|Role.CLIENT -> Spake2(Spake2Role.ALICE, CLIENT_NAME, SERVER_NAME, random)|Role.CLIENT -> Spake2(Spake2Role.ALICE, SERVER_NAME, CLIENT_NAME, random)|selfadb_suite"
  # ... the GCM nonce counter big-endian, an empty pairing payload accepted ...
  "SA6|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/pair/PairingCipher.kt|n[i] = (s and 0xff).toByte()|n[11 - i] = (s and 0xff).toByte()|selfadb_suite"
  "SA7|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/pair/PairingPacket.kt|len == 0L|len < 0L|selfadb_suite"
  # ... the adb public key's n0inv not negated, an adb message with a bad magic read, adbd's legacy AUTH not refused as
  # "not paired", a pinned adbd certificate not compared.
  "SA8|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/key/AdbPublicKey.kt|val n0inv = TWO_32.subtract(n.mod(TWO_32).modInverse(TWO_32))|val n0inv = n.mod(TWO_32).modInverse(TWO_32)|selfadb_suite"
  "SA9|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/client/AdbMessage.kt|if (getU32(h, 20) != command xor -1) throw AdbProtocolException(\"bad magic for \${commandName(command)}\")||selfadb_suite"
  "SA10|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/client/AdbConnection.kt|AdbMessage.A_AUTH -> throw AdbNotAuthorizedException(\"adbd asked for legacy RSA AUTH, not TLS\")|AdbMessage.A_AUTH -> throw AdbProtocolException(\"auth\")|selfadb_suite"
  "SA11|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/tls/AdbTls.kt|is ServerTrust.Pinned -> if (!MessageDigest.isEqual(spkiSha256(leaf), trust.spkiSha256)) {|is ServerTrust.Pinned -> if (false) {|selfadb_suite"
  # WS-SELFADB S3/S4: the product helper's wire, launch command, session, the app's link and call bridge, and the
  # call-audio lifecycle. A link that accepts a helper not running as shell; a launch command that lets an unchecked
  # path segment (a shell metacharacter) through, or drops the stderr redirect that keeps the frame stream clean; a
  # helper that keeps the audio open after its input ended; a STOP with a payload accepted (lax decoding); a bridge that
  # calls a route working when no capture opened, or sends uplink with no injection; ACTIVE without a confirmed helper;
  # an "off" with Wi-Fi up counted as the system's (re-enabling what the user turned off); a re-enable that ignores the
  # user's switch; a backoff with no cap.
  "SA12|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/helper/HelperLink.kt|if (first.uid != HelperWire.SHELL_UID) throw HelperProtocolException(\"helper uid \${first.uid} is not shell\")||selfadb_suite"
  "SA13|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/helper/HelperLaunch.kt|require(SEGMENT.matches(s)) { \"apk path segment\" }||selfadb_suite"
  "SA14|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/helper/HelperLaunch.kt| 2>/dev/null\"|\"|selfadb_suite"
  "SA15|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/helper/HelperSession.kt|            stop(null)||selfadb_suite"
  "SA16|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/helper/HelperWire.kt|T_STOP -> { need(0); HelperMessage.Stop }|T_STOP -> HelperMessage.Stop|selfadb_suite"
  "SA17|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/helper/HelperCallBridge.kt|s.audioFlows && (injectOk|(injectOk|selfadb_suite"
  "SA18|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/helper/HelperCallBridge.kt|if (!injecting) continue||selfadb_suite"
  "SA19|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/service/CallAudioLifecycle.kt|Event.HelperReady -> if (m.pending == Pending.CONNECT) {|Event.HelperReady -> if (true) {|selfadb_suite"
  "SA20|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/service/CallAudioLifecycle.kt|Pending.GRACE -> settle(m.copy(offCause = OffCause.USER, pending = Pending.NONE))|Pending.GRACE -> settle(m.copy(offCause = OffCause.SYSTEM, pending = Pending.NONE))|selfadb_suite"
  "SA21|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/service/CallAudioLifecycle.kt|if (!(m.autoReEnable && m.canWriteSecureSettings)|if (!(m.canWriteSecureSettings)|selfadb_suite"
  "SA22|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/service/CallAudioLifecycle.kt|return minOf(RETRY_BASE_MILLIS shl shift, RETRY_MAX_MILLIS)|return RETRY_BASE_MILLIS shl shift|selfadb_suite"
  # WS-SELFADB S5 (connect-port "adb proof", AdbConnectProof): the device showed adbd's connect-port certificate differs
  # from the pairing one, so the proof is trust-on-first-use for the connect port, then a pin. A first connect that does
  # not record the pin (so it is never enforced); a mismatch reported as a confirmation; a trust that never pins.
  "SA23|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/client/AdbConnectProof.kt|                store.saveConnectPin(observed)||selfadb_suite"
  "SA24|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/client/AdbConnectProof.kt|            else -> Outcome.MISMATCH|            else -> Outcome.CONFIRMED|selfadb_suite"
  "SA25|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/client/AdbConnectProof.kt|        store.loadConnectPin()?.let { AdbTls.ServerTrust.Pinned(it) } ?: AdbTls.ServerTrust.Any|        AdbTls.ServerTrust.Any|selfadb_suite"
  # WS-SELFADB S5 (per-phone capability, CallAudioCapability/CapabilityProbe, owner D41 — no model list): two-way only
  # when a routed uplink is confirmed; a call that opened no capture carries no evidence; the verdict never downgrades;
  # an offer with no capture route is unsupported.
  "SA26|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/service/CallAudioCapability.kt|started.inject == Opened.OPEN && started.routedToCall == true -> Working|started.inject == Opened.OPEN -> Working|selfadb_suite"
  "SA27|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/service/CallAudioCapability.kt|started.capture != Opened.OPEN|started.capture == Opened.OPEN|selfadb_suite"
  "SA28|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/service/CallAudioCapability.kt|                if (confirmed != CallAudioCapability.Working) confirmed = CallAudioCapability.DownlinkOnly|                confirmed = CallAudioCapability.DownlinkOnly|selfadb_suite"
  "SA29|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/service/CallAudioCapability.kt|                offered!!.captureMethods.isEmpty() ->|                offered!!.captureMethods.isNotEmpty() ->|selfadb_suite"
  # WS-SELFADB S5 (honest status card, CallAudioCard §7): an unsupported phone's verdict must override the connection
  # state; while serving, a one-way (downlink-only) phone must not show the two-way "active" card.
  "SA30|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/service/CallAudioCard.kt|            if (capability is CallAudioCapability.Unsupported) return NotSupported(capability.reason)|            if (false) return NotSupported(capability.reason)|selfadb_suite"
  "SA31|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/service/CallAudioCard.kt|                CallAudioState.ACTIVE -> if (capability is CallAudioCapability.DownlinkOnly) DownlinkOnly else Active|                CallAudioState.ACTIVE -> Active|selfadb_suite"
  # WS-SELFADB S5 (enablement guide, EnableGuide §4 item 1): a stored pairing must end setup even if the switches read
  # off; wireless debugging must count as not-on unless ON (so an unknown read never skips the page); the checklist must
  # infer developer-options-done from a later milestone.
  "SA32|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/enable/EnableGuide.kt|        f.paired -> SetupStep.READY|        false -> SetupStep.READY|selfadb_suite"
  "SA33|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/enable/EnableGuide.kt|        f.wirelessDebugging != Flag.ON -> SetupStep.ENABLE_WIRELESS_DEBUGGING|        f.wirelessDebugging == Flag.ON -> SetupStep.ENABLE_WIRELESS_DEBUGGING|selfadb_suite"
  "SA34|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/enable/EnableGuide.kt|        val devDone = f.developerOptions == Flag.ON|        val devDone = f.developerOptions == Flag.ON; val droppedInference = false|selfadb_suite"
  # WS-SELFADB S5-b (:callaudio): an unpaired key used to connect; a re-pairing that keeps the old connect pin; another
  # phone's adbd picked; a connect-port MISMATCH that got past TLS accepted; an unreadable switch guessed as on.
  "SA35|apps/android/callaudio/src/main/kotlin/com/example/simcompanion/callaudio/AdbIdentityStore.kt|    fun pairedIdentity(): Identity? = (load() as? Loaded.Ok)?.takeIf { it.paired }?.identity|    fun pairedIdentity(): Identity? = (load() as? Loaded.Ok)?.identity|callaudio_suite"
  "SA36|apps/android/callaudio/src/main/kotlin/com/example/simcompanion/callaudio/AdbIdentityStore.kt|        write(identity.keyPair, paired = true, pin = null)|        write(identity.keyPair, paired = true, pin = now.connectPin)|callaudio_suite"
  "SA37|apps/android/callaudio/src/main/kotlin/com/example/simcompanion/callaudio/OwnAdbService.kt|r.port in 1..65_535 && r.hosts.any { it in own }|r.port in 1..65_535|callaudio_suite"
  "SA38|apps/android/callaudio/src/main/kotlin/com/example/simcompanion/callaudio/SelfAdbClient.kt|                ConnectResult.ProofMismatch|                ConnectResult.Connected(connected.connection, outcome)|callaudio_suite"
  "SA39|apps/android/callaudio/src/main/kotlin/com/example/simcompanion/callaudio/PhoneSetup.kt|            else -> EnableGuide.Flag.UNKNOWN|            else -> EnableGuide.Flag.ON|callaudio_suite"
  "SA40|apps/android/callaudio/src/main/kotlin/com/example/simcompanion/callaudio/CallAudioRuntime.kt|mine != attempt|false|callaudio_suite"
  "SA41|apps/android/callaudio/src/main/kotlin/com/example/simcompanion/callaudio/CallAudioRuntime.kt|        val grant = model.autoReEnable && !model.canWriteSecureSettings|        val grant = !model.canWriteSecureSettings|callaudio_suite"
  "SA42|apps/android/callaudio/src/main/kotlin/com/example/simcompanion/callaudio/CallAudioRuntime.kt|                    probe.onStarted(started)|                    Unit|callaudio_suite"
  "SA43|apps/android/callaudio/src/main/kotlin/com/example/simcompanion/callaudio/CallAudioRuntime.kt|        if (session !== s) return|        if (session == null) return|callaudio_suite"
  "SA44|apps/android/callaudio/src/main/kotlin/com/example/simcompanion/callaudio/CallAudioRoute.kt|                afterBoot = bootCount >= 0 && prefs.getInt(KEY_LINKED_BOOT, -1) != bootCount,|                afterBoot = bootCount >= 0,|callaudio_suite"
  "SA45|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/service/CallAudioCapability.kt|DownlinkOnly -> if (confirmed != CallAudioCapability.Working) confirmed|DownlinkOnly -> if (true) confirmed|selfadb_suite"
  "SA46|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/media/HelperMediaPort.kt|        override fun onFailed(reason: String) = sink.onPortFailed(reason)|        override fun onFailed(reason: String) = Unit|product_suite"
  "SA47|apps/android/selfadb/src/main/kotlin/com/example/simcompanion/selfadb/client/AdbConnection.kt|TimeUnit.MILLISECONDS) && remoteId != 0|TimeUnit.MILLISECONDS) && !isClosed|selfadb_suite"
  # WS-SELFADB S5-d (setup screens): a one-way route read as ready; a five-digit code accepted; the checklist shown
  # before the disclosure; Settings opened with no code notification up; a reply that is not a code sent to the route;
  # the pill saying works; the pairing receiver exported.
  "SA48|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioSetupPresenter.kt|        CallAudioCard.DownlinkOnly -> Status.ONE_WAY|        CallAudioCard.DownlinkOnly -> Status.READY|product_suite"
  "SA49|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioSetupPresenter.kt|.takeIf { it.length == 6 }|.takeIf { it.length >= 5 }|product_suite"
  "SA50|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioScreens.kt|    val showDisclosureFirst = step != null && !understood|    val showDisclosureFirst = false|product_suite"
  "SA51|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioScreens.kt|                if (event == Lifecycle.Event.ON_STOP && armed) {|                if (false) {|product_suite"
  "SA52|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioPairingNotice.kt|        val code = CallAudioSetupPresenter.code(typed)|        val code = typed?.toString()|product_suite"
  "SA53|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioSetupPresenter.kt|    val pill: Int = R.string.callaudio_pill_in_testing|    val pill: Int = R.string.shell_pill_works|product_suite"
  "SA54|apps/android/app/src/productSelfadb/AndroidManifest.xml|android:exported=\"false\" />|android:exported=\"true\" />|product_suite"
  # WS-SELFADB S6 (the shell is the product app): the shell finished in product builds; the development screens' intent
  # given in a product build; Settings' Developer section shown without development screens; MainActivity kept in the
  # product manifest; the legal notices left out of product builds.
  "SA55|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellActivity.kt|    if (product) return true|    if (false) return true|product_suite"
  "SA56|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/ShellActivity.kt|    if (product) {|    if (false) {|product_suite"
  "SA57|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/shell/screens/SettingsScreen.kt|        if (facts.developmentScreens) {|        if (true) {|product_suite"
  "SA58|apps/android/app/src/product/AndroidManifest.xml|tools:node=\"remove\" />|tools:node=\"merge\" />|product_suite"
  "SA59|apps/android/app/build.gradle.kts|            val product = flavor in productChannels.keys|            val product = false|product_suite"
  "SA60|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/pairing/KeystoreStorage.kt|    private val keyStore: KeyStore by lazy { KeyStore.getInstance(PROVIDER).apply { load(null) } }|    private val keyStore: KeyStore = KeyStore.getInstance(PROVIDER).apply { load(null) }|product_suite"
  "SA61|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioScreens.kt|                        if (missing.isEmpty()) go() else askPermissions(missing) { go() }|                        go()|product_suite"
  "SA62|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioSetupPresenter.kt|        if (sdk >= LOCAL_NETWORK_SDK && !granted(LOCAL_NETWORK)) add(LOCAL_NETWORK)|        if (sdk >= LOCAL_NETWORK_SDK) add(LOCAL_NETWORK)|product_suite"
  "SA63|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioScreens.kt|                        val missing = if (step.codeEntry) model.missingPermissions() else emptyList()|                        val missing = model.missingPermissions()|product_suite"
  "SA64|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioScreens.kt|                    armed = false|                    armed = true|product_suite"
  "SA65|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioScreens.kt|                                model.openBeside(action.target)|                                model.open(action.target)|product_suite"
  "SA66|apps/android/callaudio/src/main/kotlin/com/example/simcompanion/callaudio/PhoneSetup.kt|(if (beside) BESIDE else 0)|0|callaudio_suite"
  "SA67|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioPairingJob.kt|                .setExpedited(true)|                .setExpedited(false)|product_suite"
  "SA68|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioPairingJob.kt|                if (once.compareAndSet(false, true)) {|                if (true) {|product_suite"
  "SA69|apps/android/app/src/productSelfadb/AndroidManifest.xml|            android:permission=\"android.permission.BIND_JOB_SERVICE\" />|            />|product_suite"
  "SA70|apps/android/app/src/productSelfadb/kotlin/com/example/simcompanion/gateway/callaudio/CallAudioSetupPresenter.kt|Action.OPEN_SETTINGS_BESIDE, true),|Action.OPEN_DEVELOPER_OPTIONS, true),|product_suite"
  "SA71|apps/android/callaudio/src/main/kotlin/com/example/simcompanion/callaudio/PhoneSetup.kt|Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT or Intent.FLAG_ACTIVITY_MULTIPLE_TASK|Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT|callaudio_suite"
  "KB60|apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/link/BootReceiver.kt|            return LinkTestController.get(context).pairing?.ui?.value?.state == PairingState.PAIRED|            return true|link_suite"
)

# An id names one entry (the result JSON and TEST_RESULTS rows cite ids): two entries with one id, as after a merge of
# branches that numbered theirs alike, stop the run before the baseline.
dup_ids=$(printf '%s\n' "${MUTATIONS[@]}" | cut -d'|' -f1 | sort | uniq -d)
if [[ -n "$dup_ids" ]]; then say "duplicate mutation ids (one entry each): $(tr '\n' ' ' <<<"$dup_ids")"; exit "$EXIT_FAIL"; fi

say "== Baseline (unmutated worktree at ${head:0:12})"
baseline_ok=true
for s in kotlin_suite swift_suite vector_check report_suite contract_suite l10n_suite shell_ui_suite sim_report_suite sim_cases_suite zsh_suite app_suite media_suite link_suite reader_suite privacy_suite gate_suite ui_suite shell_suite secure_suite core_media_suite media_vector_suite lab_suite lab_report_suite synthrun_suite battery_app_suite battery_report_suite brand_suite selfadb_suite callaudio_suite product_suite; do
  why=$(blocked_reason "$s")
  if [[ -n "$why" ]]; then say "   $s: BLOCKED ($why)"; continue; fi
  if $s; then say "   $s: pass"; else say "   $s: FAIL"; baseline_ok=false; fi
done
$baseline_ok || { say "baseline failed; mutation results would be meaningless"; exit "$EXIT_FAIL"; }

results=()
status=0
blocked_any=false
for m in "${MUTATIONS[@]}"; do
  IFS='|' read -r id file from to suite <<<"$m"
  n=$(grep -cF -- "$from" "$WT/$file" || true)
  if [[ "$n" != "1" ]]; then
    say "   $id: target text found $n times (expected 1) — mutation not applied"; status=$EXIT_FAIL
    results+=("{\"id\":\"$id\",\"file\":\"$file\",\"applied\":false,\"caught\":null,\"reverted\":true}")
    continue
  fi
  FROM="$from" TO="$to" python3 -I -c '
import os, sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
p.write_text(s.replace(os.environ["FROM"], os.environ["TO"], 1))' "$WT/$file"
  why=$(blocked_reason "$suite")
  if [[ -n "$why" ]]; then
    git -C "$WT" checkout -q -- "$file"
    say "   $id ($suite): BLOCKED ($why)"; blocked_any=true
    results+=("{\"id\":\"$id\",\"file\":\"$file\",\"suite\":\"$suite\",\"applied\":false,\"caught\":null,\"reverted\":true,\"blocked\":true}")
    continue
  fi
  if $suite; then caught=false; status=$EXIT_FAIL; else caught=true; fi
  git -C "$WT" checkout -q -- "$file"
  if [[ -z "$(git -C "$WT" status --porcelain=v1 --untracked-files=no)" ]]; then reverted=true; else reverted=false; status=$EXIT_FAIL; fi
  say "   $id ($suite): caught=$caught reverted=$reverted"
  results+=("{\"id\":\"$id\",\"file\":\"$file\",\"suite\":\"$suite\",\"applied\":true,\"caught\":$caught,\"reverted\":$reverted}")
done

after=$(git -C "$ROOT" status --porcelain=v1 | sha256sum | cut -d' ' -f1)
main_untouched=$([[ "$before" == "$after" ]] && echo true || echo false)
[[ "$main_untouched" == true ]] || status=$EXIT_FAIL
{
  printf '{"format":"simcompanion-mutation-smoke","format_version":1,"commit":"%s",' "$head"
  printf '"main_tree_status_unchanged":%s,"mutations":[%s]}\n' "$main_untouched" "$(IFS=,; echo "${results[*]}")"
} | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin), indent=1))' > "$OUT"
say "main working tree unchanged: $main_untouched"
say "result: $OUT"
[[ $status == 0 && $blocked_any == true ]] && status=$EXIT_BLOCKED
exit $status
