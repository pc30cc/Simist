// The sample phone's made-up data (D17-UI-PLAN.md section 4, rule 6, and section 8 "Sample phone"; COPY-RULES.md
// section 6; spec §21: mock content only in design/test modes with visible labelling).
//
// - Synthetic only: fictional people, texts and SIMs, localized through the Shell table's `demo.*` keys (the app
//   passes its table lookup; tests pass their own). Numbers only in the North American fictional range
//   +1 NPA 555-0100…0199, checked by `isFictional` when the dataset is built. The only code-like text is the documented
//   sample code "123 456", in ASCII digits inside a left-to-right isolate, whatever the language.
// - Built the way the live data is: synthetic SCv1 `contacts_page`, `call_log_page`, `sms_page` and `device_status`
//   envelopes, each valid under the catalogue's rules, fed into a separate `ConversationStore` with a memory-only
//   notice mark and memory-only read marks through `observe(_:authenticated: true)`. Pages notify nothing (only
//   `sms_event` and `missed_call` do), and the store is never the live one, so nothing reaches notifications, the link
//   or a log.
// - NF-3: the store's read state is the live store's once its syncs are over (`makeStore`): the texts can be counted
//   from, and the missed call is not seen yet (noted in the read state as its `missed_call` would note it, with no
//   notice made), its call-log row read by the call log's sync. The sample phone's screens read and see from there
//   (`DemoShellSource.readScreen`).
// - Deterministic: the same `nowMs` and text give the same envelopes; times are minutes before `nowMs`.
// - What it shows: five contacts and an organization (two favourites), eight calls with exactly one missed call (not
//   seen yet) and one withheld caller, five conversations with three unread messages, two SIMs, a battery bucket, and
//   a caller for the in-app sample call preview.

import Foundation
import SimCompanionPhone
import SimCompanionProtocol

/// The caller of the in-app sample call preview (U11; never CallKit, no ringtone, no audio session).
public struct DemoCall: Equatable, Sendable {
    public let name: String
    public let number: String
    /// The SIM it comes in on (`DeviceStatus.sims` index).
    public let simIndex: Int
}

public struct DemoDataset: Equatable {
    /// The documented sample one-time code (COPY-RULES.md section 2): the only code-like text of the sample phone.
    public static let sampleCode = "123 456"

    public let nowMs: UInt64
    /// In the order the store is fed: contacts, call log, messages, then the Android phone's status.
    public let envelopes: [SCv1_Envelope]
    public let deviceStatus: SCv1_DeviceStatus
    public let sampleCall: DemoCall

    /// Whether [number] is in the fictional range: +1, an area code (2–9 first), exchange 555, line 0100…0199.
    /// Separators are ignored (`PhoneFormat.dialString`); anything else is not fictional.
    public static func isFictional(_ number: String) -> Bool {
        let d = Array(PhoneFormat.dialString(number))
        guard d.count == 12, d[0] == "+", d[1] == "1" else { return false }
        let national = d[2...]
        guard national.allSatisfy({ $0.isASCII && $0.isNumber }), let first = national.first, first >= "2" else { return false }
        let exchange = String(d[5..<8]), line = Int(String(d[8..<12])) ?? -1
        return exchange == "555" && (100...199).contains(line)
    }

