import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import SwiftUI
import UIKit

/// Messages (WS-I), development quality (final look D17). Flows and states adapted from Tether 1.3.3's MessagesViews
/// (MIT, d1f97d3 = 2tell-old b5998b5): conversations with unread marker, name, time and a two-line preview, search,
/// All / Unread; a thread with bubbles (tail on the last of a run), rich text (links, numbers, one-time codes, sender
/// formatting, right-to-left isolation), time separators, "Show earlier messages", copy / copy code / call / forward;
/// compose. One send per tap; the client never resends. Delivery states keep their meanings. Texts are never logged.
/// Not taken (the catalogue or the SMS role does not allow them yet): delete, mark read, block, mute, reactions.
struct MessagesView: View {
    let phone: PhoneCenter
    @State private var composing = false
    @State private var search = ""
    @State private var unreadOnly = false

    var body: some View {
        let _ = phone.version
        let all = phone.store.conversations
        let shown = all.filter(matches)
        List {
            if !phone.commands.connected {
                Text("messages.not_connected").font(.footnote)
            }
            if all.isEmpty {
                Text("messages.empty").font(.footnote)
            }
            ForEach(shown) { c in
                NavigationLink {
                    ThreadView(phone: phone, conversationID: c.id, address: c.address)
                } label: {
                    ConversationRow(phone: phone, conversation: c)
                }
            }
            if phone.commands.connected, phone.serves(.smsSync) {
                // SMS older than the oldest one held, one page per tap (ConversationStore.loadOlder). At the cursor
                // sync's session cap the tap is offered whatever is older: it also lets that sync go on (loadMore).
                switch phone.store.olderMessages(client: phone.commands) {
                case let older where older.offersTap(syncCapped: phone.reachedHistoryCap(.sms)):
                    Button("messages.more") { phone.loadMore(.sms) }
                case .available: EmptyView() // always offered by the case above
                case .loading: Text("messages.more.loading").font(.footnote).foregroundStyle(.secondary)
                case .unknownOldest: Text("messages.more.unknown").font(.footnote).foregroundStyle(.secondary)
                case .nothingOlder: Text("messages.more.none").font(.footnote).foregroundStyle(.secondary)
                case .full: Text("messages.more.full").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.plain)
        .searchable(text: $search, prompt: Text("messages.search"))
        .refreshable { phone.refresh() }
        .navigationTitle(Text("messages.title"))
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("messages.filter", selection: $unreadOnly) {
                    Text("messages.filter.all").tag(false)
                    Text("messages.filter.unread").tag(true)
                }
                .pickerStyle(.segmented).frame(width: 180)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { composing = true } label: {
                    Image(systemName: "square.and.pencil").accessibilityLabel(Text("messages.new"))
                }
                .disabled(!phone.serves(.smsSend))
            }
        }
        .sheet(isPresented: $composing) { NewMessageView(phone: phone, number: "") }
        .onAppear { phone.screenOpened() }
    }

    /// The filter and the search (name, number, or text of the conversation; Tether's SearchText folding).
    private func matches(_ c: Conversation) -> Bool {
        if unreadOnly && c.unread == 0 { return false }
        if search.isEmpty { return true }
        if SearchText.matches(search, names: [phone.name(for: c.address) ?? ""], numbers: [c.address]) { return true }
        let q = SearchText.fold(search)
        return phone.store.thread(c.id).contains { SearchText.fold($0.body).contains(q) }
    }
}

struct ConversationRow: View {
    let phone: PhoneCenter
    let conversation: Conversation

