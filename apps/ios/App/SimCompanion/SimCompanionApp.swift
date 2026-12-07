import Combine
import SwiftUI

@main
struct SimCompanionApp: App {
    /// Creates `CompanionLinkService` at process start, also for a background relaunch (ADR-0009 decision 2).
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    @State private var tab = LinkSessionView.launchedForLt1Soak ? 0 : 1
    #endif

    var body: some Scene {
        WindowGroup {
            content
                // Log the diagnostics rows whenever the app becomes active, whichever tab is shown,
                // so opening the app is enough to record DIAG-001 (R19: no launch from the Mac).
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active {
                        DiagnosticsLog.write(PlatformFactsProvider.collect(), trigger: "app-active")
                        #if DEBUG
                        // Also the link session's "came to the front" when no willEnterForeground marked it (EV-B04-BG-1
                        // B9 logged this DIAG1 line but no "LK1 app front"; LINK.md 5.1 "Pending work").
                        CompanionLinkService.shared.sceneBecameActive()
                        #endif
                    }
                    #if DEBUG
                    if phase == .background { CompanionLinkService.shared.sceneEnteredBackground() }
                    #endif
                }
                #if DEBUG
                // NF-2: a tapped SMS or "Not sent" notice opens its conversation over the session tab.
                .onReceive(NotificationCenter.default.publisher(for: SmsNoticeTap.name)) { _ in tab = 1 }
                #endif
                // D22 switch 2: a call started from the Phone app's Recents or a contact card (INStartCallIntent).
                .onContinueUserActivity(CallIntentRoute.activityType) { activity in
                    #if DEBUG
                    tab = 1 // the session screens show the confirmation naming the Android SIM
                    #endif
                    CallIntentRoute.continueActivity(activity)
                }
        }
    }

    @ViewBuilder private var content: some View {
        #if DEBUG
        // Debug builds only. The LK1 session tab opens first on a plain launch and with `-sc_link_mode session`. The
        // unauthenticated BLE link test (LT1) tab exists only with `-sc_link_mode lt1soak` (it then opens first) or
        // `-sc_lab_tools YES` (ADR-0009 decision 10): a plain launch shows no unauthenticated path.
        TabView(selection: $tab) {
            if LinkSessionView.labToolsEnabled {
                LinkTestView()
                    .tabItem { Label("tab.linktest", systemImage: "antenna.radiowaves.left.and.right") }
                    .tag(0)
            }
            LinkSessionView()
                .tabItem { Label("tab.linksession", systemImage: "link") }
                .tag(1)
            DiagnosticsView()
                .tabItem { Label("tab.diagnostics", systemImage: "stethoscope") }
                .tag(2)
        }
        #else
        DiagnosticsView()
        #endif
    }
}
