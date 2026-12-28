import SwiftUI
import UIKit

/// A message's photo where it sits in the conversation. Its size is known before it loads, so nothing moves when it does.
struct PhotoBubble: View {
    enum Source: Equatable {
        case message(DirectMessage)
        case unsent(PendingMessage)

        /// Nil for one that is broken.
        var photo: MessageCrypto.Photo? {
            switch self {
            case .message(let message): message.photo
            case .unsent(let message): message.photo
            }
        }

        /// Blurred until this player asks to see it.
        @MainActor var isVeiled: Bool {
            guard case .message(let message) = self, !message.fromMe, let photo = message.photo else { return false }
            return MessagePhotos.shared.veiled.contains(photo.sha256)
        }
    }

    private enum Showing: Equatable {
        case loading
        /// Low Data Mode: not fetched until asked for.
        case held
        case trouble(MessagePhotos.Trouble)
    }

    private struct Attempt: Equatable {
        var photo: String?
        var number: Int
        var online: Bool
    }

    let source: Source
    let size: CGSize
    var report: ((ReportReason) -> Void)?
    @Environment(AppModel.self) private var model
    @State private var image: OpenedPhoto?
    @State private var showing = Showing.loading
    @State private var tries = 0

    /// `wide`: on an iPad's or a Mac's width.
    static func size(of photo: MessageCrypto.Photo?, captioned: Bool, wide: Bool, veiled: Bool = false) -> CGSize {
        let most = wide ? CGSize(width: 320, height: 380) : CGSize(width: 260, height: 340)
        let least = veiled ? CGSize(width: 200, height: 170) : CGSize(width: captioned ? 200 : 120, height: 80)
        guard let photo else { return CGSize(width: 220, height: 110) }
        let width = CGFloat(photo.width), height = CGFloat(photo.height)
        let scale = min(1, most.width / width, most.height / height)
        return CGSize(width: max(least.width, width * scale), height: max(least.height, height * scale))
    }

    var body: some View {
        content
            .background(Color(uiColor: .secondarySystemBackground))
            .task(id: Attempt(photo: source.photo?.sha256, number: tries, online: model.isOnline)) { await load() }
            .onAppear { image = image ?? source.photo.flatMap(MessagePhotos.shared.cached) }
            // Rows scrolled away keep what they hold.
            .onDisappear { image = nil }
    }

    @ViewBuilder
    private var content: some View {
        if let image, source.isVeiled {
            PhotoVeil(photo: image, size: size, report: report)
        } else if let image {
            PhotoPicture(photo: image)
                .frame(width: size.width, height: size.height)
                .clipped()
        } else {
            Group {
                switch showing {
                case .loading:
                    ProgressView()
                case .held:
                    Button { tries += 1 } label: { note(String(localized: "Tap to Load"), "arrow.down.circle") }
                case .trouble(.unreachable):
                    Button { tries += 1 } label: { note(String(localized: "Couldn't load. Try again"), "arrow.clockwise") }
                case .trouble(let trouble):
                    note(trouble.text, "photo")
                }
            }
            .buttonStyle(.plain)
            .frame(width: size.width)
            .frame(minHeight: size.height)
        }
    }

    private func note(_ words: String, _ symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.title3)
            Text(words)
                .font(.footnote)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(Palette.secondaryText)
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: size.height)
        .contentShape(Rectangle())
    }

    private func load() async {
        guard image == nil else { return }
        guard let photo = source.photo else {
            showing = .trouble(.broken)
            return
        }
        if case .message(let message) = source, tries == 0, model.isLowDataMode, !MessagePhotos.shared.isKept(photo, in: message.id) {
            showing = .held
            return
        }
        showing = .loading
        do {
            let loaded = switch source {
            case .message(let message): try await MessagePhotos.shared.image(photo, in: message.id, theirs: !message.fromMe, account: model.account)
            case .unsent(let message): try await MessagePhotos.shared.image(unsent: message)
            }
            if !Task.isCancelled { image = loaded }
        } catch {
            if !Task.isCancelled { showing = .trouble(error as? MessagePhotos.Trouble ?? .unreachable) }
        }
    }
}

/// Over a photo that may be nudity (PhotoCheck). A tap on the bubble takes it off.
struct PhotoVeil: View {
    let photo: OpenedPhoto
    let size: CGSize
    var report: ((ReportReason) -> Void)?

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "eye.slash.fill").font(.title3)
            Text("This might be sensitive").font(.footnote.weight(.semibold))
            Text("Tap to View").font(.caption)
            if let report {
                Menu {
                    ForEach(ReportReason.allCases) { reason in
                        Button(reason.title) { report(reason) }
                    }
                } label: {
                    Label("Report", systemImage: "flag.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.4), in: Capsule())
                        .overlay { Capsule().stroke(.white.opacity(0.45)) }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .padding(.top, 6)
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        // Larger, the words don't fit a small photo.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(width: size.width)
        .frame(minHeight: size.height)
        .background {
            Image(uiImage: photo.still)
                .resizable()
                .scaledToFill()
                .blur(radius: 28, opaque: true)
                .overlay(.black.opacity(0.55))
        }
        .clipped()
        .contentShape(Rectangle())
    }
}

/// A photo filling its place, moving where it does unless the device is told to keep still or save power.
struct PhotoPicture: View {
    let photo: OpenedPhoto
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityPlayAnimatedImages) private var playsAnimatedImages
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var frame: UIImage?

    private var moving: Data? {
        playsAnimatedImages && !calm && !model.isLowPowerMode ? photo.moving : nil
    }

    var body: some View {
        Image(uiImage: frame ?? photo.still)
            .resizable()
            .scaledToFill()
            .task(id: moving == nil ? nil : ObjectIdentifier(photo)) {
                frame = nil
                if let moving { await FilmPlayer.play(moving) { frame = $0 } }
            }
    }
}
