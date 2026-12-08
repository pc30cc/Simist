// Buttons of the product shell (D17-UI-PLAN.md section 5): capsules at least 52 pt high. The primary button is a
// gradient with a white label and a soft glow (flat and without glow when disabled); the secondary button is Liquid
// Glass on iOS 26 (navigation layer and secondary actions only) and a bordered system button before.

import SwiftUI
import SimCompanionShell

struct PrimaryGradientButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.shell(.headline))
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? ShellTheme.buttonLabel : ShellTheme.buttonDisabledLabel)
            .padding(.horizontal, ShellMetrics.grid * 6)
            .padding(.vertical, ShellMetrics.grid * 3)
            .frame(maxWidth: .infinity, minHeight: ShellMetrics.buttonMinHeight)
            .background {
                if isEnabled {
                    Capsule()
                        .fill(LinearGradient(colors: [ShellTheme.buttonStart, ShellTheme.buttonEnd],
                                             startPoint: .leading, endPoint: .trailing))
                        .shadow(color: ShellTheme.buttonGlow, radius: CGFloat(ShellTokens.Button.glowRadius),
                                x: 0, y: CGFloat(ShellTokens.Button.glowY))
                } else {
                    Capsule().fill(ShellTheme.buttonDisabled)
                }
            }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// The one main action of a screen.
struct PrimaryGradientButton: View {
    let title: ShellKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(shell: title)
        }
        .buttonStyle(PrimaryGradientButtonStyle())
    }
}

/// A second action next to the primary one.
struct SecondaryButton: View {
    let title: ShellKey
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        let button = Button(role: role, action: action) {
            Text(shell: title)
                .font(.shell(.headline))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: ShellMetrics.touchMin)
        }
        if #available(iOS 26.0, *) {
            button
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
        } else {
            button
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(ShellTheme.accent)
        }
    }
}
