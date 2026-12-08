// A new message (D17-UI-PLAN.md section 8, "Messages: thread and compose"), also opened by "Forward", and the composer
// it shares with a conversation.
//
// - "To" is left to right while it holds no letter (a number, never mirrored, in every language) and takes a typed
//   name's own direction once it has a letter (`ThreadPresenter.typingRightToLeft`; review L10N-6), so a name typed in
//   Arabic, Persian or Urdu is laid out right to left; the contacts matching what is typed (name or number in any
//   notation) are offered under it (`ThreadPresenter.suggestions`).
// - Send follows sending texts and needs text that can be sent to a number that can take a text
//   (`ThreadPresenter.send`); its reason is shown when sending texts is not offered. The parts count and the
//   characters left show how many SMS the text takes. A send that was not handed to the Android phone keeps the draft.
// - The note says that sending texts is in testing and that the text goes out on the Android phone's SIM; a
//   conversation's composer shows it too (U9 review R4).
// - The text field takes the text's own direction once it has a letter, and the layout's until then (U9 review R8).
// - The SIM chooser only when the Android phone reports more than one SIM.

import SimCompanionPhone
import SimCompanionProtocol
import SimCompanionShell
import SwiftUI

struct ShellComposeSheet: View {
    let model: ShellModel
    /// Called with the number once the text was handed to the Android phone, after the sheet goes.
    let onSent: (String) -> Void
    @State private var to: String
    @State private var text: String
    @State private var sim: Data?
    @Environment(\.dismiss) private var dismiss

    init(model: ShellModel, to: String = "", text: String = "", onSent: @escaping (String) -> Void = { _ in }) {
        self.model = model
        self.onSent = onSent
        _to = State(initialValue: to)
        _text = State(initialValue: text)
    }

    var body: some View {
        let context = model.listContext
        let suggestions = ThreadPresenter.suggestions(to, contacts: model.source.store.contactList)
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: ShellMetrics.grid * 3) {
                        HStack(spacing: ShellMetrics.grid * 2) {
                            Text(shell: .composeTo)
                                .font(.shell(.headline))
                                .foregroundStyle(ShellTheme.textSecondary)
                            TextField(text: $to, prompt: nil) {
                                Text(shell: .composeTo)
                            }
                            .keyboardType(.namePhonePad)
                            .textContentType(.telephoneNumber)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .foregroundStyle(ShellTheme.textPrimary)
                            .environment(\.layoutDirection,
                                         ThreadPresenter.typingRightToLeft(to) == true ? .rightToLeft : .leftToRight)
                        }
                        .frame(minHeight: ShellMetrics.touchMin)
                        .padding(.horizontal, ShellMetrics.grid * 4)
                        .background(ShellTheme.cardTint, in: RoundedRectangle(cornerRadius: ShellMetrics.innerRadius,
                                                                               style: .continuous))
                        if let name = context.name(to), !name.isEmpty {
                            Text(verbatim: name)
                                .font(.shell(.subheadline))
                                .foregroundStyle(ShellTheme.textSecondary)
                        }
                        ForEach(suggestions) { suggestion in
                            Button {
                                to = suggestion.number
                            } label: {
                                ShellSuggestionRow(suggestion: suggestion, region: context.region)
                            }
                            .buttonStyle(.plain)
                        }
                        Label {
                            Text(shell: .composeNote)
                        } icon: {
                            Image(systemName: "paperplane")
                        }
                        .font(.shell(.footnote))
                        .foregroundStyle(ShellTheme.textSecondary)
                    }
                    .padding(.horizontal, ShellMetrics.screenMargin)
                    .padding(.vertical, ShellMetrics.grid * 3)
                }
                ShellComposer(sims: model.source.deviceStatus?.sims ?? [], text: $text, sim: $sim,
                              send: ThreadPresenter.send(text, to: to, context: context)) {
                    let number = PhoneFormat.dialString(to)
                    if model.send(text, to: number, sim: sim) {
                        text = ""
                        dismiss()
                        onSent(number)
                    }
                }
            }
            .shellScreenBackground()
            .navigationTitle(Text(shell: .composeTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text(shell: .actionClose)
                    }
                }
            }
            // Exit leaves the sample phone, and with it this sheet.
            .sheetSampleBanner(model) { dismiss() }
            .modifier(ShellNoticeHost(model: model))
        }
        .tint(ShellTheme.accent)
    }
}

