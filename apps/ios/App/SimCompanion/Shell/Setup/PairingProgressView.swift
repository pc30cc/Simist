// The pair step while a scanned code is being confirmed (D17-UI-PLAN.md section 8, "Setup 1 of 2: Pair"): "Pairing
// with your Android phone", the seconds left of the code's two minutes (`CompanionPairing.deadline`, counted down by the
// pair step's timeline), a note to keep the phones close, and Cancel (`LinkSessionModel.cancelPairing()`). No code to
// compare (D16/D19): the pairing is committed at key confirmation.

import SimCompanionShell
import SwiftUI

struct PairingProgressView: View {
    /// Seconds left of the code; nil when unknown (no deadline).
    let secondsLeft: Int?
    /// Cancels the attempt; nil once there is nothing to cancel (the pairing is done).
    let cancel: (() -> Void)?

    var body: some View {
        ShellCard {
            HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 3) {
                ProgressView()
                    .tint(ShellTheme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: ShellMetrics.grid * 1.5) {
                    Text(shell: .recoveryPairing)
                        .font(.shellRow)
                        .foregroundStyle(ShellTheme.textPrimary)
                    if let secondsLeft {
                        Text(verbatim: ShellKey.pairSecondsLeft.localizedFormat(secondsLeft))
                            .font(.shell(.subheadline).monospacedDigit())
                            .foregroundStyle(ShellTheme.textSecondary)
                    }
                    Text(shell: .pairWaitingDetail)
                        .font(.shell(.subheadline))
                        .foregroundStyle(ShellTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            if let cancel {
                SecondaryButton(title: .actionCancel, role: .cancel, action: cancel)
            }
        }
    }
}
