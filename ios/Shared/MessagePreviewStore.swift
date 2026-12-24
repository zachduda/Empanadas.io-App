import Foundation
import Security

/// What the notification extension needs to show an encrypted message, written by the app (MessagePreviews) and gone at sign-out.
struct MessagePreviewStore: Codable, Equatable {
    /// The player's own id, which messages to them are sealed to.
    var me = ""
    /// Notifications say only who wrote.
    var hidesText = false
    /// The devices seen for each friend, by id: words sealed on another aren't shown.
    var known: [String: [String]] = [:]

    static let key = "messages.preview"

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

/// A copy of this device's message key where the extension can read it: the App Group is a Keychain access group too. Never leaves the device, and readable after the first unlock, as the app's own is (MessageKeychain).
enum MessagePreviewKeychain {
    /// Tests only: an unsigned test host has no Keychain.
    nonisolated(unsafe) static var inMemory: Data??

    static func key() -> Data? {
        if let inMemory { return inMemory }
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess ? item as? Data : nil
    }

    static func set(_ raw: Data?) {
        if inMemory != nil {
            inMemory = .some(raw)
            return
        }
        if let raw, key() == raw { return }
        SecItemDelete(query as CFDictionary)
        guard let raw else { return }
        var q = query
        q[kSecValueData as String] = raw
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.empanadas.app.message-preview",
         kSecAttrAccount as String: "key",
         kSecAttrAccessGroup as String: GamesSnapshot.appGroup]
    }
}
