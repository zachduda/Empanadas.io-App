import SwiftUI
import UIKit

/// Colourful tab bar icons: the selected tab is a glossy gradient tile with a white glyph, the others a soft tint of the same colour with the glyph in it. Drawn as original-colour images so the tab bar does not flatten them to its tint.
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

    static func image(for tab: AppTab, selected: Bool, dark: Bool) -> UIImage {
        let key = "\(tab)-\(selected)-\(dark)"
        if let cached = cache[key] { return cached }
        let image = draw(style(for: tab), selected: selected, dark: dark)
        cache[key] = image
        return image
    }

    private static func draw(_ style: Style, selected: Bool, dark: Bool) -> UIImage {
        let side: CGFloat = 30
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let tile = UIBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerRadius: 9)

        let image = UIGraphicsImageRenderer(size: rect.size).image { context in
            let cg = context.cgContext
            let glyphColor: UIColor

            if selected {
                cg.saveGState()
                tile.addClip()
                let colors = [style.top.cgColor, style.bottom.cgColor] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                    cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side * 0.4, y: side), options: [])
                }
                UIColor.white.withAlphaComponent(0.22).setFill()
                UIBezierPath(ovalIn: CGRect(x: -side * 0.25, y: -side * 0.62, width: side * 1.5, height: side)).fill()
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
            let scale = min(1, (side - 10) / max(glyph.size.width, glyph.size.height))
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