    var body: some View {
        let name = phone.displayName(conversation.address)
        let last = phone.store.thread(conversation.id).last
        HStack(spacing: 10) {
            Circle().fill(conversation.unread > 0 ? Color.blue : Color.clear).frame(width: 10, height: 10)
                .accessibilityLabel(conversation.unread > 0 ? Text("messages.unread \(conversation.unread)") : Text(verbatim: ""))
            Avatar(name: phone.name(for: conversation.address) ?? "", size: 46)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: name).font(.body.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Text(verbatim: CallLabels.shortTime(conversation.lastTimestampMs)).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(verbatim: MessageText.plain(last?.body ?? conversation.preview))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
                if case .listed(let m)? = last, let sim = phone.simName(m.simRef) {
                    Label { Text(verbatim: sim) } icon: { Image(systemName: "simcard") }
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// One conversation, oldest first (the newest 100 drawn; "Show earlier messages" adds 100), and the compose bar.
struct ThreadView: View {
    let phone: PhoneCenter
    let conversationID: String
    let address: String
    @State private var text: String
    @State private var sim: Data?
    @State private var shown = 100
    @State private var forward: String?
    private let onText: ((String) -> Void)?

    /// [draft] and [sim]: what the composer starts with (NF-2: a "Not sent" notice's draft and the SIM its text came in
    /// on); nothing is sent until the person taps send. [onText]: the composer's text as it changes (NF-2: the
    /// notice's sheet holds input while it is not empty).
    init(phone: PhoneCenter, conversationID: String, address: String, draft: String = "", sim: Data? = nil,
         onText: ((String) -> Void)? = nil) {
        self.phone = phone
        self.conversationID = conversationID
        self.address = address
        self.onText = onText
        _text = State(initialValue: draft)
        _sim = State(initialValue: sim)
    }

    var body: some View {
        let _ = phone.version
        let items = phone.store.thread(conversationID)
        let window = Array(items.suffix(shown))
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        if items.count > window.count {
                            Button { shown += 100 } label: {
                                Label("messages.show_earlier", systemImage: "arrow.up.circle")
                            }
                            .padding(.vertical, 8)
                        }
                        ForEach(Array(window.enumerated()), id: \.element.id) { i, item in
                            let previous = i > 0 ? window[i - 1] : nil
                            let next = i + 1 < window.count ? window[i + 1] : nil
                            if previous == nil || item.timestampMs > previous!.timestampMs + 3_600_000 {
                                Text(verbatim: CallLabels.transcriptTime(item.timestampMs))
                                    .font(.caption2).foregroundStyle(.secondary).padding(.top, 10)
                            }
                            Bubble(phone: phone, item: item, status: status(item),
                                   tail: next == nil || next!.isMine != item.isMine,
                                   showStatus: item.isMine && (next == nil || !next!.isMine || status(item).issue != nil),
                                   onForward: { forward = item.body })
                                .id(item.id)
                        }
                    }
                    .padding(.horizontal)
                }
                .onAppear { if let last = window.last { proxy.scrollTo(last.id, anchor: .bottom) } }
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
        .navigationTitle(Text(verbatim: phone.displayName(address)))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: text) { _, t in onText?(t) }
        .onAppear { phone.threadAppeared(conversationID, inNoticeSheet: onText != nil) } // NF-3: read, its notices go
        .onDisappear { phone.threadDisappeared(conversationID, inNoticeSheet: onText != nil) }
        .toolbar {
            if NumberShape.canReply(to: address) {
                ToolbarItem(placement: .primaryAction) {
                    Button { phone.dial(address) } label: { Image(systemName: "phone").accessibilityLabel(Text("calls.action.call")) }
                        .disabled(!phone.serves(.callDial))
                }
            }
        }
        .sheet(item: Binding(get: { forward.map { ForwardDraft(text: $0) } }, set: { forward = $0?.text })) { d in
            NewMessageView(phone: phone, number: "", text: d.text)
        }
    }

    private func status(_ item: ThreadItem) -> DeliveryStatus {
        DeliveryStatus.of(item, operation: item.operationID.flatMap { phone.commands.operations[$0] })
    }
}

/// NF-2: a tap on an SMS, "Not sent" or "Not confirmed" notice opens its conversation over the session screen (as
/// `CallScreenPresenter` does for a call notice), with the notice's draft in the composer addressed to exactly the
/// number the text came from (review round 3, N1). The development screen's smallest way to open one thread from
/// outside the list; the product's thread target is the UI branch's. The sheet comes up once no other sheet of these
/// screens is open (`PhoneCenter.openThread`); its target and draft stay until the sheet has appeared and closed.
struct ThreadTargetPresenter: ViewModifier {
    let phone: PhoneCenter

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { phone.threadTarget }, set: { if $0 == nil { phone.dismissThreadSheet() } })) {
            target in
            ThreadTargetSheet(phone: phone, target: target)
        }
    }
}

/// The sheet: it holds the person's input while its composer (or the draft shown as text) is not empty, so a later
/// tap does not close it (`heldInput`).
private struct ThreadTargetSheet: View {
    let phone: PhoneCenter
    let target: ThreadTarget
    @State private var typed: String

    init(phone: PhoneCenter, target: ThreadTarget) {
        self.phone = phone
        self.target = target
        _typed = State(initialValue: target.draft)
    }

