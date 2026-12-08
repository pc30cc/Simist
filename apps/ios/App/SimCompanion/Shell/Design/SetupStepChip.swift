// "Setup 1 of 2" above a setup step (D17-UI-PLAN.md section 5), read as a value. Liquid Glass on iOS 26 (it sits on
// the navigation layer); a material capsule before, solid under Reduce Transparency.

import SwiftUI
import SimCompanionShell

struct SetupStepChip: View {
    let step: Int
    let total: Int
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let text = ShellKey.setupChip.localizedFormat(step, total)
        let chip = Text(verbatim: text)
            .font(.shell(.footnote, weight: .semibold))
            .foregroundStyle(ShellTheme.textSecondary)
            .padding(.horizontal, ShellMetrics.grid * 3)
            .padding(.vertical, ShellMetrics.grid * 1.5)
        Group {
            if #available(iOS 26.0, *) {
                chip.glassEffect(.regular, in: .capsule)
            } else if reduceTransparency {
                chip.background(ShellTheme.cardSolid, in: Capsule())
            } else {
                chip.background(.ultraThinMaterial, in: Capsule())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(Text(verbatim: text))
    }
}
