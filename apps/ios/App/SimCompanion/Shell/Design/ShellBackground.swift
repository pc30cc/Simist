// The shell's screen background: the iPhone's grouped background (light grey in light, black in dark; owner decision
// D36), behind the cards and inset-grouped lists of Settings, setup and the detail screens. Plain lists (Recents,
// Contacts, Messages) draw the system background themselves. Before D36 this was the dark "Nightglass" gradient.

import SwiftUI
import SimCompanionShell

struct ShellBackground: View {
    var body: some View {
        ShellTheme.groupedBackground.ignoresSafeArea()
    }
}

extension View {
    /// The shell background behind a screen's content.
    func shellScreenBackground() -> some View {
        background { ShellBackground() }
    }

    /// The system background (white in light, black in dark) behind a screen that is not made of cards: a
    /// conversation.
    func shellPlainBackground() -> some View {
        background { ShellTheme.plainBackground.ignoresSafeArea() }
    }
}
