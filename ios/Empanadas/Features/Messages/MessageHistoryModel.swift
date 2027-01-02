import SwiftUI

/// Offering to restore from iCloud Keychain in a conversation with messages this device can't read: once per device key.
enum CloudRestoreAsk {
    private static func key(_ device: String) -> String { "messages.cloudRestoreAsked." + device }

    static func mayAsk(device: String) -> Bool { !UserDefaults.standard.bool(forKey: key(device)) }

    static func asked(device: String) { UserDefaults.standard.set(true, forKey: key(device)) }
}

/// Offering Message Backup: once an encrypted conversation is open, and right after approving another device (linked). Not Now is kept: asked again after `again` days, `times` in all.
enum BackupAsk {
    static let again: TimeInterval = 14 * 86400
    static let times = 3
    private static let declinesKey = "messages.backupDeclines"
    private static let declinedAtKey = "messages.backupDeclinedAt"

    private static var declines: (times: Int, at: Date) {
        let defaults = UserDefaults.standard
        return (defaults.integer(forKey: declinesKey), Date(timeIntervalSince1970: defaults.double(forKey: declinedAtKey)))
    }

    static func mayAsk(linked: Bool) -> Bool {
        let was = declines
        if was.times >= times { return false }
        return linked || was.times == 0 || !was.at.isFresh(for: again)
    }

    static func declined() {
        let was = declines
        UserDefaults.standard.set(was.times + 1, forKey: declinesKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: declinedAtKey)
    }

    /// At sign-out: the next account hasn't been asked.
    static func clear() {
        for key in [declinesKey, declinedAtKey] { UserDefaults.standard.removeObject(forKey: key) }
    }
}

@MainActor
@Observable
final class MessageHistoryModel {
    enum Step: Equatable {
        case menu
        /// Turn On: a synced passkey, or a PIN instead.
        case turnOn
        case newPin(changing: Bool)
        /// Change PIN: the current one first, so the backup, its passkeys and its iCloud Keychain copy stay.
        case currentPin
        case enterPin
        /// Restore with the backup's passkey, or another device instead.
        case restorePasskey
        /// The Backup PIN, to save the backup there is to iCloud Keychain.
        case cloudPin
        /// The Backup PIN, then a passkey to seal the backup for.
        case passkeyPin
        case showCode(String)
        case enterCode
        case working(String)
        case finished(String)
    }

    static let tries = 10

    /// approve: the code another device shows, or empty to scan or type it.
    enum Start { case menu, restore, backup, approve(String) }

    var step: Step = .menu {
        didSet {
            // A new backup is saved to iCloud Keychain unless the one it replaces wasn't.
            if case .newPin(let changing) = step, oldValue != step { saveToICloud = changing ? (state?.cloud ?? true) : true }
        }
    }
    var state: AccountAPI.RecoveryState?
    /// The state couldn't be read as the screen opened: Try Again instead of a spinner.
    var loadFailed = false
    /// Something arrived that the screen behind hasn't read yet.
    var needsReload = false
    var saveToICloud = true
    /// The backup is in iCloud Keychain and this device has the secret.
    var cloudReady = false
    var devices: [AccountAPI.MessageDevice]?
    /// nil until the site says, or from one from before it.
    var storage: MessageStorage?
    var photoDays = 0
    private(set) var isClearing = false
    var error: String?
    var pin = ""
    var pinAgain = ""
    /// Change PIN keeps the backup key: opened with this current PIN, or with a passkey (keepWithPasskey).
    var oldPin = ""
    var keepWithPasskey = false
    var keeping: Bool { !oldPin.isEmpty || keepWithPasskey }
    var code = ""
    var found: AccountAPI.PairAsk?
    private(set) var isFinding = false
    /// While another device sends this one its history, newest first: how far it has got.
    var receiving: String?
    /// Right after this device sent another its history, with no backup yet: offered once there.
    var offerBackup = false
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var readingNow = false
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var begun = false

    /// As the screen opens, and after a failure. `start` waits for the state, which says which way to restore; approving another device doesn't need it.
    func open(_ start: Start, app: AppModel) async {
        await load(app: app)
        guard !begun, !Task.isCancelled else { return }
        if state == nil {
            guard case .approve = start else { return }
        }
        begun = true
        await begin(start, app: app)
    }

