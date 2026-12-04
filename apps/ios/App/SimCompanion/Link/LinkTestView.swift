import SwiftUI

/// Development-only BLE link test (companion side). States are text, never colour-only. The
/// notice says plainly that the link is unauthenticated and carries only synthetic test bytes.
struct LinkTestView: View {
    @State private var model = LinkTestModel()
    @State private var autoStarted = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("linktest.notice").font(.callout)
                }
                Section {
                    HStack {
                        Button("linktest.start") { model.start() }
                            .buttonStyle(.borderedProminent)
                        Button("linktest.stop") { model.stop() }
                            .buttonStyle(.bordered)
                    }
                }
                Section("linktest.section.status") {
                    LabeledContent("linktest.phase", value: model.phase)
                    if let d = model.detail { Text(verbatim: d).font(.caption) }
                    LabeledContent("linktest.unit", value: model.unitBytes > 0 ? "\(model.unitBytes)" : "–")
                    if let info = model.discoveryInfo {
                        Text(verbatim: info).font(.caption.monospaced())
                    }
                    if let s = model.summary {
                        Text(verbatim: s).font(.headline)
                    }
                }
                if !model.steps.isEmpty {
                    Section("linktest.section.steps") {
                        ForEach(model.steps) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: "#\(row.id) \(row.channel) \(row.sizes) B — \(row.outcome)")
                                    .font(.subheadline.weight(row.passed ? .regular : .bold))
                                Text(verbatim: String(format: "%.1f ms · %.2f KiB/s", row.millis, row.kibPerSecond))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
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
            .navigationTitle(Text("linktest.title"))
        }
        .onAppear {
            // Debug builds start the test once on first appearance, so one tap on the app icon runs it.
            if !autoStarted {
                autoStarted = true
                model.start()
            }
        }
    }
}
