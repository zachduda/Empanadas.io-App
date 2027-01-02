import Foundation
import Security

/// What the notification extension needs to show an encrypted message, written by the app (MessagePreviews) and gone at sign-out.
struct MessagePreviewStore: Codable, Equatable {
    /// The player's own id, which messages to them are sealed to.
    var me = ""
    /// Notifications say only who wrote.
    var hidesText = false
    /// The devices seen for each friend, by id, and for each in a group (slot): words sealed on another aren't shown.
    var known: [String: [String]] = [:]
    /// Friends whose conversation is encrypted: words the site could read are said to be. Nil from an app before it.
    var encrypted: [String]?

    static let key = "messages.preview"

    static func slot(group: String, member: String) -> String { group + "/" + member }

    static func load(from defaults: UserDefaults? = GamesSnapshot.defaults) -> MessagePreviewStore? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(MessagePreviewStore.self, from: $0) }
    }

    static func save(_ store: MessagePreviewStore?, to defaults: UserDefaults? = GamesSnapshot.defaults) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = store.flatMap { try? encoder.encode($0) }
        guard let defaults, data != defaults.data(forKey: key) else { return }
        defaults.set(data, forKey: key)
    }
}

/// A copy of this device's message key where the extension can read it.
enum MessagePreviewKeychain {
    private static let secret = SharedSecret(service: "io.empanadas.app.message-preview")

    static func key() -> Data? { secret.read() }
    static func set(_ raw: Data?) { secret.write(raw) }
}

/// Something the app leaves in the Keychain for its extensions: the App Group is an access group too. Never leaves the device, and readable after the first unlock, as the app's own message key is (MessageKeychain).
struct SharedSecret: Sendable {
    let service: String

    /// Tests only: an unsigned test host has no Keychain.
    nonisolated(unsafe) static var inMemory: [String: Data]?

    func read() -> Data? {
        if let inMemory = Self.inMemory { return inMemory[service] }
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess ? item as? Data : nil
    }

    func write(_ data: Data?) {
        if Self.inMemory != nil {
            Self.inMemory?[service] = data
            return
        }
        if let data, read() == data { return }
        SecItemDelete(query as CFDictionary)
        guard let data else { return }
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "key",
         kSecAttrAccessGroup as String: GamesSnapshot.appGroup]
    }
}
