import Foundation

// Built into the notification extension too, with MessageCrypto.swift and MessagePreview.swift (project.yml).

/// Both players' (GET ?with=).
struct MessageKeys: Equatable {
    struct Device: Decodable, Equatable, Hashable {
        var device: String
        var key: String
        /// Listed beside its devices.
        var recovery: Bool? = nil
    }

    var mine: [Device] = []
    var theirs: [Device] = []

    var all: [Device] { mine + theirs }
}

enum MessageText {
    /// One to three emoji and nothing else: shown large, without a bubble. Spaces between are fine; digits and symbols that only can be emoji ("1", "#", "©") are not.
    static func isEmojiOnly(_ text: String) -> Bool {
        let marks = text.filter { !$0.isWhitespace }
        guard (1...3).contains(marks.count) else { return false }
        return marks.allSatisfy { character in
            let scalars = character.unicodeScalars
            guard let first = scalars.first else { return false }
            if first.properties.isEmojiPresentation { return true }
            // Text-default emoji made emoji by what follows: VS16, a skin tone, a keycap, a ZWJ sequence.
            return first.properties.isEmoji && scalars.count > 1
                && scalars.dropFirst().contains { $0.value == 0xFE0F || $0.value == 0x20E3 || $0.value == 0x200D || $0.properties.isEmojiModifier }
        }
    }

    /// DM_MAX_LENGTH; the site says so with each answer too.
    static let maxLength = 1000

    /// What a photo's message says in words, for whatever can't show the photo. Not translated: the other player's device reads it.
    static let photoMark = "\u{1F4F7} "
    private static let photoWord = "Photo"

    static func photoWords(_ caption: String) -> String {
        let caption = cleaned(caption)
        return photoMark + (caption.isEmpty ? photoWord : caption)
    }

    static func photoCaption(_ words: String) -> String {
        let said = cleaned(words)
        // By scalar: a caption that starts with a mark of its own joins the camera in one Character.
        let marked = said.unicodeScalars.first == photoMark.unicodeScalars.first
        let caption = marked ? String(said.unicodeScalars.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) : said
        return caption == photoWord ? "" : caption
    }

    /// For a list or a notification.
    static func line(_ words: String) -> String {
        words == photoMark + photoWord ? String(localized: "\u{1F4F7} Photo") : words
    }

    static func cleaned(_ text: String) -> String {
        // Literal: any other search passes over one that a combining mark follows.
        var out = text.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
            .replacingOccurrences(of: "\r", with: "\n", options: .literal)
            .replacingOccurrences(of: "\t", with: " ", options: .literal)
            .replacingOccurrences(of: "\u{2028}", with: "\n", options: .literal)
            .replacingOccurrences(of: "\u{2029}", with: "\n", options: .literal)
        out = withoutControls(out)
        out = out.replacingOccurrences(of: "(\\p{M}{4})\\p{M}+", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: "[ \u{00A0}]+\n", with: "\n", options: .regularExpression)
        out = out.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func withoutControls(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let drop = v == 0xFEFF || (v <= 0x1F && v != 0x0A) || (0x7F...0x9F).contains(v)
                || (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v)
                || v == 0x200B || v == 0x2060 || v == 0x180E
            if !drop { scalars.append(scalar) }
        }
        return String(scalars)
    }

    /// dmVisible(): not only spaces, marks, format characters or letters that draw nothing (Hangul fillers, blank Braille), which make an empty bubble.
    static func isVisible(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .spaceSeparator, .lineSeparator, .paragraphSeparator, .control, .format,
                 .nonspacingMark, .spacingMark, .enclosingMark:
                return false
            default:
                return ![0x3164, 0x115F, 0x1160, 0xFFA0, 0x2800].contains(scalar.value)
            }
        }
    }

    /// The site can't tidy what it can't read, so the reader does, and cuts it at the longest the site would take.
    static func shown(_ text: String) -> String {
        let out = cleaned(text)
        guard !out.isEmpty else { return "\u{2026}" }
        let scalars = Array(out.unicodeScalars)
        guard scalars.count > maxLength else { return out }
        var cut = String.UnicodeScalarView()
        cut.append(contentsOf: scalars.prefix(maxLength - 1))
        return String(String(cut).reversed().drop(while: \.isWhitespace).reversed()) + "\u{2026}"
    }

    /// The site counts Unicode scalars (mb_strlen), not the grapheme clusters String.count gives (an emoji with a skin tone is two).
    static func length(_ text: String) -> Int {
        cleaned(text).unicodeScalars.count
    }

    static func canSend(_ text: String) -> Bool {
        isVisible(cleaned(text))
    }

    /// As the site cuts it, never half of one.
    static func prefix(_ text: String, scalars: Int) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: text.unicodeScalars.prefix(max(0, scalars)))
        return String(view)
    }

    static func nonce() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func isNonce(_ value: String) -> Bool {
        (8...32).contains(value.count) && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}
