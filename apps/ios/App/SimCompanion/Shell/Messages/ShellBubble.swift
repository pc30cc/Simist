// One message of a conversation (D17-UI-PLAN.md section 8, "Messages: thread and compose"; `ThreadPresenter` decides
// what is drawn). The text keeps its own direction (`ParsedMessage.rightToLeft`), whatever the app's language; links,
// numbers and codes inside right-to-left text keep their order in left-to-right isolates (`ParsedMessage.isolates`).
//
// - Own messages on the trailing side on the button gradient, received ones on the system grey (D36: as the iPhone's
//   Messages app, light or dark); the tail on the last of a run (`BubbleShape`, the development screen's outline).
// - The delivery status under an own message is a symbol and a word (`IssueKeys`), with its issue under it; an
//   unknown outcome is never drawn like "Sent".
// - A one-time code is copied only by an explicit tap: on the code itself, or "Copy code" in the menu, whose label and
//   spoken name carry no digits. Copies stay on this iPhone for two minutes (`LocalPasteboard`). VoiceOver reads the
//   code as a word, never its digits, and while it runs the code is no link (`SpokenText`, U9 review R2).
// - A number in the text is a link only while placing calls is offered, whoever sent the text (U9 review R5); a tap asks
//   first ("Call <number>"), and the call goes through `ShellModel.call`, which sends an emergency number to this
//   iPhone's own Phone app.
// - The text is parsed once, by `RichTextCache`, the app's one cache of parsed texts, which Unpair and a new pairing
//   clear (`PhoneCenter.clear`, PRIVACY_DATA_MAP C8); the shell keeps no copy of its own (`ShellRichText`, U9 review R1).
// - Web links and e-mail addresses open in the system's apps on a tap; postal addresses are plain text.

import SimCompanionPhone
import SimCompanionShell
import SwiftUI

struct ShellBubble: View {
    let entry: ThreadEntry
    /// Placing calls is offered now.
    let canCall: Bool
    let perform: (BubbleAction) -> Void
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var askedNumber: String?

    var body: some View {
        let item = entry.item
        let mine = item.isMine
        // `BubbleShape` is drawn in left-to-right coordinates; in a right-to-left layout the sides swap.
        let onRight = (direction == .leftToRight) == mine
        let parsed = RichTextCache.shared.entry(id: item.id, body: item.body, mine: mine).parsed
        let text = ShellRichText.render(parsed, mine: mine, canCall: canCall, codeAsLink: !voiceOver)
        let actions = BubbleAction.menu(parsed.entities, canCall: canCall)
        VStack(alignment: mine ? .trailing : .leading, spacing: ShellMetrics.grid) {
            HStack(spacing: 0) {
                if mine { Spacer(minLength: ShellMetrics.grid * 12) }
                Text(text)
                    .environment(\.layoutDirection, parsed.rightToLeft ? .rightToLeft : .leftToRight)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(mine ? ShellTheme.buttonLabel : ShellTheme.textPrimary)
                    .padding(.horizontal, ShellMetrics.grid * 3)
                    .padding(.vertical, ShellMetrics.grid * 2)
                    .background(mine ? AnyShapeStyle(Self.mineFill) : AnyShapeStyle(ShellTheme.incomingBubble),
                                in: BubbleShape(mine: onRight, tail: entry.tail))
                    .environment(\.openURL, OpenURLAction { url in open(url) })
                    .modifier(ShellSpokenLabel(spoken: SpokenText.message(parsed, codeWord: ShellKey.spokenCode.localized)))
                    .contextMenu {
                        ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
                            Button {
                                perform(action)
                            } label: {
                                Label {
                                    ShellBubbleActionLabel(action: action)
                                } icon: {
                                    Image(systemName: action.symbol)
                                }
                            }
                        }
                    }
                    .accessibilityActions {
                        ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
                            Button {
                                perform(action)
                            } label: {
                                ShellBubbleActionLabel(action: action)
                            }
                        }
                    }
                if !mine { Spacer(minLength: ShellMetrics.grid * 12) }
            }
            if let status = entry.status {
                ShellDeliveryLine(status: status)
            }
        }
        .confirmationDialog(Text(verbatim: askedNumber.map { PhoneFormat.display($0, region: ShellFormat.region) } ?? ""),
                            isPresented: Binding(get: { askedNumber != nil }, set: { if !$0 { askedNumber = nil } }),
                            titleVisibility: .visible) {
            if let number = askedNumber {
                Button {
                    perform(.call(number))
                } label: {
                    ShellBubbleActionLabel(action: .call(number))
                }
            }
        }
    }

    private static var mineFill: LinearGradient {
        LinearGradient(colors: [ShellTheme.buttonStart, ShellTheme.buttonEnd], startPoint: .leading, endPoint: .trailing)
    }

    /// A tap on a link inside the text.
    private func open(_ url: URL) -> OpenURLAction.Result {
        switch url.scheme {
        case ShellRichText.codeScheme:
            perform(.copyCode(String(url.absoluteString.dropFirst(ShellRichText.codeScheme.count + 1))))
            return .handled
        case ShellRichText.phoneScheme:
            if canCall { askedNumber = String(url.absoluteString.dropFirst(ShellRichText.phoneScheme.count + 1)) }
            return .handled
        default:
            return .systemAction(url)
        }
    }
}

/// A bubble action's words: "Copy code" with no digits; "Call <number>" with the number in its left-to-right isolate.
struct ShellBubbleActionLabel: View {
    let action: BubbleAction

    var body: some View {
        if case .call(let number) = action {
            Text(verbatim: action.label.localizedFormat(PhoneFormat.display(number, region: ShellFormat.region)))
        } else {
            Text(shell: action.label)
        }
    }
}

/// Under an own message: the delivery status as a symbol and a word, and its issue in the shell's words.
struct ShellDeliveryLine: View {
    let status: DeliveryStatus

    var body: some View {
        VStack(alignment: .trailing, spacing: ShellMetrics.grid / 2) {
            Label {
                statusText
            } icon: {
                Image(systemName: IssueKeys.deliverySymbol(status))
            }
            .foregroundStyle(status.issue == nil ? ShellTheme.textSecondary : ShellTheme.tone(.danger))
            if let issue = status.issue {
                Text(shell: IssueKeys.key(issue))
                    .foregroundStyle(ShellTheme.textSecondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .font(.shell(.caption))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var statusText: some View {
        if case .partial(let delivered, _, let of) = status {
            Text(verbatim: ShellKey.deliveryPartial.localizedFormat(Int(delivered), Int(of)))
        } else {
            Text(shell: IssueKeys.key(status))
        }
    }
}

/// Replaces what VoiceOver reads with [spoken] when there is one: a text holding a one-time code is read with the code
/// as a word, never its digits (`SpokenText`; COPY-RULES.md section 5; U9 review R2). Any other text keeps its own label.
struct ShellSpokenLabel: ViewModifier {
    let spoken: String?

    @ViewBuilder func body(content: Content) -> some View {
        if let spoken {
            content.accessibilityLabel(Text(verbatim: spoken))
        } else {
            content
        }
    }
}
