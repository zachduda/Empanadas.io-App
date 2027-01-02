import Foundation

struct FriendCode: Equatable {
    let code: String
    /// What it was made of.
    let devices: MessageDeviceBook.Verified
}

/// Friends who compared codes, so the site can't list a device of its own as either's.
extension AccountAPI {
    /// Over the devices the site lists now, and this one. No code: one of the two has none.
    func friendCode(_ playerID: String) async throws -> FriendCode {
        let raw = try Self.uuidField(playerID)
        let own = try await ownMessageKey().device
        let keys = try await thread(with: playerID, after: Int(Int32.max)).keys
        guard let me else { throw AccountError.unavailable("no account uuid") }
        let mine = Set(keys.mine.map(\.device)).union([own]).sorted(), theirs = keys.theirs.map(\.device)
        return FriendCode(code: MessageCrypto.verifyCode((me, mine), (raw, theirs)), devices: .init(theirs: theirs, mine: mine))
    }

    func check(of playerID: String) -> MessageDeviceBook.Check {
        guard let raw = PlayerID.raw(playerID), let account = bookAccount else { return .none }
        return MessageDeviceBook.check(account: account, player: raw, keys: conversationKeys[raw] ?? MessageKeys(), own: messageKey?.key.device)
    }

    func setVerified(_ playerID: String, _ devices: MessageDeviceBook.Verified?) {
        guard let raw = PlayerID.raw(playerID), let account = bookAccount else { return }
        MessageDeviceBook.setVerified(devices, account: account, player: raw)
    }

    /// Sent to them all the same: the friend is no longer verified, or the viewer's own new ones are taken as theirs.
    func takeNewDevices(_ playerID: String) {
        guard case .changed(let theirs, _) = check(of: playerID), let raw = PlayerID.raw(playerID) else { return }
        if theirs { setVerified(playerID, nil) } else { trustOwn((conversationKeys[raw] ?? MessageKeys()).mine.map(\.device)) }
    }

    func tookNotice(ofNewDevices playerID: String) {
        guard let raw = PlayerID.raw(playerID), let account = messageKey?.account else { return }
        MessageDeviceBook.taken(account: account, player: raw)
    }

    /// Let in by the viewer on this device.
    func trustOwn(_ devices: [String]) {
        guard let account = bookAccount else { return }
        MessageDeviceBook.trustOwn(devices, account: account)
    }
}
