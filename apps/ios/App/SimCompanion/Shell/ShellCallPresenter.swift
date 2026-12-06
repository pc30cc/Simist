// The shell's own call presenter (D17-UI-PLAN.md sections 2, 4 rule 6 and 5): the unchanged `InCallView(phone:)` in a
// full-screen cover while a call is shown, and a return-to-call banner (#15803D, white text, 5.0:1, the shell's own
// words) while the call screen is hidden. Mounted once on the live shell's root and bound to the live `PhoneCenter`
// only; the sample phone mounts none and gives way to a live call first (`LiveCallRule`, ShellRootView.swift), so the
// call screen and its return banner never sit under the sample banner. The development `CallScreenPresenter` (white on
// system green, below 4.5:1, in a protected file) is never mounted on the product root: the root is replaced, not
// overlaid, so each surface has at most one presenter. In a release build there is no live phone and the presenter
// does nothing.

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

    func body(content: Content) -> some View {
        let _ = phone.version
        let live = phone.screenCall != nil || phone.dialingNumber != nil
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if live && !phone.showCallScreen {
                    Button {
                        phone.showCallScreen = true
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
            }
    }
}