    func load(app: AppModel) async {
        loadFailed = false
        do {
            state = try await app.account.recoveryState()
        } catch {
            guard !Task.isCancelled else { return }
            if state == nil { loadFailed = true } else { self.error = error.localizedDescription }
            return
        }
        cloudReady = state?.cloud == true ? await app.account.cloudRestoreReady() : false
        if let listed = try? await app.account.messageDevices() { devices = listed.devices }
        if let kept = try? await app.account.messageStorage() { show(kept) }
    }

    private func show(_ kept: StorageChange) {
        if let storage = kept.storage { self.storage = storage }
        if let settings = kept.settings {
            MessageSettings.known = settings
            photoDays = settings.photoDays
        }
    }

    func setPhotoDays(_ days: Int, app: AppModel) async {
        await clear(app: app) { try await app.account.setPhotoDays(days) }
    }

    func clearPhotos(app: AppModel) async {
        await clear(app: app) { try await app.account.clearPhotos() }
    }

    /// True once done: the screens behind are out of date and close.
    func eraseAll(app: AppModel) async -> Bool {
        let players = MessageCache.inbox()?.conversations.map(\.with.playerID) ?? []
        guard await clear(app: app, { try await app.account.eraseAllMessages() }) else { return false }
        UnsentMessages.forgetAll()
        MessageDrafts.forgetAll()
        PhotoDraft.clear()
        PinnedConversations.clear()
        Spotlight.clear(.chat)
        for player in players { PushNotifications.shared.conversationOpened(with: player) }
        needsReload = false
        return true
    }

    /// What this device kept goes too, search included, and is fetched again.
    @discardableResult
    private func clear(app: AppModel, _ work: @MainActor () async throws -> StorageChange) async -> Bool {
        guard !isClearing else { return false }
        isClearing = true
        defer { isClearing = false }
        do {
            let answer = try await work()
            show(answer)
            MessageCache.forgetAccount()
            needsReload = true
            app.setUnreadMessages(answer.unread)
            Haptics.play("success")
            return true
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            self.error = MessageRefusal.changeText(error)
            return false
        }
    }

    func begin(_ start: Start, app: AppModel) async {
        switch start {
        case .menu: break
        case .restore: restoreMessages(app: app)
        case .backup: if state?.available == true, state?.set == false { turnOn() }
        case .approve(let typed):
            step = .enterCode
            code = typed
            if MessageCrypto.pairCode(typed) != nil { await find(app: app) }
        }
    }

    /// Turn On: a passkey when the account has one (nothing to remember, and stronger than a PIN), else a Backup PIN.
    func turnOn() {
        oldPin = ""
        keepWithPasskey = false
        step = Self.passkeysAvailable && state?.accountPasskeys.isEmpty == false ? .turnOn : .newPin(changing: false)
    }

    enum Way { case cloud, passkey, pin }

    /// What opens the backup here, best first: iCloud Keychain, a passkey, then the PIN.
    var backupWay: Way? {
        guard let state, state.set else { return nil }
        if cloudReady { return .cloud }
        if canRestoreWithPasskey { return .passkey }
        return state.pin ? .pin : nil
    }

    /// Restore Messages picks the way: the backup (iCloud Keychain, its passkey, else its PIN), else another device.
    func restoreMessages(app: AppModel) {
        switch backupWay {
        case .cloud:
            job?.cancel()
            job = Task { await restoreFromCloud(app: app) }
        case .passkey: step = .restorePasskey
        case .pin: step = .enterPin
        case nil: askForHistory(app: app)
        }
    }

    /// From the code screen: the backup instead.
    func useBackup(app: AppModel) {
        job?.cancel()
        job = nil
        receiving = nil
        Task { await app.account.pairCancel() }
        restoreMessages(app: app)
    }

    func remove(_ device: AccountAPI.MessageDevice, app: AppModel) async {
        do {
            try await app.account.forgetDevice(device.device)
            devices?.removeAll { $0.device == device.device }
            Haptics.play("light")
        } catch { self.error = error.localizedDescription }
    }

