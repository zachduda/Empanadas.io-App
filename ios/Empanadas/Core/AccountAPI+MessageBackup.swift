import CryptoKit
import Foundation
import UIKit
import WebKit

extension AccountAPI {
    struct HistoryJob {
        let id = UUID()
        var granter: MessageCrypto.DeviceKey
        var target: MessageKeys.Device
        var pair: String?
        /// The other player whose device asked for this player's copy of their conversation (restore_grants).
        var restore: String?
        /// Fills a backup this device made.
        var backup = false
        var before = 0
        var walked = 0
        var total = 0
        var granted = 0
        var unopenable = 0
    }

    struct HistoryProgress: Equatable {
        var granted = 0
        var unopenable = 0
        var walked = 0
        var total = 0
        var done = false
        var received = false
    }

    /// A new device's ask for its history: waiting, sending (another device is sealing it, newest first, done of total so far), done, expired or none.
    struct PairProgress: Equatable {
        var state = "none"
        var done = 0
        var total = 0
        /// Once done: what the approving device sent, and how many it couldn't open itself (nil from one that doesn't say).
        var sent: Int?
        var unopenable: Int?
    }

    struct RecoveryState: Equatable {
        var available = false
        var set = false
        var attemptsLeft: Int?
        var salt: String?
        var iterations: Int?
        /// Also sealed under this account's iCloud Keychain secret.
        var cloud = false
        var device: String?
        /// Passkeys it's also sealed for.
        var passkeys: [BackupPasskey] = []
        /// False once too many wrong PINs locked the PIN out, while a passkey or iCloud Keychain still opens it.
        var pin = false
        /// The player turned the PIN off: a synced passkey restores it instead.
        var pinOff = false
        /// The account's passkeys (credential ids) that can be added.
        var accountPasskeys: [String] = []
        /// This device made it and stopped before all its messages were in it.
        var unfinished = false

        init(available: Bool = false, set: Bool = false, attemptsLeft: Int? = nil, salt: String? = nil, iterations: Int? = nil,
             cloud: Bool = false, device: String? = nil, passkeys: [BackupPasskey] = [], pin: Bool? = nil, pinOff: Bool = false, accountPasskeys: [String] = []) {
            self.available = available
            self.set = set
            self.attemptsLeft = attemptsLeft
            self.salt = salt
            self.iterations = iterations
            self.cloud = cloud
            self.device = device
            self.passkeys = passkeys
            self.pin = pin ?? (set && (attemptsLeft ?? 1) > 0)
            self.pinOff = set && pinOff
            self.accountPasskeys = accountPasskeys
        }

        /// Also sealed under a passkey or iCloud Keychain: too many wrong PINs then only lock the PIN out.
        var otherCopies: Bool { cloud || !passkeys.isEmpty }

        /// What restores it now, in a sentence. Empty: nothing does (its only passkey was taken off the account).
        var restoresText: String {
            let hasPasskeys = !passkeys.isEmpty
            if hasPasskeys && pin { return String(localized: "Your passkey or Backup PIN restores your messages on a new device.") }
            if hasPasskeys { return String(localized: "Your passkey restores your messages on a new device.") }
            if pin { return String(localized: "Your Backup PIN restores your messages on a new device.") }
            if cloud { return String(localized: "iCloud Keychain restores your messages on your Apple devices.") }
            return ""
        }

        init(_ r: [String: Any]) {
            let passkeys = (r["passkeys"] as? [[String: Any]] ?? []).compactMap { p -> BackupPasskey? in
                guard let credential = p["credential"] as? String else { return nil }
                return BackupPasskey(credential: credential, name: p["name"] as? String ?? "",
                                     created: AccountAPI.intValue(p["created"]).map { Date(timeIntervalSince1970: TimeInterval($0)) })
            }
            self.init(available: r["available"] as? Bool ?? false, set: r["set"] as? Bool ?? false,
                      attemptsLeft: AccountAPI.intValue(r["attempts_left"]), salt: r["salt"] as? String,
                      iterations: AccountAPI.intValue(r["iterations"]), cloud: r["cloud"] as? Bool ?? false, device: r["device"] as? String,
                      passkeys: passkeys, pin: r["pin"] as? Bool, pinOff: r["pin_off"] as? Bool ?? false,
                      accountPasskeys: (r["account_passkeys"] as? [Any] ?? []).compactMap { $0 as? String })
        }
    }

