import Foundation
import Testing
@testable import SimCompanionCore

@Suite struct IOSCapabilityEvaluatorTests {
    let iphone = IOSPlatformFacts(osMajor: 26, osMinor: 1, bluetoothAuthorization: .notDetermined,
                                  bluetoothPowerState: .notObserved, isSimulator: false)

    func of(_ r: [CapabilityAssessment], _ id: CapabilityId) -> CapabilityAssessment {
        r.first { $0.id == id }!
    }

    @Test func everyFlagReportedOnce() {
        let r = IOSCapabilityEvaluator.evaluate(iphone)
        #expect(r.count == CapabilityId.allCases.count)
        #expect(Set(r.map(\.id)) == Set(CapabilityId.allCases))
    }

    @Test func diagnosticsOnlyBuildNeverClaimsWorkingFeature() {
        let r = IOSCapabilityEvaluator.evaluate(iphone)
        #expect(r.allSatisfy { $0.state != .prerequisitesPresent })
        #expect(of(r, .localTransport).state == .notImplemented)
        #expect(of(r, .localTransport).findings.contains("bluetooth_not_yet_requested"))
    }

    @Test func bluetoothFindingFollowsTheCurrentAuthorization() {
        // Device finding (TEST_RESULTS #67): the view showed a launch-time snapshot. The evaluator
        // itself must report whatever authorization it is given, with no leftover finding.
        var f = iphone
        f.bluetoothAuthorization = .allowedAlways
        let r = IOSCapabilityEvaluator.evaluate(f)
        for id in [CapabilityId.localTransport, .securePairing, .localMediaTransport, .bleAudioTransport,
                   .iosLockedDelivery, .iosSuspendedDelivery] {
            #expect(of(r, id).state == .notImplemented)
            #expect(of(r, id).findings.isEmpty)
        }
        #expect(of(r, .iosForceQuitRecovery).findings == ["requires_accessorysetupkit_eligibility_unknown"])
        f.bluetoothAuthorization = .denied
        #expect(of(IOSCapabilityEvaluator.evaluate(f), .localTransport).findings == ["bluetooth_denied"])
    }

    @Test func gatewayOwnedFlagsAreNotEvaluatedLocally() {
        let r = IOSCapabilityEvaluator.evaluate(iphone)
        #expect(of(r, .cellularAudioDownlink).state == .notApplicableOnThisDevice)
        #expect(of(r, .smsSend).findings == ["evaluated_by_android_gateway"])
    }

    @Test func simulatorCannotProvideBluetooth() {
        var f = iphone
        f.isSimulator = true
        let r = IOSCapabilityEvaluator.evaluate(f)
        #expect(of(r, .localTransport).state == .unavailable)
        #expect(of(r, .localTransport).findings.contains("simulator_has_no_bluetooth"))
    }

    @Test func forceQuitRecoveryUnavailableBeforeIOS26WithSource() {
        var f = iphone
        f.osMajor = 17
        let a = of(IOSCapabilityEvaluator.evaluate(f), .iosForceQuitRecovery)
        #expect(a.state == .unavailable)
        #expect(a.sourceIds == ["S05"])
    }

    @Test func forceQuitRecoveryOnIOS26IsNotClaimed() {
        let a = of(IOSCapabilityEvaluator.evaluate(iphone), .iosForceQuitRecovery)
        #expect(a.state == .notImplemented)
        #expect(a.findings.contains("requires_accessorysetupkit_eligibility_unknown"))
    }

    @Test func wifiAwareNeedsIOS26() {
        var f = iphone
        f.osMajor = 18
        #expect(of(IOSCapabilityEvaluator.evaluate(f), .wifiAware).state == .unavailable)
    }

    @Test func belowMinimumOSIsUnavailable() {
        var f = iphone
        f.osMajor = 16
        let r = IOSCapabilityEvaluator.evaluate(f).filter { $0.state != .notApplicableOnThisDevice }
        #expect(r.allSatisfy { $0.state == .unavailable })
    }

    @Test func implementedWithoutPathChecksIsUnknown() {
        let r = IOSCapabilityEvaluator.evaluate(iphone, build: IOSBuildImplementation(implemented: [.localTransport]))
        #expect(of(r, .localTransport).state == .unknown)
    }

    /// Keeps Swift, Kotlin and proto names aligned by parsing the proto schema.
    @Test func matchesWireSchemaEnum() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let proto = try String(contentsOf: root.appendingPathComponent("packages/protocol/proto/simcompanion/v1/envelope.proto"), encoding: .utf8)
        var wire: [String: Int] = [:]
        for line in proto.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("CAPABILITY_ID_"), !t.hasPrefix("CAPABILITY_ID_UNSPECIFIED") else { continue }
            let parts = t.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            let name = String(parts[0].dropFirst("CAPABILITY_ID_".count))
            wire[name] = Int(parts[1].trimmingCharacters(in: CharacterSet(charactersIn: ";")))
        }
        #expect(wire.count == CapabilityId.allCases.count)
        for id in CapabilityId.allCases {
            #expect(wire[id.wireName] == id.rawValue, "\(id.wireName)")
        }
    }
}
