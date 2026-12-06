import Foundation
import Testing
@testable import SimCompanionProtocol

// The iPhone's not-answered hint (UnansweredHint.swift; LINK.md 5.1 "Unanswered handshakes and the not-answered hint";
// ADR-0005 amendment 2026-12-06, decision 3, PROPOSED). The driver's count and `notRecognisedHintDue` are tested in
// LinkDriverTests; these tests cover the app's decision and its bookkeeping.
@Suite struct UnansweredHintTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func theHintShowsOnlyWhenDueWhilePairedOnTheStoredPairingsSession() {
        #expect(UnansweredHint.shows(due: true, pairingState: .paired, storedPairingSession: true))
    }

    @Test func noOtherPairingStateShowsTheHint() {
        // Pending (a scanned code: its PAIRING may go unanswered too), unpaired, an expired attempt, repair needed
        // (local key loss) and revoked: the footnote sits under "Paired" only.
        for state in PairingState.allCases where state != .paired {
            #expect(!UnansweredHint.shows(due: true, pairingState: state, storedPairingSession: true), "\(state)")
        }
    }

    @Test func aSessionOfOtherKeysShowsNoHint() {
        // Debug fixture keys or a development session: the count is not about the stored pairing's gateway.
        #expect(!UnansweredHint.shows(due: true, pairingState: .paired, storedPairingSession: false))
    }

    @Test func aHintThatIsNotDueIsNotShown() {
        for state in PairingState.allCases {
            for stored in [true, false] {
                #expect(!UnansweredHint.shows(due: false, pairingState: state, storedPairingSession: stored), "\(state) \(stored)")
            }
        }
    }

    @Test func theFootnoteShowsTheCountSinceTheAppFirstSawOne() {
        var t = UnansweredHint.Tracker()
        #expect(t.refresh(count: 0, due: false, pairingState: .paired, storedPairingSession: true, now: t0) == nil)
        #expect(t.firstSeen == nil && t.shown == nil)
        let first = t0.addingTimeInterval(5)
        #expect(t.refresh(count: 1, due: false, pairingState: .paired, storedPairingSession: true, now: first) == nil)
        #expect(t.firstSeen == first && t.shown == nil, "counted, not yet due")
        let due = t0.addingTimeInterval(130)
        #expect(t.refresh(count: 6, due: true, pairingState: .paired, storedPairingSession: true, now: due) == .shown(count: 6))
        #expect(t.shown == UnansweredHint.Shown(count: 6, since: first), "since the first count seen, not since due")
        #expect(t.refresh(count: 7, due: true, pairingState: .paired, storedPairingSession: true, now: due.addingTimeInterval(20)) == nil,
                "a new count while shown is no change to log")
        #expect(t.shown == UnansweredHint.Shown(count: 7, since: first))
    }

    @Test func anAuthenticatedReadyClearsTheFootnote() {
        // The driver's count goes back to zero only at an authenticated READY (or with a new driver).
        var t = UnansweredHint.Tracker()
        _ = t.refresh(count: 1, due: false, pairingState: .paired, storedPairingSession: true, now: t0)
        #expect(t.refresh(count: 6, due: true, pairingState: .paired, storedPairingSession: true, now: t0.addingTimeInterval(125)) == .shown(count: 6))
        #expect(t.refresh(count: 0, due: false, pairingState: .paired, storedPairingSession: true, now: t0.addingTimeInterval(200)) == .cleared)
        #expect(t.firstSeen == nil && t.shown == nil)
        #expect(t.refresh(count: 0, due: false, pairingState: .paired, storedPairingSession: true, now: t0.addingTimeInterval(210)) == nil,
                "cleared once")
        let again = t0.addingTimeInterval(300)
        _ = t.refresh(count: 1, due: false, pairingState: .paired, storedPairingSession: true, now: again)
        #expect(t.firstSeen == again, "a later count starts a new since")
    }

    @Test func leavingPairedClearsTheFootnote() {
        var t = UnansweredHint.Tracker()
        _ = t.refresh(count: 6, due: true, pairingState: .paired, storedPairingSession: true, now: t0)
        #expect(t.shown != nil)
        #expect(t.refresh(count: 6, due: true, pairingState: .revoked, storedPairingSession: true, now: t0.addingTimeInterval(1)) == .cleared)
        #expect(t.shown == nil)
    }

    @Test func theSinceCarriesItsDateOnALaterDay() throws {
        // The stored pairing's session never gives up, so the first unanswered handshake can be from an earlier day:
        // the footnote then names the date too, by calendar day in the user's time zone, not by 24 hours.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tehran"))
        func at(_ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
        }
        let evening = UnansweredHint.Shown(count: 6, since: try at(4, 23, 10))
        #expect(!evening.sinceNeedsDate(now: try at(4, 23, 10), calendar: calendar), "the same minute")
        #expect(!evening.sinceNeedsDate(now: try at(4, 23, 59), calendar: calendar), "later the same day: the time alone")
        #expect(evening.sinceNeedsDate(now: try at(5, 0, 30), calendar: calendar), "after midnight, 80 minutes later")
        #expect(evening.sinceNeedsDate(now: try at(5, 15, 0), calendar: calendar), "the next afternoon")
        #expect(evening.sinceNeedsDate(now: try at(6, 9, 0), calendar: calendar), "days later")
        let morning = UnansweredHint.Shown(count: 6, since: try at(5, 0, 5))
        #expect(!morning.sinceNeedsDate(now: try at(5, 23, 55), calendar: calendar), "almost 24 hours, the same day")
    }

    @Test func aNewDriverStartsWithoutAFootnote() {
        // Stop drops the driver and the next Start makes a new one at zero (LinkSessionModel.stop/start).
        var t = UnansweredHint.Tracker()
        #expect(t.reset() == nil, "nothing shown, nothing to log")
        _ = t.refresh(count: 6, due: true, pairingState: .paired, storedPairingSession: true, now: t0)
        #expect(t.reset() == .cleared)
        #expect(t.firstSeen == nil && t.shown == nil)
        #expect(t.reset() == nil)
    }
}
