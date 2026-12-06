// The shell's screen background (D17-UI-PLAN.md section 5): a vertical gradient with a soft glow at the top; the flat
// colour under Reduce Transparency or Increase Contrast.

import SwiftUI
import SimCompanionShell

struct ShellBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if reduceTransparency || contrast == .increased {
            ShellTheme.backgroundFlat.ignoresSafeArea()
        } else {
            LinearGradient(stops: [
                Gradient.Stop(color: ShellTheme.backgroundTop, location: 0),
                Gradient.Stop(color: ShellTheme.backgroundMiddle, location: CGFloat(ShellTokens.Background.middleStop)),
                Gradient.Stop(color: ShellTheme.backgroundBottom, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .overlay(alignment: .top) {
                RadialGradient(colors: [ShellTheme.glow, Color.clear], center: .top, startRadius: 0, endRadius: 360)
                    .frame(height: 360)
            }
            .ignoresSafeArea()
        }
    }
}

extension View {
    /// The shell background behind a screen's content.
    func shellScreenBackground() -> some View {
        background { ShellBackground() }
    }
}
