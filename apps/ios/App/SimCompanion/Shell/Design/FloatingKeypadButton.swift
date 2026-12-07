// The round keypad button at the trailing corner of Calls and Contacts (D17-UI-PLAN.md section 5): 64 pt, scaled with
// Dynamic Type; Liquid Glass (`.regular.interactive()` in a `GlassEffectContainer`) on iOS 26, a material circle before,
// solid under Reduce Transparency.

import SwiftUI
import SimCompanionShell

struct FloatingKeypadButton: View {
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .title) private var size = ShellTokens.Size.keypadButton

    var body: some View {
        let button = Button(action: action) {
            Image(systemName: "circle.grid.3x3.fill")
                .font(.title2.weight(.semibold))
                .foregroundStyle(ShellTheme.textPrimary)
                .frame(width: CGFloat(size), height: CGFloat(size))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(shell: .keypadOpen))

        if #available(iOS 26.0, *) {
            GlassEffectContainer {
                button.glassEffect(.regular.interactive(), in: .circle)
            }
        } else if reduceTransparency {
            button.background(ShellTheme.cardSolid, in: Circle())
        } else {
            button
                .background(.ultraThinMaterial, in: Circle())
                .overlay {
                    Circle().strokeBorder(ShellTheme.cardStroke(increasedContrast: false), lineWidth: 1)
                }
        }
    }
}
