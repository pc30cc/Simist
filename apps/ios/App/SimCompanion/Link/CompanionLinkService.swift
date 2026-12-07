import Foundation
import SimCompanionProtocol
import UIKit

/// The companion's one link service per process (ADR-0009 decision 2). Created when the process starts, also for a
/// background relaunch by iOS (`AppDelegate.application(_:didFinishLaunchingWithOptions:)`), never by a view. It owns
/// the process's one `CBCentralManager` (`SharedCentral`, with the restore identifier) and the LK1 session model
/// (`LinkSessionModel`: the `LinkDriver`, the pairing, the command client and the phone center). Views only observe it.
///
/// What runs where (ADR-0009): the session's link, its handshakes and its Ping answers run whenever iOS lets the process
/// run (`bluetooth-central`); the development screen's RTT Pings and the session renewal run only while the app is in
/// front; nothing runs to keep the app alive (no timers, polling, audio or other activity). Before the first unlock
/// after a restart the stored pairing cannot be read: the session waits for `protectedDataDidBecomeAvailable`, and an
/// unreadable Keychain is never taken for a missing pairing.
///
/// Debug builds only, like the LK1 session itself: a release build has no link session yet and creates no manager.
@MainActor
final class CompanionLinkService {
    static let shared = CompanionLinkService()

    let central = SharedCentral()
    private(set) lazy var session = LinkSessionModel(central: central)
    private var started = false
    #if DEBUG
    /// The start-delay probe, when a launch asked for it (EV-B04-BG-3 F12 option D step 2); the session does not run then.
    private var probe: StartDelayProbeRunner?
    #endif

    private init() {}

    /// Once per process, at launch.
    func processStarted() {
        guard !started else { return }
        started = true
        #if DEBUG
        if let mode = StartDelayProbeRunner.requestedMode { return startProbe(mode) }
        let wantsSession = LinkSessionView.launchedForSession || LinkSessionView.launchedForPairing
        central.sessionWillRun = wantsSession
        central.onLine = { [weak self] line in MainActor.assumeIsolated { self?.session.note("LK1 \(line)") } }
        _ = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.session.protectedDataBecameAvailable() }
        }
        let s = session
        let state = UIApplication.shared.applicationState
        s.note("LK1 process start: app=\(state == .background ? "background" : "front") protected_data=\(UIApplication.shared.isProtectedDataAvailable ? "yes" : "no")")
        // Restoration needs the manager with its identifier at launch; created only when Bluetooth is already allowed,
        // so that a launch never prompts by itself (the first session start prompts, as before).
        // F17 (EV-B04-BG-5): the first process after a restart logged its start and, 6 s later, the restore, but no
        // session line. How long the manager took to create, and how much background time iOS gave this launch, tell a
        // slow start from one that never ran.
        let createdFrom = DispatchTime.now().uptimeNanoseconds
        let hadManager = central.manager != nil
        central.createIfAuthorized()
        let createMs = (DispatchTime.now().uptimeNanoseconds - createdFrom) / 1_000_000
        let manager = hadManager ? "already there"
            : central.manager != nil ? "created in \(createMs) ms" : "not created (Bluetooth not allowed yet)"
        let left = UIApplication.shared.backgroundTimeRemaining
        let time = left > 86_400 ? "unlimited" : "\(Int(left)) s"
        s.note("LK1 BLE manager at process start: \(manager); background time left \(time)")
        if wantsSession { s.startWhenTrustReadable() }
        #endif
    }

    #if DEBUG
    /// The start-delay probe instead of the session (`-sc_start_delay_probe front|background`): no link session, no
    /// SharedCentral manager; the probe's own connects are the only ones. `background` starts it when the app enters the
    /// background, or at once for a process iOS started in the background.
    private func startProbe(_ mode: StartDelayProbe.Mode) {
        central.sessionWillRun = false
        let s = session
        let probe = StartDelayProbeRunner { line in MainActor.assumeIsolated { s.note("LK1 \(line)") } }
        self.probe = probe
        let state = UIApplication.shared.applicationState
        s.note("LK1 process start: app=\(state == .background ? "background" : "front") protected_data=\(UIApplication.shared.isProtectedDataAvailable ? "yes" : "no")")
        s.note("LK1 \(StartDelayProbe.started(mode))")
        if mode == .front || state == .background { return probe.begin() }
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.probe?.begin() }
        }
    }
    #endif

    /// The app's scene became active (`SimCompanionApp`): the session counts it as coming to the front when no
    /// willEnterForeground did (`LinkSessionModel.sceneBecameActive`). Debug builds only, like the session.
    func sceneBecameActive() {
        #if DEBUG
        guard started else { return }
        session.sceneBecameActive()
        session.phone.sceneBecameActive() // NF-2: the shown sheet's draft notice goes
        #endif
    }

    /// The app's scene went to the background (`SimCompanionApp`): a tapped notice's draft whose sheet never came up,
    /// and the shown thread sheet's text, go to Notification Center (NF-2, `PhoneCenter.sceneEnteredBackground`).
    /// Debug builds only.
    func sceneEnteredBackground() {
        #if DEBUG
        guard started else { return }
        session.phone.sceneEnteredBackground()
        #endif
    }
}

/// Creates the link service when the process starts (scene-based SwiftUI app: the delegate still gets
/// `didFinishLaunching`, also for a background relaunch by iOS).
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MainActor.assumeIsolated {
            #if DEBUG
            // NF-2: the notification delegate and the SMS Reply category first, as an explicit launch step: they must be
            // set before the app finishes launching, so a tap or a Reply that relaunched the app is delivered, whatever
            // later creates the session and its notifier (debug builds only, like the notices themselves).
            NoticeSetup.register()
            #endif
            CompanionLinkService.shared.processStarted()
        }
        return true
    }
}
