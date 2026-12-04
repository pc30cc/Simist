import AVFoundation
import SimCompanionProtocol
import SwiftUI
import UIKit

/// Camera scan of the gateway's pairing QR (ADR-0007, development UI). Hands back the first QR text that starts with
/// the PB1 prefix and stops the camera; the text is never logged or shown. Camera access is asked for only when the
/// user opens this view (NSCameraUsageDescription).
struct PairingScannerView: View {
    let onText: (String) -> Void
    let onClose: () -> Void
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        NavigationStack {
            Group {
                switch access {
                case .authorized:
                    QRCameraView(onText: onText)
                        .ignoresSafeArea(edges: .bottom)
                        .accessibilityLabel(Text("pairing.scan.camera"))
                case .notDetermined:
                    ProgressView()
                        .task {
                            _ = await AVCaptureDevice.requestAccess(for: .video)
                            access = AVCaptureDevice.authorizationStatus(for: .video)
                        }
                default:
                    ContentUnavailableView("pairing.scan.denied.title", systemImage: "camera",
                                           description: Text("pairing.scan.denied.body"))
                }
            }
            .navigationTitle(Text("pairing.scan.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("pairing.cancel", action: onClose) }
            }
        }
    }
}

private struct QRCameraView: UIViewControllerRepresentable {
    let onText: (String) -> Void

    func makeUIViewController(context: Context) -> QRCameraController {
        let c = QRCameraController()
        c.onText = onText
        return c
    }

    func updateUIViewController(_ controller: QRCameraController, context: Context) {}
}

/// The capture session is started and stopped on its own queue, as AVFoundation asks.
private final class CaptureBox: @unchecked Sendable {
    let session = AVCaptureSession()
    let queue = DispatchQueue(label: "sc-qr-camera")
    func start() { queue.async { if !self.session.isRunning { self.session.startRunning() } } }
    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }
}

final class QRCameraController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onText: ((String) -> Void)?
    private let box = CaptureBox()
    private var session: AVCaptureSession { box.session }
    private var preview: AVCaptureVideoPreviewLayer?
    private var delivered = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        preview = layer
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        box.start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        box.stop()
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                                    from connection: AVCaptureConnection) {
        let texts = metadataObjects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
        MainActor.assumeIsolated {
            guard !delivered, let text = texts.first(where: { $0.hasPrefix(PairingConstants.textPrefix) }) else { return }
            delivered = true
            box.stop()
            onText?(text)
        }
    }
}
