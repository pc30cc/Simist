import SwiftUI

@main
struct SimCompanionApp: App {
    var body: some Scene {
        WindowGroup {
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
}