    /// Work the Cancel button stops: what it would show after is dropped.
    func perform(_ work: @escaping @MainActor @Sendable () async -> Void) {
        job?.cancel()
        job = Task { await work() }
    }

    func cancel(app: AppModel) {
        if !readingNow {
            job?.cancel()
            job = nil
        }
        if case .showCode = step, receiving == nil { Task { await app.account.pairCancel() } }
        // Not a friend's copy, which their conversation is sending.
        if app.account.historyRestoring == nil { app.account.cancelHistory() }
        reset()
        Task { await refresh(app: app) }
    }

    /// The sheet went away: a code nobody has used is taken back, and what is already arriving keeps arriving.
    func closed(app: AppModel) {
        isClosed = true
        guard case .showCode = step else { return }
        if receiving != nil { startReading(app: app) } else { stopAsking(app: app) }
    }

    func reset() {
        pin = ""
        pinAgain = ""
        oldPin = ""
        keepWithPasskey = false
        code = ""
        found = nil
        receiving = nil
        offerBackup = false
        step = .menu
    }

    static func count(_ n: Int) -> String { String(localized: "\(n) messages") }
    private static func olderCount(_ n: Int) -> String { String(localized: "\(n) older messages") }

    enum Result { case restored, sent(String), copy(String), received }

    /// What a grant run did, and why when nothing went. unopenable: messages the granting key couldn't open itself.
    static func result(_ kind: Result, _ done: AccountAPI.HistoryProgress) -> String {
        let n = done.granted, missing = done.unopenable
        let older = olderCount(missing)
        func sent(_ name: String, copy: Bool) -> String {
            let place = copy ? String(localized: "\(name)'s new device") : name
            if n > 0 {
                return String(localized: "\(count(n)) can be read on \(place) now.")
                    + (missing > 0 ? " " + String(localized: "\(count(missing)) couldn't be sent, because this \(AccountAPI.deviceLabel) can't read them either.") : "")
            }
            if missing > 0 {
                return String(localized: "Nothing could be sent. This \(AccountAPI.deviceLabel) can't read the \(older) either: they were sent before it had its key.")
                    + (copy ? "" : " " + String(localized: "Approve \(name) from a device you've had longer, or use Message Backup."))
            }
            let subject = String(place.prefix(1)).uppercased() + String(place.dropFirst())
            return done.walked > 0 ? String(localized: "\(subject) can already read everything this \(AccountAPI.deviceLabel) can.")
                : String(localized: "There were no encrypted messages to send.")
        }
        switch kind {
        case .sent(let name): return sent(name, copy: false)
        case .copy(let name): return sent(name, copy: true)
        case .restored:
            if n > 0 {
                return String(localized: "\(count(n)) can be read here now.")
                    + (missing > 0 ? " " + String(localized: "\(count(missing)) weren't in your backup: they were sent before it was set up, and the device that set it up couldn't read them.") : "")
            }
            if missing > 0 {
                return String(localized: "Nothing to restore. Your backup doesn't have your older messages: \(count(missing)) were sent before it was set up, and the device that set it up couldn't read them. Approve this \(AccountAPI.deviceLabel) from another device of yours instead.")
            }
            return done.walked > 0 ? String(localized: "This \(AccountAPI.deviceLabel) can already read everything in your backup.") : String(localized: "Your backup doesn't have any encrypted messages yet.")
        case .received:
            if n > 0 {
                return String(localized: "Approved. \(count(n)) can be read on this \(AccountAPI.deviceLabel) now.")
                    + (missing > 0 ? " " + String(localized: "\(count(missing)) couldn't be sent: your other device can't read them either.") : "")
            }
            if missing > 0 {
                return String(localized: "Nothing was sent. Your other device can't read your \(older) either: they were sent before it had its key. Try a device you've had longer, or Message Backup.")
            }
            return done.walked > 0 ? String(localized: "Approved. This \(AccountAPI.deviceLabel) can already read everything your other device can.") : String(localized: "Approved. Your messages can be read on this \(AccountAPI.deviceLabel) now.")
        }
    }