    /// The sample phone's data for [nowMs] (ms since 1970). [text] returns a Shell table value (`demo.*`).
    public init(nowMs: UInt64, text: (ShellKey) -> String) {
        self.nowMs = nowMs
        let minute: UInt64 = 60_000
        func ago(_ minutes: UInt64) -> UInt64 { nowMs > minutes * minute ? nowMs - minutes * minute : 1 }

        // SIMs: two, so SIM badges and choosers show.
        let personal = Data("sample-sim-1".utf8), work = Data("sample-sim-2".utf8)
        var sim1 = SCv1_SimStatus()
        sim1.simRef = personal
        sim1.userLabel = text(.demoSimPersonal)
        sim1.carrierName = text(.demoCarrier)
        sim1.slotIndex = 0
        sim1.signalLevel = 3
        sim1.serviceState = .inService
        sim1.defaultForCalls = true
        sim1.defaultForSms = true
        var sim2 = SCv1_SimStatus()
        sim2.simRef = work
        sim2.userLabel = text(.demoSimWork)
        sim2.carrierName = text(.demoCarrier)
        sim2.slotIndex = 1
        sim2.signalLevel = 2
        sim2.serviceState = .inService
        var status = SCv1_DeviceStatus()
        status.batteryPercent = 60
        status.charging = false
        status.sims = [sim1, sim2]
        status.rolesHeld = [.dialer, .sms]
        status.features = [.smsSync, .smsEvents, .smsSend, .callEvents, .callControl, .callDial, .contactsSync, .callLogSync]
        status.revision = 1
        deviceStatus = status

        // Numbers: one line each in 555-0100…0199.
        let maya = Self.number(101), omar = Self.number(102), lina = Self.number(103), daniel = Self.number(104)
        let grace = Self.number(105), library = Self.number(110), codeSender = Self.number(150)
        let stranger = Self.number(177)

        // Contacts (stored the way Android keeps them: with separators).
        func phone(_ n: String, _ t: SCv1_PhoneType) -> SCv1_ContactPhone {
            var p = SCv1_ContactPhone()
            p.number = n
            p.type = t
            return p
        }
        func contact(_ id: UInt64, _ name: ShellKey?, organization: ShellKey? = nil, _ phones: [SCv1_ContactPhone],
                     starred: Bool = false) -> SCv1_Contact {
            var c = SCv1_Contact()
            c.id = id
            if let name { c.displayName = text(name) }
            if let organization { c.organization = text(organization) }
            c.phones = phones
            c.starred = starred
            c.revision = 1
            return c
        }
        var contacts = SCv1_ContactsPage()
        contacts.contacts = [
            contact(1, .demoContactA, [phone(Self.stored(maya), .mobile)], starred: true),
            contact(2, .demoContactB, [phone(Self.stored(omar, style: .parenthesised), .mobile)]),
            contact(3, .demoContactC, [phone(lina, .mobile), phone(Self.stored(Self.number(113)), .work)], starred: true),
            contact(4, .demoContactD, [phone(Self.stored(daniel), .work)]),
            contact(5, .demoContactE, [phone(Self.stored(grace), .home)]),
            contact(6, nil, organization: .demoContactOrganization, [phone(Self.stored(library), .main)]),
        ]
        contacts.nextCursor = Data([1])

        // Call history: exactly one missed call, one withheld caller.
        func call(_ id: UInt64, _ number: String, _ t: SCv1_CallLogType, minutesAgo: UInt64, seconds: UInt32, sim: Data,
                  presentation: SCv1_NumberPresentation = .allowed) -> SCv1_CallLogEntry {
            var c = SCv1_CallLogEntry()
            c.id = id
            c.number = presentation == .allowed ? number : ""
            c.presentation = presentation
            c.type = t
            c.startedMs = ago(minutesAgo)
            c.durationS = seconds
            c.simRef = sim
            c.isNew = t == .missed
            return c
        }
        var calls = SCv1_CallLogPage()
        calls.entries = [
            call(1, maya, .outgoing, minutesAgo: 25, seconds: 184, sim: personal),
            call(2, lina, .missed, minutesAgo: 62, seconds: 0, sim: personal),
            call(3, omar, .incoming, minutesAgo: 190, seconds: 425, sim: personal),
            call(4, "", .incoming, minutesAgo: 1_500, seconds: 61, sim: personal, presentation: .restricted),
            call(5, daniel, .incoming, minutesAgo: 1_560, seconds: 722, sim: work),
            call(6, grace, .outgoing, minutesAgo: 2_900, seconds: 95, sim: work),
            call(7, library, .outgoing, minutesAgo: 5_800, seconds: 47, sim: personal),
            call(8, stranger, .incoming, minutesAgo: 8_700, seconds: 33, sim: personal),
        ]
        calls.nextCursor = Data([1])

        // Messages: five conversations, three unread received messages (two from Lina, the sample code).
        func sms(_ id: UInt64, thread: UInt64, _ address: String, _ body: String, _ box: SCv1_SmsBox, minutesAgo: UInt64,
                 read: Bool, sim: Data) -> SCv1_SmsMessage {
            var m = SCv1_SmsMessage()
            m.id = id
            m.threadID = thread
            m.address = address
            m.body = body
            m.box = box
            m.timestampMs = ago(minutesAgo)
            m.read = read
            m.simRef = sim
            m.segmentCount = 1
            return m
        }
        let code = text(.demoMessageCode)
            .replacingOccurrences(of: "%1$@", with: String(PhoneFormat.lri) + Self.sampleCode + String(PhoneFormat.pdi))
        var page = SCv1_SmsPage()
        page.messages = [
            sms(1, thread: 1, omar, text(.demoMessageC1), .inbox, minutesAgo: 4_300, read: true, sim: personal),
            sms(2, thread: 2, daniel, text(.demoMessageD1), .inbox, minutesAgo: 1_480, read: true, sim: work),
            sms(3, thread: 2, daniel, text(.demoMessageD2), .sent, minutesAgo: 1_470, read: true, sim: work),
            sms(4, thread: 3, maya, text(.demoMessageA1), .inbox, minutesAgo: 130, read: true, sim: personal),
            sms(5, thread: 3, maya, text(.demoMessageA2), .sent, minutesAgo: 120, read: true, sim: personal),
            sms(6, thread: 4, lina, text(.demoMessageB1), .inbox, minutesAgo: 45, read: false, sim: personal),
            sms(7, thread: 4, lina, text(.demoMessageB2), .inbox, minutesAgo: 44, read: false, sim: personal),
            sms(8, thread: 5, codeSender, code, .inbox, minutesAgo: 2, read: false, sim: personal),
        ]
        page.nextCursor = Data([1])

        envelopes = [
            Self.envelope(correlation: 1) { $0.contactsPage = contacts },
            Self.envelope(correlation: 2) { $0.callLogPage = calls },
            Self.envelope(correlation: 3) { $0.smsPage = page },
            Self.envelope(correlation: nil) { $0.deviceStatus = status },
        ]
        sampleCall = DemoCall(name: text(.demoContactE), number: grace, simIndex: 0)

        for n in numbers { precondition(Self.isFictional(n), "sample phone number outside 555-0100…0199") }
    }

