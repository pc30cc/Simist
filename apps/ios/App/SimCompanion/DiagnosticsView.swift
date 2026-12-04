import os
import SimCompanionCore
import SwiftUI

/// Diagnostics-only home. States are text (never colour-only). Finding keys are stable,
/// untranslated diagnostics identifiers that contain no personal data.
struct DiagnosticsView: View {
    /// Re-read whenever the screen appears, on pull-to-refresh and when the app becomes active:
    /// the TabView builds this view at launch, and a value read only then goes stale once the
    /// user answers the Bluetooth alert or changes the setting (TEST_RESULTS #67).
    @State private var facts = PlatformFactsProvider.collect()
    @Environment(\.scenePhase) private var scenePhase

    private var assessments: [CapabilityAssessment] { IOSCapabilityEvaluator.evaluate(facts) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("diagnostics.notice")
                        .font(.callout)
                }
                Section("diagnostics.section.capabilities") {
                    ForEach(assessments, id: \.id) { a in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(verbatim: a.id.wireName.lowercased())
                                Spacer()
                                Text(LocalizedStringKey("state.\(a.state.rawValue)"))
                                    .font(.subheadline.weight(.semibold))
                            }
                            if !a.findings.isEmpty {
                                Text(verbatim: a.findings.joined(separator: "\n"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if !a.sourceIds.isEmpty {
                                Text(verbatim: "S: " + a.sourceIds.joined(separator: ", "))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                Section("diagnostics.section.platform") {
                    LabeledContent("iOS", value: "\(facts.osMajor).\(facts.osMinor)")
                    LabeledContent("bluetooth.authorization", value: facts.bluetoothAuthorization.rawValue)
                    LabeledContent("bluetooth.power", value: facts.bluetoothPowerState.rawValue)
                    LabeledContent("simulator", value: facts.isSimulator ? "yes" : "no")
                }
            }
            .navigationTitle(Text("diagnostics.title"))
            .refreshable { refresh(trigger: "refresh") }
            .onAppear { refresh(trigger: "appear") }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refresh(trigger: "active") }
            }
        }
    }

    private func refresh(trigger: String) {
        let current = PlatformFactsProvider.collect()
        facts = current
        logRows(current, trigger: trigger)
    }

    /// Writes the rows to the device log with a stable `DIAG1` prefix, so DIAG-001 can be recorded
    /// from the Mac when the screen cannot be captured. Values are OS/Bluetooth states and
    /// capability keys only: no personal data.
    private func logRows(_ facts: IOSPlatformFacts, trigger: String) {
        let log = Logger(subsystem: "com.example.simcompanion.companion", category: "diagnostics")
        let assessments = IOSCapabilityEvaluator.evaluate(facts)
        log.notice("DIAG1 facts ios=\(facts.osMajor, privacy: .public).\(facts.osMinor, privacy: .public) bt_auth=\(facts.bluetoothAuthorization.rawValue, privacy: .public) bt_power=\(facts.bluetoothPowerState.rawValue, privacy: .public) simulator=\(facts.isSimulator, privacy: .public) trigger=\(trigger, privacy: .public)")
        for a in assessments {
            log.notice("DIAG1 row \(a.id.wireName, privacy: .public) \(a.state.rawValue, privacy: .public) findings=\(a.findings.joined(separator: ","), privacy: .public)")
        }
        log.notice("DIAG1 rows=\(assessments.count, privacy: .public)")
    }
}
