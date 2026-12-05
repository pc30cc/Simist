import SwiftUI

@main
struct SimCompanionApp: App {
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    @State private var tab = LinkSessionView.launchedForSession ? 1 : 0
    #endif

    var body: some Scene {
        WindowGroup {
            content
                // Log the diagnostics rows whenever the app becomes active, whichever tab is shown,
                // so opening the app is enough to record DIAG-001 (R19: no launch from the Mac).
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active {
                        DiagnosticsLog.write(PlatformFactsProvider.collect(), trigger: "app-active")
                    }
                }
        }
    }

    @ViewBuilder private var content: some View {
        #if DEBUG
        // Debug builds only. The LK1 session tab opens first on a plain launch and with `-sc_link_mode session`;
        // the unauthenticated BLE link test (LT1) tab opens first only with `-sc_link_mode lt1soak`.
        TabView(selection: $tab) {
            LinkTestView()
                .tabItem { Label("tab.linktest", systemImage: "antenna.radiowaves.left.and.right") }
                .tag(0)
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
