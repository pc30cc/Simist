import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import SwiftUI
import UIKit

/// The phone screen (WS-I), development quality (final look D17). Flows adapted from Tether 1.3.3's PhoneViews and
/// ContactsViews (MIT, d1f97d3 = 2tell-old b5998b5): Recents with All / Missed and search, Contacts, Keypad. Numbers
/// and names are shown, never logged.
struct PhoneView: View {
    let phone: PhoneCenter
    enum Page: Hashable { case recents, contacts, keypad }
    @State private var page = Page.recents
    /// NF-2 (D27): the warning before "Reply from the Lock Screen without unlocking" is turned on.
    @State private var confirmLockScreenReply = false

    var body: some View {
        let _ = phone.version
        VStack(spacing: 0) {
            Picker("calls.title", selection: $page) {
                Text("calls.page.recents").tag(Page.recents)
                Text("calls.page.contacts").tag(Page.contacts)
                Text("calls.page.keypad").tag(Page.keypad)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
            if !phone.commands.connected {
                Text("calls.not_connected").font(.footnote).padding(.horizontal)
            }
            if let issue = phone.lastIssue {
                Text(verbatim: issue.text(phone.language)).font(.footnote).padding(.horizontal)
            }
            switch page {
            case .recents: RecentsList(phone: phone)
            case .contacts: ContactsList(phone: phone)
            case .keypad: KeypadView(phone: phone)
            }
        }
        .navigationTitle(Text("calls.title"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { phone.showUssd = true } label: { Label("calls.ussd.open", systemImage: "number") }
                        .disabled(!phone.serves(.ussd))
                    // D22 switches (development toggles; the product's Settings and setup are the UI branch's).
                    // NF-1 (e): "Not available" once CallKit refused this app for a missing VoIP mode (never added).
                    Toggle(isOn: Binding(get: { phone.systemCallScreen && phone.systemCallScreenAvailable },
                                         set: { phone.systemCallScreen = $0 })) {
                        Label(LocalizedStringKey(phone.systemCallScreenAvailable
                                                 ? "calls.setting.system_screen" : "calls.setting.system_screen.unavailable"),
                              systemImage: "phone.arrow.down.left")
                    }
                    .disabled(!phone.systemCallScreenAvailable)
                    Toggle(isOn: Binding(get: { phone.callsInPhoneRecents }, set: { phone.callsInPhoneRecents = $0 })) {
                        Label("calls.setting.recents", systemImage: "clock.arrow.circlepath")
                    }
                    .disabled(!phone.systemCallScreen || !phone.systemCallScreenAvailable) // switch 2 needs switch 1
                    // NF-2, owner decision D27: off by default; turning it on asks first, turning it off does not. The
                    // second line says what happens now.
                    Toggle(isOn: Binding(get: { phone.lockScreenReply },
                                         set: { on in if on { confirmLockScreenReply = true } else { phone.lockScreenReply = false } })) {
                        Text("messages.setting.lock_screen_reply")
                        Text(LocalizedStringKey(phone.lockScreenReply ? "messages.setting.lock_screen_reply.on"
                                                                      : "messages.setting.lock_screen_reply.off"))
                    }
                    Button { phone.refresh() } label: { Label("calls.refresh", systemImage: "arrow.clockwise") }
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel(Text("calls.more"))
                }
            }
        }
        .sheet(isPresented: Binding(get: { phone.showUssd }, set: { phone.showUssd = $0 })) { UssdSheet(phone: phone) }
        .alert("messages.setting.lock_screen_reply.confirm.title", isPresented: $confirmLockScreenReply) {
            Button("messages.setting.lock_screen_reply.confirm.turn_on", role: .destructive) { phone.lockScreenReply = true }
            Button("messages.setting.lock_screen_reply.confirm.cancel", role: .cancel) {}
        } message: {
            Text("messages.setting.lock_screen_reply.confirm.message")
        }
        .onAppear { phone.screenOpened() }
    }
}

/// The call log (Tether's Recents): newest first, All / Missed, search by name or number; a tap calls back.
struct RecentsList: View {
    let phone: PhoneCenter
    @State private var missedOnly = false
    @State private var search = ""

    private var entries: [SCv1_CallLogEntry] {
        var list = phone.store.recents
        if missedOnly { list = list.filter { $0.type == .missed || $0.type == .rejected } }
        if !search.isEmpty {
            list = list.filter { e in
                SearchText.matches(search, names: [phone.name(for: e.number) ?? ""], numbers: e.presentation == .allowed ? [e.number] : [])
            }
        }
        return Array(list.prefix(500))
    }

