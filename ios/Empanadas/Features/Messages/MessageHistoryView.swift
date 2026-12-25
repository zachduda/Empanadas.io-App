import SwiftUI

// Message Settings > Encrypted Messages: whether the backup is on and how it restores, and this device; the rest (the PIN, passkeys, iCloud Keychain, devices) under Advanced. A device that can open a message seals its key again for another of theirs (AccountAPI.historyStep): one it approves with the code the other shows, or the backup key unlocked with the Backup PIN or the iCloud Keychain secret.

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
        app.account.cancelHistory()
        reset()
        Task { await refresh(app: app) }
    }

    /// The sheet went away: a code nobody has used is taken back, and what is already arriving keeps arriving.
    func closed(app: AppModel) {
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

    static func count(_ n: Int) -> String { n == 1 ? String(localized: "1 message") : String(localized: "\(n.formatted()) messages") }

    enum Result { case restored, sent(String), copy(String), received }

    /// What a grant run did, and why when nothing went. unopenable: messages the granting key couldn't open itself.
    static func result(_ kind: Result, _ done: AccountAPI.HistoryProgress) -> String {
        let n = done.granted, missing = done.unopenable
        let older = missing == 1 ? String(localized: "1 older message") : String(localized: "\(missing.formatted()) older messages")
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
            + (done.unopenable > 0 ? String(localized: "\(count(done.unopenable)) older ones couldn't be, because this \(AccountAPI.deviceLabel) can't read them. Turn backup on from a device that can to include them.") + " " : "")
            + String(localized: "New messages are backed up as they arrive.") + " "
    }

    static func triesText(_ left: Int, state: AccountAPI.RecoveryState?) -> String {
        if state?.otherCopies == true {
            return left == 1 ? String(localized: "1 try left before the PIN stops working. Your passkey or iCloud Keychain copy would still open the backup.")
                : String(localized: "\(left) tries left before the PIN stops working. Your passkey or iCloud Keychain copy would still open the backup.")
        }
        return left == 1 ? String(localized: "1 try left before the backup is deleted.") : String(localized: "\(left) tries left before the backup is deleted.")
    }

    private func wrongPin(_ refusal: MessageRefusal, back: Step) {
        pin = ""
        oldPin = ""
        state?.attemptsLeft = refusal.attemptsLeft
        error = String(localized: "That's not your Backup PIN.") + (refusal.attemptsLeft.map { " " + Self.triesText($0, state: state) } ?? "")
        step = back
    }

    /// Too many wrong PINs: only the PIN stops working when a passkey or iCloud Keychain still opens the backup, else it's gone.
    private func locked(_ refusal: MessageRefusal, app: AppModel, gone: String) async {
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

    private static func passkeyError(_ error: Error) -> String? {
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
            self.error = Self.passkeyError(error)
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
            self.error = Self.passkeyError(error)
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

    private func changePin(to typed: String, app: AppModel) async {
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
            self.error = Self.passkeyError(error)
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
                error = readingNow ? String(localized: "Your other device stopped sending messages. Restore again to get the rest.") : String(localized: "That code expired. Try again.")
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
    }
}

struct MessageHistoryView: View {
    enum Page: Hashable { case advanced }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var history = MessageHistoryModel()
    @State private var path: [Page] = []
    @State private var encrypt: Bool?
    @State private var confirmingOff = false
    @State private var confirmingPinOff = false
    @State private var confirmingCloudOff = false
    @State private var removingPasskey: AccountAPI.BackupPasskey?
    @State private var removing: AccountAPI.MessageDevice?
    @State private var scanning = false
    private let start: MessageHistoryModel.Start
    /// The friend whose conversation this was opened from, who can be asked for their copy when no other device or backup can restore it.
    private let friend: String?
    private let onAskFriend: (() -> Void)?
    private let onReceived: () -> Void

    init(start: MessageHistoryModel.Start = .menu, friend: String? = nil, onAskFriend: (() -> Void)? = nil, onReceived: @escaping () -> Void = {}) {
        self.start = start
        self.friend = friend
        self.onAskFriend = onAskFriend
        self.onReceived = onReceived
    }

    // In parts: as one expression it is more than the compiler will type-check.
    var body: some View {
        deviceDialogs
    }

    private var pages: some View {
        NavigationStack(path: $path) {
            Form { content(main: true) }
                .navigationTitle("Encrypted Messages")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(history.step == .menu || isFinished ? String(localized: "Done") : String(localized: "Cancel")) {
                            if isFinished { finish() } else if history.step == .menu { dismiss() } else { history.cancel(app: app) }
                        }
                    }
                }
                .navigationDestination(for: Page.self) { _ in
                    Form { content(main: false) }
                        .navigationTitle("Advanced")
                        .navigationBarTitleDisplayMode(.inline)
                        .navigationBarBackButtonHidden(history.step != .menu)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                if isFinished {
                                    Button("Done") { finish() }
                                } else if history.step != .menu {
                                    Button("Cancel") { history.cancel(app: app) }
                                }
                            }
                        }
                }
                .task {
                    encrypt = MessageSettings.known.encrypt
                    await history.open(start, app: app)
                }
        }
    }

    private var sheet: some View {
        pages
            .closesOnNavigation($scanning)
            .sheet(isPresented: $scanning) {
                PairScannerSheet { code in
                    history.code = MessageCrypto.formatPairCode(code)
                    Task { await history.find(app: app) }
                }
            }
            .interactiveDismissDisabled(isWorking)
            .onChange(of: isWorking, initial: true) { _, working in app.sheetIsBusy = working }
            .onChange(of: staysAwake, initial: true) { _, awake in
                UIApplication.shared.isIdleTimerDisabled = awake || app.activeGame != nil
            }
            .onChange(of: app.isOnline) { _, online in
                if online, history.loadFailed { Task { await history.open(start, app: app) } }
            }
            .onDisappear {
                app.sheetIsBusy = false
                UIApplication.shared.isIdleTimerDisabled = app.activeGame != nil
                history.closed(app: app)
                // Swiped away rather than Done.
                if history.needsReload {
                    history.needsReload = false
                    onReceived()
                }
            }
            .alert("Couldn't Do That", isPresented: Binding(get: { history.error != nil }, set: { if !$0 { history.error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(history.error ?? "")
            }
    }

    private var removingPasskeyName: String {
        guard let removingPasskey else { return "" }
        return removingPasskey.name.isEmpty ? String(localized: "This Passkey") : removingPasskey.name
    }

    private var backupDialogs: some View {
        sheet
            .confirmationDialog("Turn Off Message Backup?", isPresented: $confirmingOff, titleVisibility: .visible) {
                Button("Turn Off", role: .destructive) { Task { await history.turnOff(app: app) } }
            } message: {
                Text("The backup is deleted, with its passkeys and iCloud Keychain copy. A new device will only be able to restore your messages from a device you still have.")
            }
            .confirmationDialog("Turn Off Your Backup PIN?", isPresented: $confirmingPinOff, titleVisibility: .visible) {
                Button("Turn Off", role: .destructive) { Task { await history.turnPinOff(app: app) } }
            } message: {
                Text("Your passkey will be the only way to restore your messages on a new device. You can turn the PIN on again here.")
            }
            .confirmationDialog("Stop Using \(removingPasskeyName)?",
                                isPresented: Binding(get: { removingPasskey != nil }, set: { if !$0 { removingPasskey = nil } }),
                                titleVisibility: .visible, presenting: removingPasskey) { passkey in
                Button("Stop Using", role: .destructive) { Task { await history.removePasskey(passkey, app: app) } }
            } message: { _ in
                Text("It won't restore your messages any more. It still signs you in.")
            }
            .confirmationDialog("Remove From iCloud Keychain?", isPresented: $confirmingCloudOff, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { Task { await history.cloudOff(app: app) } }
            } message: {
                Text("Your Apple devices will need your passkey or Backup PIN to restore your messages. The backup itself stays on.")
            }
    }

    private var removingName: String {
        guard let removing else { return "" }
        return removing.label.isEmpty ? String(localized: "This Device") : removing.label
    }

    private var foundName: String {
        guard let found = history.found, !found.label.isEmpty else { return String(localized: "This Device") }
        return found.label
    }

    private var deviceDialogs: some View {
        backupDialogs
            .confirmationDialog("Remove \(removingName)?",
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible, presenting: removing) { device in
                Button("Remove", role: .destructive) { Task { await history.remove(device, app: app) } }
            } message: { _ in
                Text("It's signed out and stops getting your encrypted messages. If you didn't add it, change your password too: someone may have it.")
            }
            .confirmationDialog("Approve \(foundName)?",
                                isPresented: Binding(get: { history.found != nil }, set: { if !$0 { history.found = nil } }),
                                titleVisibility: .visible, presenting: history.found) { ask in
                Button("Approve") { history.perform { await history.send(to: ask, app: app) } }
            } message: { _ in
                Text("It will be able to read every encrypted message this \(AccountAPI.deviceLabel) can. Only approve a device that's yours.")
            }
    }

    private var isWorking: Bool {
        if case .working = history.step { return true }
        return false
    }

    private var isFinished: Bool {
        if case .finished = history.step { return true }
        return false
    }

    /// A locked phone would stop what is being sent or received.
    private var staysAwake: Bool {
        if case .showCode = history.step { return true }
        return isWorking
    }

    private func finish() {
        if history.offerBackup { BackupAsk.declined() }
        history.needsReload = false
        history.reset()
        onReceived()
    }

    /// main: the first page; else Advanced. A step other than the menu shows on the page it started from.
    @ViewBuilder private func content(main: Bool) -> some View {
        switch history.step {
        case .menu: if main { menu } else { advanced }
        case .turnOn: turnOn
        case .newPin(let changing): newPin(changing)
        case .currentPin: currentPin
        case .enterPin: enterPin
        case .restorePasskey: restorePasskey
        case .cloudPin: cloudPin
        case .passkeyPin: passkeyPin
        case .showCode(let code): showCode(code)
        case .enterCode: enterCode
        case .working(let text):
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(text)
                }
            }
        case .finished(let text):
            Section { Text(text) }
            if history.offerBackup {
                Section {
                    Button("Turn On Message Backup") {
                        history.offerBackup = false
                        history.turnOn()
                    }
                    Button("Not Now") {
                        history.offerBackup = false
                        BackupAsk.declined()
                    }
                } header: {
                    Text("Skip This Step Next Time?")
                } footer: {
                    Text("Turn on Message Backup, and your next phone or computer can restore your encrypted messages on its own, without another device.")
                }
            }
            Section {
                Button("Done") { finish() }
            }
        }
    }

    @ViewBuilder private var menu: some View {
        let state = history.state
        if let state, state.available {
            let lost = state.set && state.restoresText.isEmpty
            let unfinished = state.unfinished && !lost
            let note: String = unfinished ? String(localized: "It stopped before all your earlier messages were backed up.") : !state.set ? String(localized: "Turn it on to keep your messages if you get a new phone or computer.")
                : lost ? String(localized: "Its passkey was removed from your account. Turn it on again to make a new backup.")
                : state.restoresText + (history.canUsePasskeyInstead ? " " + String(localized: "A passkey is easier and safer.") : "")
            Section {
                LabeledContent("Message Backup", value: !state.set ? String(localized: "Off") : lost ? String(localized: "Can't Be Opened") : unfinished ? String(localized: "Not Finished") : String(localized: "On"))
                if !state.set {
                    Button("Turn On Message Backup") { history.turnOn() }
                } else if lost {
                    Button("Turn On Again") { history.turnOn() }
                } else if unfinished {
                    Button("Finish Backup") { history.perform { await history.finishBackup(app: app) } }
                } else if history.canUsePasskeyInstead {
                    Button("Use a Passkey Instead") { history.startAddPasskey(app: app) }
                }
            } footer: {
                Text(note)
            }
        } else if state != nil {
            Section { Text("Message Backup isn't available right now.").foregroundStyle(.secondary) }
        } else if history.loadFailed {
            Section {
                Text(app.isOnline ? String(localized: "Message Backup couldn't be checked.") : String(localized: "You're offline. Message Backup can be checked once you're back online."))
                    .foregroundStyle(.secondary)
                if app.isOnline {
                    Button("Try Again") { Task { await history.open(start, app: app) } }
                }
            }
        } else {
            Section { ProgressView() }
        }
        Section {
            Button("Restore Messages") { history.restoreMessages(app: app) }
                .disabled(state == nil)
        } header: {
            Text("This \(AccountAPI.deviceLabel)")
        } footer: {
            Text("New here? Bring over your earlier messages.")
        }
        Section {
            NavigationLink("Advanced", value: Page.advanced)
        }
    }

    /// What few people need: encrypting new conversations, the backup's PIN, passkeys and iCloud Keychain copy, and devices.
    @ViewBuilder private var advanced: some View {
        if let encrypt {
            Section {
                Toggle("Encrypt New Conversations", isOn: Binding(get: { encrypt }, set: { on in Task { await setEncrypt(on) } }))
            } header: {
                Text("Encryption")
            } footer: {
                Text("Off, new conversations aren't encrypted unless you or your friend turn it on in the conversation's menu.")
            }
        }
        if let state = history.state, state.available, state.set {
            Section {
                if state.pinOff {
                    LabeledContent("Backup PIN", value: String(localized: "Off"))
                    Button("Turn On Backup PIN") { history.changePin() }
                } else if !state.pin {
                    LabeledContent("Backup PIN", value: String(localized: "Locked"))
                    Button("Set a New PIN") { history.changePin() }
                } else {
                    LabeledContent("Backup PIN", value: String(localized: "On"))
                    Button("Change Backup PIN") { history.changePin() }
                    if !state.passkeys.isEmpty {
                        Button("Turn Off Backup PIN", role: .destructive) { confirmingPinOff = true }
                    }
                }
            } header: {
                Text("Message Backup")
            } footer: {
                if state.pinOff {
                    Text("Your passkey restores your messages instead.")
                } else if !state.pin {
                    Text("Too many wrong tries locked your PIN.")
                }
            }
            Section {
                ForEach(state.passkeys) { passkey in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(passkey.name.isEmpty ? String(localized: "Passkey") : passkey.name)
                            Text(passkey.created.map { String(localized: "Added \($0.formatted(date: .abbreviated, time: .omitted))") } ?? String(localized: "Passkey"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove", role: .destructive) { removingPasskey = passkey }
                            .buttonStyle(.borderless)
                    }
                    .accessibilityElement(children: .combine)
                }
                if MessageHistoryModel.passkeysAvailable && !state.accountPasskeys.isEmpty {
                    Button(state.passkeys.isEmpty ? String(localized: "Add a Passkey") : String(localized: "Add Another Passkey")) { history.startAddPasskey(app: app) }
                }
            } header: {
                Text("Passkeys")
            } footer: {
                Text(state.accountPasskeys.isEmpty && MessageHistoryModel.passkeysAvailable
                     ? String(localized: "To restore with a passkey instead of a PIN, first add one in Settings under Passkeys.")
                     : String(localized: "Restore with a passkey instead of a PIN."))
            }
            Section {
                LabeledContent("iCloud Keychain", value: state.cloud ? (history.cloudReady ? String(localized: "Saved") : String(localized: "Saved, Not on This \(AccountAPI.deviceLabel)")) : String(localized: "Not Saved"))
                if state.cloud {
                    Button("Remove From iCloud Keychain", role: .destructive) { confirmingCloudOff = true }
                } else if state.pin || history.canRestoreWithPasskey {
                    Button("Save to iCloud Keychain") { history.startCloudOn(app: app) }
                }
            } footer: {
                Text(MessageHistoryView.cloudNote)
            }
            Section {
                Button("Turn Off Message Backup", role: .destructive) { confirmingOff = true }
            } footer: {
                Text("Deletes the backup. A new device can still restore from one you have.")
            }
        }
        Section {
            ForEach(history.devices ?? []) { device in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.label.isEmpty ? String(localized: "Device") : device.label)
                        Text(device.current ? String(localized: "This \(AccountAPI.deviceLabel)") : device.seen.map { String(localized: "Last used \($0.formatted(date: .abbreviated, time: .omitted))") } ?? "")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !device.current {
                        Button("Remove", role: .destructive) { removing = device }
                            .buttonStyle(.borderless)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Button("Approve a Device") { history.step = .enterCode }
        } header: {
            Text("Your Devices")
        } footer: {
            Text("When a new device of yours shows a code, approve it here.")
        }
    }

    private func setEncrypt(_ on: Bool) async {
        let was = encrypt
        encrypt = on
        do {
            let fresh = try await app.account.messageSettings(encrypt: on)
            MessageSettings.known = fresh
            encrypt = fresh.encrypt
            Haptics.play("light")
        } catch {
            encrypt = was
            history.error = error.localizedDescription
        }
    }

    @ViewBuilder private var turnOn: some View {
        Section {
            Button("Use Passkey") { history.perform { await history.backupWithPasskey(app: app) } }
            Button("Use a PIN Instead") { history.step = .newPin(changing: false) }
        } header: {
            Text("Back Up Your Messages")
        } footer: {
            Text("Use your passkey, and a new phone or computer can restore your encrypted messages with it. There's nothing else to remember.")
        }
    }

    @ViewBuilder private func newPin(_ changing: Bool) -> some View {
        @Bindable var history = history
        let turningOn = history.state?.pinOff == true && history.keeping
        Section {
            SecureField("New Backup PIN (\(MessageCrypto.newPinMin) or more digits)", text: $history.pin)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
            SecureField("Confirm PIN", text: $history.pinAgain)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
        } header: {
            Text(turningOn ? String(localized: "Turn On Backup PIN") : history.keeping ? String(localized: "New Backup PIN") : String(localized: "Set a Backup PIN"))
        } footer: {
            if history.keeping {
                Text((history.keepWithPasskey ? String(localized: "You'll use your backup's passkey next.") + " " : "") + String(localized: "Your backup and its passkeys stay as they are. Keep your PIN somewhere safe: we can't reset it."))
            } else if changing {
                Text(String(localized: "This makes a new backup from the messages this \(AccountAPI.deviceLabel) can read. Anything only your other devices could read isn't in it.")
                    + (history.state?.otherCopies == true ? " " + String(localized: "Passkeys you added stop restoring it and need to be added again.") : ""))
            } else {
                Text("You'll need it to restore your messages on a new device. We can't see it or reset it.")
            }
        }
        Section {
            Toggle("Also Save to iCloud Keychain", isOn: $history.saveToICloud)
        } footer: {
            Text(MessageHistoryView.cloudNote)
        }
        Section {
            Button(turningOn || !changing ? String(localized: "Turn On") : String(localized: "Change PIN")) { history.perform { await history.setUp(app: app) } }
                .disabled((MessageCrypto.pin(history.pin)?.count ?? 0) < MessageCrypto.newPinMin || history.pinAgain.isEmpty)
        }
    }

    @ViewBuilder private var currentPin: some View {
        @Bindable var history = history
        Section {
            SecureField("Current Backup PIN", text: $history.oldPin)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
        } header: {
            Text("Change Backup PIN")
        } footer: {
            if let left = history.state?.attemptsLeft, left < MessageHistoryModel.tries {
                Text(String(localized: "Enter your current Backup PIN.") + " " + MessageHistoryModel.triesText(left, state: history.state))
            } else {
                Text("Enter your current Backup PIN.")
            }
        }
        Section {
            Button("Next") { history.step = .newPin(changing: true) }
                .disabled(MessageCrypto.pin(history.oldPin) == nil)
            Button("I Forgot It") {
                history.oldPin = ""
                history.keepWithPasskey = history.canRestoreWithPasskey
                history.step = .newPin(changing: true)
            }
        }
    }

    @ViewBuilder private var enterPin: some View {
        @Bindable var history = history
        Section {
            SecureField("Backup PIN", text: $history.pin)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
        } header: {
            Text("Restore Your Messages")
        } footer: {
            if let left = history.state?.attemptsLeft, left < MessageHistoryModel.tries {
                Text(String(localized: "Enter your Backup PIN.") + " " + MessageHistoryModel.triesText(left, state: history.state))
            } else {
                Text("Enter your Backup PIN.")
            }
        }
        Section {
            Button("Restore") { history.perform { await history.restore(app: app) } }
                .disabled(MessageCrypto.pin(history.pin) == nil)
            Button("Use Another Device") { history.askForHistory(app: app) }
        }
    }

    @ViewBuilder private var restorePasskey: some View {
        Section {
            Button("Use Passkey") { history.perform { await history.restoreWithPasskey(app: app) } }
            Button("Use Another Device") { history.askForHistory(app: app) }
        } header: {
            Text("Restore Your Messages")
        } footer: {
            Text("Use your passkey to restore your encrypted messages on this \(AccountAPI.deviceLabel).")
        }
    }

    static let cloudNote = String(localized: "Your iPhone, iPad and Mac signed in to the same Apple ID can then restore your messages without a passkey or PIN, if iCloud Keychain is on. Anyone who shares this Apple ID could restore them too.")

    @ViewBuilder private var cloudPin: some View {
        @Bindable var history = history
        Section {
            SecureField("Backup PIN", text: $history.pin)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
        } header: {
            Text("Save to iCloud Keychain")
        } footer: {
            Text(String(localized: "Enter your Backup PIN to unlock the backup on this \(AccountAPI.deviceLabel) and save it.") + " " + MessageHistoryView.cloudNote)
        }
        Section {
            Button("Save to iCloud Keychain") { history.perform { await history.cloudOn(app: app) } }
                .disabled(MessageCrypto.pin(history.pin) == nil)
        }
    }

    @ViewBuilder private var passkeyPin: some View {
        @Bindable var history = history
        let first = history.state?.passkeys.isEmpty != false
        Section {
            SecureField("Backup PIN", text: $history.pin)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
        } header: {
            Text(first ? String(localized: "Use a Passkey Instead") : String(localized: "Add a Passkey"))
        } footer: {
            Text(first ? String(localized: "Enter your Backup PIN, then choose your passkey. After that your passkey restores your messages and your PIN is turned off.")
                 : String(localized: "Enter your Backup PIN first. A wrong PIN uses one of your tries. Anyone who can use the passkey, for example in a shared password manager, can restore your messages too."))
        }
        Section {
            Button("Next") { history.perform { await history.addPasskey(app: app) } }
                .disabled(MessageCrypto.pin(history.pin) == nil)
        }
    }

    @ViewBuilder private func showCode(_ code: String) -> some View {
        Section {
            if let link = MessageCrypto.pairLink(code) {
                PairQRCode(text: link)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
            Text(code)
                .font(.system(.largeTitle, design: .monospaced, weight: .bold))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .accessibilityLabel(code.map(String.init).joined(separator: " "))
            HStack(spacing: 12) {
                ProgressView()
                Text(history.receiving ?? String(localized: "Waiting for your other device…"))
            }
        } header: {
            Text("Restore Your Messages")
        } footer: {
            Text("Scan this with your phone, or open Messages on a device that can read your messages. It will ask you to approve this \(AccountAPI.deviceLabel). If it doesn't, open Message Settings there, then Security (Encrypted Messages on a computer), Advanced, and Approve a Device.")
        }
        if history.receiving != nil {
            Section {
                Button("Start Reading") { history.startReading(app: app) }
            } footer: {
                Text("You can read your newest messages now, and the rest keep arriving.")
            }
        } else if history.backupWay != nil || (friend != nil && onAskFriend != nil) {
            Section {
                if history.backupWay != nil {
                    Button("Use Message Backup Instead") { history.useBackup(app: app) }
                }
                if let friend, let onAskFriend {
                    Button("No Other Device? Ask \(friend) for Their Copy") {
                        history.stopAsking(app: app)
                        onAskFriend()
                    }
                }
            }
        }
    }

    @ViewBuilder private var enterCode: some View {
        @Bindable var history = history
        if PairScanner.hasCamera {
            Section {
                Button {
                    scanning = true
                } label: {
                    Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                }
            } footer: {
                Text("On your new device, open Messages and choose Restore Messages. Scan the QR code it shows, or type its code below.")
            }
        }
        Section {
            TextField("XXXXX-XXXXX", text: $history.code)
                .accessibilityLabel("Code")
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.body.monospaced())
        } footer: {
            if !PairScanner.hasCamera {
                Text("On your new device, open Messages and choose Restore Messages. Type the code it shows.")
            }
        }
        Section {
            Button { Task { await history.find(app: app) } } label: {
                HStack {
                    Text("Next")
                    if history.isFinding {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(history.isFinding || MessageCrypto.pairCode(history.code) == nil)
        }
    }
}
