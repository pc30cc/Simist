// Host tests of switch 3's pure logic (D22, ADR-0010 B1; MESSAGES.md §5.3 "Companion behaviour: the contacts list for
// the Contacts app"): the mapper from the gateway's `Contact`, the planner that applies a complete re-read and never
// empties the list, the extension's content and change paging, the shared file and the re-read driver. Synthetic data
// only: made-up names, numbers in the fictional +1 555-0100xx range.

import Foundation
@testable import SimCompanionPhone
import SimCompanionProtocol
import Testing

private func number(_ n: Int) -> String { String(format: "+15550100%02d", n) }

private func stable(_ n: UInt8) -> Data { Data(repeating: n, count: CatalogueLimits.contactStableIdBytes) }

private func contact(_ id: UInt64, _ name: String, stableID: Data? = nil, phones: [(String, SCv1_PhoneType, String)]? = nil,
                     organization: String = "", revision: UInt64 = 1) -> SCv1_Contact {
    var c = SCv1_Contact()
    c.id = id
    c.displayName = name
    c.organization = organization
    c.revision = revision
    c.stableID = stableID ?? stable(UInt8(truncatingIfNeeded: id))
    for (n, t, l) in phones ?? [(number(Int(id % 100)), .mobile, "")] {
        var p = SCv1_ContactPhone()
        p.number = n
        p.type = t
        p.label = l
        c.phones.append(p)
    }
    return c
}

private func book(_ n: Int) -> [SCv1_Contact] { (1...n).map { contact(UInt64($0), "Test Person \($0)") } }

private func stored(_ read: [SCv1_Contact], scope: String = "aaaaaaaaaaaaaaaa", nowMs: UInt64 = 1_000) -> ProvidedContactList {
    guard case .store(let l, _, _, _) = ProvidedContactsPlanner.apply(read: read, to: nil, nowMs: nowMs, newScope: { scope })
    else { fatalError("no list") }
    return l
}

private func applied(_ read: [SCv1_Contact], to list: ProvidedContactList, nowMs: UInt64 = 2_000) -> ProvidedContactList {
    guard case .store(let l, _, _, _) = ProvidedContactsPlanner.apply(read: read, to: list, nowMs: nowMs) else {
        fatalError("kept")
    }
    return l
}

@Suite struct ProvidedContactsMapperTests {
    @Test func idsComeFromTheStableIdScopedToTheList() {
        let a = ProvidedContactsMapper.item(contact(7, "Test Person A", stableID: stable(0xab)), scope: "s1")
        #expect(a.id == "s1.s." + String(repeating: "ab", count: 16))
        #expect(a.gatewayID == 7)
        let b = ProvidedContactsMapper.item(contact(7, "Test Person A", stableID: stable(0xab)), scope: "s2")
        #expect(a.id != b.id, "another pairing's list: other ids")
        // No stable id (an older gateway, no lookup key) or a malformed one: the gateway id, still scoped.
        #expect(ProvidedContactsMapper.item(contact(9, "Test Person B", stableID: Data()), scope: "s1").id == "s1.g.9")
        #expect(ProvidedContactsMapper.item(contact(9, "Test Person B", stableID: Data([1, 2, 3])), scope: "s1").id == "s1.g.9")
    }

    @Test func phonesKeepTheirKindAndOnlyCustomKeepsALabel() {
        let c = contact(3, "Test Person C", phones: [
            (number(1), .mobile, ""), (number(2), .home, ""), (number(3), .work, ""), (number(4), .main, ""),
            (number(5), .other, ""), (number(6), .custom, "Studio"), (number(7), .custom, ""), ("", .mobile, ""),
        ])
        let i = ProvidedContactsMapper.item(c, scope: "s")
        #expect(i.phones.map(\.kind) == ["mobile", "home", "work", "main", "other", "custom", "other"])
        #expect(i.phones.map(\.label) == ["", "", "", "", "", "Studio", ""])
        #expect(i.phones.map(\.number) == (1...7).map(number))
        #expect(Set(i.phones.map(\.kind)).isSubset(of: ProvidedContactPhone.kinds))
    }

