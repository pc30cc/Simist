import SimCompanionProtocol
import SwiftUI

/// Development-only LK1 session and pairing (companion side). States are text, never colour-only; the notice says
/// when the session is not authenticated.
struct LinkSessionView: View {
    @State private var model = LinkSessionModel()
    @State private var autoStarted = false
    @State private var scanning = false

    /// The debug mode a launch asked for (`xcrun devicectl device process launch … -sc_link_mode MODE`); nil when the
    /// person opened the app from the home screen.
    static var launchMode: String? { UserDefaults.standard.string(forKey: "sc_link_mode") }

    /// This tab opens first and the session starts by itself when the Mac asked for it (`-sc_link_mode session`) and
    /// also on a plain launch: a person who opens the app from the home screen (after a force quit or a restart of the
    /// iPhone) gets the LK1 session over their pairing, or the pairing screen. Until 2026-12-05 a plain launch of a debug
    /// build opened the LT1 tab and started its unauthenticated soak, which the paired gateway refused ("handshake
    /// failed: unknown mode"), so the app showed FAILED (lifecycle run 20261205-102753, step S5). The LT1 soak now runs
    /// only when asked (`-sc_link_mode lt1soak`).
    static var launchedForSession: Bool { launchMode == nil || launchMode == "session" }

    /// `-sc_link_mode lt1soak`: the unauthenticated LT1 soak of LinkTestView (B04 soak runs).
    static var launchedForLt1Soak: Bool { launchMode == "lt1soak" }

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
                               unpair: model.unpair)
                Section {
                    NavigationLink("calls.open") { PhoneView(phone: model.phone) }
                    NavigationLink("messages.open") { MessagesView(phone: model.phone) }
                    NavigationLink("commands.dev.open") { CommandDevView(model: model) }
                }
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
        .modifier(CallScreenPresenter(phone: model.phone)) // WS-I: the full-screen call view and its return banner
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

/// Pairing with the Android phone (ADR-0007 rev 2, development UI): scan its QR; the phones pair as soon as the secure
/// session has checked both keys (no code to compare); unpair.
private struct PairingSection: View {
    let pairing: CompanionPairing?
    let scan: () -> Void
    let cancel: () -> Void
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
