import os
import SimCompanionCore
import SwiftUI

/// Diagnostics-only home. States are text (never colour-only). Finding keys are stable,
/// untranslated diagnostics identifiers that contain no personal data.
struct DiagnosticsView: View {
    @State private var facts = PlatformFactsProvider.collect()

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
            .refreshable { facts = PlatformFactsProvider.collect() }
            .onAppear { logRows() }
        }
    }

    /// Writes the rows to the device log with a stable `DIAG1` prefix, so DIAG-001 can be recorded
    /// from the Mac when the screen cannot be captured. Values are OS/Bluetooth states and
    /// capability keys only: no personal data.
    private func logRows() {
        let log = Logger(subsystem: "com.example.simcompanion.companion", category: "diagnostics")
        log.notice("DIAG1 facts ios=\(facts.osMajor, privacy: .public).\(facts.osMinor, privacy: .public) bt_auth=\(facts.bluetoothAuthorization.rawValue, privacy: .public) bt_power=\(facts.bluetoothPowerState.rawValue, privacy: .public) simulator=\(facts.isSimulator, privacy: .public)")
        for a in assessments {
            log.notice("DIAG1 row \(a.id.wireName, privacy: .public) \(a.state.rawValue, privacy: .public) findings=\(a.findings.joined(separator: ","), privacy: .public)")
        }
        log.notice("DIAG1 rows=\(assessments.count, privacy: .public)")
    }
}