    @Test func anOrganizationWithoutANameIsShownAsOne() {
        let i = ProvidedContactsMapper.item(contact(4, "", organization: "Test Company"), scope: "s")
        #expect(i.isOrganization)
        #expect(!ProvidedContactsMapper.item(contact(5, "Test Person E", organization: "Test Company"), scope: "s").isOrganization)
    }

    @Test func scopesAreRandomHex() {
        let a = ProvidedContactsMapper.newScope()
        #expect(a.count == 16 && a.allSatisfy { $0.isHexDigit })
        #expect(a != ProvidedContactsMapper.newScope())
    }

    @Test func oneItemPerIdAtMostTheBoundByGatewayId() {
        var read = book(3)
        read.append(contact(10, "Test Duplicate", stableID: stable(2))) // the same person twice: the lower gateway id wins
        read.append(contact(11, "", stableID: stable(0x33), phones: [])) // nothing to show
        let items = ProvidedContactsMapper.items(read, scope: "s")
        #expect(items.map(\.gatewayID) == [1, 2, 3])
        let many = (1...(ProvidedContactsPlanner.maxItems + 20)).map {
            contact(UInt64($0), "Test Person \($0)", stableID: Data())
        }
        let capped = ProvidedContactsMapper.items(many.reversed(), scope: "s")
        #expect(capped.count == ProvidedContactsPlanner.maxItems)
        #expect(capped.last?.gatewayID == UInt64(ProvidedContactsPlanner.maxItems))
    }
}

@Suite struct ProvidedContactsPlannerTests {
    @Test func aFirstReadMakesAListWithANewScope() {
        let plan = ProvidedContactsPlanner.apply(read: book(3), to: nil, nowMs: 5, newScope: { "0123456789abcdef" })
        guard case .store(let l, let updated, let deleted, let changed) = plan else { Issue.record("kept"); return }
        #expect((updated, deleted, changed) == (3, 0, true))
        #expect(l.scope == "0123456789abcdef" && l.generation == 1 && l.logBase == 1 && l.changes.isEmpty)
        #expect(l.items.map(\.id) == l.items.map(\.id).sorted())
        #expect(l.items.allSatisfy { $0.id.hasPrefix("0123456789abcdef.") })
        #expect(l.readAtMs == 5)
    }

    @Test func anEmptyOrRefusedReadNeverDeletes() {
        let list = stored(book(3))
        #expect(ProvidedContactsPlanner.apply(read: [], to: list, nowMs: 9) == .keep(.emptyRead))
        #expect(ProvidedContactsPlanner.apply(read: [], to: nil, nowMs: 9) == .keep(.emptyRead))
        let blank = contact(1, "", stableID: stable(1), phones: [])
        #expect(ProvidedContactsPlanner.apply(read: [blank], to: list, nowMs: 9) == .keep(.emptyRead))
    }

    @Test func editsAdditionsAndDeletionsMakeOneGeneration() {
        let list = stored(book(3))
        var read = book(3)
        read[0].displayName = "Test Person 1 Edited"
        read.remove(at: 1) // contact 2 deleted on Android
        read.append(contact(4, "Test Person 4"))
        let plan = ProvidedContactsPlanner.apply(read: read, to: list, nowMs: 7)
        guard case .store(let l, let updated, let deleted, let changed) = plan else { Issue.record("kept"); return }
        #expect((updated, deleted, changed) == (2, 1, true))
        #expect(l.generation == 2 && l.scope == list.scope && l.readAtMs == 7)
        #expect(l.items.map(\.gatewayID).sorted() == [1, 3, 4])
        let id = { (n: UInt64) in ProvidedContactsMapper.item(contact(n, ""), scope: list.scope).id }
        #expect(l.changes == [ProvidedContactList.Change(generation: 2, updated: [id(1), id(4)].sorted(), deleted: [id(2)])])
    }

    @Test func anUnchangedReadOnlyRecordsItsTime() {
        let list = stored(book(3))
        let plan = ProvidedContactsPlanner.apply(read: book(3).reversed(), to: list, nowMs: 99)
        guard case .store(let l, 0, 0, false) = plan else { Issue.record("\(plan)"); return }
        var expected = list
        expected.readAtMs = 99
        #expect(l == expected)
    }

