import SwiftUI
import UIKit

/// One photo over the whole screen: pinch or double tap to zoom, pull down to close.
struct PhotoViewer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let message: DirectMessage
    let sender: String
    @State private var image: OpenedPhoto?
    @State private var trouble: MessagePhotos.Trouble?
    @State private var tries = 0
    @State private var screen = CGSize.zero

    private var isVeiled: Bool { PhotoBubble.Source.message(message).isVeiled }

    var body: some View {
        ZStack {
            Color.black
                .onGeometryChange(for: CGSize.self) { $0.size } action: { screen = $0 }
            if image != nil, isVeiled {
                ContentUnavailableView {
                    Label("This might be sensitive", systemImage: "eye.slash")
                } actions: {
                    Button("View Photo") {
                        if let photo = message.photo { MessagePhotos.shared.reveal(photo) }
                    }
                    .buttonStyle(.readableProminent)
                }
            } else if let image {
                ZoomingImage(photo: image, label: Bubble.photoLabel(fromMe: message.fromMe, sender: sender, caption: message.caption)) { dismiss() }
            } else if let trouble {
                ContentUnavailableView {
                    Label(trouble.text, systemImage: "photo")
                } actions: {
                    if trouble == .unreachable {
                        Button("Try Again") { tries += 1 }
                            .buttonStyle(.readableProminent)
                    }
                }
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) { bar }
        .overlay(alignment: .bottom) { caption }
        .overlay {
            // For the app switcher's picture, as MessagesGate.
            if model.messagesLock.isOn, scenePhase != .active { Color.black.ignoresSafeArea() }
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .accessibilityAction(.escape) { dismiss() }
        .task(id: tries) { await load() }
    }

    private func load() async {
        guard image == nil else { return }
        trouble = nil
        do {
            image = try await MessagePhotos.shared.whole(message, account: model.account)
        } catch {
            guard !Task.isCancelled else { return }
            trouble = error as? MessagePhotos.Trouble ?? .unreachable
        }
    }

    private var bar: some View {
        HStack(spacing: 12) {
            button("xmark", String(localized: "Close")) { dismiss() }
                .keyboardShortcut(.cancelAction)
            VStack(spacing: 2) {
                Text(message.fromMe ? String(localized: "You") : sender)
                    .font(.subheadline.weight(.semibold))
                if let sent = message.sent {
                    Text(sent.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                }
            }
            .lineLimit(1)
            .shrinksToFitWidth(0.6)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            button("square.and.arrow.up", String(localized: "Share Photo")) {
                if let image { Task { ShareSheet.present([await image.shareable()]) } }
            }
            .disabled(image == nil || isVeiled)
        }
        // As far as the system's own bars grow. Holding a button shows it large.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background {
            // As dark as the caption's all the way behind the words, and fading out below them.
            VStack(spacing: 0) {
                Color.black.opacity(0.6)
                LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 28)
            }
            .padding(.bottom, -28)
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.18), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer { Label(label, systemImage: symbol) }
    }

    /// The photo's, so its words start where it does.
    private var captionWidth: CGFloat {
        guard let size = image?.still.size, size.width > 0, size.height > 0, screen.height > 0 else { return .infinity }
        return max(320, screen.height * size.width / size.height)
    }

    @ViewBuilder
    private var caption: some View {
        if image != nil, !message.caption.isEmpty {
            ScrollView {
                Text(MessageLinks.attributed(message.caption))
                    .font(.callout)
                    .foregroundStyle(.white)
                    .tint(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 160)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: captionWidth)
            .frame(maxWidth: .infinity)
            .background { Color.black.opacity(0.6).ignoresSafeArea() }
        }
    }
}

private struct ZoomingImage: UIViewRepresentable {
    let photo: OpenedPhoto
    let label: String
    let close: () -> Void

    func makeUIView(context: Context) -> ZoomingScrollView { ZoomingScrollView(photo: photo, label: label, close: close) }

    func updateUIView(_ view: ZoomingScrollView, context: Context) {}
}

private final class ZoomingScrollView: UIScrollView, UIScrollViewDelegate {
    private let picture: UIImageView
    private let moving: Data?
    private var playing: Task<Void, Never>?
    private let close: () -> Void
    private var fitted = CGSize.zero
    /// Past here, letting go closes it.
    private static let pull: CGFloat = 80

    init(photo: OpenedPhoto, label: String, close: @escaping () -> Void) {
        picture = UIImageView(image: photo.still)
        moving = photo.moving
        self.close = close
        super.init(frame: .zero)
        delegate = self
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        alwaysBounceVertical = true
        picture.isAccessibilityElement = true
        picture.accessibilityLabel = label
        picture.accessibilityTraits = .image
        addSubview(picture)
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice))
        twice.numberOfTapsRequired = 2
        addGestureRecognizer(twice)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Opened to be seen, so it moves whatever the device is told.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        playing?.cancel()
        guard window != nil, let moving else { return }
        playing = Task { [picture] in await FilmPlayer.play(moving) { picture.image = $0 } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if fitted != bounds.size {
            fitted = bounds.size
            fit()
        }
        center(picture)
    }

    private func fit() {
        guard let size = picture.image?.size, size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        zoomScale = 1
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        picture.frame = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
        contentSize = picture.frame.size
        maximumZoomScale = max(3, 1 / scale)
    }

    private func center(_ view: UIView) {
        view.center = CGPoint(x: max(bounds.width, contentSize.width) / 2, y: max(bounds.height, contentSize.height) / 2)
    }

    @objc private func tappedTwice(_ tap: UITapGestureRecognizer) {
        guard zoomScale == minimumZoomScale else {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let at = tap.location(in: picture), size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
        zoom(to: CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { center(picture) }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        if zoomScale <= minimumZoomScale, contentOffset.y < -Self.pull { close() }
    }
}
