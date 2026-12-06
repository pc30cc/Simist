// The shell's scan sheet (D17-UI-PLAN.md section 8, "Scan sheet"): the camera with a viewfinder and a hint, Cancel, and
// "Open Settings" when the camera is not allowed. It is a new representable over the development path's internal
// `QRCameraController` (Link/PairingScannerView.swift, unchanged and protected): that controller hands back only text
// with the PB1 prefix (`SCPB:`), once, and stops the camera. The text goes to the pair step, which passes it to
// `LinkSessionModel.pair(with:)`; it is never shown or logged here. Camera access is asked for only when the sheet
// opens (NSCameraUsageDescription). VoiceOver hears "Code read" when a code was taken.

import AVFoundation
import SimCompanionShell
import SwiftUI
import UIKit

struct ShellScannerSheet: View {
    /// Receives the scanned pairing text (PB1 prefix only). The sheet does not close itself: the caller does.
    let onText: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        NavigationStack {
            Group {
                switch access {
                case .authorized:
                    ZStack(alignment: .bottom) {
                        ShellQRCamera { text in deliver(text) }
                            .ignoresSafeArea(edges: .bottom)
                            .accessibilityElement()
                            .accessibilityLabel(Text(shell: .scanCamera))
                        Viewfinder()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        Text(shell: .scanHint)
                            .font(.subheadline.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(ShellTheme.textPrimary)
                            .padding(.horizontal, ShellMetrics.grid * 4)
                            .padding(.vertical, ShellMetrics.grid * 3)
                            .background(ShellTheme.cardSolid, in: Capsule())
                            .padding(.horizontal, ShellMetrics.screenMargin)
                            .padding(.bottom, ShellMetrics.sectionGap)
                    }
                case .notDetermined:
                    ProgressView()
                        .tint(ShellTheme.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .task {
                            _ = await AVCaptureDevice.requestAccess(for: .video)
                            access = AVCaptureDevice.authorizationStatus(for: .video)
                        }
                default:
                    ContentUnavailableView {
                        Label {
                            Text(shell: .scanDeniedTitle)
                        } icon: {
                            Image(systemName: "camera")
                        }
                    } description: {
                        Text(shell: .scanDeniedDetail)
                    } actions: {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        } label: {
                            Text(shell: .actionOpenSettings)
                        }
                    }
                    .foregroundStyle(ShellTheme.textPrimary)
                }
            }
            .shellScreenBackground()
            .navigationTitle(Text(shell: .scanTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text(shell: .actionCancel)
                    }
                }
            }
            .modifier(ShellNavigationChrome())
        }
        .preferredColorScheme(.dark)
        .tint(ShellTheme.accent)
    }

    private func deliver(_ text: String) {
        UIAccessibility.post(notification: .announcement, argument: ShellKey.scanRead.localized)
        onText(text)
    }
}

/// The square the code goes in. Decorative: the hint says what to do. Its size has nothing to do with text size (no
/// Dynamic Type scaling): at most `maxSide`, and never wider or taller than the camera area less the screen margins,
/// so it stays on screen on every iPhone and at every text size (U8 review R6).
private struct Viewfinder: View {
    static let maxSide: CGFloat = 260

    var body: some View {
        GeometryReader { geometry in
            let room = min(geometry.size.width, geometry.size.height) - 2 * ShellMetrics.screenMargin
            let side = max(0, min(Self.maxSide, room))
            RoundedRectangle(cornerRadius: ShellMetrics.cardRadius, style: .continuous)
                .strokeBorder(ShellTheme.accent, lineWidth: 3)
                .frame(width: side, height: side)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .accessibilityHidden(true)
    }
}

/// The development path's camera controller, unchanged: it delivers the first `SCPB:` text once and stops.
private struct ShellQRCamera: UIViewControllerRepresentable {
    let onText: (String) -> Void

    func makeUIViewController(context: Context) -> QRCameraController {
        let controller = QRCameraController()
        controller.onText = onText
        return controller
    }

    func updateUIViewController(_ controller: QRCameraController, context: Context) {
        controller.onText = onText
    }
}
