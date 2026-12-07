import SimCompanionShell
import SwiftUI

@main
struct SimCompanionApp: App {
    /// Creates `CompanionLinkService` at process start, also for a background relaunch (ADR-0009 decision 2).
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    @State private var tab = LinkSessionView.launchedForLt1Soak ? 0 : 1
    /// Which root this launch shows (D17 product preview, owner decision D21; docs/product/DEV-UI-CONTRACT.md). The
    /// development screens on every plain or script launch; the product shell only for `-sc_ui product` or
    /// `-sc_ui_demo YES` with no development argument (`AppSurface.initial`, tested on Linux). Kept in memory only:
    /// every relaunch starts on the development screens again.
    @State private var surface = AppSurface.initial { key in
        UserDefaults.standard.object(forKey: key).map { String(describing: $0) }
    }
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
                }
                // D22 switch 2: a call started from the Phone app's Recents or a contact card (INStartCallIntent).
                .onContinueUserActivity(CallIntentRoute.activityType) { activity in
                    #if DEBUG
                    tab = 1 // the session screens show the confirmation naming the Android SIM
                    // That confirmation belongs to the development call presenter, mounted only inside LinkSessionView.
                    // From the product shell the development root comes back first, as its Leave does, so the dialog
                    // shows now and not later on leaving the shell (D17 preview, review R1-DEV-1).
                    surface = .development // the shell's root mounts no such confirmation
                    #endif
                    CallIntentRoute.continueActivity(activity)
                }
        }
    }

    @ViewBuilder private var content: some View {
        #if DEBUG
        // The surface replaces the root, never overlays it: exactly one call presenter is mounted (the development one
        // inside LinkSessionView, or the shell's own `ShellCallPresenter`). The scene-phase hook above stays on
        // `content`, so it runs whichever surface is shown.
        switch surface {
        case .development:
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
                // The product preview's entry, never selected by default.
                PreviewEntryView { mode in surface = .shell(mode) }
                    .tabItem { Label { Text(shell: .previewTab) } icon: { Image(systemName: "sparkles") } }
                    .tag(3)
            }
        case .shell(let mode):
            ShellRootView(mode: mode, switchMode: { surface = .shell($0) }, leave: {
                // Back to the LK1 session tab, as on a plain launch.
                tab = AppSurface.sessionTab
                surface = .development
            })
        }
        #else
        DiagnosticsView()
        #endif
    }
}
