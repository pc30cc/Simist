// "Setup 1 of 2: Pair" (D17-UI-PLAN.md section 8), also opened from the link banner's "Pair now" and "Pair again" in a
// sheet. Two numbered steps: open the pairing code on the Android phone (its own labels, "New design (preview)" and
// "Pair an iPhone", in the iPhone's language), then scan it. Then one of:
// - "Scan the code" (`PairStepState.scan`);
// - the seconds left and Cancel while the scanned code is confirmed (`PairingProgressView`);
// - one localized reason and one action when it stopped: scan a new code (expired, not accepted), pair again (the
//   saved pairing can't be used), or forget the pairing first (already paired), which asks before it forgets.
// "Pairing help" has the tips. No log sharing and no code comparison (D16/D19).
//
// Pairing is the development path's own (`LinkSessionModel.pair(with:)`, `cancelPairing()`, `unpair()`), so the LK1
// pairing transitions it logs are the same. What the step shows comes from `SetupFlow.pairStep` (U2): the pairing state,
// the deadline, and whether `CompanionPairing.lastProblem` was set by a scan made in this step (`PairStepScans`), never
// its English text and never a problem left from before. A step opened while this iPhone still holds a pairing (the
// Android phone unpaired it: "Pair again" on the banner) starts at "already paired", whose action forgets it first.
// The scanned text is handed on, never shown or logged.

import SimCompanionProtocol
import SimCompanionShell
import SwiftUI

struct PairStepView: View {
    let model: ShellModel
    /// Setup step 1 shows its chip ("Setup 1 of 2"); the sheet from the banner does not.
    let showsChip: Bool
    @State private var scans = PairStepScans()
    @State private var scannerShown = false
    @State private var forgetAsked = false
    /// Whether this step has seen this iPhone without a pairing. A step that opens while paired shows "already
    /// paired"; a pairing that is made in it is the step's success.
    @State private var sawUnpaired: Bool

    init(model: ShellModel, showsChip: Bool) {
        self.model = model
        self.showsChip = showsChip
        _sawUnpaired = State(initialValue: model.pairingState != .paired)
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
            if state != .paired { sawUnpaired = true }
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
                // A new attempt starts here: the problem of the scan made while paired is not its own.
                scans = PairStepScans()
            } label: {
                Text(shell: .forgetConfirm)
            }
            Button(role: .cancel) {
            } label: {
                Text(shell: .forgetKeep)
            }
        } message: {
            Text(shell: .forgetMessage)
        }
    }

    /// What the step shows at [now].
    private func stepState(now: Date) -> PairStepState {
        guard let pairing = model.pairing else { return .scan }
        let state = pairing.pairingState
        let openedWhilePaired = state == .paired && !sawUnpaired
        let hasProblem = scans.hasProblem(lastProblemSet: pairing.pairingProblemSet) || openedWhilePaired
        return SetupFlow.pairStep(state, hasProblem: hasProblem,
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
            // Done: setup moves to step 2 and the banner's sheet closes (`ShellModel.pairingChanged`).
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
                .font(.body)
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
            .font(.body)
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
                        .font(.subheadline)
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