    @Test func aReaggregatedContactKeepsItsItem() {
        let list = stored([contact(5, "Test Person R", stableID: stable(0x55))])
        // Android gave the same person a new aggregate id; the stable id (from the lookup key) is the same.
        let l = applied([contact(42, "Test Person R", stableID: stable(0x55))], to: list)
        #expect(l.items.map(\.id) == list.items.map(\.id))
        #expect(l.items.first?.gatewayID == 42)
        #expect(l.changes.last?.deleted == [], "updated in place, never deleted and added")
    }

    @Test func theLogStaysBoundedAndMovesItsBase() {
        var list = stored(book(2))
        for i in 0..<(ProvidedContactList.maxChanges + 8) {
            var read = book(2)
            read[0].displayName = "Test Person 1 v\(i)"
            list = applied(read, to: list)
        }
        #expect(list.changes.count == ProvidedContactList.maxChanges)
        #expect(list.logBase == list.generation - UInt64(ProvidedContactList.maxChanges))
    }
}

@Suite struct ProvidedContactsPagingTests {
    private typealias P = ProvidedContactsPaging

    @Test func contentComesInPagesOfOneGeneration() {
        let list = stored(book(7))
        guard case .page(let p1, let n1?, nil) = P.content(list, marker: nil, offset: 0, pageSize: 3) else {
            Issue.record("first page"); return
        }
        #expect(p1 == Array(list.items[0..<3]) && n1.offset == 3)
        guard case .page(let p2, let n2?, nil) = P.content(list, marker: n1.marker, offset: n1.offset, pageSize: 3) else {
            Issue.record("second page"); return
        }
        #expect(p2 == Array(list.items[3..<6]))
        guard case .page(let p3, nil, let end?) = P.content(list, marker: n2.marker, offset: n2.offset, pageSize: 3) else {
            Issue.record("last page"); return
        }
        #expect(p3 == [list.items[6]])
        #expect(P.Marker(end) == P.Marker(scope: list.scope, base: 1, target: 1))
        // The app wrote a new generation during the enumeration: the system starts again.
        var read = book(7)
        read[6].displayName = "Test Person 7 Edited"
        #expect(P.content(applied(read, to: list), marker: n2.marker, offset: n2.offset, pageSize: 3) == .expired)
    }

    @Test func noListProvidesNothing() {
        guard case .page(let items, nil, let end?) = P.content(nil, marker: nil, offset: 0, pageSize: 10) else {
            Issue.record("page"); return
        }
        #expect(items.isEmpty)
        #expect(P.changes(nil, anchor: end, offset: 0, batchSize: 10) == .expired)
    }

    @Test func changesFollowTheLogAndEndAtTheCurrentGeneration() {
        let list = stored(book(3))
        let anchor = P.marker(list).data // what didFinishEnumeratingContent gave
        guard case .batch(let none) = P.changes(list, anchor: anchor, offset: 0, batchSize: 10) else {
            Issue.record("no change"); return
        }
        #expect(none.updated.isEmpty && none.deleted.isEmpty && !none.moreComing && P.Marker(none.anchor) == P.marker(list))
        var read = book(3)
        read[2].displayName = "Test Person 3 Edited"
        read.remove(at: 0)
        let next = applied(read, to: list)
        guard case .batch(let b) = P.changes(next, anchor: anchor, offset: 0, batchSize: 10) else {
            Issue.record("batch"); return
        }
        #expect(b.deleted == [list.items.first { $0.gatewayID == 1 }!.id])
        #expect(b.updated.map(\.gatewayID) == [3])
        #expect(!b.moreComing && b.offset == 0 && P.Marker(b.anchor) == P.marker(next))
    }

    @Test func aSeriesOfBatchesKeepsItsTargetWhileNewerGenerationsAreWritten() {
        let list = stored(book(4))
        let anchor = P.marker(list).data
        var read = book(4)
        for i in read.indices { read[i].displayName += " Edited" }
        let gen2 = applied(read, to: list)
        guard case .batch(let b1) = P.changes(gen2, anchor: anchor, offset: 0, batchSize: 3) else {
            Issue.record("b1"); return
        }
        #expect(b1.updated.count == 3 && b1.moreComing && b1.offset == 3)
        // Generation 3 deletes contact 4 before the system asks for the next batch.
        let gen3 = applied(Array(read.prefix(3)), to: gen2)
        guard case .batch(let b2) = P.changes(gen3, anchor: b1.anchor, offset: b1.offset, batchSize: 3) else {
            Issue.record("b2"); return
        }
        #expect(b2.updated.isEmpty && b2.deleted.isEmpty, "contact 4 is gone: generation 3's own change deletes it")
        #expect(!b2.moreComing && P.Marker(b2.anchor) == P.Marker(scope: list.scope, base: 2, target: 2))
        guard case .batch(let b3) = P.changes(gen3, anchor: b2.anchor, offset: 0, batchSize: 3) else {
            Issue.record("b3"); return
        }
        #expect(b3.deleted.count == 1 && b3.updated.isEmpty && P.Marker(b3.anchor) == P.marker(gen3))
    }

