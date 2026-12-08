// One conversation (D17-UI-PLAN.md section 8, "Messages: thread and compose"; `ThreadPresenter` decides what is
// drawn): oldest first, the newest 100 items and "Show earlier messages" for more, a time line where an hour or more
// passed, bubbles in their own text direction (`ShellBubble`), the delivery status under own messages.
//
// - The composer is offered while the sender can take replies; a sender that is not a phone number gets "You can't
//   reply to this sender" instead. Send follows sending texts (its reason is shown when it is not offered, and while it
//   is offered the note that sending texts is in testing, U9 review R4); a send that was not handed to the Android
//   phone keeps the draft, and so does the sample phone, which sends nothing.
// - The call button is there only while placing calls is offered and the sender is a number; a number inside a text
//   is callable while placing calls is offered, whoever sent it. A call goes through `ShellModel.call`.
// - "Forward" opens a new message with the text; "Copy", "Copy code" and "Copy link" copy to this iPhone only.
// - NF-3 (owner decision D38): while it is on display its conversation is read, as the development thread's is (the same
//   conversation and count, `ShellReadScreens.thread`); the forward sheet covers it.

import SimCompanionPhone
import SimCompanionShell
import SwiftUI

struct ShellThreadView: View {
    let model: ShellModel
    let address: String
    @State private var presenter = ThreadPresenter()
    @State private var draft = ""
    @State private var sim: Data?
    @State private var forward: ShellForwardDraft?
    @Environment(\.openURL) private var openURL

    var body: some View {
        let context = model.listContext
        let items = model.source.store.thread(PhoneFormat.matchKey(address))
        let drawn = presenter.entries(items, status: { model.source.deliveryStatus($0) })
        // Numbers inside the texts are callable while placing calls is offered, whoever sent them (U9 review R5); the
        // sender itself only when it is a number.
        let callsOffered = context.action(.placeCalls).isAvailable
        let canCallSender = callsOffered && NumberShape.canReply(to: address)
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: ShellMetrics.grid * 2) {
                        if drawn.hasEarlier {
                            Button {
                                presenter.showEarlier()
                            } label: {
                                Text(shell: .threadShowEarlier)
                                    .font(.shell(.subheadline, weight: .semibold))
                                    .foregroundStyle(ShellTheme.accent)
                                    .frame(minHeight: ShellMetrics.touchMin)
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(drawn.entries) { entry in
                            if entry.showsTime {
                                Text(verbatim: ShellFormat.timeLine(entry.item.timestampMs))
                                    .font(.shell(.caption))
                                    .foregroundStyle(ShellTheme.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.top, ShellMetrics.grid * 2)
                            }
                            ShellBubble(entry: entry, canCall: callsOffered) { action in
                                run(action, on: entry.item)
                            }
                            .id(entry.id)
                        }
                    }
                    .padding(.horizontal, ShellMetrics.screenMargin)
                    .padding(.vertical, ShellMetrics.grid * 2)
                }
                .onAppear { scrollToNewest(drawn.entries, proxy) }
                .onChange(of: drawn.entries.last?.id) { _, _ in scrollToNewest(drawn.entries, proxy) }
            }
            ShellReplyBar(model: model, address: address, draft: $draft, sim: $sim)
        }
        .shellPlainBackground()
        .navigationTitle(Text(verbatim: ShellFormat.title(context.title(number: address))))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canCallSender {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        if let url = model.call(address, sim: nil) { openURL(url) }
                    } label: {
                        Image(systemName: "phone")
                    }
                    .accessibilityLabel(Text(shell: .actionCall))
                }
            }
        }
        .sheet(item: $forward) { draft in
            ShellComposeSheet(model: model, text: draft.text)
                .shellReadCover(model.readScreens)
        }
        .shellReadScreen(ShellReadScreens.thread(address), in: model.readScreens)
    }

    private func scrollToNewest(_ entries: [ThreadEntry], _ proxy: ScrollViewProxy) {
        if let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
    }

    private func run(_ action: BubbleAction, on item: ThreadItem) {
        switch action {
        case .copyText:
            LocalPasteboard.copy(MessageText.plain(item.body))
            model.show(ActionNotice.copied)
        case .forward:
            forward = ShellForwardDraft(text: item.body)
        case .copyCode(let code):
            // Only on this explicit tap; the note says "Copied", never the code.
            LocalPasteboard.copy(code)
            model.show(ActionNotice.copied)
        case .copyLink(let link):
            if let url = URL(string: link) {
                LocalPasteboard.copy(url)
                model.show(ActionNotice.copied)
            }
        case .call(let number):
            if let url = model.call(number, sim: nil) { openURL(url) }
        }
    }
}

/// The text of a message being forwarded.
struct ShellForwardDraft: Identifiable {
    let id = UUID()
    let text: String
}

/// The bottom of a conversation: the composer, or why there is none.
private struct ShellReplyBar: View {
    let model: ShellModel
    let address: String
    @Binding var draft: String
    @Binding var sim: Data?

    var body: some View {
        let context = model.listContext
        switch ThreadPresenter.reply(to: address, context: context) {
        case .cannotReply:
            Label {
                Text(shell: .threadCannotReply)
            } icon: {
                Image(systemName: "info.circle")
            }
            .font(.shell(.footnote))
            .foregroundStyle(ShellTheme.textSecondary)
            .frame(maxWidth: .infinity, minHeight: ShellMetrics.touchMin)
            .padding(.horizontal, ShellMetrics.screenMargin)
            .background(.bar)
        case .composer(let sending):
            ShellComposer(sims: model.source.deviceStatus?.sims ?? [], text: $draft, sim: $sim,
                          send: ThreadPresenter.send(draft, to: address, context: context),
                          note: sending.isAvailable ? .composeNote : nil) {
                if model.send(draft, to: address, sim: sim) { draft = "" }
            }
        }
    }
}
