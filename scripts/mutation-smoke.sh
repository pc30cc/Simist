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
vector_check() { ( cd "$WT" && for g in gen_envelope_vectors.py gen_negotiation_vectors.py gen_pairing_vectors.py; do python3 -I "packages/test-vectors/generator/$g" --check >/dev/null 2>&1 || exit 1; done ); }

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
)

say "== Baseline (unmutated worktree at ${head:0:12})"
baseline_ok=true
for s in kotlin_suite swift_suite vector_check; do
  if $s; then say "   $s: pass"; else say "   $s: FAIL"; baseline_ok=false; fi
done
$baseline_ok || { say "baseline failed; mutation results would be meaningless"; exit "$EXIT_FAIL"; }

results=()
status=0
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
exit $status
