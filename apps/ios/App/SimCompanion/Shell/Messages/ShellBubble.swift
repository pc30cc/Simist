// One message of a conversation (D17-UI-PLAN.md section 8, "Messages: thread and compose"; `ThreadPresenter` decides
// what is drawn). The text keeps its own direction (`ParsedMessage.rightToLeft`), whatever the app's language; links,
// numbers and codes inside right-to-left text keep their order in left-to-right isolates (`ParsedMessage.isolates`).
//
// - Own messages on the trailing side on the button gradient, received ones on the card tint; the tail on the last of a
//   run (`BubbleShape`, the development screen's outline, unchanged).
// - The delivery status under an own message is a symbol and a word (`IssueKeys`), with its issue under it; an
//   unknown outcome is never drawn like "Sent".
// - A one-time code is copied only by an explicit tap: on the code itself, or "Copy code" in the menu, whose label and
//   spoken name carry no digits. Copies stay on this iPhone for two minutes (`LocalPasteboard`).
// - A number in the text is a link only while placing calls is offered; a tap asks first ("Call <number>"), and the
//   call goes through `ShellModel.call`, which sends an emergency number to this iPhone's own Phone app.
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
    @State private var askedNumber: String?

    var body: some View {
        let item = entry.item
        let mine = item.isMine
        // `BubbleShape` is drawn in left-to-right coordinates; in a right-to-left layout the sides swap.
        let onRight = (direction == .leftToRight) == mine
        let rich = ShellRichText.shared.entry(id: item.id, body: item.body, mine: mine, canCall: canCall)
        let actions = BubbleAction.menu(rich.parsed.entities, canCall: canCall)
        VStack(alignment: mine ? .trailing : .leading, spacing: ShellMetrics.grid) {
            HStack(spacing: 0) {
                if mine { Spacer(minLength: ShellMetrics.grid * 12) }
                Text(rich.text)
                    .environment(\.layoutDirection, rich.parsed.rightToLeft ? .rightToLeft : .leftToRight)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(mine ? ShellTheme.buttonLabel : ShellTheme.textPrimary)
                    .padding(.horizontal, ShellMetrics.grid * 3)
                    .padding(.vertical, ShellMetrics.grid * 2)
                    .background(mine ? AnyShapeStyle(Self.mineFill) : AnyShapeStyle(ShellTheme.cardTint),
                                in: BubbleShape(mine: onRight, tail: entry.tail))
                    .environment(\.openURL, OpenURLAction { url in open(url) })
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
        .font(.caption)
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

/// A message body as drawn: sender formatting (*bold*, _italic_, ~strike~, `code`), links, e-mail addresses, numbers
/// (while calls are offered) and one-time codes as links the bubble handles, in token colours. Parsed once per message
/// (`MessageText.parse`), held in memory only, never logged.
@MainActor
final class ShellRichText {
    static let shared = ShellRichText()
    struct Entry {
        let text: AttributedString
        let parsed: ParsedMessage
    }

    nonisolated static let codeScheme = "shell-code"
    nonisolated static let phoneScheme = "shell-phone"
    private var cache: [String: Entry] = [:]

    func entry(id: String, body: String, mine: Bool, canCall: Bool) -> Entry {
        let key = "\(id)|\(mine ? 1 : 0)|\(canCall ? 1 : 0)|\(body.count)|\(body.hashValue)"
        if let entry = cache[key] { return entry }
        if cache.count > 3_000 { cache.removeAll(keepingCapacity: true) }
        let parsed = MessageText.parse(body)
        let entry = Entry(text: Self.render(parsed, mine: mine, canCall: canCall), parsed: parsed)
        cache[key] = entry
        return entry
    }

    static func render(_ p: ParsedMessage, mine: Bool, canCall: Bool) -> AttributedString {
        var a = AttributedString(p.text)
        for s in p.styles {
            guard let r = Range(s.range, in: a) else { continue }
            var intent = a[r].inlinePresentationIntent ?? []
            if s.style.contains(.bold) { intent.insert(.stronglyEmphasized) }
            if s.style.contains(.italic) { intent.insert(.emphasized) }
            if s.style.contains(.strike) { intent.insert(.strikethrough) }
            if s.style.contains(.mono) { intent.insert(.code) }
            a[r].inlinePresentationIntent = intent
        }
        let linkColour = mine ? ShellTheme.buttonLabel : ShellTheme.accent
        for e in p.entities {
            guard let r = Range(e.range, in: a) else { continue }
            switch e.kind {
            case .link(let url):
                a[r].link = url
            case .email(let address):
                guard let url = URL(string: "mailto:\(address)") else { continue }
                a[r].link = url
            case .phone(let number):
                guard canCall, let url = URL(string: "\(phoneScheme):\(number)") else { continue }
                a[r].link = url
            case .address:
                continue
            case .code(let code):
                guard let url = URL(string: "\(codeScheme):\(code)") else { continue }
                a[r].link = url
                a[r].inlinePresentationIntent = (a[r].inlinePresentationIntent ?? []).union(.stronglyEmphasized)
                a[r].backgroundColor = mine ? ShellTheme.backgroundTop.opacity(0.35) : ShellTheme.accent.opacity(0.28)
                a[r].foregroundColor = mine ? ShellTheme.buttonLabel : ShellTheme.textPrimary
                continue
            }
            a[r].foregroundColor = linkColour
            a[r].underlineStyle = .single
        }
        if p.rightToLeft {
            // Left-to-right isolate … pop isolate, inserted back to front so earlier ranges stay valid.
            for range in p.isolates.sorted(by: { $0.location > $1.location }) {
                guard let r = Range(range, in: a) else { continue }
                a.characters.insert(PhoneFormat.pdi, at: r.upperBound)
                a.characters.insert(PhoneFormat.lri, at: r.lowerBound)
            }
        }
        return a
    }
}
