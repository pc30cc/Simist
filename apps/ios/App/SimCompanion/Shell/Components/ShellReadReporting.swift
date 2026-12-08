// NF-3 in the product shell (owner decision D38; `ShellReadScreens` decides, in SimCompanionShell, tested on Linux):
// the shell's thread and Recents views tell what they show while they are on display, and the shell's own sheets and
// overlays tell that they cover them. The live phone's read state follows (`LiveShellSource` → `PhoneCenter`, with the
// development views' counts); the sample phone's made-up store follows by the same rule, in memory only
// (`DemoShellSource`).
//
// SwiftUI may tell a view's appearance again without its disappearance, and tells a change of a value also to a view
// in a tab that is not selected: the views pass their own token, and `ShellReadScreens` tells each appearance once and
// a change only for a view on display.

import SimCompanionPhone
import SimCompanionShell
import SwiftUI

/// A thread or a Recents list of the shell on display.
private struct ShellReadScreenReport: ViewModifier {
    let screen: ReadScreen
    let screens: ShellReadScreens
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { screens.show(screen, by: token) }
            .onDisappear { screens.hide(token) }
            .onChange(of: screen) { _, now in screens.update(now, by: token) }
    }
}

/// A sheet or overlay of the shell over its screens.
private struct ShellReadCoverReport: ViewModifier {
    let screens: ShellReadScreens
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { screens.coverShown(token) }
            .onDisappear { screens.coverHidden(token) }
    }
}

extension View {
    /// NF-3: this view shows [screen] (a conversation's thread, or the list of missed calls Recents shows) while it is
    /// on display.
    func shellReadScreen(_ screen: ReadScreen, in screens: ShellReadScreens) -> some View {
        modifier(ShellReadScreenReport(screen: screen, screens: screens))
    }

    /// NF-3: this sheet or overlay covers the shell's screens while it is on display.
    func shellReadCover(_ screens: ShellReadScreens) -> some View {
        modifier(ShellReadCoverReport(screens: screens))
    }
}
