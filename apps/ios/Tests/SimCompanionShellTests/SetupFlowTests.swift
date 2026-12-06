// Host tests of the setup flow: Welcome, pair (1 of 2), share (2 of 2), Ready; a stored pairing skips setup; a pairing
// that completes while Welcome is shown skips the pair step; the sample phone from Welcome; an expired code and a
// pairing that needs renewing on the pair step; a problem left from an earlier scan is not the pair step's; "Pair
// again" in step 2 and Ready goes back to setup's own pair step (U8 review R4); a step opened while paired, a step that
// sees the pairing made, and a step's own Forget (U8 review R1, R3); the pairing-made haptic (R7).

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
        for e in [SetupEvent.start, .continueTapped, .back, .exitSample, .pairTapped] {
            do { let accepted = f.handle(e); #expect(!accepted) }
            #expect(f.step == .welcome)
        }
        do { let accepted = f.handle(.setUp); #expect(accepted) }
        // The pair step moves on only when PAIRED, never with a tap.
        do { let accepted = f.handle(.continueTapped); #expect(!accepted) }
        do { let accepted = f.handle(.start); #expect(!accepted) }
        do { let accepted = f.handle(.pairTapped); #expect(!accepted) }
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
        for opening in PairingState.allCases where opening != .paired {
            let fresh = PairStepScans(opening: opening)
            #expect(!fresh.scannedInThisStep)
            #expect(fresh.sawUnpaired)
            #expect(!fresh.hasProblem(opening, lastProblemSet: true), "\(opening)")
        }
        let fresh = PairStepScans(opening: .unpaired)
        #expect(fresh.stepState(.unpaired, lastProblemSet: true, deadline: nil, now: 0) == .scan)
        for state in [PairingState.revoked, .repairRequired] {
            #expect(PairStepScans(opening: state).stepState(state, lastProblemSet: true, deadline: nil, now: 0)
                == .failed(.pairAgain), "\(state)")
        }
        #expect(PairStepScans(opening: .expiredPairingAttempt)
            .stepState(.expiredPairingAttempt, lastProblemSet: true, deadline: nil, now: 0) == .failed(.expired))
        // A scan made in this step that was rejected: its problem is shown.
        var scans = PairStepScans(opening: .unpaired)
        scans.scanned()
        #expect(scans.hasProblem(.unpaired, lastProblemSet: true))
        #expect(scans.stepState(.unpaired, lastProblemSet: true, deadline: nil, now: 0) == .failed(.notAccepted))
        // An accepted scan cleared `lastProblem`.
        #expect(!scans.hasProblem(.pendingLocalConsent, lastProblemSet: false))
        #expect(scans.stepState(.pendingLocalConsent, lastProblemSet: false, deadline: 120, now: 0)
            == .waiting(secondsLeft: 120))
        // A new pair step starts clean.
        #expect(PairStepScans(opening: .unpaired) != scans)
        #expect(!PairStepScans(opening: .unpaired).hasProblem(.unpaired, lastProblemSet: true))
    }

    @Test func aStepOpenedWhilePairedStartsAtAlreadyPaired() {
        // "Pair again" for a pairing the Android phone no longer has: this iPhone still holds it (PAIRED), so the step
        // asks to forget it first, whether or not `lastProblem` is set.
        let opened = PairStepScans(opening: .paired)
        #expect(!opened.sawUnpaired)
        for problem in [false, true] {
            #expect(opened.hasProblem(.paired, lastProblemSet: problem))
            #expect(opened.stepState(.paired, lastProblemSet: problem, deadline: nil, now: 0) == .failed(.alreadyPaired))
        }
        #expect(PairingProblem.alreadyPaired.action == .forgetPairing)
        // Nothing else changes while the pairing is still held.
        var still = opened
        still.pairingChanged(.paired)
        #expect(still == opened)
        #expect(still.stepState(.paired, lastProblemSet: false, deadline: nil, now: 0) == .failed(.alreadyPaired))
    }

    @Test func aStepThatSawNoPairingTakesPairedAsItsSuccess() {
        // Opened without a pairing, a code scanned, confirmed: PAIRED is the step's success, not "already paired".
        var scans = PairStepScans(opening: .unpaired)
        scans.scanned()
        scans.pairingChanged(.pendingLocalConsent)
        #expect(scans.stepState(.pendingLocalConsent, lastProblemSet: false, deadline: 60, now: 0) == .waiting(secondsLeft: 60))
        scans.pairingChanged(.paired)
        #expect(!scans.hasProblem(.paired, lastProblemSet: false))
        #expect(scans.stepState(.paired, lastProblemSet: false, deadline: nil, now: 0) == .paired)
        // Opened while paired, forgotten elsewhere (the development screen), then paired in this step: success too.
        var later = PairStepScans(opening: .paired)
        later.pairingChanged(.revoked)
        #expect(later.sawUnpaired)
        #expect(later.stepState(.revoked, lastProblemSet: false, deadline: nil, now: 0) == .failed(.pairAgain))
        later.scanned()
        later.pairingChanged(.pendingLocalConsent)
        later.pairingChanged(.paired)
        #expect(later.stepState(.paired, lastProblemSet: false, deadline: nil, now: 0) == .paired)
    }

    @Test func theStepsOwnForgetStartsANewAttempt() {
        // Opened while paired ("already paired"), Forget confirmed: REVOKED is where a new attempt starts, not the
        // failure "The saved pairing can't be used any more" (U8 review R1). The problem of the scan made while paired
        // (`lastProblem`, kept by unpair) is not the new attempt's.
        var scans = PairStepScans(opening: .paired)
        scans.forgotten()
        scans.pairingChanged(.revoked)
        #expect(scans.forgottenInThisStep)
        #expect(!scans.hasProblem(.revoked, lastProblemSet: true))
        #expect(scans.stepState(.revoked, lastProblemSet: true, deadline: nil, now: 0) == .scan)
        #expect(scans.stepState(.revoked, lastProblemSet: false, deadline: nil, now: 0) == .scan)
        // A code scanned after the Forget that was rejected (the state stays REVOKED): "not accepted".
        var rejected = scans
        rejected.scanned()
        #expect(rejected.stepState(.revoked, lastProblemSet: true, deadline: nil, now: 0) == .failed(.notAccepted))
        // An accepted one: the seconds left, then the step's success.
        var accepted = scans
        accepted.scanned()
        accepted.pairingChanged(.pendingLocalConsent)
        #expect(accepted.stepState(.pendingLocalConsent, lastProblemSet: false, deadline: 30, now: 0) == .waiting(secondsLeft: 30))
        accepted.pairingChanged(.paired)
        #expect(accepted.stepState(.paired, lastProblemSet: false, deadline: nil, now: 0) == .paired)
        // A Forget that did not take (the state is still PAIRED): still "already paired", never the step's success.
        var notTaken = PairStepScans(opening: .paired)
        notTaken.forgotten()
        #expect(notTaken.stepState(.paired, lastProblemSet: false, deadline: nil, now: 0) == .failed(.alreadyPaired))
        // REVOKED that this step did not make keeps its reason.
        #expect(PairStepScans(opening: .revoked).stepState(.revoked, lastProblemSet: false, deadline: nil, now: 0)
            == .failed(.pairAgain))
    }

    @Test func pairAgainInStepTwoAndReadyUsesSetupsOwnPairStep() {
        // The Android phone unpaired this iPhone during step 2 or Ready (still PAIRED here): "Pair again" goes back to
        // setup's pair step, never to a pair sheet over setup (U8 review R4).
        for tapsContinue in [false, true] {
            var f = SetupFlow(pairing: .unpaired)
            f.handle(.setUp)
            f.pairingChanged(.pendingLocalConsent)
            f.pairingChanged(.paired)
            if tapsContinue { f.handle(.continueTapped) }
            #expect(f.step == (tapsContinue ? .ready : .share))
            do { let accepted = f.handle(.pairTapped); #expect(accepted) }
            #expect(f.step == .pair)
            #expect(f.step.chip.map { [$0.index, $0.of] } == [1, 2])
            // Back while the pairing is still held returns to step 2.
            do { let accepted = f.handle(.back); #expect(accepted) }
            #expect(f.step == .share)
            // Pair again, Forget (REVOKED): the pair step stays; a new pairing moves on to step 2.
            f.handle(.pairTapped)
            f.pairingChanged(.revoked)
            #expect(f.step == .pair)
            f.pairingChanged(.pendingLocalConsent)
            #expect(f.step == .pair)
            f.pairingChanged(.paired)
            #expect(f.step == .share)
        }
        // Once setup is over, "Pair again" belongs to the link banner's sheet, not to setup.
        var done = SetupFlow(pairing: .paired)
        do { let accepted = done.handle(.pairTapped); #expect(!accepted) }
        #expect(done.step == .finished)
    }

    @Test func onlyAPairingJustMadeIsASuccess() {
        #expect(SetupFlow.pairingMade(from: .pendingLocalConsent, to: .paired))
        for old in PairingState.allCases where old != .pendingLocalConsent {
            #expect(!SetupFlow.pairingMade(from: old, to: .paired), "\(old)")
        }
        for new in PairingState.allCases where new != .paired {
            #expect(!SetupFlow.pairingMade(from: .pendingLocalConsent, to: new), "\(new)")
        }
        #expect(!SetupFlow.pairingMade(from: nil, to: .paired))
        #expect(!SetupFlow.pairingMade(from: nil, to: nil))
    }
}
