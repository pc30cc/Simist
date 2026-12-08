// The recovery view (D17-UI-PLAN.md section 8, "Link banner and recovery"; COPY-RULES.md sections 4 and 7): one link
// status at a time with its symbol, word, one sentence, the checklist "Can't reach your Android phone" shows, and at most
// one action. Shown in full in the link banner's details sheet, and inline in setup (the pair step shows only
// "Bluetooth isn't allowed"; the share step and Ready show any status that is not "Linked").
//
// The one action comes from `CompanionStatus` itself: "Open Settings" (Bluetooth not allowed), "Pair now" or "Pair
// again" (the shell's own pair step, U8). The shell has no Start of its own yet, so a link stopped on this iPhone says
// that the development screens start it and offers "Development screens" (debug builds only, like every entry to the
// shell; U7 review R5). Nothing else: a state with nothing to do on this iPhone has no button.

import SimCompanionShell
import SwiftUI
import UIKit

/// The one action a link status offers in the shell.
enum LinkStatusAction: Equatable {
    /// This app's page in iOS Settings.
    case openSettings
    /// The pair step, as "Pair now" or "Pair again".
    case pair(RecoveryAction)
    /// The development screens, which start a stopped link (debug builds only).
    case developmentScreens

    static func of(_ status: CompanionStatus) -> LinkStatusAction? {
        switch status.action {
        case .openSettings?: return .openSettings
        case .pairNow?: return .pair(.pairNow)
        case .pairAgain?: return .pair(.pairAgain)
        case nil: break
        }
        #if DEBUG
        if status.developmentScreensNote != nil { return .developmentScreens }
        #endif
        return nil
    }

    var label: ShellKey {
        switch self {
        case .openSettings: return RecoveryAction.openSettings.label
        case .pair(let action): return action.label
        case .developmentScreens: return .developerScreens
        }
    }

    /// The note shown above the action, if any: where the link is started for now.
    func note(_ status: CompanionStatus) -> ShellKey? {
        self == .developmentScreens ? status.developmentScreensNote : nil
    }
}

/// What the actions do where the status is shown.
struct LinkStatusHandlers {
    /// Opens the pair step.
    let pair: () -> Void
    /// Leaves the shell for the development screens.
    let leave: () -> Void
}

extension LinkStatusAction {
    /// Runs the action; "Open Settings" goes through [openURL].
    @MainActor
    func run(_ handlers: LinkStatusHandlers, openURL: OpenURLAction) {
        switch self {
        case .openSettings:
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        case .pair:
            handlers.pair()
        case .developmentScreens:
            handlers.leave()
        }
    }
}

struct RecoveryView: View {
    let status: CompanionStatus
    let handlers: LinkStatusHandlers
    @Environment(\.openURL) private var openURL

    var body: some View {
        let action = LinkStatusAction.of(status)
        ShellCard {
            HStack(alignment: .firstTextBaseline, spacing: ShellMetrics.grid * 3) {
                Image(systemName: status.symbol)
                    .font(.headline)
                    .foregroundStyle(ShellTheme.tone(status.tone))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: ShellMetrics.grid * 1.5) {
                    Text(shell: status.word)
                        .font(.shellRow)
                        .foregroundStyle(ShellTheme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    if let detail = status.detail {
                        Text(shell: detail)
                            .font(.shell(.subheadline))
                            .foregroundStyle(ShellTheme.textSecondary)
                    }
                    ForEach(status.tips, id: \.self) { tip in
                        Label {
                            Text(shell: tip)
                        } icon: {
                            Image(systemName: "checkmark.circle")
                        }
                        .font(.shell(.subheadline))
                        .foregroundStyle(ShellTheme.textSecondary)
                    }
                    if let note = action?.note(status) {
                        Text(shell: note)
                            .font(.shell(.subheadline))
                            .foregroundStyle(ShellTheme.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let action {
                SecondaryButton(title: action.label) {
                    action.run(handlers, openURL: openURL)
                }
            }
        }
    }
}