    @Test func anchorsOfAnotherListOrBeyondTheLogExpire() {
        var list = stored(book(2))
        let old = P.marker(list).data
        #expect(P.changes(stored(book(2), scope: "bbbbbbbbbbbbbbbb"), anchor: old, offset: 0, batchSize: 5) == .expired)
        #expect(P.changes(list, anchor: Data("garbage".utf8), offset: 0, batchSize: 5) == .expired)
        #expect(P.changes(list, anchor: P.Marker(scope: list.scope, base: 9, target: 9).data, offset: 0, batchSize: 5) == .expired)
        for i in 0..<(ProvidedContactList.maxChanges + 1) {
            var read = book(2)
            read[1].displayName = "Test Person 2 v\(i)"
            list = applied(read, to: list)
        }
        #expect(P.changes(list, anchor: old, offset: 0, batchSize: 5) == .expired, "the log no longer reaches generation 1")
    }
}

@Suite struct ProvidedContactsFileTests {
    @Test func roundTripDamageAndDelete() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sc-provided-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = ProvidedContactsFile(directory: dir)
        #expect(file.read() == .none)
        let list = stored(book(3))
        #expect(file.write(list))
        #expect(file.read() == .list(list))
        #expect(file.load() == list)
        try Data("not json".utf8).write(to: try #require(file.url))
        #expect(file.read() == .unreadable, "a damaged or locked file is never read as no contacts")
        #expect(file.load() == nil)
        file.delete()
        #expect(file.read() == .none)
        #expect(!FileManager.default.fileExists(atPath: try #require(file.url).path))
        #expect(ProvidedContactsFile(directory: nil).read() == .none)
        #expect(!ProvidedContactsFile(directory: nil).write(list))
    }

    /// Review m5: a failed write keeps the earlier (good) file; only a file written but perhaps not excluded from backups
    /// is removed.
    @Test func aFailedWriteKeepsTheEarlierFileAndOnlyAnUnexcludedOneGoes() {
        struct Refused: Error {}
        var removed = 0
        #expect(!ProvidedContactsFile.commit(write: { throw Refused() }, exclude: {}, remove: { removed += 1 }))
        #expect(removed == 0, "the atomic write did not replace the earlier file: it stays")
        #expect(!ProvidedContactsFile.commit(write: {}, exclude: { throw Refused() }, remove: { removed += 1 }))
        #expect(removed == 1, "written but not excluded from backups: removed")
        #expect(ProvidedContactsFile.commit(write: {}, exclude: {}, remove: { removed += 1 }))
        #expect(removed == 1)
    }
}

@Suite struct ContactsRereadTests {
    /// The command client's explicit fetch as the app glue drives it: send the range handed out, then report its id.
    private final class Gateway {
        var requests: [(id: Data, range: ClosedRange<UInt64>)] = []
        var sendable = true
        /// `CommandClient.sessionNumber` and the monotonic clock.
        var session: UInt64 = 1
        var nowMs: UInt64 = 1_000
        private var n: UInt8 = 0

        func fetch(_ r: ClosedRange<UInt64>) -> Data? {
            guard sendable else { return nil }
            n += 1
            let id = Data(repeating: n, count: 16)
            requests.append((id, r))
            return id
        }

        /// The session's activation ended: its `device_status` (with the contacts feature unless [contacts] is false).
        func ready(_ reread: inout ContactsReread, contacts: Bool = true) {
            var e = SCv1_Envelope()
            var st = SCv1_DeviceStatus()
            st.features = contacts ? [.smsSync, .contactsSync] : [.smsSync]
            e.deviceStatus = st
            _ = reread.observe(e, session: session)
        }

