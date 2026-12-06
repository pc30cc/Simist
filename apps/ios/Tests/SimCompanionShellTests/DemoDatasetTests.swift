// Host tests of the sample phone (D17-UI-PLAN.md section 4, rule 6; COPY-RULES.md section 6): its data is synthetic,
// deterministic and valid catalogue data, built into a separate memory-only store without a single notice; every
// number is in +1 NPA 555-0100…0199; the only code-like text is the sample code "123 456"; everything it shows is
// flagged as sample; it has no command path (no CommandClient or PhoneCenter anywhere in it), its actions do nothing
// and say so, emergency numbers still go to this iPhone's own Phone app, and a live call leaves it.
//
// The English text comes from the intent comments of ShellKey.swift until the Shell tables exist (U4); every
// `*.lproj/Shell.strings` found then is checked the same way, so a translated sample text with digits fails here.

import Foundation
import SimCompanionPhone
import SimCompanionProtocol
import SimCompanionShell
import Testing

/// The English intent after each `case … = "key" // text` line of ShellKey.swift: key → text.
func shellKeyIntents() throws -> [String: String] {
    let url = shellRepoRoot.appendingPathComponent("apps/ios/Sources/SimCompanionShell/ShellKey.swift")
    var out: [String: String] = [:]
    for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("case "), let eq = t.range(of: " = \""), let close = t[eq.upperBound...].firstIndex(of: "\""),
              let slash = t.range(of: "// ", range: close..<t.endIndex) else { continue }
        out[String(t[eq.upperBound..<close])] = String(t[slash.upperBound...])
    }
    return out
}

/// `"key" = "value";` lines of a .strings file (enough for the shell's tables: one entry per line, \" \\ \n escapes).
func parseStrings(_ text: String) -> [String: String] {
    var out: [String: String] = [:]
    for line in text.split(separator: "\n") {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("\""), t.hasSuffix(";") else { continue }
        var parts: [String] = []
        var cur = "", inQuote = false, escaped = false
        for ch in t {
            if escaped {
                cur.append(ch == "n" ? "\n" : ch)
                escaped = false
            } else if ch == "\\" && inQuote {
                escaped = true
            } else if ch == "\"" {
                if inQuote { parts.append(cur); cur = "" }
                inQuote.toggle()
            } else if inQuote {
                cur.append(ch)
            }
        }
        if parts.count == 2 { out[parts[0]] = parts[1] }
    }
    return out
}

/// The Shell tables that exist now, by lproj name (none before U4).
func shellTables() throws -> [String: [String: String]] {
    let dir = shellRepoRoot.appendingPathComponent("apps/ios/App/SimCompanion")
    var out: [String: [String: String]] = [:]
    for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where name.hasSuffix(".lproj") {
        let url = dir.appendingPathComponent(name).appendingPathComponent("Shell.strings")
        if let text = try? String(contentsOf: url, encoding: .utf8) { out[name] = parseStrings(text) }
    }
    return out
}

private let now: UInt64 = 1_800_000_000_000

private func english() throws -> (ShellKey) -> String {
    let intents = try shellKeyIntents()
    return { intents[$0.rawValue] ?? $0.rawValue }
}

