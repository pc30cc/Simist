// The live shell's setup (D17-UI-PLAN.md section 8): Welcome, "Setup 1 of 2: Pair" (with Back), "Setup 2 of 2: What
// your Android phone shares", Ready, then the tabs. The steps follow `SetupFlow` (U2), held by `ShellModel`: taps go
// to `SetupFlow.handle`, pairing changes to `SetupFlow.pairingChanged` (the pair step moves on once PAIRED; a pairing
// lost during step 2 or Ready goes back to the pair step). "Pair again" in step 2 and Ready (the Android phone unpaired
// this iPhone) goes back to setup's own pair step too, never to a pair sheet over setup (U8 review R4). "Try the sample
// phone" opens the sample phone; its Exit comes back to a new live shell, which starts at Welcome again while there is
// no pairing. In debug builds the toolbar keeps the way back to the development screens, as Settings does once setup
// is over.

import SimCompanionShell
import SwiftUI

struct SetupFlowView: View {
    let model: ShellModel
    let step: SetupStep
    let switchMode: (ShellMode) -> Void
    let leave: () -> Void

    var body: some View {
        let handlers = LinkStatusHandlers(pair: { model.handle(.pairTapped) }, leave: leave)
        NavigationStack {
            Group {
                switch step {
                case .welcome:
                    WelcomeView(setUp: { model.handle(.setUp) }, trySample: {
                        model.handle(.trySample)
                        switchMode(.sample)
                    })
                case .pair:
                    PairStepView(model: model, showsChip: true)
                case .share:
                    ShareStepView(model: model, handlers: handlers) { model.handle(.continueTapped) }
                case .ready:
                    ReadyView(model: model, handlers: handlers, start: { model.handle(.start) }, takeTour: {
                        model.handle(.start)
                        model.startTour()
                    })
                case .finished, .samplePhone:
                    ShellBackground()
                }
            }
            .navigationBarBackButtonHidden(true)
            .toolbar {
                if step == .pair {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            model.handle(.back)
                        } label: {
                            Label {
                                Text(shell: .actionBack)
                            } icon: {
                                Image(systemName: "chevron.backward")
                            }
                            .labelStyle(.titleAndIcon)
                        }
                    }
                }
                #if DEBUG
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: leave) {
                        Text(shell: .developerScreens)
                    }
                }
                #endif
            }
            .modifier(ShellNavigationChrome())
        }
        // Each step is a new screen: its own scroll position and state.
        .id(step)
    }
}