    var body: some View {
        NavigationStack {
            ThreadTargetView(phone: phone, target: target, typed: $typed)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("calls.close") { phone.dismissThreadSheet() } }
                }
        }
        // Each report names this sheet's own target: only closing this sheet removes it (review round 4).
        .onAppear { phone.threadTargetAppeared(target.id, text: typed) }
        .onChange(of: typed) { _, t in phone.threadTyped(target.id, t) }
        .onDisappear { phone.threadSheetClosed(target.id) }
        .heldInput(phone, holds: !typed.isEmpty, close: { phone.dismissThreadSheet() })
    }
}

/// The target's conversation with the composer to exactly the sender (`PhoneCenter.threadOpen`). Otherwise no composer:
/// a note and the draft as selectable text, so it is never lost and never goes to a look-alike number. Until this iPhone
/// holds the conversation (iOS ended the app since: the sync or the fetch of its row brings it) the note says so; when
/// the conversation is held but no held text is from exactly that number, the note says it could not be matched.
private struct ThreadTargetView: View {
    let phone: PhoneCenter
    let target: ThreadTarget
    @Binding var typed: String

    var body: some View {
        let _ = phone.version
        switch phone.threadOpen(for: target) {
        case .thread(let conversationID, let address):
            ThreadView(phone: phone, conversationID: conversationID, address: address, draft: target.draft,
                       sim: target.route.simRef.isEmpty ? nil : target.route.simRef, onText: { typed = $0 })
        case .unmatched:
            DraftOnlyView(note: "messages.open_thread.unmatched", draft: target.draft)
        case .waiting:
            DraftOnlyView(note: "messages.open_thread.waiting", draft: target.draft)
        case .unconfirmed:
            // It may have gone out: never in a composer; a resend is a deliberate new message (review round 4).
            DraftOnlyView(note: "messages.open_thread.unconfirmed", draft: target.draft)
        }
    }
}

private struct DraftOnlyView: View {
    let note: LocalizedStringKey
    let draft: String

    var body: some View {
        List {
            Text(note).font(.footnote)
            if !draft.isEmpty {
                Text(verbatim: draft).textSelection(.enabled)
            }
        }
        .navigationTitle(Text("messages.title"))
    }
}

/// NF-2 review round 3 (N3): an open sheet of these screens, as `PhoneCenter` needs to know it when a notice is tapped.
/// The tap closes it ([close]) only while it holds none of the person's input ([holds]: typed text, a forward, a USSD
/// code); otherwise it stays and the tapped conversation comes up once it has closed (its disappearance tells).
private struct HeldInput: ViewModifier {
    let phone: PhoneCenter
    let holds: Bool
    let close: () -> Void
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { phone.presentationOpened(id, holdsInput: holds) }
            .onChange(of: holds) { _, now in phone.presentationOpened(id, holdsInput: now) }
            .onChange(of: phone.presentationsCleared) { if !holds { close() } }
            .onDisappear { phone.presentationClosed(id) }
    }
}

extension View {
    func heldInput(_ phone: PhoneCenter, holds: Bool, close: @escaping () -> Void) -> some View {
        modifier(HeldInput(phone: phone, holds: holds, close: close))
    }
}

private struct ForwardDraft: Identifiable {
    let text: String
    var id: String { text }
}

/// A new message to a typed number (also used by Forward and by a contact's message button).
struct NewMessageView: View {
    let phone: PhoneCenter
    @Environment(\.dismiss) private var dismiss
    @State private var number: String
    @State private var text: String
    @State private var sim: Data?
    private let openedWith: String

    init(phone: PhoneCenter, number: String, text: String = "") {
        self.phone = phone
        openedWith = number
        _number = State(initialValue: number)
        _text = State(initialValue: text)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Form {
                    TextField("messages.to", text: $number)
                        .keyboardType(.phonePad)
                        .environment(\.layoutDirection, .leftToRight)
                    if let name = phone.name(for: number) {
                        Text(verbatim: name).font(.footnote).foregroundStyle(.secondary)
                    }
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
        // NF-2: a tapped notice closes it only while nothing is typed (a forward holds its text).
        .heldInput(phone, holds: !text.isEmpty || number != openedWith, close: { dismiss() })
    }
}

/// The compose bar: the text, its SMS parts estimate, the SIM, and the send button (disabled while nothing may be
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
            HStack(alignment: .bottom, spacing: 8) {
                TextField("messages.compose.placeholder", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                    .environment(\.layoutDirection, MessageText.isRightToLeft(text) ? .rightToLeft : .leftToRight)
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                        .accessibilityLabel(Text("messages.send"))
                }
                .disabled(MessageText.sendable(text) == nil || !phone.commands.connected || !phone.serves(.smsSend))
            }
            if segments.count > 0 {
                Text("messages.compose.segments \(segments.count) \(segments.remaining)").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal).padding(.vertical, 8)
    }
}

