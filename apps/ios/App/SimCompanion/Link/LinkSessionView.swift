import SimCompanionProtocol
import SwiftUI

/// Development-only LK1 session and pairing (companion side). States are text, never colour-only; the notice says
/// when the session is not authenticated. Observes the process's session (`CompanionLinkService`, ADR-0009 decision 2):
/// the view neither creates nor starts it; the service starts it at launch.
struct LinkSessionView: View {
    private var model: LinkSessionModel { CompanionLinkService.shared.session }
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

    /// The LT1 tab and its start buttons (an unauthenticated test path) exist only when a launch asks for them:
    /// `-sc_link_mode lt1soak` or `-sc_lab_tools YES` (ADR-0009 decision 10). A plain launch shows none.
    static var labToolsEnabled: Bool { launchedForLt1Soak || UserDefaults.standard.bool(forKey: "sc_lab_tools") }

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
                PairingSection(pairing: model.pairing, notAnswered: model.notAnsweredHint,
                               revokedByGateway: model.revokedByGateway, scan: { scanning = true },
                               cancel: model.cancelPairing, unpair: model.unpair)
                #if DEBUG
                Section {
                    // ADR-0009 decision 8: asked only here, by the person, never at launch.
                    Button { model.syntheticNotifier.requestAuthorization() } label: {
                        Text(verbatim: "Allow test-event notifications (debug)")
                    }
                }
                #endif
                Section {
                    NavigationLink("calls.open") { PhoneView(phone: model.phone) }
                    NavigationLink("messages.open") { MessagesView(phone: model.phone) }
                    NavigationLink("commands.dev.open") { CommandDevView(model: model) }
                }
                Section("linktest.section.status") {
                    LabeledContent("linktest.phase", value: model.state)
                    if let note = model.rejectionNote {
                        Text(verbatim: note).font(.callout) // the rejection back-off, any peer passed over (LINK.md 5.1)
                    }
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
    }
}

/// Pairing with the Android phone (ADR-0007 rev 2, development UI): scan its QR; the phones pair as soon as the secure
/// session has checked both keys (no code to compare); unpair, after a confirmation (`UnpairButton`). While PAIRED, the
/// not-answered hint (LINK.md 5.1 "Unanswered handshakes and the not-answered hint"; ADR-0005 amendment 2026-12-06,
/// decision 3, PROPOSED, wording awaiting the owner) is a footnote above Unpair: text only, with no action of its own;
/// the state still reads "Paired" and Unpair keeps its confirmation. After the Android phone unpaired and said so with
/// an authenticated Revoke (ADR-0007 decision 10 amendment, PROPOSED, wording awaiting the owner), "Unpaired" carries a
/// footnote saying so, above the usual Scan. No button deletes the Android phone's data here: that waits for the
/// owner's decision on it (DECISIONS D20 question 3).
private struct PairingSection: View {
    let pairing: CompanionPairing?
    let notAnswered: UnansweredHint.Shown?
    let revokedByGateway: Bool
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
                if let hint = notAnswered {
                    NotAnsweredFootnote(hint: hint)
                }
                UnpairButton(unpair: unpair)
            default:
                if state == .revoked && revokedByGateway {
                    Text("pairing.revoked_by_gateway").font(.footnote)
                }
                Button("pairing.scan", action: scan)
            }
            if let problem = pairing?.lastProblem {
                Text(verbatim: problem).font(.footnote)
            }
        }
    }
}

/// The not-answered footnote's text. Its "since" is a clock time on the day the app first saw an unanswered handshake
/// and carries the date too on any later day (`UnansweredHint.Shown.sinceNeedsDate`): only an authenticated READY or a
/// new driver resets it and the stored pairing's session never gives up, so it can be days old, and a bare time would
/// read as today. Re-read every minute, so the date appears at midnight while the screen is open.
private struct NotAnsweredFootnote: View {
    let hint: UnansweredHint.Shown

    var body: some View {
        TimelineView(.everyMinute) { context in
            let withDate = hint.sinceNeedsDate(now: context.date, calendar: .current)
            Text("pairing.not_answered \(hint.count) \(hint.since.formatted(date: withDate ? .abbreviated : .omitted, time: .shortened))")
                .font(.footnote)
        }
    }
}

/// Unpair asks first: the button sits right below Start/Stop, which test runs ask the owner to tap, and a mis-tap would
/// lose the pairing (the Android phone stays PAIRED and refuses to start a new pairing, so it must be unpaired too and
/// then show a new QR for this iPhone to scan). Only the dialog's destructive button unpairs; Keep pairing, or closing
/// the dialog, changes nothing. The flag lives in this view, so it goes when the pairing leaves PAIRED. The debug
/// launch argument `-sc_pairing_unpair` (LinkSessionModel) does not come here.
private struct UnpairButton: View {
    let unpair: () -> Void
    @State private var confirming = false

    var body: some View {
        Button("pairing.unpair", role: .destructive) { confirming = true }
            .confirmationDialog("pairing.unpair.title", isPresented: $confirming, titleVisibility: .visible) {
                Button("pairing.unpair.confirm", role: .destructive, action: unpair)
                Button("pairing.unpair.keep", role: .cancel) {}
            } message: {
                Text("pairing.unpair.body")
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
