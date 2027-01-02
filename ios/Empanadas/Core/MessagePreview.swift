import CryptoKit
import Foundation

/// A message's notification as the extension shows it.
enum MessagePreview {
    /// PUSH_SEALED_BODY on the site.
    static let hidden = String(localized: "Sent you a message.")
    static let maxLength = 240
    /// What the site writes for one it can't read, in each language it writes in.
    private static let sealed: Set<String> = ["Sent you a message.", "Sent you a photo.", "Te envió un mensaje.", "Te envió una foto.",
                                              "Added you to this group.", "Te añadió a este grupo."]

    /// Who a message is from, nil for any other notification and a deleted message's.
    static func sender(_ userInfo: [AnyHashable: Any]) -> (id: String, name: String, picture: URL?)? {
        guard let dm = userInfo["dm"] as? [String: Any], dm["retract"] == nil,
              let from = dm["from"] as? String else { return nil }
        let id = MessageCrypto.Context.player(from)
        guard id.count == 32, id.allSatisfy(\.isHexDigit) else { return nil }
        return (id, dm["name"] as? String ?? "", picture(dm["pfp"] as? String))
    }

    /// The group it was sent in. Nil between two players.
    static func group(_ userInfo: [AnyHashable: Any]) -> (id: String, name: String)? {
        guard let dm = userInfo["dm"] as? [String: Any], let group = dm["group"] as? String else { return nil }
        let id = MessageCrypto.Context.player(group)
        guard id.count == 32, id.allSatisfy(\.isHexDigit) else { return nil }
        return (id, dm["group_name"] as? String ?? "")
    }

    /// The site's own pictures only.
    private static func picture(_ path: String?) -> URL? {
        guard let path, !path.isEmpty,
              let url = URL(string: path, relativeTo: URL(string: "https://empanadas.io"))?.absoluteURL,
              url.scheme == "https", url.host()?.lowercased() == "empanadas.io" else { return nil }
        return url
    }

    /// The words to show, or nil to leave `said`, what the site wrote.
    static func body(_ userInfo: [AnyHashable: Any], said: String = "", store: MessagePreviewStore?, key: Data?) -> String? {
        guard let store, let sender = sender(userInfo), let dm = userInfo["dm"] as? [String: Any] else { return nil }
        let group = Self.group(userInfo)?.id
        if store.hidesText { return dm["added"] == nil ? hidden : nil }
        if let text = opened(dm, from: sender.id, group: group, store: store, key: key) { return line(text) }
        // A group's always are.
        guard group != nil || store.encrypted?.contains(sender.id) == true, !said.isEmpty, !sealed.contains(said) else { return nil }
        return String(localized: "Not encrypted: \(said)")
    }

    private static func opened(_ dm: [String: Any], from sender: String, group: String?, store: MessagePreviewStore, key: Data?) -> String? {
        guard let cipher = dm["cipher"] as? String, let key,
              let own = (try? P256.KeyAgreement.PrivateKey(rawRepresentation: key)).map(MessageCrypto.DeviceKey.init) else { return nil }
        // A notification's is always sealed for this device: one that reaches it through a grant could be the site's own.
        guard MessageCrypto.granter(cipher, device: own.device) == nil else { return nil }
        // As the inbox: words said to be theirs but sealed on a device not seen before aren't shown until the conversation is opened.
        if let known = store.known[group.map { MessagePreviewStore.slot(group: $0, member: sender) } ?? sender], !known.isEmpty {
            guard let sealer = MessageCrypto.sealedBy(cipher), known.contains(sealer) else { return nil }
        }
        return try? MessageCrypto.open(cipher, with: own, context: MessageCrypto.Context(sender: sender, recipient: group.map(MessageCrypto.groupContext) ?? store.me,
                                                                                         nonce: dm["nonce"] as? String))
    }

    static func line(_ text: String) -> String {
        let words = MessageText.line(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.count > maxLength ? words.prefix(maxLength - 1) + "\u{2026}" : words
    }
}
