// "Setup 1 of 2: Pair" (D17-UI-PLAN.md section 8), also opened from the link banner's "Pair now" and "Pair again" in a
// sheet once setup is over (in setup, "Pair again" goes back to this step: `SetupEvent.pairTapped`). Two numbered steps:
// open the pairing code on the Android phone (its own labels, "New design (preview)", "Set up this phone" and "Pair an
// iPhone", in the iPhone's language), then scan it. Then one of:
// - "Scan the code" (`PairStepState.scan`);
// - the seconds left and Cancel while the scanned code is confirmed (`PairingProgressView`);
// - one localized reason and one action when it stopped: scan a new code (expired, not accepted), pair again (the
//   saved pairing can't be used), or forget the pairing first (already paired), which asks before it forgets.
// "Pairing help" has the tips. No log sharing and no code comparison (D16/D19).
//
// Pairing is the development path's own (`LinkSessionModel.pair(with:)`, `cancelPairing()`, `unpair()`), so the LK1
// pairing transitions it logs are the same. What the step shows comes from `PairStepScans.stepState` over
// `SetupFlow.pairStep` (SimCompanionShell, host-tested): the pairing state, the deadline, and what this step has seen
// (U8 review R1, R3): whether `CompanionPairing.lastProblem` was set by a scan made in this step (never its English text
// and never a problem left from before); whether the step opened while this iPhone still held a pairing (the Android
// phone unpaired it: "Pair again"), which starts at "already paired", whose action forgets it first; and whether the
// step's own Forget made the pairing REVOKED, which is a new attempt ("Scan the code"), not a failure.
// The scanned text is handed on, never shown or logged.

import SimCompanionProtocol
import SimCompanionShell
import SwiftUI

struct PairStepView: View {
    let model: ShellModel
    /// Setup step 1 shows its chip ("Setup 1 of 2"); the sheet from the banner does not.
    let showsChip: Bool
    /// What this step has seen: its own scans, whether it opened while paired, its own Forget.
    @State private var scans: PairStepScans
    @State private var scannerShown = false
    @State private var forgetAsked = false

    init(model: ShellModel, showsChip: Bool) {
        self.model = model
        self.showsChip = showsChip
        _scans = State(initialValue: PairStepScans(opening: model.pairingState ?? .unpaired))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShellMetrics.cardGap) {
                if showsChip, let chip = SetupStep.pair.chip {
                    SetupStepChip(step: chip.index, total: chip.of)
                }
                // Pairing needs Bluetooth: the one link status the pair step shows.
                if let status = model.status, status == .bluetoothNotAllowed {
                    RecoveryView(status: status, handlers: LinkStatusHandlers(pair: {}, leave: {}))
                }
                PairInstructions()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    content(stepState(now: context.date))
                }
                PairingHelp()
            }
            .padding(.horizontal, ShellMetrics.screenMargin)
            .padding(.top, ShellMetrics.grid * 2)
            .padding(.bottom, ShellMetrics.sectionGap)
        }
        .shellScreenBackground()
        .navigationTitle(Text(shell: .pairTitle))
        .onChange(of: model.pairingState) { _, state in
            if let state { scans.pairingChanged(state) }
        }
        .sheet(isPresented: $scannerShown) {
            ShellScannerSheet { text in
                scans.scanned()
                model.pairing?.pair(with: text)
                scannerShown = false
            }
        }
        .confirmationDialog(Text(shell: .forgetTitle), isPresented: $forgetAsked, titleVisibility: .visible) {
            Button(role: .destructive) {
                _ = model.source.perform(.forgetPhone)
                // A new attempt starts here ("Scan the code"): the REVOKED this makes is not a failure, and the problem
                // of a scan made while paired is not the new attempt's.
                scans.forgotten()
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

    /// What the step shows at [now].
    private func stepState(now: Date) -> PairStepState {
        guard let pairing = model.pairing else { return .scan }
        return scans.stepState(pairing.pairingState, lastProblemSet: pairing.pairingProblemSet,
                               deadline: pairing.pairingDeadline?.timeIntervalSince1970,
                               now: now.timeIntervalSince1970)
    }

    @ViewBuilder private func content(_ state: PairStepState) -> some View {
        switch state {
        case .scan:
            PrimaryGradientButton(title: .actionScan) { scannerShown = true }
                .padding(.vertical, ShellMetrics.grid * 2)
        case .waiting(let secondsLeft):
            PairingProgressView(secondsLeft: secondsLeft) { model.pairing?.cancelPairing() }
        case .failed(let problem):
            PairingProblemCard(problem: problem) {
                switch problem.action {
                case .scanNewCode, .pairAgain: scannerShown = true
                case .forgetPairing: forgetAsked = true
                }
            }
        case .paired:
            // Done: setup moves to step 2 and the banner's sheet closes (`ShellModel.pairingChanged`); the success
            // haptic plays in `ShellContent`, which stays while this step goes.
            PairingProgressView(secondsLeft: nil, cancel: nil)
        }
    }
}

/// The two numbered steps.
private struct PairInstructions: View {
    var body: some View {
        ShellCard {
            PairInstruction(symbol: "1.circle.fill", text: .pairStepOpen)
            PairInstruction(symbol: "2.circle.fill", text: .pairStepScan)
        }
    }
}

private struct PairInstruction: View {
    let symbol: String
    let text: ShellKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 3) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(ShellTheme.accent)
                .accessibilityHidden(true)
            Text(shell: text)
                .font(.shell(.body))
                .foregroundStyle(ShellTheme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Why pairing stopped, and the one thing to do.
private struct PairingProblemCard: View {
    let problem: PairingProblem
    let act: () -> Void

    var body: some View {
        ShellCard {
            Label {
                Text(shell: problem.reason)
                    .foregroundStyle(ShellTheme.textPrimary)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(ShellTheme.tone(.warning))
            }
            .font(.shell(.body))
            PrimaryGradientButton(title: problem.action.label, action: act)
        }
    }
}

/// "Pairing help": the tips, folded.
private struct PairingHelp: View {
    @State private var expanded = false

    var body: some View {
        ShellCard {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: ShellMetrics.grid * 2) {
                    ForEach([ShellKey.pairHelpCodeTime, .pairHelpFrame, .pairHelpOneIPhone, .pairHelpNearby], id: \.self) { tip in
                        Label {
                            Text(shell: tip)
                        } icon: {
                            Image(systemName: "lightbulb")
                        }
                        .font(.shell(.subheadline))
                        .foregroundStyle(ShellTheme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, ShellMetrics.grid * 2)
            } label: {
                Text(shell: .pairHelpTitle)
                    .font(.shellRow)
                    .foregroundStyle(ShellTheme.textPrimary)
            }
            .tint(ShellTheme.accent)
        }
    }
}
