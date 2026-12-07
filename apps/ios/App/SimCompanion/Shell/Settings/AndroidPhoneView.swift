// "Your Android phone" (D17-UI-PLAN.md section 8, Settings; step U10): the Android phone card (`AndroidPhoneCard`, the
// one Ready shows: link pill, battery, SIM cards, the device details this version does not share), call audio on this
// iPhone as "Not yet" with its reason (you talk on the Android phone; G2-MEDIA is open, U10 review R4), then two
// actions:
// - "Pair with another phone" (live shell only) opens the shell's pair step in its sheet; while this iPhone holds a
//   pairing the step starts at "already paired", whose action forgets it first (the row's detail says so).
// - "Forget this phone" asks first (a destructive confirmation dialog: "Forget your Android phone?", what goes, Forget
//   or Keep), then runs the development path's own `LinkSessionModel.unpair()` through the source, which also deletes
//   what this iPhone copied and this app's notifications. While one of main's D22 switches is on, the message also says
//   that calls in the Phone app's Recents stay and that the list in the Contacts app goes (`CopiesOutsideApp`, review
//   HC2-3). The sample phone forgets nothing and says so at once, without that confirmation, which would promise a
//   deletion (`ShellMode.asksBeforeForgetOrDelete`, review R3-COPY-3).

import SimCompanionShell
import SwiftUI

struct AndroidPhoneView: View {
    let model: ShellModel
    @State private var forgetAsked = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                AndroidPhoneCard(source: model.source)
                if let callAudio = UnavailableRow(feature: .callAudioOnIPhone, context: model.source.featureContext) {
                    ShellCard {
                        callAudio
                    }
                }
                ShellCard {
                    if model.mode == .live {
                        SettingsRow(symbol: "qrcode.viewfinder", tile: ShellTokens.Tile.calls, title: .androidPairOther,
                                    detail: .androidPairOtherDetail) {
                            model.pairSheetShown = true
                        }
                    }
                    SettingsRow(symbol: "trash", tile: ShellTokens.Tile.alerts, title: .androidForget, detail: nil,
                                role: .destructive) {
                        if model.mode.asksBeforeForgetOrDelete {
                            forgetAsked = true
                        } else {
                            model.forgetPhone() // the sample phone: "nothing was deleted"
                        }
                    }
                }
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.top, ShellMetrics.grid * 2)
            .padding(.bottom, ShellMetrics.sectionGap)
        }
        .navigationTitle(Text(shell: SettingsPage.androidPhone.title))
        .confirmationDialog(Text(shell: .forgetTitle), isPresented: $forgetAsked, titleVisibility: .visible) {
            Button(role: .destructive) {
                model.forgetPhone()
            } label: {
                Text(shell: .forgetConfirm)
            }
            Button(role: .cancel) {
            } label: {
                Text(shell: .forgetKeep)
            }
        } message: {
            Text(shell: model.source.copiesOutsideApp.forgetMessage)
        }
    }
}
