// The iPhone's not-answered hint (LINK.md 5.1 "Unanswered handshakes and the not-answered hint"; ADR-0005 amendment
// 2026-12-06, decision 3, PROPOSED; its wording waits for the owner, DECISIONS D20 question 4). The central's driver
// counts the handshakes left unanswered since the last authenticated READY and says when the hint is due
// (`LinkDriver.notRecognisedHintDue`); this file holds the app's decision and its bookkeeping only (host tested). The
// app reads the driver and shows a footnote under "Paired" (LinkSessionModel.swift, LinkSessionView.swift). The hint is
// text only: it gates nothing and never changes keys, the pin, a Keychain item or its protection, the pairing state,
// the mode, a timeout or the pacing; it is never persisted, never notified and offers no action of its own.

import Foundation

public enum UnansweredHint {
    /// Whether the iPhone shows the hint: the driver says it is due, the pairing is PAIRED (a scan is refused while
    /// PAIRED, so every handshake is then a RECONNECT), and the running session is the stored pairing's own (never
    /// debug fixture keys, never a development session).
    public static func shows(due: Bool, pairingState: PairingState, storedPairingSession: Bool) -> Bool {
        due && pairingState == .paired && storedPairingSession
    }

    /// What the footnote shows: the driver's count, and when the app first saw a count above zero from this driver
    /// (wall clock, at a refresh: approximate).
    public struct Shown: Equatable, Sendable {
        public let count: Int
        public let since: Date

        public init(count: Int, since: Date) {
            self.count = count
            self.since = since
        }

        /// Whether the footnote's "since" needs its date as well as its time: `since` is not on `now`'s day in
        /// `calendar` (its time zone). Only an authenticated READY or a new driver resets `since`, and the stored
        /// pairing's session keeps looking for its gateway without end (ADR-0009 decision 5), so `since` can be from
        /// an earlier day; a bare clock time would then read as today.
        public func sinceNeedsDate(now: Date, calendar: Calendar) -> Bool {
            !calendar.isDate(since, inSameDayAs: now)
        }
    }

    /// A change worth one log line.
    public enum Change: Equatable, Sendable {
        case shown(count: Int)
        case cleared
    }

    /// The app's bookkeeping between refreshes, for one driver. It only reads what it is given.
    public struct Tracker: Sendable {
        /// When a count above zero was first seen from this driver; nil while the count is zero.
        public private(set) var firstSeen: Date?
        /// What the footnote shows now; nil: no footnote.
        public private(set) var shown: Shown?

        public init() {}

        /// One refresh (after each driver status, when the app comes to the front). Returns `.shown` when the footnote
        /// appears and `.cleared` when it goes; nil otherwise (a new count while shown is no change).
        public mutating func refresh(count: Int, due: Bool, pairingState: PairingState, storedPairingSession: Bool,
                                     now: Date) -> Change? {
            if count <= 0 {
                firstSeen = nil
            } else if firstSeen == nil {
                firstSeen = now
            }
            let wasShown = shown != nil
            if let since = firstSeen,
               UnansweredHint.shows(due: due, pairingState: pairingState, storedPairingSession: storedPairingSession) {
                shown = Shown(count: count, since: since)
            } else {
                shown = nil
            }
            switch (wasShown, shown) {
            case (false, let s?): return .shown(count: s.count)
            case (true, nil): return .cleared
            default: return nil
            }
        }

        /// The driver is gone (Stop; a new Start makes a new driver at zero): forget its count. `.cleared` if the
        /// footnote was shown.
        public mutating func reset() -> Change? {
            let wasShown = shown != nil
            firstSeen = nil
            shown = nil
            return wasShown ? .cleared : nil
        }
    }
}
