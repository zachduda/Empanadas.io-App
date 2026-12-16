import SwiftUI
import UIKit

@MainActor
enum TabIcons {
    struct Style {
        let symbol: String
        let top: UIColor
        let bottom: UIColor
    }

    static func style(for tab: AppTab) -> Style {
        switch tab {
        case .home:
            Style(symbol: "house.fill", top: UIColor(hex: 0xFF8A3D), bottom: UIColor(hex: 0xF0412A))
        case .games:
            Style(symbol: "gamecontroller.fill", top: UIColor(hex: 0xB46BFF), bottom: UIColor(hex: 0x6A2EE8))
        case .messages:
            Style(symbol: "bubble.left.and.bubble.right.fill", top: UIColor(hex: 0x2FD9A0), bottom: UIColor(hex: 0x0A9F6E))
        case .leaderboard:
            Style(symbol: "trophy.fill", top: UIColor(hex: 0xFFC83D), bottom: UIColor(hex: 0xF08A00))
        }
    }

    private static var cache: [String: UIImage] = [:]

    private static let tileSide: CGFloat = 28
    private static let padding: CGFloat = 4
    static let imageSide = tileSide + padding * 2

    static func image(for tab: AppTab, selected: Bool, dark: Bool) -> UIImage {
        let key = "\(tab)-\(selected)-\(dark)"
        if let cached = cache[key] { return cached }
        let image = draw(style(for: tab), selected: selected, dark: dark)
        cache[key] = image
        return image
    }

    private static func draw(_ style: Style, selected: Bool, dark: Bool) -> UIImage {
        let side = imageSide
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let tileRect = rect.insetBy(dx: padding, dy: padding)
        let tile = UIBezierPath(roundedRect: tileRect, cornerRadius: 9)

        let image = UIGraphicsImageRenderer(size: rect.size).image { context in
            let cg = context.cgContext
            let glyphColor: UIColor

            if selected {
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 1), blur: 3,
                             color: style.bottom.withAlphaComponent(dark ? 0.55 : 0.4).cgColor)
                style.bottom.setFill()
                tile.fill()
                cg.restoreGState()

                cg.saveGState()
                tile.addClip()
                let colors = [style.top.cgColor, style.bottom.cgColor] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                    cg.drawLinearGradient(gradient, start: tileRect.origin,
                                          end: CGPoint(x: tileRect.minX + tileSide * 0.4, y: tileRect.maxY),
                                          options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
                UIColor.white.withAlphaComponent(0.22).setFill()
                UIBezierPath(ovalIn: CGRect(x: tileRect.minX - tileSide * 0.25, y: tileRect.minY - tileSide * 0.62,
                                            width: tileSide * 1.5, height: tileSide)).fill()
                cg.restoreGState()
                glyphColor = .white
            } else {
                style.bottom.withAlphaComponent(dark ? 0.28 : 0.16).setFill()
                tile.fill()
                glyphColor = dark ? style.top : style.bottom
            }

            let config = UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)
            guard let glyph = UIImage(systemName: style.symbol, withConfiguration: config)?
                .withTintColor(glyphColor, renderingMode: .alwaysOriginal) else { return }
            let scale = min(1, (tileSide - 8) / max(glyph.size.width, glyph.size.height))
            let size = CGSize(width: glyph.size.width * scale, height: glyph.size.height * scale)
            let origin = CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2)

            if selected {
                cg.setShadow(offset: CGSize(width: 0, height: 1), blur: 1.5, color: UIColor.black.withAlphaComponent(0.25).cgColor)
            }
            glyph.draw(in: CGRect(origin: origin, size: size))
        }
        return image.withRenderingMode(.alwaysOriginal)
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }
}

struct TabIconLabel: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let tab: AppTab
    let selected: Bool

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(uiImage: TabIcons.image(for: tab, selected: selected, dark: scheme == .dark))
                .renderingMode(.original)
        }
    }
}

extension View {
    func popsTabIcon(at index: Int?) -> some View {
        background(TabIconPopHook(index: index))
    }
}

private struct TabIconPopHook: UIViewRepresentable {
    let index: Int?

    func makeUIView(context: Context) -> TabIconPopHookView {
        let view = TabIconPopHookView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: TabIconPopHookView, context: Context) {
        view.index = index
    }
}

private final class TabIconPopHookView: UIView {
    var index: Int? {
        didSet { if index != oldValue { check() } }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        check()
    }

    private func check() {
        guard window != nil, let index,
              let controller = sequence(first: self as UIResponder, next: { $0.next })
                .first(where: { $0 is UITabBarController }) as? UITabBarController
        else { return }
        TabIconPop.select(index, in: controller.tabBar)
    }
}

@MainActor
enum TabIconPop {
    private static let key = "empanadas.poppedTab"

    static func select(_ index: Int, in tabBar: UITabBar) {
        let last = tabBar.layer.value(forKey: key) as? Int
        tabBar.layer.setValue(index, forKey: key)
        guard let last, last != index, !UIAccessibility.isReduceMotionEnabled else { return }
        Task { @MainActor in
            for view in iconViews(at: index, in: tabBar) { play(on: view.layer) }
        }
    }

    private static func iconViews(at index: Int, in tabBar: UITabBar) -> [UIImageView] {
        let side = TabIcons.imageSide
        var icons: [UIImageView] = []
        var stack: [UIView] = [tabBar]
        while let view = stack.popLast() {
            if let imageView = view as? UIImageView, !imageView.isHidden,
               abs(imageView.bounds.width - side) < 1, abs(imageView.bounds.height - side) < 1 {
                icons.append(imageView)
            }
            stack.append(contentsOf: view.subviews)
        }
        var places: [(x: CGFloat, views: [UIImageView])] = []
        for icon in icons {
            let x = icon.convert(CGPoint(x: icon.bounds.midX, y: icon.bounds.midY), to: tabBar).x
            if let place = places.firstIndex(where: { abs($0.x - x) < side / 2 }) {
                places[place].views.append(icon)
            } else {
                places.append((x, [icon]))
            }
        }
        places.sort { $0.x < $1.x }
        if tabBar.effectiveUserInterfaceLayoutDirection == .rightToLeft { places.reverse() }
        return places.indices.contains(index) ? places[index].views : []
    }

    private static func play(on layer: CALayer) {
        let springs: [(keyPath: String, from: CGFloat, to: CGFloat)] = [
            ("transform.translation.x", -3, 0),
            ("transform.rotation.z", -6 * .pi / 180, 0),
            ("transform.scale", 1.05, 1),
        ]
        let start = layer.convertTime(CACurrentMediaTime(), from: nil) + 0.14
        for spring in springs {
            let animation = CASpringAnimation(perceptualDuration: 0.6, bounce: 0.6)
            animation.beginTime = start
            animation.fillMode = .backwards
            animation.keyPath = spring.keyPath
            animation.fromValue = spring.from
            animation.toValue = spring.to
            animation.duration = animation.settlingDuration
            layer.add(animation, forKey: "empanadas.pop.\(spring.keyPath)")
        }
    }
}