    /// The approving device's result (pairState()): sent nil before it said, unopenable nil from a client that doesn't say.
    static func received(sent: Int?, unopenable: Int?) -> String {
        guard let sent else { return String(localized: "Approved. Your messages can be read on this \(AccountAPI.deviceLabel) now.") }
        guard let unopenable else {
            return sent > 0 ? String(localized: "Approved. \(count(sent)) can be read on this \(AccountAPI.deviceLabel) now.")
                : String(localized: "Your other device approved this \(AccountAPI.deviceLabel) but didn't send any messages. It may not be able to read your older messages either.")
        }
        return result(.received, AccountAPI.HistoryProgress(granted: sent, unopenable: unopenable, walked: 1))
    }

    static func backedUp(_ done: AccountAPI.HistoryProgress) -> String {
        (done.granted > 0 ? String(localized: "\(count(done.granted)) backed up.") + " " : "")
            + (done.unopenable > 0 ? String(localized: "\(olderCount(done.unopenable)) couldn't be, because this \(AccountAPI.deviceLabel) can't read them. Turn backup on from a device that can to include them.") + " " : "")
            + String(localized: "New messages are backed up as they arrive.") + " "
    }

    static func triesText(_ left: Int, state: AccountAPI.RecoveryState?) -> String {
        if state?.otherCopies == true {
            return String(localized: "\(left) tries left before the PIN stops working. Your passkey or iCloud Keychain copy would still open the backup.")
        }
        return String(localized: "\(left) tries left before the backup is deleted.")
    }

    private func wrongPin(_ refusal: MessageRefusal, back: Step) {
        pin = ""
        oldPin = ""
        state?.attemptsLeft = refusal.attemptsLeft
        error = String(localized: "That's not your Backup PIN.") + (refusal.attemptsLeft.map { " " + Self.triesText($0, state: state) } ?? "")
        step = back
    }

    /// Too many wrong PINs: only the PIN stops working when a passkey or iCloud Keychain still opens the backup, else it's gone.
    func locked(_ refusal: MessageRefusal, app: AppModel, gone: String) async {
        pin = ""
        oldPin = ""
        await load(app: app)
        if refusal.kept {
            error = refusal.localizedDescription
            step = .menu
        } else {
            step = .finished(gone)
        }
    }

    /// Advanced: a new PIN for the same backup (or the first one, when it has only passkeys). The current PIN first when it still works, else a passkey, else a new backup.
    func changePin() {
        oldPin = ""
        keepWithPasskey = false
        if state?.pin == true { step = .currentPin }
        else if canRestoreWithPasskey { keepWithPasskey = true; step = .newPin(changing: true) }
        else { step = .newPin(changing: state?.set == true) }
    }

    /// Newest first, as a share of every message walked (a site from before says only how many were sealed).
    static func progress(_ verb: String, walked: Int, total: Int) -> String {
        total > 0 ? String(localized: "\(verb) \(min(100, walked * 100 / total))% of \(count(total)), newest first…") : String(localized: "\(verb) \(count(walked))…")
    }

    /// Dropped connections in a row a run waits out, about half a minute: a step that failed is walked again from the same place.
    static let patience = 5

    private func run(_ verb: String, app: AppModel) async -> AccountAPI.HistoryProgress? {
        step = .working(String(localized: "Starting…"))
        var dropped = 0
        while !Task.isCancelled {
            do {
                let progress = try await app.account.historyStep()
                dropped = 0
                step = .working(Self.progress(verb, walked: progress.total > 0 ? progress.walked : progress.granted, total: progress.total))
                if progress.done { return progress }
            } catch AccountError.rateLimited {
                try? await Task.sleep(for: .seconds(20))
            } catch let refusal as MessageRefusal where refusal.reason == "rate_limited" {
                try? await Task.sleep(for: .seconds(20))
            } catch AccountError.network where dropped < Self.patience && !Task.isCancelled {
                dropped += 1
                step = .working(String(localized: "Waiting for a connection…"))
                try? await Task.sleep(for: .seconds(2 * dropped))
            } catch is CancellationError {
                if !Task.isCancelled, case .working = step { step = .menu }
                return nil
            } catch {
                guard !Task.isCancelled else { return nil }
                app.account.cancelHistory()
                self.error = error.localizedDescription
                step = .menu
                await refresh(app: app)
                return nil
            }
        }
        return nil
    }

