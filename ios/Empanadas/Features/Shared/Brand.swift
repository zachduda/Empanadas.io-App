import SwiftUI
import UIKit

@MainActor
enum NavigationTitles {
    static func usePoppins() {
        guard let large = UIFont(name: Poppins.extraBold.rawValue, size: 34),
              let small = UIFont(name: Poppins.bold.rawValue, size: 17) else { return }
        let bar = UINavigationBar.appearance()
        // Up to where "Leaderboards" still fits a phone's width.
        bar.largeTitleTextAttributes = [
            .font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: large, maximumPointSize: 46),
        ]
        bar.titleTextAttributes = [
            .font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: small, maximumPointSize: 24),
        ]
    }
}

struct WaveBanner: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let colors = contrast == .increased
            ? [Palette.bannerTopContrast, Palette.bannerBottomContrast]
            : [Palette.bannerTop, Palette.bannerBottom]
        Canvas { context, size in
            let gradient = Gradient(colors: colors)
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))

            let art = WaveArt.size
            let scale = max(size.width / art.width, size.height / art.height)
            let drawn = CGSize(width: art.width * scale, height: art.height * scale)
            let origin = CGPoint(x: (size.width - drawn.width) * 0.3, y: (size.height - drawn.height) * 0.3)
            let transform = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale)
            // The art's own gradient spans the art, not the banner.
            let fill = GraphicsContext.Shading.linearGradient(
                gradient, startPoint: origin, endPoint: CGPoint(x: origin.x, y: origin.y + drawn.height))
            let wave = WaveArt.wave.applying(transform)

            var shadow = context
            shadow.opacity = 0.11
            shadow.fill(WaveArt.shadow.applying(transform), with: fill)
            context.fill(wave, with: fill)

            var swoosh = context
            swoosh.clip(to: wave)
            swoosh.opacity = 0.14
            swoosh.stroke(WaveArt.swoosh.applying(transform), with: .color(colors[0]), lineWidth: 128 * scale)
        }
        .accessibilityHidden(true)
    }
}

private enum WaveArt {
    static let size = CGSize(width: 1920.183, height: 1075.636)

    static var wave: Path {
        Path { p in
            p.move(to: pt(-0.03, 607.52))
            p.addCurve(to: pt(401.18, 768.66), control1: pt(-0.03, 607.52), control2: pt(95.24, 811.71))
            p.addCurve(to: pt(945.37, 865.56), control1: pt(707.12, 725.62), control2: pt(820.84, 736.56))
            p.addCurve(to: pt(1518.28, 932.62), control1: pt(1069.9, 994.55), control2: pt(1289.34, 973.1))
            p.addCurve(to: pt(1920.07, 1075.59), control1: pt(1747.21, 892.15), control2: pt(1878.47, 1000.78))
            p.addLine(to: pt(1919.99, -0.03))
            p.addLine(to: pt(-0.01, -0.02))
            p.closeSubpath()
        }
    }

    static var shadow: Path {
        Path { p in
            p.move(to: pt(-0.09, 607.36))
            p.addCurve(to: pt(401.12, 798.84), control1: pt(-0.09, 607.36), control2: pt(100.34, 847.31))
            p.addCurve(to: pt(938.75, 913.78), control1: pt(701.89, 750.37), control2: pt(843.18, 808.42))
            p.addCurve(to: pt(1519.73, 966.16), control1: pt(1034.31, 1019.15), control2: pt(1290.84, 1008.11))
            p.addCurve(to: pt(1920.09, 1075.59), control1: pt(1748.63, 924.2), control2: pt(1882.9, 1007.95))
            p.addLine(to: pt(1919.72, -0.01))
            p.addLine(to: pt(-0.05, -0.04))
            p.closeSubpath()
        }
    }

    static var swoosh: Path {
        Path { p in
            p.move(to: pt(25.63, 687.7))
            p.addCurve(to: pt(843.07, 432.67), control1: pt(25.63, 687.7), control2: pt(199.87, 295.65))
            p.addCurve(to: pt(1899.23, -31.31), control1: pt(1486.26, 569.68), control2: pt(1712.48, 510.14))
        }
    }

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x, y: y)
    }
}

extension View {
    func waveBanner(cornerRadius: CGFloat = 24, shadow: Bool = true) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return foregroundStyle(.white)
            .background {
                WaveBanner()
                    .clipShape(shape)
                    .shadow(color: Palette.bannerTop.opacity(shadow ? 0.22 : 0), radius: 14, y: 6)
            }
    }

    func bannerCapsule() -> some View {
        font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.white.opacity(0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1))
            .contentShape(Capsule())
    }

    func bannerInset(cornerRadius: CGFloat = 14) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(.black.opacity(0.2), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.2), lineWidth: 1))
    }
}

struct BannerAvatar: View {
    let url: URL?
    var size: CGFloat

    var body: some View {
        Avatar(url: url, size: size)
            .padding(3)
            .background(.white.opacity(0.9), in: Circle())
            .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
    }
}
