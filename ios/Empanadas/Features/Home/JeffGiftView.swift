import ImageIO
import SwiftUI
import UIKit

/// A gift from Jeff over the whole app (RootView). As rewards.js on the site and shell/js/gifts.js on desktop.
struct JeffGiftView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var textSize
    let gift: JeffGift?
    let phase: JeffGifts.Phase
    let claim: () -> Void
    let close: () -> Void

    var body: some View {
        ZStack {
            if gift != nil {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
            if let gift {
                ViewThatFits(in: .vertical) {
                    card(gift)
                    ScrollView { card(gift) }
                        .scrollBounceBehavior(.basedOnSize)
                }
                .id(gift.id)
                .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.4, bounce: 0.3), value: gift?.id)
        .allowsHitTesting(gift != nil)
        .onChange(of: gift?.id, initial: true) { _, id in
            guard id != nil else { return }
            Haptics.play("medium")
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .claimed: Haptics.play("success")
            case .failed: Haptics.play("error")
            case .offered, .claiming, .over: break
            }
        }
    }

    private var isClaimed: Bool { phase == .claimed }
    /// A phone on its side: Jeff goes beside the words.
    private var isWide: Bool { height == .compact && !textSize.isAccessibilitySize }

    private func card(_ gift: JeffGift) -> some View {
        let layout = isWide ? AnyLayout(HStackLayout(spacing: 18)) : AnyLayout(VStackLayout(spacing: 14))
        return layout {
            JeffPicture(name: isClaimed ? "JeffHearts" : "JeffHat")
                .frame(width: 128, height: 128)
            words(gift)
        }
        .padding(isWide ? 18 : 22)
        .frame(maxWidth: isWide ? 600 : 360)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.22), radius: 24, y: 8)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
    }

    private func words(_ gift: JeffGift) -> some View {
        VStack(spacing: isWide ? 10 : 14) {
            VStack(spacing: 6) {
                Text(isClaimed ? String(localized: "It's all yours!") : gift.heading)
                    .font(.brand(.title2, .bold))
                    .foregroundStyle(Color.primary)
                    .accessibilityAddTraits(.isHeader)
                if !gift.message.isEmpty, !isClaimed {
                    Text(gift.message)
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            BalancedGrid(minItemWidth: textSize.isAccessibilitySize ? 200 : 84, spacing: 10) {
                // By place: there can be two of a kind.
                ForEach(Array(gift.items.enumerated()), id: \.offset) { _, item in
                    JeffGiftTile(item: item, bounces: isClaimed && !reduceMotion)
                }
            }

            if let note = note(gift) {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            buttons
                .controlSize(.large)
                .padding(.top, 2)
        }
    }

    private func note(_ gift: JeffGift) -> String? {
        switch phase {
        case .offered, .claiming: nil
        case .claimed: gift.items.contains(where: \.isForSpin) ? String(localized: "They're waiting for you in Spin the Empanada.") : nil
        case .over(let words), .failed(let words): words
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch phase {
        case .claimed, .over:
            Button(action: close) {
                Text(isClaimed ? String(localized: "Thanks, Jeff!") : String(localized: "Close"))
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.readableProminent)
        case .offered, .claiming, .failed:
            let layout = isWide ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 10))
            layout {
                Button(action: claim) {
                    Text(claimTitle)
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.readableProminent)

                Button(action: close) {
                    Text("Later")
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(Color.primary)
                }
                .buttonStyle(.bordered)
                .tint(.gray)
            }
            .disabled(phase == .claiming)
        }
    }

    private var claimTitle: String {
        switch phase {
        case .claiming: String(localized: "Claiming…")
        case .failed: String(localized: "Try Again")
        case .offered, .claimed, .over: String(localized: "Claim")
        }
    }
}

private struct JeffGiftTile: View {
    let item: JeffGift.Item
    let bounces: Bool
    @ScaledMetric(relativeTo: .title3) private var pepper: CGFloat = 26

    var body: some View {
        VStack(spacing: 6) {
            picture
                .accessibilityHidden(true)
            Text(verbatim: "+" + item.amount.formatted())
                .font(.brand(.title3, .bold))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(item.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(tint.opacity(0.14), in: .rect(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var picture: some View {
        if item.kind == "peppers" {
            Image("Pepper")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: pepper, height: pepper)
                .phaseAnimator([CGFloat(1), 1.25], trigger: bounces) { image, scale in
                    image.scaleEffect(scale)
                } animation: { _ in .spring(duration: 0.25) }
        } else {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(tint)
                .symbolEffect(.bounce, value: bounces)
        }
    }

    private var symbol: String {
        switch item.kind {
        case "spins": Game.spin.systemImage
        case "auto_spinners": "bolt.fill"
        default: "gift.fill"
        }
    }

    private var tint: Color {
        switch item.kind {
        case "peppers": Palette.peppers
        case "spins": Palette.spin
        case "auto_spinners": Palette.ascensions
        case "pumpkins": Palette.pumpkin
        default: Palette.friends
        }
    }
}

/// Jeff's GIFs from the asset catalog, one frame under Reduce Motion.
struct JeffPicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let name: String
    @State private var frames: [UIImage] = []

    /// Every frame of them lasts this.
    private static let step: TimeInterval = 0.14

    var body: some View {
        TimelineView(.animation(minimumInterval: Self.step, paused: reduceMotion || frames.count < 2)) { timeline in
            if let image = frames.isEmpty ? nil : frames[index(at: timeline.date)] {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
            } else {
                Color.clear
            }
        }
        .task(id: name) { frames = Self.frames(of: name) }
        .accessibilityElement()
        .accessibilityLabel(Text("Jeff the Giraffe"))
        .accessibilityAddTraits(.isImage)
    }

    private func index(at date: Date) -> Int {
        reduceMotion ? 0 : Int(date.timeIntervalSinceReferenceDate / Self.step) % frames.count
    }

    static func frames(of name: String) -> [UIImage] {
        guard let data = NSDataAsset(name: name)?.data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return [] }
        return (0..<CGImageSourceGetCount(source)).compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil).map { UIImage(cgImage: $0) } }
    }
}
