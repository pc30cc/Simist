import Testing
@testable import SimCompanionProtocol

// The install binding of the companion's stored trust (InstallBinding.swift; PAIRING.md section 8; DECISIONS D15).
@Suite struct InstallBindingTests {
    private let mine = [UInt8](repeating: 7, count: InstallBinding.idBytes)
    private let other = [UInt8](repeating: 8, count: InstallBinding.idBytes)

    @Test func aRecordOfThisInstallIsKept() {
        #expect(InstallBinding.decide(.present(mine), .present(boundTo: mine)) == .keep)
    }

    @Test func anInstallIdWithoutARecordChangesNothing() {
        #expect(InstallBinding.decide(.present(mine), .absent) == .nothingStored)
    }

    @Test func withoutAnInstallIdEveryRecordIsClearedAndANewIdWritten() {
        // A delete and reinstall, a restore of the app's data, another phone: the id file (excluded from backups) is gone.
        for r in [StoredRecordState.absent, .present(boundTo: mine), .present(boundTo: other), .present(boundTo: nil)] {
            #expect(InstallBinding.decide(.absent, r) == .clear(.newInstall, newInstallId: true), "\(r)")
        }
    }

    @Test func aRecordOfAnotherInstallIsCleared() {
        #expect(InstallBinding.decide(.present(mine), .present(boundTo: other)) == .clear(.otherInstall, newInstallId: false))
        let oneBitOff = [UInt8](repeating: 7, count: InstallBinding.idBytes - 1) + [6]
        #expect(InstallBinding.decide(.present(mine), .present(boundTo: oneBitOff)) == .clear(.otherInstall, newInstallId: false))
        #expect(InstallBinding.decide(.present(mine), .present(boundTo: [7])) == .clear(.otherInstall, newInstallId: false))
    }

    @Test func aRecordWrittenBeforeTheBindingIsCleared() {
        #expect(InstallBinding.decide(.present(mine), .present(boundTo: nil)) == .clear(.unbound, newInstallId: false))
    }

    @Test func aDamagedInstallIdCountsAsANewInstall() {
        for bad in [[UInt8](), [UInt8](repeating: 7, count: InstallBinding.idBytes - 1), [UInt8](repeating: 7, count: InstallBinding.idBytes + 1)] {
            #expect(InstallBinding.decide(.present(bad), .present(boundTo: bad)) == .clear(.newInstall, newInstallId: true), "\(bad.count)")
        }
    }

    @Test func nothingIsDecidedWhileTheFileOrTheKeychainCannotBeRead() {
        // Before the first unlock: neither clear nor keep; the app reports its trust as unavailable and retries.
        for (id, r) in [(InstallIdState.unreadable, StoredRecordState.present(boundTo: mine)), (.unreadable, .absent),
                        (.present(mine), .unavailable), (.absent, .unavailable)] {
            #expect(InstallBinding.decide(id, r) == .wait, "\(id) \(r)")
        }
    }

    @Test func theComparisonIsExact() {
        #expect(InstallBinding.equal(mine, mine))
        #expect(!InstallBinding.equal(mine, other))
        #expect(!InstallBinding.equal(mine, Array(mine.dropLast())))
        #expect(InstallBinding.equal([], []))
    }

    @Test func everyByteOfTheIdCounts() {
        // An id that differs from this install's in any one byte is another install's, wherever that byte is.
        for i in 0..<InstallBinding.idBytes {
            var near = mine
            near[i] ^= 1
            #expect(!InstallBinding.equal(mine, near), "byte \(i)")
            #expect(InstallBinding.decide(.present(mine), .present(boundTo: near)) == .clear(.otherInstall, newInstallId: false),
                    "byte \(i)")
        }
    }
}
