import SimCompanionProtocol
import SwiftUI

/// Development-only LK1 session and pairing (companion side). States are text, never colour-only; the notice says
/// when the session is not authenticated.
struct LinkSessionView: View {
    @State private var model = LinkSessionModel()
    @State private var autoStarted = false
    @State private var scanning = false

    /// `xcrun devicectl device process launch … -sc_link_mode session` opens the app in this mode.
    static var launchedForSession: Bool { UserDefaults.standard.string(forKey: "sc_link_mode") == "session" }

    /// Debug builds: `-sc_pairing_scan SCPB:…` (lk1-pairing-qa-run.sh) also starts the session.
    static var launchedForPairing: Bool {
        #if DEBUG
        UserDefaults.standard.string(forKey: "sc_pairing_scan") != nil
        #else
        false
        #endif
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("linksession.notice").font(.callout)
                }
                Section {
                    HStack {
                        Button("linktest.start") { model.start() }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.running)
                        Button("linktest.stop") { model.stop() }
                            .buttonStyle(.bordered)
                    }
                }
                PairingSection(pairing: model.pairing, scan: { scanning = true }, cancel: model.cancelPairing,
                               confirm: model.confirmPairingCode, reject: model.rejectPairingCode, unpair: model.unpair)
                Section("linktest.section.status") {
                    LabeledContent("linktest.phase", value: model.state)
                    LabeledContent("linksession.ready", value: "\(model.readySessions)")
                    LabeledContent("linksession.agreed", value: model.agreed ?? "–")
                    LabeledContent("linksession.pings", value: "\(model.pongs)/\(model.pingsSent)")
                    LabeledContent("linksession.rtt", value: model.lastRttMs.map { String(format: "%.1f ms", $0) } ?? "–")
                }
                if !model.peerCapabilities.isEmpty {
                    Section("linksession.section.peer") {
                        ForEach(model.peerCapabilities, id: \.id) { e in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(verbatim: CapabilityReports.idName(e.id).lowercased())
                                    Spacer()
                                    Text(LocalizedStringKey("state.\(e.state)")).font(.subheadline.weight(.semibold))
                                }
                                if !e.prerequisites.isEmpty {
                                    Text(verbatim: e.prerequisites.joined(separator: "\n"))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                Section("linktest.section.log") {
                    ForEach(Array(model.log.reversed().enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line).font(.caption2.monospaced())
                    }
                }
            }
            .navigationTitle(Text("linksession.title"))
        }
        .sheet(isPresented: $scanning) {
            PairingScannerView(onText: { text in
                scanning = false
                model.pair(with: text)
            }, onClose: { scanning = false })
        }
        .onAppear {
            if !autoStarted && (Self.launchedForSession || Self.launchedForPairing) {
                autoStarted = true
                model.start()
            }
        }
    }
}

/// Pairing with the Android phone (ADR-0007, development UI): scan its QR, compare the six-digit code, unpair.
private struct PairingSection: View {
    let pairing: CompanionPairing?
    let scan: () -> Void
    let cancel: () -> Void
    let confirm: () -> Void
    let reject: () -> Void
    let unpair: () -> Void

    var body: some View {
        let state = pairing?.state ?? .unpaired
        Section("pairing.section") {
            LabeledContent("pairing.state", value: String(localized: String.LocalizationValue("pairing.state.\(state.rawValue)")))
            switch state {
            case .pendingLocalConsent:
                Text("pairing.waiting")
                Countdown(deadline: pairing?.deadline)
                Button("pairing.cancel", action: cancel)
            case .verifyingPeer:
                let code = pairing?.code ?? ""
                Text(verbatim: code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code)
                    .font(.largeTitle.monospacedDigit().weight(.semibold))
                    .accessibilityLabel(Text(verbatim: code.map(String.init).joined(separator: " ")))
                Text("pairing.compare")
                Countdown(deadline: pairing?.deadline)
                HStack {
                    Button("pairing.match", action: confirm).buttonStyle(.borderedProminent)
                    Button("pairing.differ", action: reject).buttonStyle(.bordered)
                }
            case .paired:
                Button("pairing.unpair", role: .destructive, action: unpair)
            default:
                Button("pairing.scan", action: scan)
            }
            if let problem = pairing?.lastProblem {
                Text(verbatim: problem).font(.footnote)
            }
        }
    }
}

private struct Countdown: View {
    let deadline: Date?

    var body: some View {
        if let deadline {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, Int(deadline.timeIntervalSince(context.date).rounded(.down)))
                Text("pairing.seconds_left \(left)").font(.footnote)
            }
        }
    }
}
