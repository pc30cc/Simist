import SimCompanionProtocol
import SwiftUI

/// Development-only LK1 session (companion side). States are text, never colour-only; the notice
/// says plainly that the session is not authenticated.
struct LinkSessionView: View {
    @State private var model = LinkSessionModel()
    @State private var autoStarted = false

    /// `xcrun devicectl device process launch … -sc_link_mode session` opens the app in this mode.
    static var launchedForSession: Bool { UserDefaults.standard.string(forKey: "sc_link_mode") == "session" }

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
        .onAppear {
            if !autoStarted && Self.launchedForSession {
                autoStarted = true
                model.start()
            }
        }
    }
}