    /// A new store holding the sample phone's data: separate from the live one, with a memory-only notice mark and
    /// memory-only read marks. Its read state is the live store's once its syncs are over (NF-3): every made-up text is
    /// held, so the texts can be counted from; the missed call is not seen yet, as its `missed_call` would have noted
    /// it, and its call-log row was written and read by the call log's sync, so the call log's Recents can see it.
    public func makeStore() -> ConversationStore {
        let now = nowMs
        let store = ConversationStore(noticeMarks: MemorySmsNoticeMarkStore(), readMarks: MemoryReadMarksStore(),
                                      nowMs: { now })
        for e in envelopes { store.observe(e, authenticated: true) }
        let read = store.readState
        for ref in missedCallRefs { read.noteMissedCall(ref) }
        read.callLogChanged() // its row is written (the call log's `dataset_changed`)
        read.callLogRequested() // the call log's sync reads it
        read.callLogSynced()
        read.textsSettled() // its SMS sync is over: every made-up text is held
        return store
    }

    /// The `call_ref` of each missed call of the call log, as its `missed_call` would carry it (the gateway's random id;
    /// here a fixed made-up one per row): what NF-3 counts as not seen until the sample phone's Recents is shown.
    public var missedCallRefs: [Data] {
        envelopes.flatMap { e -> [Data] in
            guard case .callLogPage(let p)? = e.body else { return [] }
            return p.entries.filter { $0.type == .missed }.map { Data("sample-call-\($0.id)".utf8) }
        }
    }

    /// Every number in the data: contact phones, call log, message addresses, the sample caller.
    public var numbers: [String] {
        var out: [String] = []
        for e in envelopes {
            switch e.body {
            case .contactsPage(let p)?: out += p.contacts.flatMap { $0.phones.map(\.number) }
            case .callLogPage(let p)?: out += p.entries.map(\.number).filter { !$0.isEmpty }
            case .smsPage(let p)?: out += p.messages.map(\.address)
            default: break
            }
        }
        return out + [sampleCall.number]
    }

    /// Every text the sample phone shows from its data: names, organizations, SIM labels, carriers, message bodies.
    public var texts: [String] {
        var out: [String] = []
        for e in envelopes {
            switch e.body {
            case .contactsPage(let p)?: out += p.contacts.flatMap { [$0.displayName, $0.organization] }
            case .smsPage(let p)?: out += p.messages.map(\.body)
            case .deviceStatus(let s)?: out += s.sims.flatMap { [$0.userLabel, $0.carrierName] }
            default: break
            }
        }
        return out.filter { !$0.isEmpty } + [sampleCall.name]
    }

    // MARK: Building blocks

    /// +1 202 555 0[line], E.164 (no separators), as Android lists call log and SMS addresses.
    static func number(_ line: Int) -> String {
        let digits = String(line)
        return "+1202555" + String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }

    enum StoredStyle { case dashed, parenthesised }

    /// A number as a contact stores it, with separators.
    static func stored(_ e164: String, style: StoredStyle = .dashed) -> String {
        let d = Array(e164.dropFirst(2))
        let area = String(d[0..<3]), exchange = String(d[3..<6]), line = String(d[6..<10])
        switch style {
        case .dashed: return "+1 \(area)-\(exchange)-\(line)"
        case .parenthesised: return "+1 (\(area)) \(exchange)-\(line)"
        }
    }

    /// A gateway-to-companion envelope on the bulk channel (a page answers request [correlation]).
    static func envelope(correlation: UInt8?, _ body: (inout SCv1_Envelope) -> Void) -> SCv1_Envelope {
        var e = SCv1_Envelope()
        e.protocolMajor = 1
        e.protocolMinor = UInt32(CatalogueLimits.protocolMinor)
        e.direction = .gatewayToCompanion
        e.channel = correlation == nil ? .control : .bulk
        if let correlation { e.correlationID = Data(repeating: correlation, count: 16) }
        body(&e)
        return e
    }
}