    /// The backup's state, for the menu: a run that stopped part way leaves it unfinished.
    private func refresh(app: AppModel) async {
        if let now = try? await app.account.recoveryState() { state = now }
    }

    func finishBackup(app: AppModel) async {
        step = .working(String(localized: "Starting…"))
        do {
            try await app.account.finishBackup()
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            step = .menu
            await refresh(app: app)
            return
        }
        guard let done = await run(String(localized: "Backed up"), app: app) else { return }
        await load(app: app)
        step = .finished(Self.backedUp(done))
    }

    func turnOff(app: AppModel) async {
        do {
            try await app.account.recoveryOff()
            await load(app: app)
            step = .finished(String(localized: "Message Backup is off."))
        } catch { self.error = error.localizedDescription }
    }

    func turnPinOff(app: AppModel) async {
        do {
            try await app.account.recoveryPinOff()
            await load(app: app)
            step = .finished(String(localized: "Your Backup PIN is off. Your passkey restores your messages."))
        } catch { self.error = error.localizedDescription }
    }

    /// PRF on a passkey needs iOS 18.
    static var passkeysAvailable: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    var canRestoreWithPasskey: Bool {
        Self.passkeysAvailable && state?.set == true && state?.passkeys.isEmpty == false
    }

    /// A backup with only a PIN, and a passkey on the account that could take its place.
    var canUsePasskeyInstead: Bool {
        guard let state, Self.passkeysAvailable else { return false }
        return state.set && state.pin && state.passkeys.isEmpty && !state.accountPasskeys.isEmpty
    }

