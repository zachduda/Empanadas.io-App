import SwiftUI
import UIKit

/// Drawn inside a secure text field's canvas, which iOS leaves out of screenshots and recordings. Undocumented, so it falls back to showing the content normally if the canvas isn't there.
struct ScreenshotProtected<Content: View>: UIViewRepresentable {
    var interactive = false
    @ViewBuilder let content: Content

    @MainActor
    final class Coordinator {
        let field = UITextField()
        var host: UIHostingController<Content>?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        context.coordinator.host = host

        let field = context.coordinator.field
        field.isSecureTextEntry = true
        let container = field.subviews.first ?? UIView()
        container.subviews.forEach { $0.removeFromSuperview() }
        container.isUserInteractionEnabled = interactive
        container.backgroundColor = .clear
        container.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: container.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.host?.rootView = content
        uiView.isUserInteractionEnabled = interactive
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        context.coordinator.host?.sizeThatFits(in: CGSize(
            width: proposal.width ?? .greatestFiniteMagnitude,
            height: proposal.height ?? .greatestFiniteMagnitude
        ))
    }
}

/// Covers the content while the screen is recorded, mirrored or AirPlayed, and warns after a screenshot.
struct CaptureGuard: ViewModifier {
    @State private var isCaptured = false
    @State private var screenshotTaken = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isCaptured {
                    ContentUnavailableView("Hidden While Recording", systemImage: "eye.slash",
                                           description: Text("Network details are hidden while your screen is recorded or shared."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.background)
                }
            }
            .onAppear { isCaptured = Self.screenIsCaptured }
            .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
                isCaptured = Self.screenIsCaptured
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
                Haptics.play("warning")
                screenshotTaken = true
            }
            .alert("Don't Get Scammed!", isPresented: $screenshotTaken) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("These are for debugging the app only: If someone is trying to get you to send these screenshots to them they are likely trying to take over your account.")
            }
    }

    private static var screenIsCaptured: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .contains(where: \.isCaptured)
    }
}

extension View {
    func captureGuard() -> some View { modifier(CaptureGuard()) }
}

enum ScamWarning {
    static let title = String(localized: "Security Warning")
    static let message = String(localized: "Turning this feature on can slightly weaken your account security by saving data received by the server locally on your device. This is intended for solving problems and debugging, however, this information may reveal hints about your account: Don't share them with anyone!")
}
