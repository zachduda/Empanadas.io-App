import SwiftUI

// Both the app and the widget bundle Shared/Fonts and list them under UIAppFonts in their Info.plist.

/// For what carries the brand: names in the banners, card titles and the big numbers. Body text, lists and controls stay the system's, as in the desktop app.
enum Poppins: String, CaseIterable {
    case semibold = "Poppins-SemiBold"
    case bold = "Poppins-Bold"
    case extraBold = "Poppins-ExtraBold"
}

extension Font {
    /// Digits are proportional, so a column of numbers to line up stays in the system font with .monospacedDigit().
    static func brand(_ style: TextStyle, _ weight: Poppins = .bold, size: CGFloat? = nil) -> Font {
        .custom(weight.rawValue, size: size ?? style.defaultPointSize, relativeTo: style)
    }
}

extension Font.TextStyle {
    var defaultPointSize: CGFloat {
        switch self {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        @unknown default: 17
        }
    }
}
