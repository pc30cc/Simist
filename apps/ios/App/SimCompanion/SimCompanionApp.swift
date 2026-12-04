import SwiftUI

@main
struct SimCompanionApp: App {
    @Environment(\.scenePhase) private var scenePhase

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
        // Debug builds only: the unauthenticated BLE link test (LT1) comes first.
        TabView {
            LinkTestView()
                .tabItem { Label("tab.linktest", systemImage: "antenna.radiowaves.left.and.right") }
            DiagnosticsView()
                .tabItem { Label("tab.diagnostics", systemImage: "stethoscope") }
        }
        #else
        DiagnosticsView()
        #endif
    }
}