        /// `ContactsProviderSwitch.startIfDue`: true when a first request went out.
        func start(_ reread: inout ContactsReread) -> Bool {
            guard let range = reread.start(session: session) else { return false }
            let id = fetch(range)
            _ = reread.sent(id, nowMs: nowMs)
            return id != nil
        }

        /// `ContactsProviderSwitch.observe`: an answer, and the next request when it asks for one.
        func deliver(_ e: SCv1_Envelope, to reread: inout ContactsReread) -> ContactsReread.Outcome? {
            switch reread.observe(e, session: session) {
            case .none: return nil
            case .finished(let o): return o
            case .fetch(let range):
                let id = fetch(range)
                return reread.sent(id, nowMs: nowMs)
            }
        }
    }

    private func page(_ cs: [SCv1_Contact], more: Bool, to request: Data) -> SCv1_Envelope {
        var e = SCv1_Envelope()
        e.correlationID = request
        var p = SCv1_ContactsPage()
        p.contacts = cs
        p.hasMore_p = more
        p.nextCursor = Data([1])
        e.contactsPage = p
        return e
    }

    private func refused(_ request: Data) -> SCv1_Envelope {
        var e = SCv1_Envelope()
        e.correlationID = request
        var r = SCv1_ErrorReport()
        r.code = .permissionRevoked
        e.error = r
        return e
    }

    private func contactsChanged(seq: UInt64 = 1, dataset: SCv1_SyncDataset = .contacts) -> SCv1_Envelope {
        var e = SCv1_Envelope()
        var d = SCv1_DatasetChanged()
        d.dataset = dataset
        d.eventSeq = seq
        e.datasetChanged = d
        return e
    }

    private func smsEvent(seq: UInt64) -> SCv1_Envelope {
        var e = SCv1_Envelope()
        var ev = SCv1_SmsEvent()
        ev.kind = .received
        ev.eventSeq = seq
        e.smsEvent = ev
        return e
    }

    @Test func readsEveryPageThenHandsOverTheWholeBook() {
        let g = Gateway()
        var r = ContactsReread()
        g.ready(&r)
        #expect(r.start(session: 1) == nil, "nothing wanted")
        r.want()
        let started = g.start(&r)
        #expect(started && r.reading && !r.wanted)
        #expect(g.requests.last?.range == 1...UInt64(Int64.max))
        let all = book(5)
        let first = g.deliver(page(Array(all[0..<2]), more: true, to: g.requests[0].id), to: &r)
        #expect(first == nil)
        #expect(g.requests.last?.range == 3...UInt64(Int64.max))
        let late = g.deliver(page(Array(all[0..<2]), more: true, to: g.requests[0].id), to: &r)
        #expect(late == nil && g.requests.count == 2, "a late answer of an earlier request is not ours")
        let second = g.deliver(page(Array(all[2..<4]), more: true, to: g.requests[1].id), to: &r)
        #expect(second == nil)
        let last = g.deliver(page([all[4]], more: false, to: g.requests[2].id), to: &r)
        #expect(last == .complete(all))
        #expect(!r.reading && g.requests.count == 3)
    }

    @Test func aRefusedReadKeepsTheListAndIsNotRetriedAtOnce() {
        let g = Gateway()
        var r = ContactsReread()
        g.ready(&r)
        r.want()
        _ = g.start(&r)
        _ = g.deliver(page(book(2), more: true, to: g.requests[0].id), to: &r)
        let outcome = g.deliver(refused(g.requests[1].id), to: &r)
        #expect(outcome == .failed(.refused))
        #expect(!r.reading && !r.wanted)
        // The store is never touched for a failed read: the planner gets only complete reads (and keeps on empty ones).
        let list = stored(book(3))
        #expect(ProvidedContactsPlanner.apply(read: [], to: list, nowMs: 1) == .keep(.emptyRead))
    }

