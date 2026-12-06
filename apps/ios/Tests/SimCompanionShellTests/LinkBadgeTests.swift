// Host tests of the link pill: "Linked" only for an authenticated session of the stored pairing
// (`CommandClient.connected`), never from READY alone.

import SimCompanionProtocol
import SimCompanionShell
import Testing

@Suite struct LinkBadgeTests {
    @Test func linkedOnlyWithTheCommandClientConnected() {
        var linked: [(LinkState, PairingState, Bool)] = []
        for link in LinkState.allCases {
            for pairing in PairingState.allCases {
                for connected in [false, true] {
                    let b = LinkBadge.of(link: link, pairing: pairing, commandsConnected: connected)
                    if b == .linked { linked.append((link, pairing, connected)) }
                    if !connected { #expect(b != .linked, "\(link) \(pairing) without commands") }
                    if pairing == .paired { #expect(b == .linked || b == .notLinked) } else { #expect(b == .notPaired) }
                }
            }
        }
        #expect(LinkState.allCases.count == 9)
        #expect(PairingState.allCases.count == 6)
        // Exactly one combination of the 108 is "Linked".
        #expect(linked.count == 1)
        #expect(linked.first.map { $0.0 == .ready && $0.1 == .paired && $0.2 } == true)
    }

    @Test func readyAndPairedWithoutCommandsIsNotLinked() {
        // An unauthenticated debug session, a pairing session or debug fixture keys reach READY without commands.
        #expect(LinkBadge.of(link: .ready, pairing: .paired, commandsConnected: false) == .notLinked)
        #expect(LinkBadge.of(link: .ready, pairing: .pendingLocalConsent, commandsConnected: false) == .notPaired)
        #expect(LinkBadge.of(link: .ready, pairing: .unpaired, commandsConnected: false) == .notPaired)
    }

    @Test func aQuietOrLostLinkIsNotLinkedEvenWhileCommandsAreStillConnected() {
        // `CommandClient.sessionEnded` runs only at RECONNECTING/DISCONNECTED; DEGRADED and REVOKED keep `connected`.
        for link in [LinkState.degraded, .reconnecting, .revoked, .disconnected] {
            #expect(LinkBadge.of(link: link, pairing: .paired, commandsConnected: true) == .notLinked, "\(link)")
        }
    }

    @Test func linkedSaysUsingYourSavedPairingAndNothingElseHasADetail() {
        #expect(LinkBadge.linked.word == .statusLinked)
        #expect(LinkBadge.linked.detail == .statusLinkedDetail)
        #expect(LinkBadge.linked.tone == .success)
        for b in LinkBadge.allCases where b != .linked {
            #expect(b.detail == nil)
            #expect(b.tone != .success)
        }
        for b in LinkBadge.allCases { #expect(!b.symbol.isEmpty) }
        #expect(Set(LinkBadge.allCases.map(\.word)).count == LinkBadge.allCases.count)
    }

    @Test func theSamplePhoneHasItsOwnPillAndTheLinkNeverGivesIt() {
        // The sample phone cannot see the real link or the saved pairing: "Sample phone", no detail, never "Linked".
        #expect(LinkBadge.sample.word == .statusSample)
        #expect(LinkBadge.sample.detail == nil && LinkBadge.sample.tone == .info)
        for link in LinkState.allCases {
            for pairing in PairingState.allCases {
                for connected in [false, true] {
                    #expect(LinkBadge.of(link: link, pairing: pairing, commandsConnected: connected) != .sample)
                }
            }
        }
    }
}
