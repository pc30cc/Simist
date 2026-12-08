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
// banner leads back to the call. Its tap is a new presentation: the cover is keyed by an item whose identity each tap
// renews (`presentation`), so SwiftUI presents it now even though the request was already set. Setting the request
// false and then true again on the next main-actor turn was not enough: both writes can reach SwiftUI as one unchanged
// value, and nothing is presented (review R3-IOS-1, not seen on a device).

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
    /// Renewed by the return banner's tap: the identity of the cover's item, so each tap is a new presentation.
    @State private var presentation = 0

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
                        .font(.shell(.footnote, weight: .semibold))
                        .foregroundStyle(ShellTheme.callBannerText)
                        .frame(maxWidth: .infinity, minHeight: ShellMetrics.touchMin)
                        .background(ShellTheme.callBannerBackground)
                    }
                    .buttonStyle(.plain)
                }
            }
            .fullScreenCover(item: Binding(get: { phone.showCallScreen && live ? CallCover(id: presentation) : nil },
                                           set: { if $0 == nil { phone.showCallScreen = false } })) { _ in
                InCallView(phone: phone)
                    .onAppear { coverShown = true }
                    .onDisappear { coverShown = false }
            }
    }

    /// The banner's tap. A request made while a sheet was up is still set but was never presented: a new item identity
    /// makes it a new presentation, which SwiftUI presents now (review R3-IOS-1).
    private func returnToCall() {
        presentation += 1
        phone.showCallScreen = true
    }
}

/// One presentation of the call screen's cover (`LiveCallPresenter.presentation`).
private struct CallCover: Identifiable {
    let id: Int
}
