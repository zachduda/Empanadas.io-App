import Foundation
import Intents

/// Keeps what the notification extension reads (MessagePreviewStore) in step with the account, the device book and the player's choices.
@MainActor
enum MessagePreviews {
    private static let key = "messages.previews"

    /// Shows the words in notifications; on unless turned off here.
    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            sync()
            if !newValue { forgetSenders() }
        }
    }

    /// Messages behind Face ID keep their words off the lock screen too.
    static var hidesText: Bool { !isOn || MessagesLock.isChosen }

    static func sync() {
        guard let account = MessageKeychain.sessionAccount, let me = MessageStore.owner else { return }
        let hides = hidesText
        MessagePreviewStore.save(MessagePreviewStore(me: me, hidesText: hides, known: hides ? [:] : MessageDeviceBook.theirs(account: account),
                                                     encrypted: hides ? nil : MessageDeviceBook.encrypted(account: account)))
        if hides {
            MessagePreviewKeychain.set(nil)
        } else if let own = MessageKeychain.existing(for: account) {
            // None for now (the Keychain is locked) leaves the copy there.
            MessagePreviewKeychain.set(own.privateKey.rawRepresentation)
        }
    }

    static func forget() {
        MessagePreviewStore.save(nil)
        MessagePreviewKeychain.set(nil)
        UserDefaults.standard.removeObject(forKey: key)
        forgetSenders()
    }

    /// Who wrote, as the notification extension told Siri.
    static func forgetSenders() {
        INInteraction.deleteAll(completion: nil)
    }
}
