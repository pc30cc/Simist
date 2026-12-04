import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import SwiftUI

/// Development-quality messages screens (WS-I; final design D17): conversations from the gateway's SMS sync and
/// events, a thread with delivery states, compose and send. One send per tap; the client never resends. Texts and
/// numbers are shown, never logged.
struct MessagesView: View {
    let phone: PhoneCenter
    @State private var composing = false

    var body: some View {
        let _ = phone.version
        let conversations = phone.store.conversations
        List {
            if !phone.commands.connected {
                Section { Text("messages.not_connected") }
            }
            if conversations.isEmpty {
                Section { Text("messages.empty").font(.footnote) }
            }
            ForEach(conversations) { c in
                NavigationLink {
                    ThreadView(phone: phone, conversationID: c.id, address: c.address)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(verbatim: PhoneFormat.display(c.address)).font(.headline)
                            Spacer()
                            if c.unread > 0 {
                                Text("messages.unread \(c.unread)").font(.caption.weight(.semibold))
                            }
                        }
                        Text(verbatim: c.preview).font(.subheadline).lineLimit(1)
                        Text(verbatim: CallLabels.time(c.lastTimestampMs)).font(.caption)
                    }
                }
            }
            if phone.reachedHistoryCap(.sms) {
                Button("messages.more") { phone.loadMore(.sms) }
            }
        }
        .navigationTitle(Text("messages.title"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("messages.new") { composing = true }.disabled(!phone.serves(.smsSend))
            }
        }
        .sheet(isPresented: $composing) { NewMessageView(phone: phone) }
        .onAppear { phone.screenOpened() }
    }
}

/// One conversation, oldest first, and the compose field.
struct ThreadView: View {
    let phone: PhoneCenter
    let conversationID: String
    let address: String
    @State private var text = ""
    @State private var sim: Data?

    var body: some View {
        let _ = phone.version
        let items = phone.store.thread(conversationID)
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(items) { item in
                            Bubble(item: item, status: status(item), language: phone.language).id(item.id)
                        }
                    }
                    .padding(.horizontal)
                }
                .onAppear { if let last = items.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                .onChange(of: items.count) { _, _ in if let last = items.last { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
            Divider()
            if NumberShape.canReply(to: address) {
                Composer(phone: phone, text: $text, sim: $sim) {
                    if phone.sendMessage(to: address, body: text, sim: sim) { text = "" }
                }
            } else {
                Text("messages.cannot_reply").font(.footnote).padding()
            }
        }
        .navigationTitle(Text(verbatim: PhoneFormat.display(address)))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func status(_ item: ThreadItem) -> DeliveryStatus {
        DeliveryStatus.of(item, operation: item.operationID.flatMap { phone.commands.operations[$0] })
    }
}

/// A new message to a typed number.
struct NewMessageView: View {
    let phone: PhoneCenter
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var text = ""
    @State private var sim: Data?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Form {
                    TextField("messages.to", text: $number)
                        .keyboardType(.phonePad)
                        .environment(\.layoutDirection, .leftToRight)
                }
                Composer(phone: phone, text: $text, sim: $sim) {
                    if phone.sendMessage(to: number, body: text, sim: sim) {
                        text = ""
                        dismiss()
                    }
                }
            }
            .navigationTitle(Text("messages.new"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("calls.close") { dismiss() } }
            }
        }
    }
}

/// The compose field: the text, its SMS parts estimate, the SIM, and the send button (disabled while nothing may be
/// sent; the field is cleared by a successful send, so a second tap cannot send the same text again by accident).
private struct Composer: View {
    let phone: PhoneCenter
    @Binding var text: String
    @Binding var sim: Data?
    let send: () -> Void

    var body: some View {
        let segments = MessageText.segments(text)
        VStack(alignment: .leading, spacing: 4) {
            if let issue = phone.lastIssue {
                Text(verbatim: issue.text(phone.language)).font(.footnote)
            }
            SimPicker(sims: phone.sims, selection: $sim)
            HStack(alignment: .bottom) {
                TextField("messages.compose.placeholder", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .textFieldStyle(.roundedBorder)
                Button("messages.send", action: send)
                    .buttonStyle(.borderedProminent)
                    .disabled(MessageText.sendable(text) == nil || !phone.commands.connected || !phone.serves(.smsSend))
            }
            if segments.count > 0 {
                Text("messages.compose.segments \(segments.count) \(segments.remaining)").font(.caption2)
            }
        }
        .padding()
    }
}

private struct Bubble: View {
    let item: ThreadItem
    let status: DeliveryStatus
    let language: CommandLanguage

    var body: some View {
        // Leading/trailing, never left/right: in Persian the sides mirror as expected.
        HStack {
            if item.isMine { Spacer(minLength: 40) }
            VStack(alignment: item.isMine ? .trailing : .leading, spacing: 2) {
                Text(verbatim: item.body)
                    .padding(10)
                    .background(item.isMine ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.15),
                                in: RoundedRectangle(cornerRadius: 12))
                HStack(spacing: 6) {
                    Text(verbatim: CallLabels.time(item.timestampMs))
                    if item.isMine {
                        Text(LocalizedStringKey(status.key))
                        if case .partial(let delivered, let failed, let of) = status {
                            Text(verbatim: "\(delivered)/\(of) · \(failed)")
                        }
                    }
                }
                .font(.caption2)
                if let issue = status.issue, item.isMine {
                    Text(verbatim: issue.text(language)).font(.caption2)
                }
            }
            if !item.isMine { Spacer(minLength: 40) }
        }
    }
}