    var body: some View {
        let _ = phone.version
        List {
            Picker("calls.filter", selection: $missedOnly) {
                Text("calls.filter.all").tag(false)
                Text("calls.filter.missed").tag(true)
            }
            .pickerStyle(.segmented)
            if phone.store.recents.isEmpty {
                Text("calls.recents.empty").font(.footnote)
            }
            ForEach(entries, id: \.id) { e in
                let missed = e.type == .missed || e.type == .rejected
                HStack(spacing: 12) {
                    Image(systemName: CallLabels.icon(e.type))
                        .foregroundStyle(missed ? Color.red : Color.secondary)
                        .frame(width: 22)
                        .accessibilityLabel(Text(LocalizedStringKey(CallLabels.logTypeKey(e.type))))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: phone.displayName(e.number, presentation: e.presentation))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(missed ? Color.red : Color.primary)
                        HStack(spacing: 6) {
                            if let sim = phone.simName(e.simRef) { SimBadge(name: sim) }
                            if e.durationS > 0 {
                                Text(Duration.seconds(Int(e.durationS)).formatted(.time(pattern: .minuteSecond)))
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(verbatim: CallLabels.shortTime(e.startedMs)).font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture { if e.presentation == .allowed { phone.dial(e.number, sim: e.simRef.isEmpty ? nil : e.simRef) } }
                .contextMenu {
                    if e.presentation == .allowed, !e.number.isEmpty {
                        Button { phone.dial(e.number, sim: e.simRef.isEmpty ? nil : e.simRef) } label: {
                            Label("calls.action.call", systemImage: "phone")
                        }
                        Button { LocalPasteboard.copy(e.number) } label: { Label("calls.copy", systemImage: "doc.on.doc") }
                    }
                }
            }
            if phone.reachedHistoryCap(.callLog) {
                Button("calls.recents.more") { phone.loadMore(.callLog) }
            }
        }
        .listStyle(.plain)
        .searchable(text: $search, prompt: Text("calls.search"))
        .refreshable { phone.refresh() }
        .onAppear { phone.recentsAppeared() } // NF-3: the missed calls are seen, their notices go (the app in front)
        .onDisappear { phone.recentsDisappeared() }
    }
}

/// The Android phone's contacts (from `contacts_page`; read only: the catalogue has no contact edit).
struct ContactsList: View {
    let phone: PhoneCenter
    @State private var search = ""

    var body: some View {
        let _ = phone.version
        let all = phone.store.contactList
        let shown = search.isEmpty ? all : all.filter {
            SearchText.matches(search, names: [$0.displayName, $0.organization], numbers: $0.phones.map(\.number))
        }
        List {
            // Only in a build with the Contact Provider extension, on iOS 18 (review m2): never a switch that cannot work.
            if phone.contactsProvider.available { ContactsProviderToggle(provider: phone.contactsProvider) }
            if !phone.serves(.contactsSync) {
                Text("calls.contacts.not_served").font(.footnote)
            } else if all.isEmpty {
                Text("calls.contacts.empty").font(.footnote)
            }
            ForEach(shown, id: \.id) { c in
                NavigationLink {
                    ContactDetailView(phone: phone, contact: c)
                } label: {
                    HStack(spacing: 10) {
                        Avatar(name: ConversationStore.title(c), size: 36)
                        Text(verbatim: ConversationStore.title(c))
                        if c.starred { Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .searchable(text: $search, prompt: Text("calls.search"))
        .refreshable { phone.refresh() }
    }
}

/// Development toggle for switch 3 (D22, ADR-0010 B1; off by default): the Android contacts as a separate, read-only
/// list in the Contacts app. Shown only where the switch is available: not in the default build, before iOS 18 or
/// without the App Group.
struct ContactsProviderToggle: View {
    let provider: ContactsProviderSwitch

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { provider.isOn }, set: { provider.set($0) })) {
                Text("calls.contacts.provider.toggle")
            }
            .disabled(provider.busy)
        } footer: {
            Text(LocalizedStringKey(footer)).font(.footnote)
        }
    }

    private var footer: String {
        switch provider.issue {
        case .denied?: return "calls.contacts.provider.denied"
        case .failed?: return "calls.contacts.provider.failed"
        case nil: return "calls.contacts.provider.note"
        }
    }
}

struct ContactDetailView: View {
    let phone: PhoneCenter
    let contact: SCv1_Contact
    @State private var messageTo: String?

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Avatar(name: ConversationStore.title(contact), size: 72)
                    Text(verbatim: ConversationStore.title(contact)).font(.title2.weight(.semibold))
                    if !contact.organization.isEmpty && !contact.displayName.isEmpty {
                        Text(verbatim: contact.organization).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            Section {
                ForEach(Array(contact.phones.enumerated()), id: \.offset) { _, ph in
                    let dial = ConversationStore.dialPart(ph.number)
                    HStack {
                        VStack(alignment: .leading) {
                            Text(LocalizedStringKey(CallLabels.phoneTypeKey(ph.type))).font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: PhoneFormat.display(ph.number, region: phone.region))
                        }
                        Spacer()
                        Button { messageTo = dial } label: { Image(systemName: "message").accessibilityLabel(Text("messages.new")) }
                            .buttonStyle(.borderless)
                            .disabled(!NumberShape.canReply(to: dial))
                        Button { phone.dial(dial) } label: { Image(systemName: "phone").accessibilityLabel(Text("calls.action.call")) }
                            .buttonStyle(.borderless)
                    }
                    .contextMenu {
                        Button { LocalPasteboard.copy(ph.number) } label: { Label("calls.copy", systemImage: "doc.on.doc") }
                    }
                }
            }
        }
        .sheet(item: Binding(get: { messageTo.map { Recipient(number: $0) } }, set: { messageTo = $0?.number })) { r in
            NewMessageView(phone: phone, number: r.number)
        }
    }
}

struct Recipient: Identifiable {
    let number: String
    var id: String { number }
}

/// Tether's keypad: digits with letters, the number formatted as it is typed, hold 0 for "+", paste, delete; a
/// carrier code (`*100#`) goes to the USSD sheet instead of being dialled (Tether, owner 2026-12-01).
struct KeypadView: View {
    let phone: PhoneCenter
    @State private var number = ""
    @State private var sim: Data?
    @State private var longPressedZero = false
    private let keys: [[(String, String)]] = [
        [("1", ""), ("2", "ABC"), ("3", "DEF")],
        [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
        [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        [("*", ""), ("0", "+"), ("#", "")],
    ]

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 8)
            Text(verbatim: number.isEmpty ? " " : phone.formatted(number))
                .font(.system(size: 34, weight: .regular, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.5)
                .environment(\.layoutDirection, .leftToRight)
            if !number.isEmpty, let name = phone.name(for: number) {
                Text(verbatim: name).font(.subheadline).foregroundStyle(.secondary)
            } else {
                Button { if let s = UIPasteboard.general.string { number = PhoneFormat.dialString(s) } } label: {
                    Label("calls.paste", systemImage: "doc.on.clipboard").font(.caption)
                }
            }
            SimPicker(sims: phone.sims, selection: $sim)
            VStack(spacing: 12) {
                ForEach(keys.indices, id: \.self) { r in
                    HStack(spacing: 24) {
                        ForEach(keys[r], id: \.0) { k in
                            Button {
                                if k.0 == "0" && longPressedZero { longPressedZero = false } else { longPressedZero = false; number.append(k.0) }
                            } label: {
                                VStack(spacing: 0) {
                                    Text(verbatim: k.0).font(.system(size: 30, weight: .regular, design: .rounded))
                                    Text(verbatim: k.1).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                                }
                                .frame(width: 72, height: 72)
                                .background(Color(.secondarySystemBackground), in: Circle())
                            }
                            .buttonStyle(.plain)
                            // Hold 0 for "+" (the tap that ends the hold must not add a 0 as well).
                            .simultaneousGesture(LongPressGesture().onEnded { _ in
                                if k.0 == "0" { number.append("+"); longPressedZero = true }
                            })
                        }
                    }
                }
            }
            HStack(spacing: 24) {
                Color.clear.frame(width: 72, height: 72)
                Button { phone.dial(number, sim: sim) } label: {
                    Image(systemName: "phone.fill").font(.system(size: 28)).foregroundStyle(.white)
                        .frame(width: 72, height: 72).background(Color.green, in: Circle())
                        .accessibilityLabel(Text("calls.action.call"))
                }
                .disabled(number.isEmpty || !phone.commands.connected)
                Button { if !number.isEmpty { number.removeLast() } } label: {
                    Image(systemName: "delete.left").font(.system(size: 22)).frame(width: 72, height: 72)
                        .accessibilityLabel(Text("calls.delete"))
                }
                .opacity(number.isEmpty ? 0 : 1)
            }
            Spacer(minLength: 8)
        }
        .environment(\.layoutDirection, .leftToRight) // a phone keypad keeps its layout in Persian too
        .onAppear { if sim == nil { sim = SimChoice.preferred(phone.sims, for: .calls)?.simRef } }
    }
}

/// The SIM for a call or a message, when the Android phone has more than one.
struct SimPicker: View {
    let sims: [SCv1_SimStatus]
    @Binding var selection: Data?

