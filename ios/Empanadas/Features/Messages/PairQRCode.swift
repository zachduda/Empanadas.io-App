@preconcurrency import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

// Drawn and read here, never by the site: the code keeps the site from putting in a key of its own.

struct PairQRCode: View {
    let text: String

    var body: some View {
        if let image = Self.image(text) {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: 200, height: 200)
                .padding(12)
                .background(.white, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("QR code for the code below")
        }
    }

    /// Made once: a context is expensive to create and the body draws again whenever its parent does.
    private static let context = CIContext()

    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cg = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

enum PairScanner {
    static var hasCamera: Bool { AVCaptureDevice.default(for: .video) != nil }
}

struct PairScannerSheet: View {
    /// Whose code to verify, rather than a new device's.
    var friend: String?
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var failed = false
    @State private var interrupted = false

    var body: some View {
        NavigationStack {
            Group {
                switch access {
                case .authorized where failed:
                    ContentUnavailableView("Camera Not Working", systemImage: "camera",
                                           description: Text(friend == nil ? String(localized: "The camera couldn't be started. Type the code instead.")
                                                             : String(localized: "The camera couldn't be started. Compare the codes yourselves instead.")))
                case .authorized:
                    QRScannerView(accept: { read($0) != nil }, found: { text in
                        guard let code = read(text) else { return }
                        dismiss()
                        found(code)
                    }, failed: { failed = true }, interrupted: { interrupted = $0 })
                    .ignoresSafeArea(edges: .bottom)
                    .overlay(alignment: .bottom) {
                        Text(hint)
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                            .padding(24)
                    }
                case .notDetermined:
                    ProgressView()
                default:
                    ContentUnavailableView {
                        Label("Camera Not Allowed", systemImage: "camera")
                    } description: {
                        Text(friend == nil ? String(localized: "Allow Empanadas.io to use the camera in Settings to scan the code, or type it instead.")
                             : String(localized: "Allow Empanadas.io to use the camera in Settings to scan the code, or compare the codes yourselves."))
                    } actions: {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                }
            }
            .navigationTitle("Scan QR Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                guard access == .notDetermined else { return }
                _ = await AVCaptureDevice.requestAccess(for: .video)
                access = AVCaptureDevice.authorizationStatus(for: .video)
            }
        }
    }

    private func read(_ text: String) -> String? {
        friend == nil ? MessageCrypto.pairCode(scanned: text) : MessageCrypto.verifyCode(scanned: text)
    }

    private var hint: String {
        guard let friend else {
            return interrupted ? String(localized: "The camera can't be used beside another app. Make Empanadas.io full screen, or type the code instead.")
                : String(localized: "Point your camera at the QR code your new device shows.")
        }
        return interrupted ? String(localized: "The camera can't be used beside another app. Make Empanadas.io full screen, or compare the codes yourselves.")
            : String(localized: "Point your camera at the QR code on \(friend)'s screen.")
    }
}

private struct QRScannerView: UIViewControllerRepresentable {
    let accept: @MainActor (String) -> Bool
    let found: @MainActor (String) -> Void
    let failed: @MainActor () -> Void
    let interrupted: @MainActor (Bool) -> Void

    func makeUIViewController(context: Context) -> QRScannerController {
        QRScannerController(accept: accept, found: found, failed: failed, interrupted: interrupted)
    }

    func updateUIViewController(_ controller: QRScannerController, context: Context) {}
}

private final class CaptureSession: @unchecked Sendable {
    // Only started/stopped on `queue`; the session itself is configured on the main thread before starting.
    nonisolated(unsafe) let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "io.empanadas.app.qr-scanner")

    func start() {
        nonisolated(unsafe) let session = session
        queue.async { if !session.isRunning { session.startRunning() } }
    }

    func stop() {
        nonisolated(unsafe) let session = session
        queue.async { if session.isRunning { session.stopRunning() } }
    }
}

private final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let capture = CaptureSession()
    private let accept: @MainActor (String) -> Bool
    private let found: @MainActor (String) -> Void
    private let failed: @MainActor () -> Void
    private let interrupted: @MainActor (Bool) -> Void
    private var preview: AVCaptureVideoPreviewLayer?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotated: NSKeyValueObservation?
    private var done = false

    init(accept: @escaping @MainActor (String) -> Bool, found: @escaping @MainActor (String) -> Void,
         failed: @escaping @MainActor () -> Void, interrupted: @escaping @MainActor (Bool) -> Void) {
        self.accept = accept
        self.found = found
        self.failed = failed
        self.interrupted = interrupted
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let session = capture.session
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return fail() }
        session.addInput(input)
        // In Split View on an iPad.
        if session.isMultitaskingCameraAccessSupported { session.isMultitaskingCameraAccessEnabled = true }
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return fail() }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        preview = layer
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sessionFailed), name: AVCaptureSession.runtimeErrorNotification, object: session)
        center.addObserver(self, selector: #selector(sessionInterrupted), name: AVCaptureSession.wasInterruptedNotification, object: session)
        center.addObserver(self, selector: #selector(sessionResumed), name: AVCaptureSession.interruptionEndedNotification, object: session)

        let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        self.rotation = rotation
        rotated = rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.turnPreview() }
        }
    }

    private func turnPreview() {
        guard let angle = rotation?.videoRotationAngleForHorizonLevelPreview, let connection = preview?.connection,
              connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
    }

    /// After this pass: SwiftUI may still be making the view.
    private func fail() {
        Task { failed() }
    }

    @objc nonisolated private func sessionFailed() {
        Task { @MainActor in failed() }
    }

    @objc nonisolated private func sessionInterrupted(_ notification: Notification) {
        let reason = (notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int).flatMap(AVCaptureSession.InterruptionReason.init)
        guard reason == .videoDeviceNotAvailableWithMultipleForegroundApps else { return }
        Task { @MainActor in interrupted(true) }
    }

    @objc nonisolated private func sessionResumed() {
        Task { @MainActor in interrupted(false) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        capture.start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        capture.stop()
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        let texts = metadataObjects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
        MainActor.assumeIsolated {
            guard !done, let text = texts.first(where: accept) else { return }
            done = true
            capture.stop()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            found(text)
        }
    }
}

extension MessageCrypto {
    /// The site's Messages with the code after the #, so opening it never sends the code.
    static func pairLink(_ code: String) -> String? {
        guard let typed = pairCode(code) else { return nil }
        return SiteURLs.site.absoluteString + "/v2/messages#pair=" + typed
    }

    static func verifyLink(_ code: String) -> String {
        SiteURLs.site.absoluteString + "/v2/messages#verify=" + code
    }
}
