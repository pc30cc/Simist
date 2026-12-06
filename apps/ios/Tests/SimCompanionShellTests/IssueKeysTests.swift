// Host tests of the shell's issue keys (exhaustive over CommandIssue, DeliveryStatus and PairingState) and of the
// key registry itself.

import Foundation
import SimCompanionCommands
import SimCompanionPhone
import SimCompanionProtocol
import SimCompanionShell
import Testing

@Suite struct IssueKeysTests {
    @Test func everyCommandIssueHasItsOwnKey() {
        var keys: Set<ShellKey> = []
        for issue in CommandIssue.allCases {
            let k = IssueKeys.key(issue)
            #expect(k.rawValue == "issue." + issue.rawValue, "\(issue)")
            keys.insert(k)
        }
        #expect(keys.count == CommandIssue.allCases.count)
        #expect(CommandIssue.allCases.count == 25)
        // Every issue key of the registry is reached.
        #expect(Set(ShellKey.allCases.filter { $0.rawValue.hasPrefix("issue.") }) == keys)
    }

    @Test func everyDeliveryStatusHasAKeyAndASymbol() {
        let all: [DeliveryStatus] = [
            .sending, .accepted, .submitted, .sent, .delivered, .partial(delivered: 1, failed: 1, of: 3),
            .failed(.carrierRejected), .notSent(.notConnected), .unknown(.outcomeUnknown), .unknown(.noAnswer), .received,
        ] + SCv1_SmsBox.allCases.map { .box($0) } + [.box(.UNRECOGNIZED(9))]
        var keys: Set<ShellKey> = []
        for s in all {
            let k = IssueKeys.key(s)
            #expect(k.rawValue.hasPrefix("delivery."), "\(s)")
            #expect(!IssueKeys.deliverySymbol(s).isEmpty)
            keys.insert(k)
        }
        #expect(Set(ShellKey.allCases.filter { $0.rawValue.hasPrefix("delivery.") }) == keys)
        // An unknown outcome is never shown as sent, by word or by symbol.
        for u in [DeliveryStatus.unknown(.outcomeUnknown), .unknown(.noAnswer)] {
            #expect(IssueKeys.key(u) == .deliveryUnknown)
            #expect(IssueKeys.deliverySymbol(u) != IssueKeys.deliverySymbol(.sent))
            #expect(IssueKeys.deliverySymbol(u) != IssueKeys.deliverySymbol(.delivered))
        }
        // Sent is not delivered: a missing delivery report is not a failure and not a delivery.
        #expect(IssueKeys.key(.sent) != IssueKeys.key(.delivered))
        #expect(IssueKeys.key(.sent) != IssueKeys.key(.failed(.failed)))
        #expect(IssueKeys.key(.box(.inbox)) == .deliveryOther)
        #expect(IssueKeys.key(.received) == .deliveryReceived)
        #expect(IssueKeys.key(.box(.queued)) == IssueKeys.key(.box(.outbox)))
        #expect(ShellKey.deliveryPartial.placeholders == ["%1$lld", "%2$lld"])
    }

    @Test func everyPairingStateWithAndWithoutAProblem() {
        var seen: [String] = []
        for state in PairingState.allCases {
            for problem in [false, true] {
                let p = IssueKeys.pairingProblem(state, hasProblem: problem)
                seen.append("\(state.rawValue)/\(problem)=\(p?.rawValue ?? "-")")
            }
        }
        #expect(seen == [
            "UNPAIRED/false=-", "UNPAIRED/true=notAccepted",
            "PENDING_LOCAL_CONSENT/false=-", "PENDING_LOCAL_CONSENT/true=notAccepted",
            "PAIRED/false=-", "PAIRED/true=alreadyPaired",
            "EXPIRED_PAIRING_ATTEMPT/false=expired", "EXPIRED_PAIRING_ATTEMPT/true=notAccepted",
            "REPAIR_REQUIRED/false=pairAgain", "REPAIR_REQUIRED/true=notAccepted",
            "REVOKED/false=pairAgain", "REVOKED/true=notAccepted",
        ])
        #expect(Set(PairingProblem.allCases.map(\.reason)).count == PairingProblem.allCases.count)
        for p in PairingProblem.allCases { #expect(!p.action.label.rawValue.isEmpty) }
    }
}

@Suite struct ShellKeyRegistryTests {
    @Test func keysAreDottedLowerCaseIdentifiers() {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_.")
        for k in ShellKey.allCases {
            let r = k.rawValue
            #expect(r.allSatisfy { allowed.contains($0) }, "\(r)")
            #expect(r.contains(".") && !r.hasPrefix(".") && !r.hasSuffix(".") && !r.contains(".."), "\(r)")
            #expect(r.first?.isLetter == true, "\(r)")
        }
        #expect(Set(ShellKey.allCases.map(\.rawValue)).count == ShellKey.allCases.count)
        #expect(ShellKey.appName.rawValue == "app.name")
        #expect(ShellKey.table == "Shell")
    }

    @Test func placeholdersArePositional() {
        for k in ShellKey.allCases {
            for (i, p) in k.placeholders.enumerated() {
                #expect(p == "%\(i + 1)$lld" || p == "%\(i + 1)$@", "\(k.rawValue): \(p)")
            }
        }
        #expect(ShellKey.setupChip.placeholders.count == 2)
        #expect(ShellKey.simNumbered.placeholders == ["%1$lld"])
    }

    @Test func noShellKeyIsADevelopmentTableKey() throws {
        // Shell text lives in its own table; the development table (en/fa Localizable.strings) is never used or edited.
        let url = shellRepoRoot.appendingPathComponent("apps/ios/App/SimCompanion/en.lproj/Localizable.strings")
        let text = try String(contentsOf: url, encoding: .utf8)
        var devKeys: Set<String> = []
        for line in text.split(separator: "\n") where line.hasPrefix("\"") {
            if let end = line.dropFirst().firstIndex(of: "\"") { devKeys.insert(String(line[line.index(after: line.startIndex)..<end])) }
        }
        #expect(devKeys.count >= 170)
        #expect(devKeys.contains("pairing.unpair.keep"))
        #expect(devKeys.isDisjoint(with: ShellKey.allCases.map(\.rawValue)))
    }
}