    var body: some View {
        if sims.count > 1 {
            Picker("calls.sim", selection: $selection) {
                Text("calls.sim.default").tag(Data?.none)
                ForEach(Array(sims.enumerated()), id: \.offset) { i, s in
                    Text(verbatim: CallLabels.simName(s, index: i)).tag(Data?.some(s.simRef))
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
        }
    }
}

struct SimBadge: View {
    let name: String
    var body: some View {
        Text(verbatim: name).font(.caption2).padding(.horizontal, 5)
            .background(Color(.tertiarySystemFill), in: Capsule())
    }
}

/// Initials in a circle (the catalogue carries no contact photos).
struct Avatar: View {
    let name: String
    let size: CGFloat
    var body: some View {
        let initials = name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined()
        ZStack {
            Circle().fill(Color.secondary.opacity(0.25))
            if initials.isEmpty || initials.contains(where: { $0.isNumber || $0 == "+" }) {
                Image(systemName: "person.fill").foregroundStyle(.secondary)
            } else {
                Text(verbatim: initials.uppercased()).font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Labels shared by the phone, call and message screens.
enum CallLabels {
    static func statusKey(_ s: SCv1_CallStatus) -> String {
        switch s {
        case .dialing, .connecting, .ringingOut: return "calls.status.calling"
        case .ringingIn: return "calls.status.ringing_in"
        case .active: return "calls.status.active"
        case .held: return "calls.status.held"
        case .ending, .ended: return "calls.status.ended"
        default: return "calls.status.unknown"
        }
    }

    static func logTypeKey(_ t: SCv1_CallLogType) -> String {
        switch t {
        case .incoming: return "calls.log.incoming"
        case .outgoing: return "calls.log.outgoing"
        case .missed: return "calls.log.missed"
        case .rejected: return "calls.log.rejected"
        case .blocked: return "calls.log.blocked"
        default: return "calls.log.other"
        }
    }

    static func icon(_ t: SCv1_CallLogType) -> String {
        switch t {
        case .incoming: return "phone.arrow.down.left"
        case .outgoing: return "phone.arrow.up.right"
        case .missed, .rejected: return "phone.down"
        case .blocked: return "nosign"
        default: return "phone"
        }
    }

    static func phoneTypeKey(_ t: SCv1_PhoneType) -> String {
        switch t {
        case .mobile: return "calls.phone_type.mobile"
        case .home: return "calls.phone_type.home"
        case .work: return "calls.phone_type.work"
        case .main: return "calls.phone_type.main"
        default: return "calls.phone_type.other"
        }
    }

    static func simName(_ s: SCv1_SimStatus, index: Int) -> String {
        if !s.userLabel.isEmpty { return s.userLabel }
        if !s.carrierName.isEmpty { return s.carrierName }
        return "SIM \(s.hasSlotIndex ? Int(s.slotIndex) + 1 : index + 1)"
    }

    /// Time today, "Yesterday", the weekday within a week, else the date (as the Phone app's Recents).
    static func shortTime(_ ms: UInt64) -> String {
        guard ms > 0 else { return "" }
        let d = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(d) { return String(localized: "messages.time.yesterday") }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: .now)).day, days < 7 {
            return d.formatted(.dateTime.weekday(.wide))
        }
        return d.formatted(date: .numeric, time: .omitted)
    }

    /// "Today 13:20" / "Yesterday 09:05" / "Mon 13:20" / "12 Nov 2026 13:20" (Tether's transcript time).
    static func transcriptTime(_ ms: UInt64) -> String {
        guard ms > 0 else { return "" }
        let d = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let cal = Calendar.current
        let time = d.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(d) { return String(localized: "messages.time.today") + " " + time }
        if cal.isDateInYesterday(d) { return String(localized: "messages.time.yesterday") + " " + time }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: .now)).day, days < 7 {
            return d.formatted(.dateTime.weekday(.abbreviated)) + " " + time
        }
        return d.formatted(.dateTime.day().month(.abbreviated).year()) + " " + time
    }
}
