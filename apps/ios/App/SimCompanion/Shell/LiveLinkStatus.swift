// The live link's status for the product shell (D17-UI-PLAN.md section 8, "Link banner and recovery"): one
// `CompanionStatusReducer` per process over the app's one link session. Debug builds only, like the session it reads
// and every entry to the shell (scripts/check-shell-ui.sh, class debug_only).
//
// - One reducer for the process (U7 review R3). It is made the first time a shell opens and kept after the shell
//   closes, so leaving and re-entering the shell, or switching between the live and the sample phone, never restarts
//   the 60-s looking window. From then on it reduces on every change of the link inputs (Observation), also while the
//   development screens are in front, so a later drop is counted from the drop. It only reads: it writes no log line
//   and changes nothing in the session.
// - Its first window starts at the process's launch when the session has not been READY since it started, else when
//   the reducer is made (`CompanionStatusReducer.firstWindowStart`): an earlier drop happened before anything watched.
// - One clock (U7 review R2). `ShellClock` counts milliseconds on `ContinuousClock`, which keeps counting while the
//   iPhone sleeps, and the timer that turns "Looking" into "Can't reach" sleeps on that same clock. If the timer wakes
//   before the reducer's due time, it waits again rather than leave the status on "Looking".
// - Bluetooth access (`CBManager.authorization`) is not observable: the shell calls `refresh()` when it appears and
//   whenever the app becomes active while it is shown; a later reduce reads it again as well.

#if DEBUG
import Darwin
import Foundation
import Observation
import SimCompanionShell

/// Milliseconds on `ContinuousClock` (it keeps counting while the iPhone sleeps), from a process-wide origin.
enum ShellClock {
    private static let origin = ContinuousClock.now

    static func nowMs() -> Int64 {
        let parts = (ContinuousClock.now - origin).components
        return parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
    }

    /// When this process started, on this clock: the kernel's start time of the process (`kinfo_proc`, wall time, which
    /// also counts through sleep) taken back from now. Nil when the system does not say.
    static func processStartMs() -> Int64? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        let startMs = Int64(start.tv_sec) * 1000 + Int64(start.tv_usec) / 1000
        let wallMs = Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
        let ageMs = wallMs - startMs
        guard startMs > 0, ageMs >= 0 else { return nil }
        return nowMs() - ageMs
    }
}

@MainActor
@Observable
final class LiveLinkStatus {
    /// Made the first time a live shell opens, never at launch: nothing of the shell touches the session before then.
    static let shared = LiveLinkStatus(session: CompanionLinkService.shared.session)

    /// The status now.
    private(set) var status: CompanionStatus
    /// When the status changes by itself if nothing else changes first (`ShellClock` milliseconds), nil when nothing
    /// is due.
    private(set) var nextChangeMs: Int64? = nil

    @ObservationIgnored private let source: LiveShellSource
    @ObservationIgnored private var reducer: CompanionStatusReducer
    @ObservationIgnored private var inputs: LinkInputs
    @ObservationIgnored private var timer: Task<Void, Never>? = nil

    private init(session: LinkSessionModel) {
        let source = LiveShellSource(session: session)
        let now = ShellClock.nowMs()
        var reducer = CompanionStatusReducer(launchedAtMs: CompanionStatusReducer.firstWindowStart(
            launchedAtMs: ShellClock.processStartMs(), nowMs: now, readySinceSessionStart: session.readySessions > 0))
        let inputs = source.linkInputs
        status = reducer.reduce(inputs, nowMs: now)
        self.source = source
        self.reducer = reducer
        self.inputs = inputs
        observe()
    }

    /// Reads the inputs again and reduces (Bluetooth access is not observable).
    func refresh() {
        reduce(source.linkInputs)
    }

    /// Reads the inputs under observation and reduces them; runs again once any of them changes.
    private func observe() {
        let new = withObservationTracking {
            source.linkInputs
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        reduce(new)
    }

    private func reduce(_ new: LinkInputs) {
        inputs = new
        let next = reducer.reduce(new, nowMs: ShellClock.nowMs())
        if next != status { status = next }
        schedule(reducer.nextChangeMs())
    }

    /// Sleeps on `ShellClock`'s clock until [due], then reduces the last inputs again. A reduce that moves or clears
    /// the due time replaces this timer; one that leaves it as it is (woken early) keeps this timer waiting.
    private func schedule(_ due: Int64?) {
        if due == nextChangeMs && (due == nil || timer != nil) { return }
        timer?.cancel()
        timer = nil
        nextChangeMs = due
        guard let due else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                let wait = due - ShellClock.nowMs()
                // `Task.sleep(for:)` sleeps on ContinuousClock, the clock of `ShellClock`. Never a busy loop: a due time
                // already passed that the reducer has not reached waits a second.
                try? await Task.sleep(for: .milliseconds(wait > 0 ? wait : 1_000))
                guard !Task.isCancelled, let self else { return }
                self.reduce(self.inputs)
            }
        }
    }
}
#endif