    @Test func aSessionEndDropsTheReadAndWantsItAgain() {
        let g = Gateway()
        var r = ContactsReread()
        g.ready(&r)
        #expect(r.sessionEnded() == nil)
        g.ready(&r)
        r.want()
        _ = g.start(&r)
        _ = g.deliver(page(book(2), more: true, to: g.requests[0].id), to: &r)
        let ended = r.sessionEnded()
        #expect(ended == .failed(.interrupted))
        #expect(r.wanted && !r.reading)
        let late = g.deliver(page(book(3), more: false, to: g.requests[1].id), to: &r)
        #expect(late == nil, "late answer ignored")
        g.session = 2
        #expect(!g.start(&r), "the next session's authorization is awaited")
        g.ready(&r)
        g.sendable = false
        let unsent = g.start(&r)
        #expect(!unsent && r.wanted && !r.reading, "no session: stays wanted")
        g.sendable = true
        let again = g.start(&r)
        #expect(again)
        #expect(g.requests.last?.range == 1...UInt64(Int64.max), "a new read starts from the first id")
    }

    @Test func aSessionEndWhileSendingIsNotUndoneByTheLateId() {
        // Sending can end the session (and call back into the glue) before `sent` is told the id.
        let g = Gateway()
        var r = ContactsReread()
        g.ready(&r)
        r.want()
        let range = r.start(session: 1)
        #expect(range != nil && r.reading)
        let ended = r.sessionEnded()
        #expect(ended == .failed(.interrupted) && r.wanted)
        let late = r.sent(Data(repeating: 9, count: 16), nowMs: 2_000)
        #expect(late == nil && !r.reading, "the id of a request of the ended session is not taken")
    }

    @Test func aChangeDuringTheReadAsksForAnotherOne() {
        let g = Gateway()
        var r = ContactsReread()
        g.ready(&r)
        let event = g.deliver(contactsChanged(seq: 1), to: &r)
        #expect(event == nil && r.wanted)
        _ = g.start(&r)
        _ = g.deliver(contactsChanged(seq: 2), to: &r)
        let done = g.deliver(page(book(1), more: false, to: g.requests[0].id), to: &r)
        #expect(done == .complete(book(1)))
        #expect(r.wanted, "the edit may have come after the pages already read")
    }

    @Test func malformedOrUnsendablePagesEndTheRead() {
        let g = Gateway()
        var r = ContactsReread()
        g.ready(&r)
        r.want()
        _ = g.start(&r)
        let empty = g.deliver(page([], more: true, to: g.requests[0].id), to: &r)
        #expect(empty == .failed(.malformed))
        r.want()
        _ = g.start(&r)
        _ = g.deliver(page([contact(9, "Test Person 9")], more: true, to: g.requests[1].id), to: &r)
        let below = g.deliver(page([contact(3, "Test Person 3")], more: true, to: g.requests[2].id), to: &r)
        #expect(below == .failed(.malformed), "a row below the requested start would loop")
        r.want()
        _ = g.start(&r)
        g.sendable = false
        let cut = g.deliver(page(book(1), more: true, to: g.requests[3].id), to: &r)
        #expect(cut == .failed(.interrupted))
        #expect(r.wanted)
        r.reset()
        #expect(!r.wanted && !r.reading)
    }

    @Test func aBookOverTheBoundEndsAtTheBound() {
        let g = Gateway()
        var r = ContactsReread()
        g.ready(&r)
        r.want()
        _ = g.start(&r)
        var outcome: ContactsReread.Outcome?
        var next: UInt64 = 1
        while outcome == nil, g.requests.count < 200 {
            let cs = (next..<(next + 50)).map { contact($0, "Test Person \($0)", stableID: Data()) }
            next += 50
            outcome = g.deliver(page(cs, more: true, to: g.requests.last!.id), to: &r)
        }
        guard case .complete(let read)? = outcome else { Issue.record("\(String(describing: outcome))"); return }
        #expect(read.count == ProvidedContactsPlanner.maxItems)
    }

    /// Review m6: no first fetch before the session's authorization is complete (its own `device_status`).
    @Test func theFirstFetchWaitsForThisSessionsAuthorization() {
        let g = Gateway()
        var r = ContactsReread()
        r.want()
        #expect(!g.start(&r), "no device_status yet: the gateway may not answer commands")
        g.ready(&r, contacts: false)
        #expect(!g.start(&r), "a gateway that does not serve contacts")
        g.ready(&r)
        g.session = 2 // a new session: the earlier status does not count
        #expect(!g.start(&r))
        g.ready(&r)
        #expect(g.start(&r))
        // Switch off and on again in the same session: the authorization stays known.
        r.reset()
        r.want()
        #expect(g.start(&r))
        // A session's end forgets it.
        _ = r.sessionEnded()
        #expect(!g.start(&r))
    }