    struct BackupPasskey: Equatable, Identifiable {
        var credential: String
        var name: String
        var created: Date?
        var id: String { credential }
    }

    struct HistoryFailure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    struct MessageDevice: Equatable, Identifiable {
        var device: String
        var label: String
        var seen: Date?
        var current: Bool
        var id: String { device }
    }

    struct PairAsk: Equatable {
        var device: String
        var key: String
        var label: String
    }

    private func messagesGet(_ query: [(String, String)]) async throws -> [String: Any] {
        let body = try await messagesData(query)
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }

    private func messagesData(_ query: [(String, String)]) async throws -> Data {
        var components = URLComponents(url: SiteURLs.appMessages, resolvingAgainstBaseURL: false)!
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } + [SiteURLs.groups]
        let (data, response) = try await sendNative(URLRequest(url: components.url!))
        return try Self.messagesBody(data, status: response.statusCode)
    }

    func messageStorage() async throws -> StorageChange {
        try Self.decode(StorageChange.self, try await messagesData([("storage", "1")]))
    }

    static func object(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    func recoveryState() async throws -> RecoveryState {
        try await ownMessageKey()
        let r = try await messagesGet([("recovery", "1")])["recovery"] as? [String: Any] ?? [:]
        var state = RecoveryState(r)
        if state.set, let account = messageKey?.account, let left = UnfinishedBackup.target(account: account) { state.unfinished = left.device == state.device }
        return state
    }

    private func startBackup(_ granter: MessageCrypto.DeviceKey, _ target: MessageKeys.Device) {
        if let account = messageKey?.account { UnfinishedBackup.set(target, account: account) }
        historyJob = HistoryJob(granter: granter, target: target, backup: true)
    }

    /// Carries on with a backup that stopped part way: historyStep() seals what it doesn't have yet.
    func finishBackup() async throws {
        try notRestoring()
        let key = try await ownMessageKey()
        guard try await recoveryState().unfinished, let account = messageKey?.account, let target = UnfinishedBackup.target(account: account)
        else { throw HistoryFailure(String(localized: "Your backup changed on another device.")) }
        startBackup(key, target)
    }

    /// The player's devices that get encrypted messages, this one first.
    func messageDevices() async throws -> (devices: [MessageDevice], recovery: RecoveryState) {
        let own = try await ownMessageKey().device
        let reply = try await messagesGet([("devices", "1")])
        let r = reply["recovery"] as? [String: Any] ?? [:]
        let recovery = RecoveryState(r)
        let devices = (reply["devices"] as? [[String: Any]] ?? []).compactMap { d -> MessageDevice? in
            guard let device = d["device"] as? String else { return nil }
            return MessageDevice(device: device, label: d["label"] as? String ?? "", seen: Self.intValue(d["seen"]).map { Date(timeIntervalSince1970: TimeInterval($0)) },
                                 current: device == own)
        }
        return (devices.filter(\.current) + devices.filter { !$0.current }, recovery)
    }

    /// Another of the player's devices stops getting encrypted messages. Signing out forgets this one.
    func forgetDevice(_ device: String) async throws {
        let own = try await ownMessageKey().device
        guard device != own else { throw MessageRefusal(reason: "invalid") }
        _ = try await messagesPost([("action", "forget_key"), ("device", device)])
    }

    /// A new recovery key whose private half is sealed under the PIN on this device, and with `iCloud` under this account's iCloud Keychain secret too. Then historyStep() backs up what this device can read.
    /// False when iCloud Keychain was asked for but couldn't be written, so only the PIN locks it.
    @discardableResult
    func setUpRecovery(pin: String, iCloud: Bool = false) async throws -> Bool {
        guard let typed = MessageCrypto.pin(pin), typed.count >= MessageCrypto.newPinMin else { throw MessageRefusal(reason: "invalid") }
        try notRestoring()
        let key = try await ownMessageKey()
        let account = try await accountID()
        let secret = iCloud ? MessageCloudKeychain.makeSecret(for: account) : nil
        cloudReadyCache = nil
        let made = try await Task.detached(priority: .userInitiated) { [secret] in
            let made = try MessageCrypto.newRecovery(typed)
            let cloud = try secret.map { try MessageCrypto.cloudFields(made.key, secret: $0) } ?? []
            return (made.key.device, made.key.publicKey, made.request + cloud)
        }.value
        _ = try await messagesPost([("action", "recovery_set")] + made.2)
        if secret == nil { MessageCloudKeychain.forget(account) }
        ownRecovery.insert(made.0)
        trustOwn([made.0])
        startBackup(key, MessageKeys.Device(device: made.0, key: made.1))
        return secret != nil || !iCloud
    }

    @discardableResult
    func changeRecoveryPin(old: String, new: String, iCloud: Bool) async throws -> Bool {
        let state = try await recoveryState()
        guard state.pin else { throw MessageRefusal(reason: "locked", kept: true) }
        return try await rewrapRecovery(try await unlockRecovery(pin: old, state: state), new: new, iCloud: iCloud, state: state)
    }

    /// As changeRecoveryPin(), opened with one of its passkeys instead: no PIN try, so it works once the PIN is locked or forgotten.
    @available(iOS 18.0, *)
    @discardableResult
    func changeRecoveryPinWithPasskey(new: String, iCloud: Bool) async throws -> Bool {
        let state = try await recoveryState()
        return try await rewrapRecovery(try await passkeyRecovery(state), new: new, iCloud: iCloud, state: state)
    }

    private func rewrapRecovery(_ recovery: MessageCrypto.DeviceKey, new: String, iCloud: Bool, state: RecoveryState) async throws -> Bool {
        guard let typed = MessageCrypto.pin(new), typed.count >= MessageCrypto.newPinMin else { throw MessageRefusal(reason: "invalid") }
        let account = try await accountID()
        let secret = iCloud && !state.cloud ? MessageCloudKeychain.makeSecret(for: account) : nil
        let fields = try await Task.detached(priority: .userInitiated) { [secret] in
            try MessageCrypto.rewrapRecovery(recovery, code: typed) + (try secret.map { try MessageCrypto.cloudFields(recovery, secret: $0) } ?? [])
        }.value
        cloudReadyCache = nil
        _ = try await messagesPost([("action", "recovery_set")] + fields + (iCloud ? [] : [("cloud_off", "1")]))
        if !iCloud { MessageCloudKeychain.forget(account) }
        return !iCloud || state.cloud || secret != nil
    }

    func recoveryOff() async throws {
        cloudReadyCache = nil
        _ = try await messagesPost([("action", "recovery_off")])
        if let account = try? await accountID() { MessageCloudKeychain.forget(account) }
    }

    /// pin nil: opened with one of the backup's passkeys instead.
    func cloudBackupOn(pin: String?) async throws {
        let recovery: MessageCrypto.DeviceKey
        if let pin {
            recovery = try await unlockRecovery(pin: pin)
        } else if #available(iOS 18.0, *) {
            recovery = try await passkeyRecovery(try await recoveryState())
        } else {
            throw MessageRefusal(reason: "locked", kept: true)
        }
        let account = try await accountID()
        guard let secret = MessageCloudKeychain.makeSecret(for: account) else { throw HistoryFailure(String(localized: "iCloud Keychain isn't available right now.")) }
        let fields = try MessageCrypto.cloudFields(recovery, secret: secret)
        cloudReadyCache = nil
        _ = try await messagesPost([("action", "recovery_cloud_set"), ("device", recovery.device)] + fields)
    }

    func cloudBackupOff() async throws {
        cloudReadyCache = nil
        _ = try await messagesPost([("action", "recovery_cloud_off")])
        if let account = try? await accountID() { MessageCloudKeychain.forget(account) }
    }

    /// The backup is saved to iCloud Keychain and this device has the secret: restoring needs no PIN. Asked of the site once a launch, until the backup changes here.
    func cloudRestoreReady() async -> Bool {
        guard let account = try? await accountID(), MessageCloudKeychain.secret(for: account) != nil else { return false }
        if let cached = cloudReadyCache, cached.account == account { return cached.ready }
        guard let state = try? await recoveryState() else { return false }
        cloudReadyCache = (account, state.set && state.cloud)
        return state.set && state.cloud
    }

    /// The backup opened with the iCloud Keychain secret, no PIN try; then historyStep() unlocks this device's history with it.
    func openCloudRecovery() async throws {
        try notRestoring()
        let key = try await ownMessageKey()
        let account = try await accountID()
        guard let secret = MessageCloudKeychain.secret(for: account) else { throw MessageRefusal(reason: "not_found") }
        let state = try await recoveryState()
        guard state.set, state.cloud, let device = state.device else { throw MessageRefusal(reason: "not_found") }
        let keys = try MessageCrypto.cloudKeys(secret, device: device)
        let answer: [String: Any]
        do {
            answer = Self.object(try await messagesPost([("action", "recovery_cloud_open"), ("auth", MessageCrypto.base64URL(keys.auth))]))
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_key" || refusal.reason == "not_found" {
            cloudReadyCache = (account, false)
            throw refusal
        }
        guard let opened = answer["device"] as? String, let publicKey = answer["key"] as? String, let sealed = answer["sealed"] as? String,
              let recovery = try? MessageCrypto.openRecovery(device: opened, key: publicKey, sealed: sealed, wrap: keys.wrap)
        else { throw HistoryFailure(String(localized: "Your message backup couldn't be opened.")) }
        try Task.checkCancellation()
        historyJob = HistoryJob(granter: recovery, target: MessageKeys.Device(device: key.device, key: key.publicKey))
    }

    /// Message Backup on with only a synced passkey: no PIN. Then historyStep() backs up what this device can read.
    @available(iOS 18.0, *)
    func setUpPasskeyRecovery() async throws {
        try notRestoring()
        let own = try await ownMessageKey()
        let state = try await recoveryState()
        guard !state.accountPasskeys.isEmpty else { throw HistoryFailure(String(localized: "Your account has no passkeys yet. Add one in Settings under Passkeys first.")) }
        let answer = try await PasskeyPRF.evaluate(allowing: state.accountPasskeys)
        guard answer.synced else { throw MessageRefusal(reason: "not_synced") }
        let key = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let sealed = Dictionary(uniqueKeysWithValues: try MessageCrypto.passkeyFields(key, prf: answer.prf))
        cloudReadyCache = nil
        _ = try await messagesPost([("action", "recovery_set"), ("public_key", key.publicKey), ("credential", answer.credential),
                                    ("passkey_auth", sealed["auth"] ?? ""), ("passkey_sealed", sealed["sealed"] ?? "")])
        if let account = try? await accountID() { MessageCloudKeychain.forget(account) }
        ownRecovery.insert(key.device)
        trustOwn([key.device])
        startBackup(own, MessageKeys.Device(device: key.device, key: key.publicKey))
    }

    func recoveryPinOff() async throws {
        _ = try await messagesPost([("action", "recovery_pin_off")])
    }

    /// Opened with the PIN, or with nil one of the backup's passkeys. A synced passkey turns the PIN off: pinOff.
    @available(iOS 18.0, *)
    @discardableResult
    func addBackupPasskey(pin: String?) async throws -> (synced: Bool, pinOff: Bool) {
        let state = try await recoveryState()
        guard !state.accountPasskeys.isEmpty else { throw HistoryFailure(String(localized: "Your account has no passkeys yet. Add one in Settings under Passkeys first.")) }
        let recovery: MessageCrypto.DeviceKey
        if let pin {
            guard state.pin else { throw MessageRefusal(reason: "locked", kept: true) }
            recovery = try await unlockRecovery(pin: pin, state: state)
        } else {
            recovery = try await passkeyRecovery(state)
        }
        let answer = try await PasskeyPRF.evaluate(allowing: state.accountPasskeys)
        let fields = try MessageCrypto.passkeyFields(recovery, prf: answer.prf)
        do {
            _ = try await messagesPost([("action", "recovery_passkey_set"), ("credential", answer.credential)] + fields)
        } catch let refusal as MessageRefusal where refusal.reason == "not_found" {
            throw HistoryFailure(String(localized: "Your backup changed on another device. Open Encrypted Messages again and try again."))
        }
        guard answer.synced, state.pin else { return (answer.synced, false) }
        do {
            try await recoveryPinOff()
            return (true, true)
        } catch {
            return (true, false)
        }
    }

    func removeBackupPasskey(_ credential: String) async throws {
        _ = try await messagesPost([("action", "recovery_passkey_off"), ("credential", credential)])
    }

    /// The backup opened with one of its passkeys, no PIN try; then historyStep() unlocks this device's history with it.
    @available(iOS 18.0, *)
    func openPasskeyRecovery() async throws {
        try notRestoring()
        let key = try await ownMessageKey()
        let recovery = try await passkeyRecovery(try await recoveryState())
        try Task.checkCancellation()
        historyJob = HistoryJob(granter: recovery, target: MessageKeys.Device(device: key.device, key: key.publicKey))
    }

    /// The recovery key, opened with one of its passkeys.
    @available(iOS 18.0, *)
    private func passkeyRecovery(_ state: RecoveryState) async throws -> MessageCrypto.DeviceKey {
        guard state.set, !state.passkeys.isEmpty, let device = state.device else { throw MessageRefusal(reason: "not_found") }
        let answer = try await PasskeyPRF.evaluate(allowing: state.passkeys.map(\.credential))
        let keys = try MessageCrypto.passkeyKeys(answer.prf, device: device)
        let reply: [String: Any]
        do {
            reply = Self.object(try await messagesPost([("action", "recovery_passkey_open"), ("credential", answer.credential),
                                                        ("auth", MessageCrypto.base64URL(keys.auth))]))
        } catch let refusal as MessageRefusal where refusal.reason == "not_found" {
            throw MessageRefusal(reason: "wrong_key")
        }
        guard let opened = reply["device"] as? String, let publicKey = reply["key"] as? String, let sealed = reply["sealed"] as? String,
              let recovery = try? MessageCrypto.openRecovery(device: opened, key: publicKey, sealed: sealed, wrap: keys.wrap)
        else { throw HistoryFailure(String(localized: "Your message backup couldn't be opened.")) }
        return recovery
    }

    func openRecovery(pin: String) async throws {
        try notRestoring()
        let key = try await ownMessageKey()
        let recovery = try await unlockRecovery(pin: pin)
        try Task.checkCancellation()
        historyJob = HistoryJob(granter: recovery, target: MessageKeys.Device(device: key.device, key: key.publicKey))
    }

    private func unlockRecovery(pin: String, state known: RecoveryState? = nil) async throws -> MessageCrypto.DeviceKey {
        guard let typed = MessageCrypto.pin(pin) else { throw MessageRefusal(reason: "invalid") }
        let state: RecoveryState
        if let known { state = known } else { state = try await recoveryState() }
        guard state.set, let saltText = state.salt, let salt = MessageCrypto.data(base64URL: saltText),
              let iterations = state.iterations else { throw MessageRefusal(reason: "not_found") }
        let keys = try await Task.detached(priority: .userInitiated) {
            let keys = try MessageCrypto.pinKeys(typed, salt: salt, iterations: iterations)
            return (keys.auth, keys.wrap.withUnsafeBytes { Data($0) })
        }.value
        let answer = Self.object(try await messagesPost([("action", "recovery_open"), ("auth", MessageCrypto.base64URL(keys.0))]))
        guard let device = answer["device"] as? String, let publicKey = answer["key"] as? String, let sealed = answer["sealed"] as? String,
              let recovery = try? MessageCrypto.openRecovery(device: device, key: publicKey, sealed: sealed, wrap: SymmetricKey(data: keys.1))
        else { throw HistoryFailure(String(localized: "Your message backup couldn't be opened.")) }
        return recovery
    }

    /// A code to type on another device of the player's.
    func pairRequest() async throws -> (code: String, seconds: Int) {
        let key = try await ownMessageKey()
        let code = MessageCrypto.newPairCode(), publicKey = key.publicKey
        // The slow one takes a moment.
        let made = await Task.detached(priority: .userInitiated) { MessageCrypto.pairTag(code, publicKey: publicKey) }.value
        guard let tag = made else { throw MessageRefusal(reason: "invalid") }
        // An earlier ask's cancel arriving after this would take this one back.
        await pairCancelling?.value
        pairAsked += 1
        _ = try await messagesPost([("action", "register_key"), ("public_key", key.publicKey), ("label", Self.deviceLabel)])
        let reply = Self.object(try await messagesPost([("action", "pair_request"), ("device", key.device), ("tag", tag)]))
        return (MessageCrypto.formatPairCode(code), Self.intValue(reply["pair_seconds"]) ?? 900)
    }

    func pairState() async throws -> PairProgress {
        let key = try await ownMessageKey()
        let reply = try await messagesGet([("pairing", "1"), ("device", key.device), ("progress", "1")])
        let p = reply["progress"] as? [String: Any] ?? [:]
        let result = reply["result"] as? [String: Any]
        return PairProgress(state: reply["state"] as? String ?? "none", done: Self.intValue(p["done"]) ?? 0, total: Self.intValue(p["total"]) ?? 0,
                            sent: result.flatMap { Self.intValue($0["sent"]) }, unopenable: result.flatMap { Self.intValue($0["unopenable"]) })
    }

    func pairCancel() async {
        let task = Task {
            guard let key = try? await ownMessageKey() else { return }
            _ = try? await messagesPost([("action", "pair_cancel"), ("device", key.device)])
        }
        pairCancelling = task
        await task.value
    }

    /// Other devices of the player's waiting for one to approve them, newest first.
    func pairAsks() async throws -> [PairAsk] {
        let own = try await ownMessageKey().device
        let asks = try await messagesGet([("pairing", "1")])["pairing"] as? [[String: Any]] ?? []
        return asks.compactMap { ask in
            guard let device = ask["device"] as? String, device != own, let publicKey = ask["key"] as? String,
                  (Self.intValue(ask["granted"]) ?? 0) == 0 else { return nil }
            return PairAsk(device: device, key: publicKey, label: ask["label"] as? String ?? "")
        }
    }

    /// Finds the device showing the typed code. The code proves the key is that device's, not one the site made.
    func pairFind(code: String) async throws -> PairAsk {
        guard MessageCrypto.pairCode(code) != nil else { throw MessageRefusal(reason: "invalid") }
        let key = try await ownMessageKey()
        let asks = try await messagesGet([("pairing", "1")])["pairing"] as? [[String: Any]] ?? []
        let waiting = asks.compactMap { ask -> (ask: PairAsk, tag: String)? in
            guard let device = ask["device"] as? String, device != key.device, let publicKey = ask["key"] as? String,
                  let tag = ask["tag"] as? String else { return nil }
            return (PairAsk(device: device, key: publicKey, label: ask["label"] as? String ?? ""), tag)
        }
        // Slow by design for each one the code isn't for.
        let epoch = keyEpoch
        let found = await Task.detached(priority: .userInitiated) {
            waiting.first { MessageCrypto.pairMatches(code, device: $0.ask.device, key: $0.ask.key, tag: $0.tag) }?.ask
        }.value
        guard epoch == keyEpoch, !Task.isCancelled else { throw CancellationError() }
        if let found { return found }
        throw HistoryFailure(String(localized: "No device is waiting with that code. Check it, or start again on the new device."))
    }

    /// Approved: historyStep() then sends it this device's history. `ask`: from pairFind, which proved its key.
    func pairStart(_ ask: PairAsk) async throws {
        let key = try await ownMessageKey()
        try Task.checkCancellation()
        try notRestoring()
        trustOwn([ask.device])
        historyJob = HistoryJob(granter: key, target: MessageKeys.Device(device: ask.device, key: ask.key), pair: ask.device)
    }

    /// A copy on its way to a friend's device, sent from their conversation, isn't cut short by a backup or a pairing.
    private func notRestoring() throws {
        guard historyRestoring == nil else { throw HistoryFailure(Self.historyBusyText) }
    }

    static var historyBusyText: String { String(localized: "This \(deviceLabel) is already sending messages to a device. Try again once it's done.") }

    /// Asks the player for their copy of the conversation: a device of theirs grants this one what it opens.
    func restoreAsk(_ playerID: String) async throws -> MessageRestore.Mine? {
        let raw = try Self.uuidField(playerID)
        let key = try await ownMessageKey()
        let reply = Self.object(try await messagesPost([("action", "restore_request"), ("with", raw), ("device", key.device)]))
        guard let mine = reply["restore"] as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: mine) else { return nil }
        return try? JSONDecoder().decode(MessageRestore.Mine.self, from: data)
    }

    func restoreCancel(_ playerID: String) async throws {
        _ = try await messagesPost([("action", "restore_cancel"), ("with", try Self.uuidField(playerID))])
    }

    func restoreDecline(_ playerID: String, device: String) async throws {
        let raw = try Self.uuidField(playerID)
        _ = try await messagesPost([("action", "restore_decline"), ("with", raw), ("device", device)])
        conversationAsks[raw] = nil
    }

    /// Sends this device's copy to the device of the player's that asked, as the site last listed it: historyStep() then walks it.
    /// `code`: what the other player read out from the asking device, so the key is that device's, not one the site made.
    func restoreStart(_ playerID: String, device: String, code: String) async throws {
        let raw = try Self.uuidField(playerID)
        guard let ask = conversationAsks[raw], ask.device == device else { throw MessageRefusal(reason: "not_found") }
        guard MessageCrypto.deviceCodeMatches(code, device: ask.device) else { throw MessageRefusal(reason: "wrong_code") }
        let key = try await ownMessageKey()
        guard !historyBusy else { throw HistoryFailure(Self.historyBusyText) }
        _ = try await messagesPost([("action", "restore_approve"), ("with", raw), ("device", device)])
        guard !historyBusy else { throw HistoryFailure(Self.historyBusyText) }
        historyJob = HistoryJob(granter: key, target: MessageKeys.Device(device: ask.device, key: ask.key), restore: raw)
    }

    /// Asked again until done; CancellationError once cancelled, or another job took its place. Newest first, so recent conversations open first on the other end; a device that asked (pair) is told how far it has got.
    func historyStep() async throws -> HistoryProgress {
        guard var job = historyJob else { throw CancellationError() }
        var query: [(String, String)] = job.restore.map { [("restore_grants", "1"), ("with", $0)] } ?? [("grants", "1"), ("newest", "1")]
        query += [("for", job.target.device), ("from", job.granter.device)]
        if job.before > 0 { query.append(("before", String(job.before))) }
        let todo = try await messagesGet(query)
        if let total = Self.intValue(todo["total"]) { job.total = total }
        job.walked += Self.intValue(todo["read"]) ?? 0
        job.unopenable += Self.intValue(todo["unopenable"]) ?? 0
        let listed = todo["items"] as? [[String: Any]] ?? []
        let sealed = listed.compactMap { item -> (id: Int, cipher: String, context: MessageCrypto.Context?)? in
            guard let id = Self.intValue(item["id"]), let cipher = item["cipher"] as? String else { return nil }
            guard let other = job.restore else { return (id, cipher, nil) }
            // For a friend, only what was sealed as this conversation's, whatever the site lists.
            guard let fromMe = item["from_me"] as? Bool,
                  let context = context(fromMe: fromMe, partner: other, nonce: item["nonce"] as? String,
                                        sent: Self.intValue(item["sent"]).map { Date(timeIntervalSince1970: TimeInterval($0)) }) else { return nil }
            return (id, cipher, context)
        }
        let granter = job.granter, target = job.target
        let grants = await Task.detached(priority: .userInitiated) {
            sealed.compactMap { item -> (id: Int, grant: [String: String])? in
                guard let grant = try? MessageCrypto.grant(item.cipher, from: granter, to: target, context: item.context) else { return nil }
                return (item.id, grant)
            }
        }.value
        guard historyJob?.id == job.id else { throw CancellationError() }
        job.unopenable += listed.count - grants.count
        let items: [[String: Any]] = grants.map { ["id": $0.id, "grant": $0.grant] }
        if let other = job.restore {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: items), as: UTF8.self)
            let reply = Self.object(try await messagesPost([("action", "restore_grant"), ("with", other), ("for", job.target.device), ("items", json),
                                                            ("progress", String(max(1, job.walked))), ("total", String(job.total))]))
            job.granted += (reply["granted"] as? [Any])?.count ?? 0
        } else if !items.isEmpty || (job.pair != nil && job.walked > 0) {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: items), as: UTF8.self)
            var fields = [("action", "grant"), ("for", job.target.device), ("items", json)]
            if job.pair != nil { fields += [("progress", String(job.walked)), ("total", String(job.total))] }
            let reply = Self.object(try await messagesPost(fields))
            job.granted += (reply["granted"] as? [Any])?.count ?? 0
        }
        guard historyJob?.id == job.id else { throw CancellationError() }
        let next = Self.intValue(todo["next"]) ?? 0
        let done = (todo["done"] as? Bool ?? false) || next == 0 || (job.before > 0 && next >= job.before)
        job.before = next
        guard done else {
            historyJob = job
            return HistoryProgress(granted: job.granted, unopenable: job.unopenable, walked: job.walked, total: job.total)
        }
        historyJob = nil
        if job.backup, let account = messageKey?.account { UnfinishedBackup.set(nil, account: account) }
        // Everything is sent: the other device waits only for this, so a dropped connection is given a few more tries, and isn't said to have failed.
        if let pair = job.pair { await sayDone([("action", "pair_done"), ("device", pair), ("unopenable", String(job.unopenable))]) }
        if let other = job.restore {
            await sayDone([("action", "restore_done"), ("with", other), ("device", job.target.device)])
            conversationAsks[other] = nil
        }
        let received = job.target.device == messageKey?.key.device
        if received { historyReceived() }
        return HistoryProgress(granted: job.granted, unopenable: job.unopenable, walked: job.walked, total: job.total, done: true, received: received)
    }

    private func sayDone(_ fields: [(String, String)]) async {
        for wait in [0, 2, 6] {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            do {
                _ = try await messagesPost(fields)
                return
            } catch AccountError.network {
            } catch { return }
        }
    }

    func cancelHistory() {
        historyJob = nil
    }

    var historyBusy: Bool { historyJob != nil }
    /// Whose conversation the job sending this player's copy is for.
    var historyRestoring: String? { historyJob?.restore }

    func historyReceived() {
        opened = [:]
        signers = [:]
    }
}
