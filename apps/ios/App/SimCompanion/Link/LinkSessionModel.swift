import Foundation
import Observation
import os
import SimCompanionCommands
import SimCompanionCore
import SimCompanionProtocol
import UIKit

/// Forwards `LinkDriver` events to closures. The driver runs on the main queue, so the closures
/// may enter the main actor with `MainActor.assumeIsolated`.
private final class DriverEvents: LinkDriverListener {
    var status: ((LinkState, LinkIndication?) -> Void)?
    var ready: ((NegotiationOutcome, [SCv1_CapabilityReport], Bool) -> Void)?
    var envelope: ((SCv1_Envelope) -> Void)?
    var line: ((String) -> Void)?
    var pairingCode: ((String) -> Void)?

    func linkPairingCode(_ code: String) { pairingCode?(code) }
    func linkStatus(_ state: LinkState, indication: LinkIndication?) { status?(state, indication) }
    func linkReady(_ agreed: NegotiationOutcome, peerCapabilities: [SCv1_CapabilityReport], authenticated: Bool) {
        ready?(agreed, peerCapabilities, authenticated)
    }
    func linkEnvelope(_ envelope: SCv1_Envelope) { self.envelope?(envelope) }
    func linkDiagnostic(_ line: String) { self.line?(line) }
}

/// Companion side of the development LK1 session (LINK.md section 5.1), debug builds only.
///
/// `LinkDriver` runs the lifecycle over GATT: discovery, connection, the handshake slot, NV1 and
/// READY, then reconnects after a loss. The handshake slot holds the B02 spike's Noise handshake when
/// the app is launched with the debug fixture keys (`NoiseFixture`, ADR-0005 candidate A, PROPOSED),
/// else `DevelopmentNoAuthentication`, which is NOT authentication: that session is a transport test,
/// never G1 evidence. While READY and the app is in front the model sends a Ping every few seconds and logs the round
/// trip; in the background it sends nothing of its own (ADR-0009 decision 4: no keepalive; the gateway judges no
/// silence). Lines use a stable `LK1` prefix (public, no personal data) for the Mac's log capture.
///
/// One instance per process, owned by `CompanionLinkService` (ADR-0009 decision 2), so the session outlives the views
/// and a background relaunch by iOS runs it without any view.
@MainActor
@Observable
final class LinkSessionModel {
    private(set) var state = LinkState.disconnected.rawValue
    private(set) var running = false
    private(set) var readySessions = 0
    private(set) var agreed: String?
    private(set) var pingsSent = 0
    private(set) var pongs = 0
    private(set) var lastRttMs: Double?
    private(set) var log: [String] = []
    /// The gateway's capability reports from the last READY: what its local checks found, sent over an
    /// unauthenticated development session. Never proof that a feature works.
    private(set) var peerCapabilities: [CapabilityReports.Entry] = []
    /// The driver's rejection back-off as the screen shows it (LINK.md 5.1 "Pending work"), nil without one: the phase
    /// alone reads CONNECTING through a delayed connect (review round 5) and says nothing of a peer passed over.
    private(set) var rejectionNote: String?

    static let pingInterval: Duration = .seconds(5)

