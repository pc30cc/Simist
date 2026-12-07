// The short note a screen of the shell shows after an action (D17-UI-PLAN.md section 8; COPY-RULES.md sections 2 and
// 6): what came of a call, a text or a copy, in the shell's own words. Nothing pretends to work:
// - The sample phone says that nothing was sent, made or deleted (`ShellActionOutcome.sampleNothingDone`).
// - A live action handed to the Android phone's path says nothing of its own; when `PhoneCenter` refused it at once,
//   its issue is shown (`IssueKeys`), never the development table's English text. Progress and the outcome then show
//   where the action lives (the call screen, the message's delivery status).
// - An emergency number says to use this iPhone's own Phone app; that note stays even if iOS refuses the `tel:` URL.

import SimCompanionCommands

public struct ActionNotice: Equatable, Sendable {
    public let text: ShellKey
    public let tone: StatusTone
    /// SF Symbol name.
    public let symbol: String

    public init(text: ShellKey, tone: StatusTone, symbol: String) {
        self.text = text
        self.tone = tone
        self.symbol = symbol
    }

    /// "Copied" after an explicit copy (a number, a text, a link, a code).
    public static let copied = ActionNotice(text: .noticeCopied, tone: .success, symbol: "doc.on.doc")

    /// The note for [outcome]; [lastIssue]: the live phone's refusal right after the action (`ShellSource.lastIssue`).
    /// Nil when there is nothing to say.
    public static func of(_ outcome: ShellActionOutcome, lastIssue: CommandIssue?) -> ActionNotice? {
        switch outcome {
        case .handedOver:
            return lastIssue.map(issue)
        case .sampleNothingDone(let text):
            return ActionNotice(text: text, tone: .info, symbol: "theatermasks")
        case .useOwnPhoneApp(_, let message):
            return ActionNotice(text: message, tone: .warning, symbol: "phone.badge.waveform")
        case .unavailable(let reason):
            if let reason { return ActionNotice(text: reason, tone: .warning, symbol: "info.circle") }
            return lastIssue.map(issue)
        case .ignored:
            return nil
        }
    }

    /// A refusal or failure of the live phone, in the shell's words.
    public static func issue(_ issue: CommandIssue) -> ActionNotice {
        ActionNotice(text: IssueKeys.key(issue), tone: .danger, symbol: "exclamationmark.circle")
    }
}