    private static func passkeyError(_ error: Error, usedPin: Bool = false) -> String? {
        if #available(iOS 18.0, *), let failure = error as? PasskeyPRF.Failure {
            switch failure {
            case .cancelled: return nil
            case .noPRF: return String(localized: "That passkey can't lock or unlock Message Backup. Try one saved in iCloud Keychain or a password manager like 1Password.")
            case .failed: return String(localized: "The passkey didn't work. Try again.")
            }
        }
        if let refusal = error as? MessageRefusal {
            switch refusal.reason {
            case "not_passkey": return String(localized: "That passkey isn't on your account. Add it in Settings under Passkeys first.")
            case "not_found" where usedPin: return String(localized: "Your backup changed on another device. Open Encrypted Messages again and try again.")
            case "wrong_key", "not_found": return String(localized: "That passkey doesn't match. Try another, or use your Backup PIN.")
            default: break
            }
        }
        return error.localizedDescription
    }

    /// Turn On with a synced passkey: no PIN. One kept on this device only couldn't restore on a new one, so a PIN instead.
    func backupWithPasskey(app: AppModel) async {
        guard #available(iOS 18.0, *) else { return }
        step = .working(String(localized: "Locking the backup with your passkey…"))
        do {
            try await app.account.setUpPasskeyRecovery()
        } catch let refusal as MessageRefusal where refusal.reason == "not_synced" {
            guard !Task.isCancelled else { return }
            error = (refusal.errorDescription ?? "") + " " + String(localized: "Choose a PIN instead.")
            step = .newPin(changing: false)
            return
        } catch {
            guard !Task.isCancelled else { return }
            self.error = Self.passkeyError(error)
            step = .turnOn
            return
        }
        guard let done = await run(String(localized: "Backed up"), app: app) else { return }
        await load(app: app)
        step = .finished(Self.backedUp(done) + String(localized: "Your passkey restores them on a new phone or computer."))
    }

    /// Add a passkey: after the PIN when it works, else after one of the backup's passkeys.
    func startAddPasskey(app: AppModel) {
        if state?.pin == true { step = .passkeyPin }
        else if canRestoreWithPasskey { perform { await self.addPasskey(app: app) } }
        else { error = String(localized: "Your PIN is locked after too many wrong tries. Set a new one first.") }
    }

    /// A synced passkey turns the PIN off; one kept on a single device leaves it on.
    func addPasskey(app: AppModel) async {
        guard #available(iOS 18.0, *) else { return }
        let withPin = state?.pin == true
        var typed: String?
        if withPin {
            guard let entered = MessageCrypto.pin(self.pin) else { error = String(localized: "Your Backup PIN is \(MessageCrypto.pinMin) or more digits."); return }
            typed = entered
        }
        step = .working(withPin ? String(localized: "Checking your PIN, then choose a passkey…") : String(localized: "Use your passkey, then choose the one to add…"))
        let added: (synced: Bool, pinOff: Bool)
        do {
            added = try await app.account.addBackupPasskey(pin: typed)
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_pin" {
            guard !Task.isCancelled else { return }
            wrongPin(refusal, back: .passkeyPin)
            return
        } catch let refusal as MessageRefusal where refusal.reason == "locked" {
            guard !Task.isCancelled else { return }
            await locked(refusal, app: app, gone: String(localized: "That was the last try, so the backup is gone. You can turn on Message Backup again."))
            return
        } catch {
            pin = ""
            guard !Task.isCancelled else { return }
            self.error = Self.passkeyError(error, usedPin: withPin)
            step = .menu
            return
        }
        pin = ""
        guard !Task.isCancelled else { return }
        await load(app: app)
        step = .finished(added.pinOff ? String(localized: "Your passkey restores your messages now, so your Backup PIN is turned off.")
            : !added.synced && withPin ? String(localized: "That passkey can restore your messages on this \(AccountAPI.deviceLabel). Your Backup PIN stays on, since this passkey doesn't sync to your other devices.")
            : String(localized: "That passkey can restore your messages now."))
    }

    func removePasskey(_ passkey: AccountAPI.BackupPasskey, app: AppModel) async {
        do {
            try await app.account.removeBackupPasskey(passkey.credential)
            await load(app: app)
            step = .finished(String(localized: "That passkey no longer restores your messages. It still signs you in."))
        } catch { self.error = error.localizedDescription }
    }

    func restoreWithPasskey(app: AppModel) async {
        guard #available(iOS 18.0, *) else { return }
        step = .working(String(localized: "Opening your backup with your passkey…"))
        do {
            try await app.account.openPasskeyRecovery()
        } catch {
            guard !Task.isCancelled else { return }
            self.error = Self.passkeyError(error)
            step = .restorePasskey
            return
        }
        guard let done = await run(String(localized: "Unlocked"), app: app) else { return }
        received(app: app)
        step = .finished(Self.result(.restored, done))
    }

    /// Save to iCloud Keychain: after the PIN when it works, else after one of the backup's passkeys.
    func startCloudOn(app: AppModel) {
        if state?.pin == true { step = .cloudPin }
        else if canRestoreWithPasskey { perform { await self.cloudOn(app: app) } }
    }

    func cloudOn(app: AppModel) async {
        var typed: String?
        if state?.pin == true {
            guard let entered = MessageCrypto.pin(self.pin) else { error = String(localized: "Your Backup PIN is \(MessageCrypto.pinMin) or more digits."); return }
            typed = entered
        }
        step = .working(String(localized: "Saving to iCloud Keychain…"))
        do {
            try await app.account.cloudBackupOn(pin: typed)
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_pin" {
            guard !Task.isCancelled else { return }
            wrongPin(refusal, back: .cloudPin)
            return
        } catch let refusal as MessageRefusal where refusal.reason == "locked" {
            guard !Task.isCancelled else { return }
            await locked(refusal, app: app, gone: String(localized: "That was the last try, so the backup is gone. You can turn on Message Backup again."))
            return
        } catch {
            guard !Task.isCancelled else { return }
            self.error = Self.passkeyError(error, usedPin: typed != nil)
            step = typed == nil ? .menu : .cloudPin
            return
        }
        pin = ""
        guard !Task.isCancelled else { return }
        await load(app: app)
        step = .finished(String(localized: "Your Message Backup is saved to iCloud Keychain. Your iPhone, iPad and Mac on the same Apple ID can restore it without a passkey or PIN, if iCloud Keychain is turned on there (Settings, your name, iCloud, Passwords and Keychain)."))
    }

    func cloudOff(app: AppModel) async {
        do {
            try await app.account.cloudBackupOff()
            await load(app: app)
            step = .finished(String(localized: "Your Message Backup is no longer saved to iCloud Keychain.") + " " + (state?.restoresText ?? ""))
        } catch { self.error = error.localizedDescription }
    }

    func restoreFromCloud(app: AppModel) async {
        step = .working(String(localized: "Opening your backup from iCloud Keychain…"))
        do {
            try await app.account.openCloudRecovery()
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_key" || refusal.reason == "not_found" {
            guard !Task.isCancelled else { return }
            cloudReady = false
            error = String(localized: "The copy in iCloud Keychain is out of date.")
            restoreMessages(app: app)
            return
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            step = .menu
            return
        }
        guard let done = await run(String(localized: "Unlocked"), app: app) else { return }
        received(app: app)
        step = .finished(Self.result(.restored, done))
    }

    func setUp(app: AppModel) async {
        guard let typed = MessageCrypto.pin(pin), typed.count >= MessageCrypto.newPinMin else { error = String(localized: "Use \(MessageCrypto.newPinMin) or more digits."); return }
        guard MessageCrypto.pin(pinAgain) == typed else { error = String(localized: "The PINs don't match."); return }
        if keeping { await changePin(to: typed, app: app); return }
        step = .working(String(localized: "Locking the backup with your PIN…"))
        let cloudSaved: Bool
        do {
            cloudSaved = try await app.account.setUpRecovery(pin: typed, iCloud: saveToICloud)
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            step = .menu
            return
        }
        pin = ""
        pinAgain = ""
        guard let done = await run(String(localized: "Backed up"), app: app) else { return }
        await load(app: app)
        step = .finished(Self.backedUp(done)
            + (state?.cloud == true ? String(localized: "It's also saved to iCloud Keychain.") + " " : cloudSaved ? "" : String(localized: "iCloud Keychain couldn't be saved to, so only your PIN locks it.") + " ")
            + String(localized: "Keep your PIN somewhere safe: we can't reset it."))
    }

    func changePin(to typed: String, app: AppModel) async {
        step = .working(keepWithPasskey ? String(localized: "Opening your backup with your passkey…") : String(localized: "Checking your current PIN…"))
        let old = oldPin
        let wasOff = state?.pinOff == true
        let cloudSaved: Bool
        do {
            if keepWithPasskey {
                guard #available(iOS 18.0, *) else { return }
                cloudSaved = try await app.account.changeRecoveryPinWithPasskey(new: typed, iCloud: saveToICloud)
            } else {
                cloudSaved = try await app.account.changeRecoveryPin(old: old, new: typed, iCloud: saveToICloud)
            }
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_pin" {
            guard !Task.isCancelled else { return }
            pinAgain = ""
            wrongPin(refusal, back: .currentPin)
            return
        } catch let refusal as MessageRefusal where refusal.reason == "locked" {
            guard !Task.isCancelled else { return }
            pinAgain = ""
            await locked(refusal, app: app, gone: String(localized: "That was the last try, so the backup is gone. You can turn on Message Backup again."))
            return
        } catch {
            guard !Task.isCancelled else { return }
            self.error = Self.passkeyError(error, usedPin: !keepWithPasskey)
            step = .menu
            return
        }
        pin = ""
        pinAgain = ""
        oldPin = ""
        keepWithPasskey = false
        guard !Task.isCancelled else { return }
        await load(app: app)
        let changed = wasOff ? String(localized: "Your Backup PIN is on. Your backup and its passkeys are unchanged.")
            : String(localized: "Backup PIN changed. Your backup and its passkeys are unchanged.")
        let cloud = state?.cloud == true ? String(localized: "It's still saved to iCloud Keychain.")
            : cloudSaved ? "" : String(localized: "iCloud Keychain couldn't be saved to, so only your PIN locks it.")
        step = .finished([changed, cloud, String(localized: "Keep your PIN somewhere safe: we can't reset it.")].filter { !$0.isEmpty }.joined(separator: " "))
    }

    func restore(app: AppModel) async {
        guard let typed = MessageCrypto.pin(pin) else { error = String(localized: "Your Backup PIN is \(MessageCrypto.pinMin) or more digits."); return }
        step = .working(String(localized: "Checking your PIN…"))
        do {
            try await app.account.openRecovery(pin: typed)
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_pin" {
            guard !Task.isCancelled else { return }
            wrongPin(refusal, back: .enterPin)
            return
        } catch let refusal as MessageRefusal where refusal.reason == "locked" {
            guard !Task.isCancelled else { return }
            await locked(refusal, app: app, gone: String(localized: "That was the last try, so the backup is gone. Another device of yours can still approve this one, and you can turn on Message Backup again."))
            if refusal.kept { restoreMessages(app: app) }
            return
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            step = .enterPin
            return
        }
        pin = ""
        guard let done = await run(String(localized: "Unlocked"), app: app) else { return }
        received(app: app)
        step = .finished(Self.result(.restored, done))
    }

    /// Waits for another device to approve this one. Once it starts sending, newest first, Start Reading lets the player in while the rest arrives: what can be read is fetched again as more comes, until it's done.
    func askForHistory(app: AppModel) {
        job?.cancel()
        receiving = nil
        readingNow = false
        step = .working(String(localized: "Getting a code…"))
        job = Task {
            do {
                let asked = try await app.account.pairRequest()
                let ask = app.account.pairAsked
                guard !Task.isCancelled else { return }
                step = .showCode(asked.code)
                var until = Date().addingTimeInterval(TimeInterval(asked.seconds))
                var seen = -1
                while !Task.isCancelled, Date() < until {
                    try await Task.sleep(for: .seconds(readingNow ? 5 : 3))
                    guard app.account.pairAsked == ask else { return }
                    guard let now = try? await app.account.pairState() else { continue }
                    guard !Task.isCancelled, app.account.pairAsked == ask else { return }
                    if now.state == "sending" {
                        until = Date().addingTimeInterval(TimeInterval(asked.seconds))
                        receiving = Self.progress(String(localized: "Received"), walked: now.done, total: now.total)
                        if readingNow, now.done != seen { received(app: app) }
                        seen = now.done
                        continue
                    }
                    if now.state == "done" {
                        await app.account.pairCancel()
                        received(app: app)
                        receiving = nil
                        if !readingNow { step = .finished(Self.received(sent: now.sent, unopenable: now.unopenable)) }
                        return
                    }
                    if now.state != "waiting" { break }
                }
                guard !Task.isCancelled, app.account.pairAsked == ask else { return }
                await app.account.pairCancel()
                receiving = nil
                let words = readingNow ? String(localized: "Your other device stopped sending messages. Restore again to get the rest.") : String(localized: "That code expired. Try again.")
                if isClosed { app.messagesNote = words } else { error = words }
                if !readingNow { step = .menu }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                step = .menu
            }
        }
    }

    /// From the code screen, for another way: stops waiting for another device.
    func stopAsking(app: AppModel) {
        job?.cancel()
        job = nil
        receiving = nil
        Task { await app.account.pairCancel() }
        reset()
    }

    /// While the rest keeps arriving.
    func startReading(app: AppModel) {
        readingNow = true
        received(app: app)
        step = .finished(String(localized: "Your newest messages can be read now. The rest keep arriving while Messages is open."))
    }

    func find(app: AppModel) async {
        guard !isFinding else { return }
        isFinding = true
        defer { isFinding = false }
        do {
            let ask = try await app.account.pairFind(code: code)
            // Not once cancelled or closed.
            if case .enterCode = step { found = ask }
        } catch is CancellationError {
        } catch {
            if case .enterCode = step { self.error = error.localizedDescription }
        }
    }

    func send(to ask: AccountAPI.PairAsk, app: AppModel) async {
        do {
            try await app.account.pairStart(ask)
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
            return
        }
        code = ""
        guard let done = await run(String(localized: "Sent"), app: app) else { return }
        step = .finished(Self.result(.sent(ask.label.isEmpty ? String(localized: "your new device") : ask.label), done))
        offerBackup = state?.available == true && state?.set == false && BackupAsk.mayAsk(linked: true)
    }

    /// What it kept sealed goes and everything is fetched again.
    private func received(app: AppModel) {
        app.account.historyReceived()
        MessageCache.forgetAccount()
        needsReload = true
        app.messagesArrived += 1
    }
}