    /// The catalogue client (WS-C). It builds commands only on an authenticated session of the stored pairing that
    /// agreed minor >= 1; [commandsVersion] changes with its model so SwiftUI redraws the development screen.
    @ObservationIgnored let commands = CommandClient(
        nowMs: { DispatchTime.now().uptimeNanoseconds / 1_000_000 },
        random: { n in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) })
    private(set) var commandsVersion = 0
    @ObservationIgnored private var commandTick: Task<Void, Never>?
    /// Calls (CallKit), messages and their notifications on top of the client (WS-I). Sees every gateway envelope
    /// before the client and every change of the client's model.
    @ObservationIgnored private(set) lazy var phone = PhoneCenter(commands: commands)

    @ObservationIgnored private var driver: LinkDriver?
    /// L2CAP channels next to the authenticated control session (ADR-0008; WS-W), for other workstreams (WS-A's audio):
    /// `setAcceptor(purpose) { offer in handler }` on the main queue. Nil without an authenticated session keyring.
    /// No channel is opened or kept while the app is in the background (ADR-0008 decision 7); a channel failure never
    /// ends the control session.
    @ObservationIgnored private(set) var channels: L2capCompanionChannels?
    @ObservationIgnored private(set) var appInFront = UIApplication.shared.applicationState != .background
    /// The last READY session's authentication (for the synthetic event's log line).
    @ObservationIgnored private var sessionAuthenticated = false
    /// The stored pairing exists but the Keychain cannot be read now (before the first unlock after a restart): the
    /// session waits for `protectedDataDidBecomeAvailable`; this is never taken for "no pairing" (ADR-0009 decision 7).
    @ObservationIgnored private(set) var trustUnreadable = false
    @ObservationIgnored private var startPending = false
    /// Debug builds: notifications for the synthetic test events (ADR-0009 decision 8).
    @ObservationIgnored let syntheticNotifier = SyntheticEventNotifier()
    @ObservationIgnored private let central: SharedCentral
    @ObservationIgnored private var probeEcho: AnyObject?
    @ObservationIgnored private var port: CentralLinkPort?
    @ObservationIgnored private let events = DriverEvents()
    @ObservationIgnored private var pingTask: Task<Void, Never>?
    @ObservationIgnored private var outstanding: [Data: UInt64] = [:]
    /// How many operations use the session now (a call, a command waiting for its result, a transfer). While above zero
    /// the session is not renewed (LINK.md 5.1, DECISIONS D19 item 4: a key change never cuts a call or an operation).
    /// Operations call `beginUse()` / `endUse()`; diagnostic Pings do not count.
    @ObservationIgnored private(set) var operationsInUse = 0

    /// Catalogue commands and calls (WS-C) are counted by `commands.inUse` instead (derived from the client's model, so
    /// a result, an error, a deadline or a lost session releases them without an `endUse()`); the renewal policy asks both.
    func beginUse() { operationsInUse += 1 }
    func endUse() { operationsInUse = max(0, operationsInUse - 1) }
    @ObservationIgnored private var lostAt: UInt64?
    @ObservationIgnored private var rtts: [Double] = []
    @ObservationIgnored private var restartsWithoutReady = 0
    /// Debug fixture keys, read once per process so a pairing pin survives stop/start.
    @ObservationIgnored private var noiseKeyring: NoiseKeyring?
    @ObservationIgnored private var noiseFixtureRead = false
    /// The companion's pairing (ADR-0007): made when the user scans a pairing QR, or at launch when trust is stored.
    /// While no debug fixture keys are set, a session authenticates with its keyring once a pairing is under way or done.
    private(set) var pairing: CompanionPairing?
    /// The keyring of the running session (nil: not authenticated).
    @ObservationIgnored private var activeKeyring: AnyObject?
    /// About five minutes of looking (30 s discovery or ~90 s of reconnect attempts per round).
    static let maxRestartsWithoutReady = 10
    @ObservationIgnored private let logger = Logger(subsystem: "com.example.simcompanion.companion", category: "linksession")

    init(central: SharedCentral) {
        self.central = central
        events.status = { [weak self] s, i in MainActor.assumeIsolated { self?.status(s, i) } }
        events.ready = { [weak self] a, caps, auth in MainActor.assumeIsolated { self?.ready(a, caps, auth) } }
        events.envelope = { [weak self] e in MainActor.assumeIsolated { self?.envelope(e) } }
        events.line = { [weak self] l in MainActor.assumeIsolated { self?.note("LK1 \(l)") } }
        events.pairingCode = { [weak self] code in
            MainActor.assumeIsolated {
                guard let self, let p = self.pairing, self.activeKeyring === p.keyring else { return }
                p.keyConfirmed(code)
                // A new pairing is committed, before its READY and first sync: nothing of an earlier pairing is kept,
                // the stored SMS notice mark included (its first sync is then a first full sync: no notices).
                if p.state == .paired { self.phone.clear() }
            }
        }
        commands.onChange = { [weak self] in
            MainActor.assumeIsolated {
                self?.commandsVersion += 1
                self?.phone.commandsChanged()
            }
        }
        // `CMD …` lines carry ids, kinds, states and counts only (SIM-CONTROL-1 reads them; never a number or text).
        commands.onLog = { [weak self] l in MainActor.assumeIsolated { self?.note("LK1 \(l)") } }
        // ADR-0008 decision 7: no channel in the background (the GATT control link keeps its own rules), except the
        // MEDIA channel of a CallKit call that is up (amendment 2026-12-04; MediaCallAudio sets it).
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setAppInFront(false) }
        }
        _ = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setAppInFront(true) }
        }
        if KeychainTrustStore.hasStoredTrust(log: { [weak self] l in self?.note("LK1 \(l)") }) {
            pairing = makePairing()
            if pairing == nil {
                trustUnreadable = true
                if UIApplication.shared.isProtectedDataAvailable {
                    // Not the before-first-unlock case: no protectedDataDidBecomeAvailable is expected to fix it.
                    note("LK1 stored pairing unreadable with protected data available: not started; nothing deleted")
                } else {
                    note("LK1 stored pairing not readable before the first unlock (protected data unavailable): waiting for it; nothing deleted")
                }
            }
        }
        phone.onLog = { [weak self] l in self?.note("LK1 \(l)") }
        syntheticNotifier.onLog = { [weak self] l in self?.note(l) }
    }

    /// Start the session at launch, or once the stored pairing can be read (ADR-0009 decision 7).
    func startWhenTrustReadable() {
        if trustUnreadable {
            startPending = true
            note("LK1 start deferred: the stored pairing cannot be read before the first unlock")
            return
        }
        start()
    }

    /// `UIApplication.protectedDataDidBecomeAvailableNotification`: read the stored pairing again, then start if asked.
    func protectedDataBecameAvailable() {
        guard trustUnreadable else { return }
        note("LK1 protected data available: reading the stored pairing again")
        if KeychainTrustStore.hasStoredTrust(log: { [weak self] l in self?.note("LK1 \(l)") }) {
            pairing = makePairing()
            guard pairing != nil else { return note("LK1 stored pairing still not readable: waiting") }
        }
        trustUnreadable = false
        if startPending {
            startPending = false
            start()
        }
    }

    private func makePairing() -> CompanionPairing? {
        let p = CompanionPairing { [weak self] l in self?.note("LK1 \(l)") }
        p?.closeSession = { [weak self] in self?.stop() }
        return p
    }

    /// The pairing, made if needed; debug fixture keys are dropped so that the next session uses it.
    private func pairingForUse() -> CompanionPairing? {
        noiseKeyring = nil
        noiseFixtureRead = true
        if pairing == nil { pairing = makePairing() }
        return pairing
    }

    /// A pairing QR was scanned: hold its payload and run a session that authenticates with the pairing's keyring.
    func pair(with text: String) {
        guard let p = pairingForUse(), p.scanned(text) else { return }
        if running && activeKeyring !== p.keyring { stop() }
        if running {
            // The running session already authenticates with this pairing's keyring: a new pairing ends the rejection
            // back-off (LINK.md 5.1 "Pending work"; any peer passed over is readmitted), and a connect it delayed starts
            // now.
            driver?.resetRejectionBackoff("new pairing")
            driver?.refreshPendingConnect()
            refreshRejectionNote()
        }
        start()
    }

    func cancelPairing() { pairing?.cancel() }
    func unpair() {
        pairing?.unpair()
        phone.clear() // the Android phone's messages and calls held on this iPhone go with the pairing
    }

    #if DEBUG
    /// Debug launch arguments for unattended device runs: `-sc_pairing_unpair YES` and `-sc_pairing_scan SCPB:…` (the
    /// text the Mac read from the gateway's QR on its screen, handed to the same path as a camera scan). No argument
    /// confirms a pairing: only the session's key confirmation stores one (ADR-0007 rev 2). Read once per process.
    @ObservationIgnored private var pairingArgumentsRead = false

    private func applyPairingArguments(_ defaults: UserDefaults = .standard) {
        guard !pairingArgumentsRead else { return }
        pairingArgumentsRead = true
        if defaults.bool(forKey: "sc_pairing_unpair") {
            pairingForUse()?.unpair()
            phone.clear() // as `unpair()`: the stored SMS notice mark goes with the pairing
        }
        if let text = defaults.string(forKey: "sc_pairing_scan"), let p = pairingForUse() {
            p.scanned(text)
        }
    }
    #endif

    #if DEBUG
    /// "New test history (debug)" (BAT-1): a new history file that begins with this session's state.
    func newTestHistory() {
        SyntheticRunRecorder.shared.newHistory(state: state, authenticated: sessionAuthenticated, readySessions: readySessions)
    }

    /// "Dump test history to log (debug)" (BAT-1): the numbered `LK1 HIST` lines, with the delivered test notifications.
    func dumpTestHistory() {
        syntheticNotifier.delivered { delivered, oldForm in
            SyntheticRunRecorder.shared.dump(delivered: delivered, oldForm: oldForm)
        }
    }
    #endif

    /// Debug builds only, for the G1 device run (GATES.md G1 open items 1 and 2), read once per process:
    /// `-sc_replay_probe_after_pongs N` (N ≥ 1) sends the last sealed record once more after the N-th Pong of the first
    /// session (`LinkDriver.replayLastRecordForTest()`; the gateway must refuse it); `-sc_session_max_age_ms MS`
    /// (≥ 10 000) shortens the session lifetime so that one renewal can be watched. Release builds have neither.
    @ObservationIgnored private var replayProbeAfterPongs: Int = {
        #if DEBUG
        return max(0, UserDefaults.standard.integer(forKey: "sc_replay_probe_after_pongs"))
        #else
        return 0
        #endif
    }()

    static var sessionMaxAgeMs: Int64 {
        #if DEBUG
        let ms = Int64(UserDefaults.standard.integer(forKey: "sc_session_max_age_ms"))
        if ms >= 10_000 { return ms }
        #endif
        return Int64(LinkPolicy.sessionMaxAgeMs)
    }

    /// Debug builds only: `-sc_link_unauthenticated YES` (lk1-reconnect-run.sh) lets an iPhone that has never set up
    /// pairing run the LK1 session without authentication. Without it such an iPhone starts no session until a scan; a
    /// release build never runs a session without authentication.
    static var unauthenticatedAllowed: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "sc_link_unauthenticated")
        #else
        return false
        #endif
    }

    func start() {
        #if DEBUG
        // F17 (EV-B04-BG-5): every start request on a line of its own, before any return, so that a start that never
        // came, one that returned at once, and one that took long (this line's time against the "LK1 start:" line's)
        // can be told apart.
        note("LK1 start requested\(running ? ": already running, nothing to do" : "")")
        #endif
        guard !running else { return }
        if trustUnreadable {
            // Never "no pairing": an unreadable Keychain must not lead to an unauthenticated session or a new pairing.
            startPending = true
            note("LK1 not started: the stored pairing cannot be read yet (before the first unlock); waiting")
            return
        }
        #if DEBUG
        applyPairingArguments() // before `running`: an unpair argument closes the (not yet running) session
        #endif
        running = true
        restartsWithoutReady = 0
        readySessions = 0
        pingsSent = 0
        pongs = 0
        rtts = []
        lastRttMs = nil
        if !noiseFixtureRead {
            noiseFixtureRead = true
            switch NoiseFixture.read() {
            case .absent: break
            case .invalid(let reason): note("LK1 Noise fixture refused: \(reason)")
            case .keys(let k):
                noiseKeyring = k
                note("LK1 Noise keys set (debug fixture, in memory)")
            case .pairing(let k):
                noiseKeyring = k
                note("LK1 Noise pairing QR keys set (debug fixture, in memory): payload held \(PairingConstants.windowMs / 1000) s")
            }
        }
        let paired: CompanionNoiseKeyring? = (pairing?.canAuthenticate == true) ? pairing?.keyring : nil
        let keyring: NoiseKeyring? = noiseKeyring ?? paired
        // A stored pairing that cannot authenticate (unpaired, revoked, expired attempt, repair needed) leaves nothing
        // to connect to: wait for a scan. The development session without authentication is only for a phone that has
        // never set up pairing; the gateway likewise runs only Noise once it has a pairing. Seen on 2026-12-04
        // (TEST_RESULTS #108): an unpaired iPhone kept offering an unauthenticated session, refused every ~20 s.
        if keyring == nil, let pairing {
            running = false
            note("LK1 not started: pairing \(pairing.state.rawValue); scan the Android phone's pairing code (no session without authentication)")
            return
        }
        // No pairing at all: the session without authentication is a debug-only test aid, run only when asked for.
        if keyring == nil && !Self.unauthenticatedAllowed {
            running = false
            note("LK1 not started: no pairing; scan the Android phone's pairing code (no session without authentication)")
            return
        }
        UIApplication.shared.isIdleTimerDisabled = true
        let port = CentralLinkPort(central: central)
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
        activeKeyring = keyring
        let authenticator: LinkAuthenticator = keyring.map { k in
            // With a clock: each handshake's steps on a line of their own (EV-B04-BG-3 F12 option E).
            NoiseLinkAuthenticator(keyring: ReportingNoiseKeyring(k, clock: MainQueueLinkClock()) { [weak self] l in
                MainActor.assumeIsolated { self?.note("LK1 \(l)") }
            })
        } ?? DevelopmentNoAuthentication()
        // Session lifetime (LINK.md 5.1, D19 item 4): an authenticated session is renewed by a new RECONNECT handshake
        // (fresh session keys, no QR) once it is max_session_age_ms old and no operation uses it.
        let renewal: SessionRenewalPolicy? = keyring == nil ? nil : SessionRenewalPolicy(maxSessionAgeMs: Self.sessionMaxAgeMs) { [weak self] in
            // A channel from a taken offer counts as in use (LINK.md 5.3): renewal waits, never cuts a transfer.
            MainActor.assumeIsolated {
                // Only while the app is in front: never in a short background wake (ADR-0009 decision 4).
                self.map { $0.appInFront && $0.operationsInUse == 0 && $0.commands.inUse == 0 && !($0.channels?.inUse() ?? false) } ?? false
            }
        }
        if renewal != nil && Self.sessionMaxAgeMs != Int64(LinkPolicy.sessionMaxAgeMs) {
            note("LK1 session lifetime \(Self.sessionMaxAgeMs) ms (debug argument)")
        }
        let driver = LinkDriver(localRole: .iosCompanion, port: port, clock: MainQueueLinkClock(),
                                authenticator: authenticator, appVersion: "\(version) (\(build))",
                                capabilities: { Self.localReports() }, sessionRenewal: renewal, listener: events)
        port.driver = driver
        port.onLine = { [weak self] l in MainActor.assumeIsolated { self?.note("LK1 \(l)") } }
        if let keyring {
            // Channels only next to an authenticated session: KK with the same pinned keys, key read per handshake.
            let connector = CentralL2capConnector()
            port.l2cap = connector
            let ch = L2capCompanionChannels(
                clock: MainQueueLinkClock(), random: { n in (0..<n).map { _ in UInt8.random(in: 0...255) } },
                keyring: ControlChannelKeyring(keyring), connector: connector,
                control: { [weak self] fill in MainActor.assumeIsolated { self?.driver?.send(.control, fill) ?? false } },
                log: { [weak self] l in MainActor.assumeIsolated { self?.note("LK1 \(l)") } })
            ch.setForeground(appInFront)
            // A call's audio over the MEDIA channel (WS-G): accepted only while a CallKit call is up.
            phone.media.install(on: ch)
            channels = ch
            #if DEBUG
            if L2capProbeEcho.requested {
                let echo = L2capProbeEcho { [weak self] l in MainActor.assumeIsolated { self?.note("LK1 \(l)") } }
                echo.install(on: ch)
                probeEcho = echo
                note("LK1 L2CAP probe echo enabled (debug argument)\(echo.stale ? ", stale step" : "")")
            }
            #endif
        }
        self.port = port
        self.driver = driver
        if noiseKeyring != nil {
            note("LK1 start: session with the Noise handshake (debug fixture keys)")
        } else if let pairing, paired != nil {
            note("LK1 start: session with the Noise handshake (stored companion key, pairing \(pairing.state.rawValue))")
        } else {
            note("LK1 start: development session, NOT authenticated")
        }
        lostAt = now()
        driver.start()
    }

    func stop() {
        guard running else { return }
        running = false   // before the driver reports DISCONNECTED, so it is not restarted
        pingTask?.cancel()
        pingTask = nil
        activeKeyring = nil
        channels?.endSession()
        channels = nil
        probeEcho = nil
        let d = driver
        driver = nil
        port = nil
        d?.stop()
        state = LinkState.disconnected.rawValue
        rejectionNote = nil // Stop ends the back-off and readmits any peer passed over; the next Start makes a new driver
        UIApplication.shared.isIdleTimerDisabled = false
        note("LK1 stopped")
    }

    // MARK: Driver events

    private func status(_ s: LinkState, _ indication: LinkIndication?) {
        state = s.rawValue
        refreshRejectionNote()
        // No channel outlives its control session (LINK.md 5.3).
        if s != .ready && s != .degraded { channels?.endSession() }
        note("LK1 state \(s.rawValue)")
        switch s {
        case .ready:
            if appInFront { startPings() }
        case .reconnecting, .disconnected:
            commands.sessionEnded()
            commandTick?.cancel()
            commandTick = nil
            pingTask?.cancel()
            pingTask = nil
            outstanding.removeAll()
            if lostAt == nil { lostAt = now() }
            if s == .disconnected && running {
                // The companion's user asked for a session: look again rather than stay idle, for a while.
                restartsWithoutReady += 1
                // The stored pairing's session keeps looking for its gateway (ADR-0009 decision 5: out of range and back,
                // in the background too); only other sessions give up after a while. After rejected handshakes in a row
                // the driver paces the next connect and, from the twelfth on, the port passes the peer that kept
                // rejecting over while the scan goes on (LINK.md 5.1 "Pending work"): discovery restarts here as always.
                let pairedSession = pairing?.state == .paired && activeKeyring != nil && activeKeyring === pairing?.keyring
                if !pairedSession && restartsWithoutReady > Self.maxRestartsWithoutReady {
                    note("LK1 giving up after \(Self.maxRestartsWithoutReady) rounds without READY")
                    stop()
                } else {
                    note("LK1 restarting discovery (round \(restartsWithoutReady))")
                    driver?.start()
                }
            }
        default:
            break
        }
    }

    private func ready(_ a: NegotiationOutcome, _ caps: [SCv1_CapabilityReport], _ authenticated: Bool) {
        readySessions += 1
        peerCapabilities = caps.map(CapabilityReports.read)
        note("LK1 peer capabilities \(CapabilityReports.summary(caps)): " + peerCapabilities.map { e in
            CapabilityReports.idName(e.id) + "=" + e.state + (e.prerequisites.isEmpty ? "" : "[" + e.prerequisites.joined(separator: ",") + "]")
        }.joined(separator: " "))
        restartsWithoutReady = 0
        sessionAuthenticated = authenticated
        guard case let .agreed(major, minor, sendMax, _) = a else { return }
        let auth = authenticated ? "authenticated" : "UNAUTHENTICATED"
        agreed = "\(major).\(minor) (\(auth))"
        if authenticated, let sid = driver?.currentSessionID {
            channels?.startSession(controlSessionId: sid, agreedMinor: Int(minor))
        }
        // Commands only for the stored pairing's sessions: never debug fixture keys, never unauthenticated.
        let pairedSession = authenticated && pairing != nil && activeKeyring === pairing?.keyring
        commands.sessionReady(minor: minor, authenticated: pairedSession, send: { [weak self] fill in
            MainActor.assumeIsolated { self?.driver?.send(.control, fill) ?? false }
        })
        commandTick?.cancel()
        commandTick = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.commands.tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        var line = "LK1 READY v\(major).\(minor) send_limit=\(sendMax) B \(auth) session=\(readySessions)"
        if let t = lostAt { line += String(format: " after %.0f ms", Double(now() - t) / 1e6) }
        lostAt = nil
        note(line)
        // Once per process, at its first authenticated READY (EV-B04-BG-3 F12 option E): yes or no only; SharedCentral
        // compares the identifiers in memory.
        if authenticated && !Self.restartSummaryLogged {
            Self.restartSummaryLogged = true
            let f = central.restartFacts(readyOn: port?.linkedPeripheralIdentifier)
            note("LK1 " + CentralLinkRules.restartSummary(restored: f.restored, readyOnRestored: f.readyOnRestored,
                                                          restoredConnectsEnded: f.restoredConnectsEnded,
                                                          cpuMs: Self.processCpuMs()))
        }
    }

    /// The restart summary is logged once per process.
    private static var restartSummaryLogged = false

    /// This process's CPU time (user and system), for the restart summary; nil when it cannot be read.
    private static func processCpuMs() -> Int64? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        let us = Int64(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1_000_000
            + Int64(usage.ru_utime.tv_usec) + Int64(usage.ru_stime.tv_usec)
        return us / 1_000
    }

    private func envelope(_ e: SCv1_Envelope) {
        // Catalogue answers and events go to the command client; never logged (they may carry numbers and texts).
        if channels?.receive(e) == true { return } // l2cap_offer / l2cap_release (ADR-0008)
        phone.observe(e) // before the client: sync pages, SMS events, missed calls and ENDED causes (never logged)
        if commands.receive(e) { return }
        if case .syntheticEvent(let ev)? = e.body { return syntheticEvent(ev) }
        guard case .pong(let p)? = e.body else {
            note("LK1 envelope received: \(e.body.map { String(describing: $0).prefix(24) } ?? "none")")
            return
        }
        guard let sent = outstanding.removeValue(forKey: p.nonce) else {
            note("LK1 unexpected pong")
            return
        }
        pongs += 1
        let ms = Double(now() - sent) / 1e6
        lastRttMs = ms
        rtts.append(ms)
        if rtts.count > 1_000 { rtts.removeFirst(rtts.count - 1_000) }
        let sorted = rtts.sorted()
        let median = sorted[sorted.count / 2]
        note(String(format: "LK1 PONG n=%d rtt=%.1f ms median=%.1f ms session=%d", pongs, ms, median, readySessions))
        if replayProbeAfterPongs > 0 && pongs >= replayProbeAfterPongs && readySessions == 1 {
            replayProbeAfterPongs = 0 // once per process
            note("LK1 replay probe requested (debug argument)")
            driver?.replayLastRecordForTest()
        }
    }

    /// Debug builds only (ADR-0009 decision 8): log the arrival with the link and app state, and post "Test event N".
    /// A release build ignores the body. Never stands for an SMS or a call.
    private func syntheticEvent(_ ev: SCv1_SyntheticEvent) {
        #if DEBUG
        let app: String
        if UIApplication.shared.applicationState == .active {
            app = "front"
        } else if !UIApplication.shared.isProtectedDataAvailable {
            app = "locked-protected-data"
        } else {
            app = "background"
        }
        // BAT-1 (I1): the receipt is noted, and so in the test history, before its notification is asked for.
        let line = SyntheticIntake.recvLine(seq: ev.seq, state: state, authenticated: sessionAuthenticated, app: app,
                                            gwSessionMs: ev.sentSessionMs)
        SyntheticIntake.receive(line: line, note: { note($0) },
                                post: { syntheticNotifier.post(seq: ev.seq, gwSessionMs: ev.sentSessionMs) })
        #else
        _ = ev
        #endif
    }

    /// This iPhone's evaluator results as the reports it sends in `Capabilities` (NEGOTIATION.md step 4).
    /// Raw values are the wire numbers; rows the gateway owns (not applicable here) are left out.
    nonisolated static func localReports() -> [SCv1_CapabilityReport] {
        CapabilityReports.build(
            IOSCapabilityEvaluator.evaluate(PlatformFactsProvider.collect())
                .filter { $0.state != .notApplicableOnThisDevice }
                .map { CapabilityReports.Entry(id: $0.id.rawValue, state: $0.state.rawValue, prerequisites: $0.findings) }
        )
    }

    // MARK: Pings

    private func startPings() {
        pingTask?.cancel()
        pingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.sendPing()
                try? await Task.sleep(for: Self.pingInterval)
            }
        }
    }

    private func sendPing() {
        guard let driver else { return }
        let nonce = Data((0..<8).map { _ in UInt8.random(in: 0...255) })
        let sentAt = now()
        let ok = driver.send(.control) { e in
            var p = SCv1_Ping()
            p.nonce = nonce
            e.ping = p
        }
        if ok {
            pingsSent += 1
            outstanding[nonce] = sentAt
            if outstanding.count > 64 { outstanding.removeAll() }   // a peer that never answers
        }
    }

    /// The app's scene became active (`SimCompanionApp`'s scenePhase `.active`, where DIAG1's app-active line is logged).
    /// It counts as coming to the front only when nothing marked the app in front before: when the owner opened the
    /// process iOS had launched in the background after a restart (EV-B04-BG-1 B9) the app logged DIAG1's app-active but
    /// no "LK1 app front" (ios-bg.txt:949-950; B7's opening logged it, line 790), so whether willEnterForeground comes
    /// then is UNKNOWN (LINK.md 5.1 "Pending work"). After a willEnterForeground this does nothing.
    func sceneBecameActive() {
        guard !appInFront else { return }
        setAppInFront(true, becameActive: true)
    }

    /// `becameActive`: marked in front by `sceneBecameActive`, with no `willEnterForeground` before it (logged as such).
    private func setAppInFront(_ inFront: Bool, becameActive: Bool = false) {
        appInFront = inFront
        note("LK1 app \(inFront ? "front" : "background") state=\(state)\(becameActive ? " (became active)" : "")")
        // In front the rejection back-off ends (any peer passed over is readmitted and looked for again), then a pending
        // connect is re-issued at once (LINK.md 5.1 "Pending work"; B9, EV-B04-BG-2 F7); nothing without one.
        if inFront {
            driver?.resetRejectionBackoff("app in front")
            driver?.refreshPendingConnect()
            refreshRejectionNote()
        }
        // Diagnostic Pings only while in front (ADR-0009 decision 4); the link itself needs none.
        if inFront && state == LinkState.ready.rawValue && driver != nil {
            startPings()
        } else if !inFront {
            pingTask?.cancel()
            pingTask = nil
        }
        guard let channels else { return }
        channels.setForeground(inFront)
        note("LK1 L2CAP app \(inFront ? "in front: offers accepted" : "in the background: no channel opened or kept but a call's MEDIA")")
    }

    private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    /// After each driver status and each reset of the back-off by the app: what `rejectionNote` shows.
    private func refreshRejectionNote() {
        guard let d = driver, d.rejectedHandshakesInARow > 0 else {
            rejectionNote = nil
            return
        }
        var text = "\(d.rejectedHandshakesInARow) rejected handshake(s) in a row: the next connect starts later (rejection back-off)."
        let passed = d.peersExcludedAfterRejections
        if passed > 0 {
            let minutes = LinkPolicy.rejectionBackoffMaxMs / 60_000 // the window of LinkDriver's excludeLastPeer(forMs:)
            text += " \(passed) Bluetooth device(s) that kept rejecting are passed over for \(minutes) minutes after each rejection;"
            text += " the search goes on for the others. Tap Stop, then Start, or leave the app and open it again, to try"
            text += " them at once."
        }
        rejectionNote = text
    }

    func note(_ line: String) {
        logger.notice("\(line, privacy: .public)")
        #if DEBUG
        SyntheticRunRecorder.shared.tap(line) // BAT-1 test history: whitelisted lines become typed records
        #endif
        log.append(line)
        if log.count > 120 { log.removeFirst(log.count - 120) }
    }
}