/// A contact offered under "To": name as written, the number's type and the number in its left-to-right isolate.
private struct ShellSuggestionRow: View {
    let suggestion: ComposeSuggestion
    let region: String?

    var body: some View {
        VStack(alignment: .leading, spacing: ShellMetrics.grid / 2) {
            Text(verbatim: suggestion.name)
                .font(.shellRow)
                .foregroundStyle(ShellTheme.textPrimary)
            HStack(spacing: ShellMetrics.grid * 2) {
                Text(verbatim: ShellFormat.phoneType(suggestion.type))
                Text(verbatim: PhoneFormat.display(suggestion.number, region: region))
            }
            .font(.shell(.subheadline))
            .foregroundStyle(ShellTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, minHeight: ShellMetrics.touchMin, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The compose bar: the SIM, the text in its own direction, the send button, the parts and characters left.
struct ShellComposer: View {
    let sims: [SCv1_SimStatus]
    @Binding var text: String
    @Binding var sim: Data?
    /// `ThreadPresenter.send`.
    let send: ActionState
    /// A note above the field: "Sending texts is in testing…" in a conversation (U9 review R4); the compose sheet shows
    /// it above, under "To".
    var note: ShellKey? = nil
    let onSend: () -> Void
    @ScaledMetric(relativeTo: .title) private var sendSize = 32.0
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        VStack(alignment: .leading, spacing: ShellMetrics.grid * 2) {
            if case .unavailable(let reason?) = send {
                ShellReasonLine(reason: reason)
            }
            if let note {
                Label {
                    Text(shell: note)
                } icon: {
                    Image(systemName: "paperplane")
                }
                .font(.shell(.footnote))
                .foregroundStyle(ShellTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ShellSimChooser(sims: sims, selection: $sim)
            HStack(alignment: .bottom, spacing: ShellMetrics.grid * 2) {
                TextField(text: $text, prompt: Text(shell: .composePlaceholder), axis: .vertical) {
                    Text(shell: .composePlaceholder)
                }
                .lineLimit(1...6)
                .foregroundStyle(ShellTheme.textPrimary)
                .padding(.horizontal, ShellMetrics.grid * 3)
                .padding(.vertical, ShellMetrics.grid * 2)
                .background(ShellTheme.cardTint, in: RoundedRectangle(cornerRadius: ShellMetrics.innerRadius,
                                                                       style: .continuous))
                // An outline, as the iPhone's message field has on the bar (light or dark, D36).
                .overlay {
                    RoundedRectangle(cornerRadius: ShellMetrics.innerRadius, style: .continuous)
                        .strokeBorder(ShellTheme.separator, lineWidth: 1)
                }
                // The text's own direction once it has a letter; until then the layout's, so an empty field's
                // placeholder and caret sit on the language's side (U9 review R8).
                .environment(\.layoutDirection, fieldDirection)
                Button(action: onSend) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: CGFloat(sendSize)))
                        .foregroundStyle(send.isAvailable ? ShellTheme.accent : ShellTheme.buttonDisabled)
                        .frame(minWidth: ShellMetrics.touchMin, minHeight: ShellMetrics.touchMin)
                }
                .buttonStyle(.plain)
                .disabled(!send.isAvailable)
                .accessibilityLabel(Text(shell: .composeSend))
            }
            if let parts = ThreadPresenter.parts(text) {
                HStack(spacing: ShellMetrics.grid * 2) {
                    Text(verbatim: ShellKey.composeParts.localizedFormat(parts.count))
                    Text(verbatim: ShellKey.composeCharactersLeft.localizedFormat(parts.remaining))
                }
                .font(.shell(.caption))
                .foregroundStyle(ShellTheme.textSecondary)
            }
        }
        .padding(.horizontal, ShellMetrics.screenMargin)
        .padding(.vertical, ShellMetrics.grid * 2)
        .background(.bar)
    }

    private var fieldDirection: LayoutDirection {
        switch ThreadPresenter.typingRightToLeft(text) {
        case true?: return .rightToLeft
        case false?: return .leftToRight
        case nil: return layoutDirection
        }
    }
}