    /// Review m6: each request gets `requestTimeoutMs` (15 s, as the sync pacer); no answer ends the read as interrupted.
    @Test func aRequestWithoutAnAnswerTimesOutAndIsWantedAgain() {
        #expect(ContactsReread.requestTimeoutMs == 15_000)
        let g = Gateway()
        var r = ContactsReread()
        g.ready(&r)
        r.want()
        #expect(r.deadlineMs == nil)
        _ = g.start(&r)
        #expect(r.deadlineMs == g.nowMs + 15_000)
        #expect(r.tick(nowMs: g.nowMs + 14_999) == nil && r.reading)
        // A page moves the deadline to the next request's.
        g.nowMs += 10_000
        _ = g.deliver(page(book(2), more: true, to: g.requests[0].id), to: &r)
        #expect(r.deadlineMs == g.nowMs + 15_000)
        #expect(r.tick(nowMs: g.nowMs + 14_999) == nil)
        let timedOut = r.tick(nowMs: g.nowMs + 15_000)
        #expect(timedOut == .failed(.interrupted))
        #expect(!r.reading && r.wanted && r.deadlineMs == nil)
        let late = g.deliver(page(book(3), more: false, to: g.requests[1].id), to: &r)
        #expect(late == nil, "the late answer is ignored")
        #expect(g.start(&r), "read again from the first id")
        #expect(g.requests.last?.range == 1...UInt64(Int64.max))
    }

    /// Review m1: a gap in `event_seq` may hide a lost `dataset_changed(CONTACTS)`: the list is read again.
    @Test func aGapInTheEventSequenceAsksForARead() {
        let g = Gateway()
        var r = ContactsReread()
        g.ready(&r)
        _ = g.deliver(smsEvent(seq: 4), to: &r)
        _ = g.deliver(contactsChanged(seq: 5, dataset: .sms), to: &r)
        #expect(!r.wanted, "in sequence, no contacts change")
        _ = g.deliver(smsEvent(seq: 5), to: &r)
        #expect(!r.wanted, "a duplicate is no gap")
        _ = g.deliver(smsEvent(seq: 7), to: &r)
        #expect(r.wanted, "6 is missing")
        r.reset()
        g.session = 2 // a new session starts its own sequence
        _ = g.deliver(smsEvent(seq: 20), to: &r)
        #expect(!r.wanted)
        _ = g.deliver(contactsChanged(seq: 22, dataset: .callLog), to: &r)
        #expect(r.wanted)
    }

    @Test func aStaleOrMissingListIsReadAtSessionStart() {
        let day: UInt64 = 86_400_000
        let list = stored(book(1), nowMs: 10 * day)
        #expect(ContactsReread.dueAtSessionStart(nil, nowMs: 0))
        #expect(!ContactsReread.dueAtSessionStart(list, nowMs: 16 * day))
        #expect(ContactsReread.dueAtSessionStart(list, nowMs: 17 * day))
        #expect(ContactsReread.dueAtSessionStart(list, nowMs: 9 * day), "the clock went back")
    }
}

/// Review M2: switch 3 follows the person's stored choice, never `isEnabled` alone.
@Suite struct ContactsProviderPolicyTests {
    private func settings(_ values: [String: Any] = [:]) -> IntegrationSettings {
        IntegrationSettings(store: MemoryKeyValueStore(values))
    }

    private let on = ContactsProviderPolicy.Plan(isOn: true, disable: false, deleteFile: false, mayRead: true)

    @Test func offByDefaultAndANonBoolReadsAsOff() {
        #expect(IntegrationSettings.contactsProviderKey == "sc_d22_contacts_provider_v1")
        #expect(!settings().contactsProvider)
        #expect(!settings([IntegrationSettings.contactsProviderKey: "true"]).contactsProvider)
        #expect(!settings([IntegrationSettings.contactsProviderKey: 1]).contactsProvider)
        #expect(settings([IntegrationSettings.contactsProviderKey: true]).contactsProvider)
        let plan = ContactsProviderPolicy.reconcile(settings(), isEnabled: false, protectedDataAvailable: true,
                                                    callInFlight: false)
        #expect(plan == .init(isOn: false, disable: false, deleteFile: true, mayRead: false))
    }