/// +1, an area code starting 2–9, 555, 0100…0199; written without separators. Independent of `isFictional`.
private func inFictionalRange(_ number: String) -> Bool {
    let digits = number.filter { !" -().".contains($0) }
    return digits.range(of: #"^\+1[2-9][0-9]{2}5550(1[0-9]{2})$"#, options: .regularExpression) != nil
}

private func typeNames(_ value: Any, depth: Int) -> [String] {
    var out = [String(reflecting: type(of: value))]
    guard depth > 0 else { return out }
    for c in Mirror(reflecting: value).children { out += typeNames(c.value, depth: depth - 1) }
    return out
}

@Suite struct DemoDatasetTests {
    @Test func theDataIsDeterministicForAFixedNow() throws {
        let text = try english()
        let a = DemoDataset(nowMs: now, text: text), b = DemoDataset(nowMs: now, text: text)
        #expect(a == b)
        #expect(try a.envelopes.map { try $0.serializedData() } == b.envelopes.map { try $0.serializedData() })
        // A later "now" moves every time by the same amount and changes nothing else.
        let later = DemoDataset(nowMs: now + 3_600_000, text: text)
        #expect(later.texts == a.texts && later.numbers == a.numbers)
        let times = { (d: DemoDataset) -> [UInt64] in
            d.envelopes.flatMap { e -> [UInt64] in
                switch e.body {
                case .smsPage(let p)?: return p.messages.map(\.timestampMs)
                case .callLogPage(let p)?: return p.entries.map(\.startedMs)
                default: return []
                }
            }
        }
        #expect(zip(times(later), times(a)).allSatisfy { $0 - $1 == 3_600_000 })
        #expect(times(a).allSatisfy { $0 > 0 && $0 < now })
    }

    @Test func theStoreIsBuiltThroughObserveWithoutANoticeAndWithAMemoryOnlyMark() throws {
        let d = DemoDataset(nowMs: now, text: try english())
        // The same envelopes into a fresh store: pages and the status notify nothing.
        let fresh = ConversationStore(noticeMarks: MemorySmsNoticeMarkStore(), nowMs: { now })
        for e in d.envelopes { #expect(fresh.observe(e, authenticated: true).isEmpty) }
        let s = d.makeStore()
        #expect(s.conversations == fresh.conversations && s.recents == fresh.recents && s.contactList == fresh.contactList)
        #expect(s.conversations.count == 5 && s.recents.count == 8 && s.contactList.count == 6)
        #expect(ThreadListPresenter.unreadCount(s) == 3)
        #expect(s.name(for: "+1 202 555 0101") == "Maya")
        let marks = Mirror(reflecting: s).children.first { $0.label == "noticeMarks" }?.value
        #expect(marks is MemorySmsNoticeMarkStore)
        #expect(d.envelopes.filter { if case .deviceStatus? = $0.body { return true } else { return false } }.count == 1)
    }

    @Test func twoStoresNeverShareState() throws {
        let d = DemoDataset(nowMs: now, text: try english())
        let a = d.makeStore(), b = d.makeStore(), fresh = d.makeStore()
        func marks(_ s: ConversationStore) -> AnyObject? {
            Mirror(reflecting: s).children.first { $0.label == "noticeMarks" }?.value as AnyObject?
        }
        #expect(marks(a) != nil && marks(a) !== marks(b))
        func same(_ x: ConversationStore, _ y: ConversationStore) -> Bool {
            x.conversations == y.conversations && x.recents == y.recents && x.contactList == y.contactList
                && x.outgoing == y.outgoing && x.missedCalls == y.missedCalls
        }
        // A new received message, a send and a missed call told to one store leave the other as the dataset built it.
        var ev = SCv1_SmsEvent()
        ev.kind = .received
        ev.eventSeq = 1
        ev.message.id = 9_001
        ev.message.address = "+12025550150"
        ev.message.body = "Synthetic test text"
        ev.message.box = .inbox
        ev.message.timestampMs = now - 1_000
        var event = SCv1_Envelope()
        event.smsEvent = ev
        #expect(!a.observe(event, authenticated: true).isEmpty)
        a.addOutgoing(OutgoingMessage(operationID: Data([7]), address: "+12025550151", body: "Synthetic send", createdMs: now))
        var missed = SCv1_MissedCall()
        missed.callRef = Data([9])
        missed.number = "+12025550152"
        missed.presentation = .allowed
        var call = SCv1_Envelope()
        call.missedCall = missed
        #expect(!a.observe(call, authenticated: true).isEmpty)
        #expect(!same(a, fresh))
        #expect(same(b, fresh))
        #expect(ThreadListPresenter.unreadCount(a) == 4 && ThreadListPresenter.unreadCount(b) == 3)
        // Clearing one (it also forgets its notice mark) leaves the other whole.
        a.clear()
        #expect(a.conversations.isEmpty && a.recents.isEmpty && a.contactList.isEmpty && a.outgoing.isEmpty)
        #expect(same(b, fresh))
        #expect(b.name(for: "+1 202 555 0101") == "Maya")
    }

    @Test func everyNumberIsInTheFictionalRange() throws {
        let d = DemoDataset(nowMs: now, text: try english())
        #expect(d.numbers.count >= 15)
        for n in d.numbers { #expect(inFictionalRange(n), "\(n)") }
        // Also every address and number in the envelopes themselves, whatever `numbers` collects.
        for e in d.envelopes {
            switch e.body {
            case .smsPage(let p)?: for m in p.messages { #expect(inFictionalRange(m.address), "\(m.address)") }
            case .callLogPage(let p)?:
                for c in p.entries where !c.number.isEmpty { #expect(inFictionalRange(c.number), "\(c.number)") }
            case .contactsPage(let p)?: for c in p.contacts { for ph in c.phones { #expect(inFictionalRange(ph.number)) } }
            default: break
            }
        }
        #expect(inFictionalRange(d.sampleCall.number))
    }

    @Test func theFictionalRangeGuardRejectsEverythingElse() {
        for ok in ["+12025550100", "+12025550199", "+1 202-555-0150", "+1 (415) 555-0123", "+1 900 555 0101"] {
            #expect(DemoDataset.isFictional(ok), "\(ok)")
        }
        for bad in ["+12025550200", "+12025550099", "+12025550999", "+12025551000", "+12025560150", "+12025450150",
                    "+442025550150", "2025550150", "12025550150", "+11025550150", "+10025550150", "+120255501500",
                    "+1202555015", "+1202555015a", "+1202555*150", "", "+"] {
            #expect(!DemoDataset.isFictional(bad), "\(bad)")
        }
    }

    @Test func theOnlyCodeLikeTextIsTheSampleCode() throws {
        var lookups: [(String, (ShellKey) -> String)] = [("ShellKey intents", try english())]
        for (lang, table) in try shellTables().sorted(by: { $0.key < $1.key }) {
            let fallback = try english()
            lookups.append((lang, { table[$0.rawValue] ?? fallback($0) }))
        }
        for (name, text) in lookups {
            let d = DemoDataset(nowMs: now, text: text)
            var codeBodies = 0
            for t in d.texts {
                let digits = String(t.filter(\.isNumber))
                if digits.isEmpty {
                    #expect(OTPExtractor.find(t) == nil, "\(name): \(t)")
                    continue
                }
                // The sample code, in ASCII digits inside a left-to-right isolate, and no other digit.
                codeBodies += 1
                #expect(digits == "123456", "\(name): \(t)")
                #expect(t.contains("\u{2066}" + DemoDataset.sampleCode + "\u{2069}"), "\(name): \(t)")
            }
            #expect(codeBodies == 1, "\(name)")
        }
        // In English the code is found as a one-time code, so the thread can offer "Copy code".
        let d = DemoDataset(nowMs: now, text: try english())
        let code = d.texts.first { $0.contains(DemoDataset.sampleCode) }!
        #expect(OTPExtractor.extract(code) == "123456")
        #expect(DemoDataset.sampleCode == "123 456")
    }

    @Test func theSampleShowsWhatTheScreensNeed() throws {
        let d = DemoDataset(nowMs: now, text: try english())
        let s = d.makeStore()
        #expect(s.recents.filter { CallKind.of($0.type).isMissed }.count == 1) // exactly one missed call
        #expect(s.recents.filter { $0.presentation == .restricted }.count == 1)
        #expect(s.contactList.filter(\.starred).count == 2)
        #expect(d.deviceStatus.sims.count == 2)
        #expect(GatewayReport(d.deviceStatus).showsSimChoice)
        #expect(GatewayReport(d.deviceStatus).battery == .high)
        #expect(!d.deviceStatus.features.contains(.ussd) && !d.deviceStatus.features.contains(.smsModify))
        #expect(ContactsPresenter.contact(matching: d.sampleCall.number, in: s.contactList) != nil)
        #expect(d.deviceStatus.sims.indices.contains(d.sampleCall.simIndex))
    }

    @Test func everyEnvelopeIsValidCatalogueData() throws {
        let d = DemoDataset(nowMs: now, text: try english())
        for e in d.envelopes {
            let body = try #require(e.body)
            #expect(e.direction == .gatewayToCompanion && e.protocolMajor == 1)
            if let name = CatalogueValidator.name(body) {
                #expect(CatalogueValidator.admitted(name, e), "\(name)")
                #expect(CatalogueValidator.violation(name, body, e) == nil, "\(name)")
            } else if case .deviceStatus(let status) = body {
                #expect(status.batteryPercent <= 100 && status.batteryPercent % 5 == 0)
                #expect(status.sims.count <= ProtocolLimits.maxSims)
                #expect(Set(status.sims.map(\.simRef)).count == status.sims.count)
                for sim in status.sims {
                    #expect((ProtocolLimits.minSimRefBytes...ProtocolLimits.maxSimRefBytes).contains(sim.simRef.count))
                    #expect(sim.userLabel.count <= ProtocolLimits.maxSimLabelChars && sim.serviceState != .unspecified)
                }
                #expect(CatalogueValidator.deviceStatusExtension(status) == nil)
            } else {
                Issue.record("unexpected body \(body)")
            }
        }
    }
}

@MainActor @Suite struct DemoShellSourceTests {
    private func source() throws -> DemoShellSource { DemoShellSource(nowMs: now, text: try english()) }

    @Test func everythingItShowsIsFlaggedSample() throws {
        let src = try source()
        #expect(src.isSample)
        #expect(src.featureContext == .sample)
        #expect(src.banner == SampleBanner() && src.banner?.dismissible == false)
        #expect(src.banner?.text == .sampleBanner && src.banner?.exit == .sampleExit)
        let ctx = src.listContext(region: nil)
        #expect(ctx.sample)
        let recents = RecentsPresenter().list(src.store, context: ctx)
        let contacts = ContactsPresenter().sections(src.store, context: ctx)
        let threads = ThreadListPresenter().list(src.store, context: ctx)
        #expect(recents.rows.count == 8 && threads.rows.count == 5 && !contacts.rows.isEmpty)
        #expect(recents.rows.allSatisfy { $0.isSample })
        #expect(contacts.rows.allSatisfy { $0.rows.allSatisfy { $0.isSample } })
        #expect(threads.rows.allSatisfy { $0.isSample })
        #expect(src.store.contactList.allSatisfy { ContactsPresenter().detail($0, context: ctx).isSample })
        // Built features show their made-up data; call audio on this iPhone and USSD stay "Not yet".
        for f in ShellFeature.readyList {
            let a = f.availability(src.featureContext)
            #expect(a == (f == .callAudioOnIPhone || f == .ussdCodes ? .notYet : .sample), "\(f)")
        }
        #expect(recents.note == nil && threads.note == nil && recents.rows.allSatisfy { $0.number == nil || $0.callBack == .available })
        #expect(src.card == .reported(GatewayReport(src.dataset.deviceStatus)))
        // Its own pill: never "Linked", and no "Using your saved pairing" line about a pairing it cannot see.
        #expect(src.badge == .sample && src.badge.word == .statusSample && src.badge.detail == nil)
    }

    @Test func itHasNoCommandPath() throws {
        let src = try source()
        let children = Mirror(reflecting: src).children.compactMap(\.label)
        #expect(Set(["isSample", "dataset", "store"]).isSubset(of: Set(children)), "\(children)")
        let names = typeNames(src, depth: 4)
        #expect(names.contains { $0.hasSuffix("ConversationStore") }) // the walk does reach the store
        for forbidden in ["CommandClient", "PhoneCenter", "CallController", "LocalNotifier", "LinkSessionModel",
                          "CompanionLinkService", "SharedCentral", "CXProvider", "UNUserNotificationCenter"] {
            #expect(!names.contains { $0.contains(forbidden) }, "\(forbidden)")
        }
    }

    @Test func actionsDoNothingAndSaySo() throws {
        let src = try source()
        let before = (src.store.conversations, src.store.recents, src.store.contactList, src.store.outgoing)
        let number = src.dataset.sampleCall.number
        #expect(src.call(number, sim: nil) == .sampleNothingDone(.sampleNoCall))
        #expect(src.perform(.call(number: number, sim: Data("sample-sim-2".utf8))) == .sampleNothingDone(.sampleNoCall))
        #expect(src.perform(.sendText(to: number, body: "Hello", sim: nil)) == .sampleNothingDone(.sampleNothingSent))
        #expect(src.perform(.deleteCopies) == .sampleNothingDone(.sampleNothingDeleted))
        #expect(src.perform(.forgetPhone) == .sampleNothingDone(.sampleNothingDeleted))
        #expect(src.perform(.refresh) == .ignored)
        #expect(src.perform(.loadOlderMessages) == .ignored)
        #expect(src.store.conversations == before.0 && src.store.recents == before.1 && src.store.contactList == before.2)
        #expect(src.store.outgoing == before.3 && src.store.outgoing.isEmpty)
    }

    @Test func emergencyNumbersGoToThisIPhonesOwnPhoneAppInTheSamplePhoneToo() throws {
        let src = try source()
        for n in ["112", "911", "۱۱۰", "1 1 2"] {
            guard case .useOwnPhoneApp(let url, let message) = src.call(n, sim: nil) else {
                Issue.record("\(n) was not routed to the own Phone app")
                continue
            }
            #expect(url == "tel:" + PhoneFormat.dialString(n) && message == .emergencyUseOwnPhoneApp)
        }
    }

    @Test func aLiveCallLeavesTheSamplePhone() {
        #expect(LiveCallRule.liveCallShown(screenCall: true, dialing: false))
        #expect(LiveCallRule.liveCallShown(screenCall: false, dialing: true))
        #expect(!LiveCallRule.liveCallShown(screenCall: false, dialing: false))
        #expect(LiveCallRule.mode(.sample, liveCallShown: true) == .live)
        #expect(LiveCallRule.mode(.sample, liveCallShown: false) == .sample)
        #expect(LiveCallRule.mode(.live, liveCallShown: true) == .live)
        #expect(LiveCallRule.samplePreview(liveCallShown: true) == .unavailable(.samplePreviewDuringCall))
        #expect(LiveCallRule.samplePreview(liveCallShown: false) == .available)
    }
}
