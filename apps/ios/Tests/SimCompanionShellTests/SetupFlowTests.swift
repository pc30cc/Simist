// Host tests of the setup flow: Welcome, pair (1 of 2), share (2 of 2), Ready; a stored pairing skips setup; a pairing
// that completes while Welcome is shown skips the pair step; the sample phone from Welcome; an expired code and a
// pairing that needs renewing on the pair step; a problem left from an earlier scan is not the pair step's.

import SimCompanionProtocol
import SimCompanionShell
import Testing

@Suite struct SetupFlowTests {
    @Test func aStoredPairingSkipsSetup() {
        #expect(SetupFlow(pairing: .paired).step == .finished)
        for p in PairingState.allCases where p != .paired {
            #expect(SetupFlow(pairing: p).step == .welcome, "\(p)")
        }
    }

    @Test func theWholeFlow() {
        var f = SetupFlow(pairing: .unpaired)
        #expect(f.step.chip == nil)
        do { let accepted = f.handle(.setUp); #expect(accepted) }
        #expect(f.step == .pair)
        #expect(f.step.chip.map { [$0.index, $0.of] } == [1, 2])
        f.pairingChanged(.pendingLocalConsent)
        #expect(f.step == .pair)
        f.pairingChanged(.paired)
        #expect(f.step == .share)
        #expect(f.step.chip.map { [$0.index, $0.of] } == [2, 2])
        do { let accepted = f.handle(.continueTapped); #expect(accepted) }
        #expect(f.step == .ready)
        do { let accepted = f.handle(.start); #expect(accepted) }
        #expect(f.step == .finished)
    }

    @Test func tapsThatDoNotBelongChangeNothing() {
        var f = SetupFlow(pairing: .unpaired)
        for e in [SetupEvent.start, .continueTapped, .back, .exitSample] {
            do { let accepted = f.handle(e); #expect(!accepted) }
            #expect(f.step == .welcome)
        }
        do { let accepted = f.handle(.setUp); #expect(accepted) }
        // The pair step moves on only when PAIRED, never with a tap.
        do { let accepted = f.handle(.continueTapped); #expect(!accepted) }
        do { let accepted = f.handle(.start); #expect(!accepted) }
        #expect(f.step == .pair)
        do { let accepted = f.handle(.back); #expect(accepted) }
        #expect(f.step == .welcome)
    }

    @Test func skipToTheSamplePhoneAndBack() {
        var f = SetupFlow(pairing: .unpaired)
        do { let accepted = f.handle(.trySample); #expect(accepted) }
        #expect(f.step == .samplePhone)
        f.pairingChanged(.paired) // pairing does not pull the user out of the sample phone
        #expect(f.step == .samplePhone)
        do { let accepted = f.handle(.exitSample); #expect(accepted) }
        #expect(f.step == .welcome)
    }

    @Test func aPairingCompletedOnWelcomeSkipsThePairStep() {
        // A pairing started on the development screen completes while the preview shows Welcome.
        var f = SetupFlow(pairing: .pendingLocalConsent)
        #expect(f.step == .welcome)
        f.pairingChanged(.paired)
        #expect(f.step == .welcome) // not moved without a tap
        do { let accepted = f.handle(.setUp); #expect(accepted) }
        #expect(f.step == .share)
        do { let accepted = f.handle(.continueTapped); #expect(accepted) }
        #expect(f.step == .ready)
        // The same after the sample phone.
        var s = SetupFlow(pairing: .unpaired)
        s.handle(.trySample)
        s.pairingChanged(.paired)
        s.handle(.exitSample)
        #expect(s.step == .welcome)
        s.handle(.setUp)
        #expect(s.step == .share)
        // A pairing that was lost again before "Set up" goes to the pair step.
        var l = SetupFlow(pairing: .unpaired)
        l.pairingChanged(.paired)
        l.pairingChanged(.unpaired)
        l.handle(.setUp)
        #expect(l.step == .pair)
    }

    @Test func aPairingLostDuringSetupGoesBackToThePairStep() {
        var f = SetupFlow(pairing: .unpaired)
        f.handle(.setUp)
        f.pairingChanged(.paired)
        f.pairingChanged(.revoked)
        #expect(f.step == .pair)
        f.pairingChanged(.paired)
        f.handle(.continueTapped)
        f.pairingChanged(.repairRequired)
        #expect(f.step == .pair)
        // Once finished, the shell stays; its link banner offers recovery.
        var done = SetupFlow(pairing: .paired)
        done.pairingChanged(.revoked)
        #expect(done.step == .finished)
    }

    @Test func thePairStepFollowsThePairing() {
        #expect(SetupFlow.pairStep(.unpaired, hasProblem: false, deadline: nil, now: 0) == .scan)
        #expect(SetupFlow.pairStep(.pendingLocalConsent, hasProblem: false, deadline: 1_120.0, now: 1_000.0)
            == .waiting(secondsLeft: 120))
        #expect(SetupFlow.pairStep(.pendingLocalConsent, hasProblem: false, deadline: 1_000.2, now: 1_000.0)
            == .waiting(secondsLeft: 1))
        #expect(SetupFlow.pairStep(.pendingLocalConsent, hasProblem: false, deadline: 990, now: 1_000) == .waiting(secondsLeft: 0))
        #expect(SetupFlow.pairStep(.pendingLocalConsent, hasProblem: false, deadline: nil, now: 1_000) == .waiting(secondsLeft: nil))
        #expect(SetupFlow.pairStep(.paired, hasProblem: false, deadline: nil, now: 0) == .paired)
    }

    @Test func anExpiredCodeAndARepairEachGetOneReasonAndOneAction() {
        let expired = SetupFlow.pairStep(.expiredPairingAttempt, hasProblem: false, deadline: 900, now: 1_000)
        #expect(expired == .failed(.expired))
        #expect(PairingProblem.expired.action == .scanNewCode)
        for state in [PairingState.repairRequired, .revoked] {
            #expect(SetupFlow.pairStep(state, hasProblem: false, deadline: nil, now: 0) == .failed(.pairAgain))
        }
        #expect(PairingProblem.pairAgain.action == .pairAgain)
        // A rejected code: "not accepted"; a scan while paired: "already paired".
        #expect(SetupFlow.pairStep(.unpaired, hasProblem: true, deadline: nil, now: 0) == .failed(.notAccepted))
        #expect(SetupFlow.pairStep(.expiredPairingAttempt, hasProblem: true, deadline: nil, now: 0) == .failed(.notAccepted))
        #expect(SetupFlow.pairStep(.paired, hasProblem: true, deadline: nil, now: 0) == .failed(.alreadyPaired))
        #expect(PairingProblem.alreadyPaired.action == .forgetPairing)
    }

    @Test func aProblemLeftFromAnEarlierScanIsNotThePairStepsFailure() {
        // `lastProblem` was set before this pair step (a scan while paired, then the pairing was forgotten): no scan in
        // this step yet, so the step shows the state's own reason, not "not accepted".
        let fresh = PairStepScans()
        #expect(!fresh.scannedInThisStep)
        #expect(!fresh.hasProblem(lastProblemSet: true))
        #expect(SetupFlow.pairStep(.unpaired, hasProblem: fresh.hasProblem(lastProblemSet: true), deadline: nil, now: 0)
            == .scan)
        for state in [PairingState.revoked, .repairRequired] {
            #expect(SetupFlow.pairStep(state, hasProblem: fresh.hasProblem(lastProblemSet: true), deadline: nil, now: 0)
                == .failed(.pairAgain), "\(state)")
        }
        #expect(SetupFlow.pairStep(.expiredPairingAttempt, hasProblem: fresh.hasProblem(lastProblemSet: true),
                                   deadline: nil, now: 0) == .failed(.expired))
        // A scan made in this step that was rejected: its problem is shown.
        var scans = PairStepScans()
        scans.scanned()
        #expect(scans.hasProblem(lastProblemSet: true))
        #expect(SetupFlow.pairStep(.unpaired, hasProblem: scans.hasProblem(lastProblemSet: true), deadline: nil, now: 0)
            == .failed(.notAccepted))
        // An accepted scan cleared `lastProblem`.
        #expect(!scans.hasProblem(lastProblemSet: false))
        // A new pair step starts clean.
        #expect(PairStepScans() != scans)
        #expect(!PairStepScans().hasProblem(lastProblemSet: true))
    }
}