    @Test func anOffThatDidNotFinishIsNotTurnedBackOn() {
        // The provider is still enabled: an off or an Unpair whose disable() never finished.
        let s = settings()
        ContactsProviderPolicy.turnedOn(s)
        ContactsProviderPolicy.turningOff(s) // the app ended before disable() returned
        #expect(!s.contactsProvider && s.contactsProviderDisablePending)
        let plan = ContactsProviderPolicy.reconcile(s, isEnabled: true, protectedDataAvailable: true, callInFlight: false)
        #expect(plan == .init(isOn: false, disable: true, deleteFile: true, mayRead: false), "disable() again, never a read")
        // Chosen off with no pending off, but the provider enabled (an earlier build, a restore): disabled again too.
        let other = settings()
        let again = ContactsProviderPolicy.reconcile(other, isEnabled: true, protectedDataAvailable: true, callInFlight: false)
        #expect(again?.disable == true && again?.mayRead == false && again?.isOn == false)
        #expect(other.contactsProviderDisablePending, "kept until disable() succeeds")
    }

    @Test func aFailedDisableStaysPendingUntilOneSucceeds() {
        let s = settings()
        ContactsProviderPolicy.turningOff(s)
        ContactsProviderPolicy.disableFinished(s, ok: false)
        #expect(s.contactsProviderDisablePending)
        let plan = ContactsProviderPolicy.reconcile(s, isEnabled: false, protectedDataAvailable: true, callInFlight: false)
        #expect(plan?.disable == true, "called again even when isEnabled reads false")
        ContactsProviderPolicy.disableFinished(s, ok: true)
        #expect(!s.contactsProviderDisablePending)
        let done = ContactsProviderPolicy.reconcile(s, isEnabled: false, protectedDataAvailable: true, callInFlight: false)
        #expect(done == .init(isOn: false, disable: false, deleteFile: true, mayRead: false))
    }

    @Test func theChoiceKeepsTheSwitchOnWhenTheManagerFails() {
        let s = settings()
        ContactsProviderPolicy.turnedOn(s)
        #expect(ContactsProviderPolicy.reconcile(s, isEnabled: true, protectedDataAvailable: true, callInFlight: false) == on)
        #expect(ContactsProviderPolicy.reconcile(s, isEnabled: nil, protectedDataAvailable: true, callInFlight: false) == on,
                "a manager that fails does not show the switch off while the provider stays on")
    }

    @Test func disabledInSettingsTurnsTheChoiceOff() {
        let s = settings()
        ContactsProviderPolicy.turnedOn(s)
        let plan = ContactsProviderPolicy.reconcile(s, isEnabled: false, protectedDataAvailable: true, callInFlight: false)
        #expect(plan == .init(isOn: false, disable: true, deleteFile: true, mayRead: false, offBySystem: true))
        #expect(!s.contactsProvider && s.contactsProviderDisablePending)
        // Turning it on again supersedes the pending off.
        ContactsProviderPolicy.turnedOn(s)
        #expect(s.contactsProvider && !s.contactsProviderDisablePending)
    }

    @Test func nothingIsDecidedBeforeTheFirstUnlockOrDuringAProviderCall() {
        let s = settings()
        ContactsProviderPolicy.turnedOn(s)
        // Before the first unlock UserDefaults reads nothing: a store that reads empty must not disable the provider.
        let locked = settings()
        #expect(ContactsProviderPolicy.reconcile(locked, isEnabled: true, protectedDataAvailable: false,
                                                 callInFlight: false) == nil)
        #expect(!locked.contactsProviderDisablePending, "nothing recorded")
        // enable() shows a prompt and the app becomes active before it returns: the choice is not stored yet.
        let enabling = settings()
        #expect(ContactsProviderPolicy.reconcile(enabling, isEnabled: true, protectedDataAvailable: true,
                                                 callInFlight: true) == nil)
        #expect(!enabling.contactsProviderDisablePending)
        #expect(ContactsProviderPolicy.reconcile(s, isEnabled: true, protectedDataAvailable: true, callInFlight: false) == on)
    }
}
