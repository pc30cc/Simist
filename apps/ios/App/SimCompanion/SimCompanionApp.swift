import Combine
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
    /// The Preview tab only on a launch with no development argument (`AppSurface.offersPreview`, review R2-DEV-1): a
    /// script or lab launch keeps the LT1 tab's test, which lives in the development `TabView`, and never reaches the
    /// shell.
    private static let previewOffered = AppSurface.offersPreview { key in
        UserDefaults.standard.object(forKey: key).map { String(describing: $0) }
    }
    #endif

    init() {
        #if DEBUG
        // The shell's Persian font (Vazirmatn) and its bars' fonts, before any view is made
        // (Shell/Design/ShellFonts.swift); nothing happens in the other languages. Debug builds only, like the shell.
        ShellFonts.prepare()
        #endif
    }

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
                    #if DEBUG
                    // The development tab above is main's, unchanged (review R3-DEV-3); only the shell is gated. Only a
                    // call that now waits for its confirmation naming the Android SIM changes the root (review
                    // R2-IOS-3): an ignored one (switch 2 off, no number) or an emergency number handed to this
                    // iPhone's Phone app leaves the shell as it is. That confirmation belongs to the development call
                    // presenter, mounted only inside LinkSessionView: from the product shell the development root comes
                    // back, as its Leave does, so the dialog shows now and not later on leaving the shell (D17 preview,
                    // review R1-DEV-1). Both changes reach SwiftUI in the same update as the request.
                    if CompanionLinkService.shared.session.phone.phoneAppCall != nil {
                        surface = .development // the shell's root mounts no such confirmation
                    }
                    #endif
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
                // The product preview's entry, never selected by default, and only on a launch with no development
                // argument (review R2-DEV-1).
                if Self.previewOffered {
                    PreviewEntryView { mode in surface = .shell(mode) }
                        .tabItem { Label { Text(shell: .previewTab) } icon: { Image(systemName: "sparkles") } }
                        .tag(3)
                }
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
