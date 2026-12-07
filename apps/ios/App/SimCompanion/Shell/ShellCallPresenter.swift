// The shell's own call presenter (D17-UI-PLAN.md sections 2, 4 rule 6 and 5): the unchanged `InCallView(phone:)` in a
// full-screen cover while a call is shown, and a return-to-call banner (#15803D, white text, 5.0:1, the shell's own
// words) while the call screen is hidden. Mounted once on the live shell's root and bound to the live `PhoneCenter`
// only; the sample phone mounts none and gives way to a live call first (`LiveCallRule`, ShellRootView.swift), so the
// call screen and its return banner never sit under the sample banner. The development `CallScreenPresenter` (white on
// system green, below 4.5:1, in a protected file) is never mounted on the product root: the root is replaced, not
// overlaid, so each surface has at most one presenter. In a release build there is no live phone and the presenter
// does nothing.
//
// The call screen can be asked for while a shell sheet is up (a CallKit answer, a call notification's tap: both set
// `PhoneCenter.showCallScreen`). SwiftUI does not present a full-screen cover over a sheet, and does not try again when
// the sheet goes (review R2-IOS-4, not seen on a device). So the return banner follows whether the cover is actually
// on screen (`coverShown`, from the cover's own appear and disappear), not the request: once the sheet has gone the
// banner leads back to the call, and its tap asks for the cover afresh.

import SwiftUI
import SimCompanionShell

struct ShellCallPresenter: ViewModifier {
    let phone: PhoneCenter?

    @ViewBuilder func body(content: Content) -> some View {
        if let phone {
            content.modifier(LiveCallPresenter(phone: phone))
        } else {
            content
        }
    }
}

private struct LiveCallPresenter: ViewModifier {
    let phone: PhoneCenter
    /// The cover with the call screen is on screen (not only asked for).
    @State private var coverShown = false

    func body(content: Content) -> some View {
        let _ = phone.version
        let live = phone.screenCall != nil || phone.dialingNumber != nil
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if live && !coverShown {
                    Button {
                        returnToCall()
                    } label: {
                        Label {
                            Text(shell: .callReturn)
                        } icon: {
                            Image(systemName: "phone.fill")
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(ShellTheme.callBannerText)
                        .frame(maxWidth: .infinity, minHeight: ShellMetrics.touchMin)
                        .background(ShellTheme.callBannerBackground)
                    }
                    .buttonStyle(.plain)
                }
            }
            .fullScreenCover(isPresented: Binding(get: { phone.showCallScreen && live },
                                                  set: { phone.showCallScreen = $0 })) {
                InCallView(phone: phone)
                    .onAppear { coverShown = true }
                    .onDisappear { coverShown = false }
            }
    }

    /// The banner's tap. A request made while a sheet was up is still set but was never presented: it is asked for
    /// again on the next turn, so the cover's binding changes and SwiftUI presents it now.
    private func returnToCall() {
        guard phone.showCallScreen else {
            phone.showCallScreen = true
            return
        }
        phone.showCallScreen = false
        Task { @MainActor in phone.showCallScreen = true }
    }
}