/// Message bubble outline: a rounded rectangle with the small tail Messages draws on the last bubble of a run.
/// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): ios/Tether/Views/MessagesViews.swift (BubbleShape).
struct BubbleShape: Shape {
    var mine: Bool
    var tail: Bool

    func path(in rect: CGRect) -> Path {
        let r: CGFloat = min(18, rect.height / 2)
        var p = Path(roundedRect: rect, cornerRadius: r, style: .continuous)
        if tail {
            // Drawn for the trailing (outgoing) side, then mirrored for incoming bubbles.
            var t = Path()
            let x = rect.maxX, y = rect.maxY
            t.move(to: CGPoint(x: x - r, y: y))
            t.addLine(to: CGPoint(x: x - 4, y: y))
            t.addQuadCurve(to: CGPoint(x: x + 6, y: y), control: CGPoint(x: x + 1, y: y + 0.5))
            t.addQuadCurve(to: CGPoint(x: x, y: y - 9), control: CGPoint(x: x + 0.5, y: y - 2))
            t.addLine(to: CGPoint(x: x, y: y - r))
            t.closeSubpath()
            if !mine {
                t = t.applying(CGAffineTransform(translationX: rect.minX + rect.maxX, y: 0).scaledBy(x: -1, y: 1))
            }
            p = p.union(t)
        }
        return p
    }
}

private struct Bubble: View {
    @Environment(\.layoutDirection) private var direction
    let phone: PhoneCenter
    let item: ThreadItem
    let status: DeliveryStatus
    let tail: Bool
    let showStatus: Bool
    let onForward: () -> Void

    var body: some View {
        let mine = item.isMine
        // The shape is drawn in left-to-right coordinates; in right-to-left layouts the sides swap.
        let onRight = (direction == .leftToRight) == mine
        let rich = RichTextCache.shared.entry(id: item.id, body: item.body, mine: mine)
        VStack(alignment: mine ? .trailing : .leading, spacing: 2) {
            HStack(spacing: 0) {
                if mine { Spacer(minLength: 60) }
                Text(rich.text)
                    // The text's own direction (Persian / English) decides its alignment, whatever the app language.
                    .environment(\.layoutDirection, rich.parsed.rightToLeft ? .rightToLeft : .leftToRight)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 13).padding(.vertical, 8)
                    .foregroundStyle(mine ? .white : .primary)
                    .background(mine ? Color.green : Color(.systemGray5), in: BubbleShape(mine: onRight, tail: tail))
                    .environment(\.openURL, OpenURLAction { url in handle(url) })
                    .contextMenu { menu(rich.parsed) }
                if !mine { Spacer(minLength: 60) }
            }
            if showStatus {
                HStack(spacing: 4) {
                    Text(LocalizedStringKey(status.key))
                    if case .partial(let delivered, let failed, let of) = status {
                        Text(verbatim: "\(delivered)/\(of) · \(failed)")
                    }
                }
                .font(.caption2).foregroundStyle(.secondary)
                if let issue = status.issue {
                    Text(verbatim: issue.text(phone.language)).font(.caption2).foregroundStyle(.red)
                }
            }
        }
    }

    private func handle(_ url: URL) -> OpenURLAction.Result {
        switch RichTextAction(url) {
        case .copyCode(let code):
            LocalPasteboard.copy(code) // this iPhone only, for 120 s (RC5)
            return .handled
        case .phone(let number):
            phone.dial(number)
            return .handled
        case .system(let u):
            return .systemAction(u)
        }
    }

    @ViewBuilder private func menu(_ parsed: ParsedMessage) -> some View {
        Button { LocalPasteboard.copy(MessageText.plain(item.body)) } label: { Label("messages.copy", systemImage: "doc.on.doc") }
        Button(action: onForward) { Label("messages.forward", systemImage: "arrowshape.turn.up.right") }
        ForEach(Array(parsed.entities.enumerated()), id: \.offset) { _, e in
            switch e.kind {
            case .code(let c):
                Button { LocalPasteboard.copy(c) } label: { Label("messages.copy_code \(c)", systemImage: "number") }
            case .link(let url):
                Button { LocalPasteboard.copy(url) } label: { Label("messages.copy_link", systemImage: "link") }
            case .phone(let n):
                Button { phone.dial(n) } label: { Label("messages.call \(phone.formatted(n))", systemImage: "phone") }
            default:
                EmptyView()
            }
        }
    }
}
