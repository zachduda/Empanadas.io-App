import SwiftUI
import UIKit

extension Color {
    /// Deep enough in dark mode for white words (the dark accent, #5B7CFA, is 3.7:1 under white).
    static let myBubble = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0x3A / 255, green: 0x57 / 255, blue: 0xD8 / 255, alpha: 1)
        : UIColor(red: 0x37 / 255, green: 0x56 / 255, blue: 0xE9 / 255, alpha: 1) })

    /// Dark enough to read on white, light enough on black.
    static let untraced = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 1, green: 0xC8 / 255, blue: 0x61 / 255, alpha: 1)
        : UIColor(red: 0x8A / 255, green: 0x4F / 255, blue: 0, alpha: 1) })
}

struct TypingBubble: View {
    @Environment(\.accessibilityReduceMotion) var calm
    @State var up = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .scaledSquare(7)
                    .opacity(up ? 0.9 : 0.35)
                    .offset(y: up ? -2 : 1)
                    .animation(calm ? nil : .easeInOut(duration: 0.5).repeatForever().delay(Double(index) * 0.15), value: up)
            }
        }
        .foregroundStyle(Palette.secondaryText)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear { up = !calm && !PowerMode.isLow }
    }
}

struct Bubble: View {
    @Environment(\.horizontalSizeClass) private var width
    let text: String
    let fromMe: Bool
    let sent: Date?
    let faded: Bool
    let sender: String
    /// Deleted, or not for this device: an outline in place of the bubble.
    var muted = false
    var highlighted = false
    /// For VoiceOver.
    var status: String?
    /// As the website and desktop app show it.
    var failed = false
    /// The corners between them tuck in.
    var joinsPrevious = false
    var joinsNext = false
    /// Above `text`, its caption.
    var photo: PhotoBubble.Source?
    /// The photo is on its way up.
    var sending = false
    /// From a blurred photo.
    var report: ((ReportReason) -> Void)?

    private var bigEmoji: Bool { !muted && photo == nil && MessageText.isEmojiOnly(text) }

    private var shape: UnevenRoundedRectangle {
        let big: CGFloat = 18, small: CGFloat = 6
        return UnevenRoundedRectangle(topLeadingRadius: !fromMe && joinsPrevious ? small : big,
                                      bottomLeadingRadius: !fromMe && joinsNext ? small : big,
                                      bottomTrailingRadius: fromMe && joinsNext ? small : big,
                                      topTrailingRadius: fromMe && joinsPrevious ? small : big,
                                      style: .continuous)
    }

    private var fill: Color {
        if muted { return .clear }
        if failed { return Color.red.opacity(0.16) }
        return fromMe ? Color.myBubble : Color(uiColor: .secondarySystemBackground)
    }

    var body: some View {
        HStack {
            if fromMe { Spacer(minLength: 48) }
            if bigEmoji {
                Text(verbatim: text)
                    .font(.system(.largeTitle))
                    .padding(.vertical, 2)
                    .overlay {
                        if highlighted {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.orange, lineWidth: 2)
                                .padding(-4)
                        }
                    }
                    .opacity(faded ? 0.6 : 1)
            } else {
                bubble
            }
            if !fromMe { Spacer(minLength: 48) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(photo == nil ? [] : .isImage)
        .accessibilityLabel(label)
        .accessibilityValue([status, sent.map { $0.formatted(date: .abbreviated, time: .shortened) }].compactMap { $0 }.joined(separator: ", "))
    }

    private var label: String {
        if photo != nil { return Self.photoLabel(fromMe: fromMe, sender: sender, caption: text, veiled: photo?.isVeiled == true) }
        return (fromMe ? String(localized: "You") : sender) + ": " + text
    }

    static func photoLabel(fromMe: Bool, sender: String, caption: String, veiled: Bool = false) -> String {
        let what = fromMe ? String(localized: "Photo you sent") : veiled ? String(localized: "Photo from \(sender), which might be sensitive") : String(localized: "Photo from \(sender)")
        return caption.isEmpty ? what : what + ": " + caption
    }

    private var words: some View {
        Text(muted ? AttributedString(text) : MessageLinks.attributed(text))
            .italic(muted)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .foregroundStyle(muted ? Palette.secondaryText : (fromMe && !failed ? Color.white : Color.primary))
            .tint(fromMe && !failed ? Color.white : Palette.accent)
    }

    @ViewBuilder
    private var filled: some View {
        if let photo {
            let size = PhotoBubble.size(of: photo.photo, captioned: !text.isEmpty, wide: width == .regular, veiled: photo.isVeiled)
            VStack(alignment: .leading, spacing: 0) {
                PhotoBubble(source: photo, size: size, report: report)
                    .overlay {
                        if sending { ProgressView().padding(12).background(.regularMaterial, in: Circle()) }
                    }
                if !text.isEmpty { words }
            }
            .frame(width: size.width, alignment: .leading)
            .background(fill)
            .clipShape(shape)
        } else {
            words.background(fill, in: shape)
        }
    }

    private var bubble: some View {
        filled
            .overlay {
                if muted {
                    shape.stroke(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                } else if highlighted {
                    shape.stroke(Color.orange, lineWidth: 2)
                }
            }
            .opacity(faded ? 0.6 : 1)
    }
}
