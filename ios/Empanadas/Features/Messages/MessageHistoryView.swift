import SwiftUI

// Message Settings > Encrypted Messages: this device, the Message Backup and the player's devices. A device that can open a message seals its key again for another of theirs (AccountAPI.historyStep): one it approves with the code the other shows, or the backup key unlocked with the Backup PIN or the iCloud Keychain secret.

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
    /// From before asking again: true once asked.
    private static let askedKey = "messages.backupAsked"

    private static var declines: (times: Int, at: Date) {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: askedKey) {
            defaults.removeObject(forKey: askedKey)
            defaults.set(max(1, defaults.integer(forKey: declinesKey)), forKey: declinesKey)
            defaults.set(Date().timeIntervalSince1970, forKey: declinedAtKey)
        }
        return (defaults.integer(forKey: declinesKey), Date(timeIntervalSince1970: defaults.double(forKey: declinedAtKey)))
    }

    static func mayAsk(linked: Bool) -> Bool {
        let was = declines
        if was.times >= times { return false }
        return linked || was.times == 0 || Date().timeIntervalSince(was.at) >= again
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
        case newPin(changing: Bool)
        /// Change PIN: the current one first, so the backup, its passkeys and its iCloud Keychain copy stay.
        case currentPin
        case enterPin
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
    /// While another device sends this one its history, newest first: how far it has got.
    var receiving: String?
    /// Right after this device sent another its history, with no backup yet: offered once there.
    var offerBackup = false
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var readingNow = false

    func load(app: AppModel) async {
        do {
            state = try await app.account.recoveryState()
        } catch {
            self.error = error.localizedDescription
            return
        }
        cloudReady = state?.cloud == true ? await app.account.cloudRestoreReady() : false
        if let listed = try? await app.account.messageDevices() { devices = listed.devices }
    }

    func begin(_ start: Start, app: AppModel) async {
        switch start {
        case .menu: break
        case .restore: restoreMessages(app: app)
        case .backup: if state?.available == true { step = .newPin(changing: state?.set == true) }
        case .approve(let typed):
            step = .enterCode
            code = typed
            if MessageCrypto.pairCode(typed) != nil { await find(app: app) }
        }
    }

    /// From iCloud Keychain when it can, or the code for another device, with the Backup PIN offered beside it when there is a backup.
    func restoreMessages(app: AppModel) {
        if cloudReady {
            job?.cancel()
            job = Task { await restoreFromCloud(app: app) }
        } else {
            askForHistory(app: app)
        }
    }

    /// From the code screen: the Backup PIN instead.
    func usePin(app: AppModel) {
        job?.cancel()
        job = nil
        receiving = nil
        Task { await app.account.pairCancel() }
        step = .enterPin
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
    }

    func reset() {
        pin = ""
        pinAgain = ""
        oldPin = ""
        keepWithPasskey = false
        code = ""
        found = nil
        receiving = nil
        step = .menu
    }

    static func count(_ n: Int) -> String { n == 1 ? "1 message" : "\(n.formatted()) messages" }

    enum Result { case restored, sent(String), copy(String), received }

    /// What a grant run did, and why when nothing went. unopenable: messages the granting key couldn't open itself.
    static func result(_ kind: Result, _ done: AccountAPI.HistoryProgress) -> String {
        let n = done.granted, missing = done.unopenable
        let older = missing == 1 ? "1 older message" : "\(missing.formatted()) older messages"
        func sent(_ name: String, copy: Bool) -> String {
            let place = copy ? name + "'s new device" : name
            if n > 0 {
                return count(n) + " can be read on " + place + " now."
                    + (missing > 0 ? " " + count(missing) + " couldn't be sent, because this \(AccountAPI.deviceLabel) can't read them either." : "")
            }
            if missing > 0 {
                return "Nothing could be sent. This \(AccountAPI.deviceLabel) can't read the " + older + " either: they were sent before it had its key."
                    + (copy ? "" : " Approve " + name + " from a device you've had longer, or use your Backup PIN.")
            }
            return done.walked > 0 ? String(place.prefix(1)).uppercased() + String(place.dropFirst()) + " can already read everything this \(AccountAPI.deviceLabel) can."
                : "There were no encrypted messages to send."
        }
        switch kind {
        case .sent(let name): return sent(name, copy: false)
        case .copy(let name): return sent(name, copy: true)
        case .restored:
            if n > 0 {
                return count(n) + " can be read here now."
                    + (missing > 0 ? " " + count(missing) + " weren't in your backup: they were sent before it was set up, and the device that set it up couldn't read them." : "")
            }
            if missing > 0 {
                return "Nothing to restore. Your backup doesn't have your older messages: " + count(missing)
                    + " were sent before it was set up, and the device that set it up couldn't read them. Approve this \(AccountAPI.deviceLabel) from another device of yours instead."
            }
            return done.walked > 0 ? "This \(AccountAPI.deviceLabel) can already read everything in your backup." : "Your backup doesn't have any encrypted messages yet."
        case .received:
            if n > 0 {
                return "Approved. " + count(n) + " can be read on this \(AccountAPI.deviceLabel) now."
                    + (missing > 0 ? " " + count(missing) + " couldn't be sent: your other device can't read them either." : "")
            }
            if missing > 0 {
                return "Nothing was sent. Your other device can't read your " + older + " either: they were sent before it had its key. Try a device you've had longer, or your Backup PIN."
            }
            return done.walked > 0 ? "Approved. This \(AccountAPI.deviceLabel) can already read everything your other device can." : "Approved. Your messages can be read on this \(AccountAPI.deviceLabel) now."
        }
    }

    /// The approving device's result (pairState()): sent nil before it said, unopenable nil from a client that doesn't say.
    static func received(sent: Int?, unopenable: Int?) -> String {
        guard let sent else { return "Approved. Your messages can be read on this \(AccountAPI.deviceLabel) now." }
        guard let unopenable else {
            return sent > 0 ? "Approved. " + count(sent) + " can be read on this \(AccountAPI.deviceLabel) now."
                : "Your other device approved this \(AccountAPI.deviceLabel) but didn't send any messages. It may not be able to read your older messages either."
        }
        return result(.received, AccountAPI.HistoryProgress(granted: sent, unopenable: unopenable, walked: 1))
    }

    static func triesText(_ left: Int, state: AccountAPI.RecoveryState?) -> String {
        (left == 1 ? "1 try" : "\(left) tries") + " left before "
            + (state?.otherCopies == true ? "the PIN stops working. Your passkey or iCloud Keychain copy would still open the backup." : "the backup is deleted.")
    }

    private func wrongPin(_ refusal: MessageRefusal, back: Step) {
        pin = ""
        oldPin = ""
        state?.attemptsLeft = refusal.attemptsLeft
        error = "That's not your Backup PIN." + (refusal.attemptsLeft.map { " " + Self.triesText($0, state: state) } ?? "")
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

    /// Change PIN from the menu: the current PIN first when it still works, else a passkey, else a new backup.
    func changePin() {
        oldPin = ""
        keepWithPasskey = false
        if state?.pin == true { step = .currentPin }
        else if canRestoreWithPasskey { keepWithPasskey = true; step = .newPin(changing: true) }
        else { step = .newPin(changing: true) }
    }

    /// Newest first, as a share of every message walked (a site from before says only how many were sealed).
    static func progress(_ verb: String, walked: Int, total: Int) -> String {
        total > 0 ? "\(verb) \(min(100, walked * 100 / total))% of \(count(total)), newest first…" : "\(verb) \(count(walked))…"
    }

    private func run(_ verb: String, app: AppModel) async -> AccountAPI.HistoryProgress? {
        step = .working("Starting…")
        while !Task.isCancelled {
            do {
                let progress = try await app.account.historyStep()
                step = .working(Self.progress(verb, walked: progress.total > 0 ? progress.walked : progress.granted, total: progress.total))
                if progress.done { return progress }
            } catch AccountError.rateLimited {
                try? await Task.sleep(for: .seconds(20))
            } catch let refusal as MessageRefusal where refusal.reason == "rate_limited" {
                try? await Task.sleep(for: .seconds(20))
            } catch {
                self.error = error.localizedDescription
                step = .menu
                return nil
            }
        }
        return nil
    }

    func turnOff(app: AppModel) async {
        do {
            try await app.account.recoveryOff()
            await load(app: app)
            step = .finished("Message Backup is off.")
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

    private static func passkeyError(_ error: Error) -> String? {
        if #available(iOS 18.0, *), let failure = error as? PasskeyPRF.Failure {
            switch failure {
            case .cancelled: return nil
            case .noPRF: return "That passkey can't lock or unlock Message Backup. Try one saved in iCloud Keychain or a password manager like 1Password."
            case .failed: return "The passkey didn't work. Try again."
            }
        }
        if let refusal = error as? MessageRefusal {
            switch refusal.reason {
            case "not_passkey": return "That passkey isn't on your account. Add it in Settings under Passkeys first."
            case "wrong_key", "not_found": return "That passkey doesn't match. Try another, or use your Backup PIN."
            default: break
            }
        }
        return error.localizedDescription
    }

    func addPasskey(app: AppModel) async {
        guard #available(iOS 18.0, *) else { return }
        guard let typed = MessageCrypto.pin(pin) else { error = "Your Backup PIN is \(MessageCrypto.pinMin) or more digits."; return }
        step = .working("Checking your PIN, then choose a passkey…")
        do {
            try await app.account.addBackupPasskey(pin: typed)
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_pin" {
            guard !Task.isCancelled else { return }
            wrongPin(refusal, back: .passkeyPin)
            return
        } catch let refusal as MessageRefusal where refusal.reason == "locked" {
            guard !Task.isCancelled else { return }
            await locked(refusal, app: app, gone: "That was the last try, so the backup is gone. You can set up Message Backup again.")
            return
        } catch {
            pin = ""
            guard !Task.isCancelled else { return }
            self.error = Self.passkeyError(error)
            step = .menu
            return
        }
        pin = ""
        guard !Task.isCancelled else { return };
        await load(app: app)
        step = .finished("That passkey can restore your messages now, instead of your Backup PIN.")
    }

    func removePasskey(_ passkey: AccountAPI.BackupPasskey, app: AppModel) async {
        do {
            try await app.account.removeBackupPasskey(passkey.credential)
            await load(app: app)
            step = .finished("That passkey no longer restores your messages. It still signs you in.")
        } catch { self.error = error.localizedDescription }
    }

    /// From the code or PIN screen.
    func usePasskey(app: AppModel) {
        job?.cancel()
        receiving = nil
        Task { await app.account.pairCancel() }
        job = Task { await restoreWithPasskey(app: app) }
    }

    func restoreWithPasskey(app: AppModel) async {
        guard #available(iOS 18.0, *) else { return }
        step = .working("Opening your backup with your passkey…")
        do {
            try await app.account.openPasskeyRecovery()
        } catch {
            self.error = Self.passkeyError(error)
            step = state?.pin == true ? .enterPin : .menu
            return
        }
        guard let done = await run("Unlocked", app: app) else { return }
        received(app: app)
        step = .finished(Self.result(.restored, done))
    }

    func cloudOn(app: AppModel) async {
        guard let typed = MessageCrypto.pin(pin) else { error = "Your Backup PIN is \(MessageCrypto.pinMin) or more digits."; return }
        step = .working("Saving to iCloud Keychain…")
        do {
            try await app.account.cloudBackupOn(pin: typed)
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_pin" {
            guard !Task.isCancelled else { return }
            wrongPin(refusal, back: .cloudPin)
            return
        } catch let refusal as MessageRefusal where refusal.reason == "locked" {
            guard !Task.isCancelled else { return }
            await locked(refusal, app: app, gone: "That was the last try, so the backup is gone. You can set up Message Backup again.")
            return
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            step = .cloudPin
            return
        }
        pin = ""
        guard !Task.isCancelled else { return };
        await load(app: app)
        step = .finished("Your Message Backup is saved to iCloud Keychain. Your iPhone, iPad and Mac on the same Apple ID can restore it without your PIN, if iCloud Keychain is turned on there (Settings, your name, iCloud, Passwords and Keychain).")
    }

    func cloudOff(app: AppModel) async {
        do {
            try await app.account.cloudBackupOff()
            await load(app: app)
            step = .finished("Your Message Backup is no longer saved to iCloud Keychain. Your Backup PIN still restores it.")
        } catch { self.error = error.localizedDescription }
    }

    func restoreFromCloud(app: AppModel) async {
        step = .working("Opening your backup from iCloud Keychain…")
        do {
            try await app.account.openCloudRecovery()
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_key" || refusal.reason == "not_found" {
            cloudReady = false
            error = "The copy in iCloud Keychain is out of date. Use your Backup PIN or another device instead."
            step = state?.pin == true ? .enterPin : .menu
            return
        } catch {
            self.error = error.localizedDescription
            step = .menu
            return
        }
        guard let done = await run("Unlocked", app: app) else { return }
        received(app: app)
        step = .finished(Self.result(.restored, done))
    }

    func setUp(app: AppModel) async {
        guard let typed = MessageCrypto.pin(pin), typed.count >= MessageCrypto.newPinMin else { error = "Use \(MessageCrypto.newPinMin) or more digits."; return }
        guard MessageCrypto.pin(pinAgain) == typed else { error = "The PINs don't match."; return }
        if keeping { await changePin(to: typed, app: app); return }
        step = .working("Locking the backup with your PIN…")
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
        guard let done = await run("Backed up", app: app) else { return }
        await load(app: app)
        step = .finished((done.granted > 0 ? Self.count(done.granted) + " backed up. " : "")
            + (done.unopenable > 0 ? Self.count(done.unopenable) + " older ones couldn't be, because this \(AccountAPI.deviceLabel) can't read them. Set it up again on a device that can to include them. " : "")
            + "New messages are backed up as they arrive. "
            + (state?.cloud == true ? "It's also saved to iCloud Keychain. " : cloudSaved ? "" : "iCloud Keychain couldn't be saved to, so only your PIN locks it. ")
            + "Keep your PIN somewhere safe: we can't reset it.")
    }

    private func changePin(to typed: String, app: AppModel) async {
        step = .working(keepWithPasskey ? "Opening your backup with your passkey…" : "Checking your current PIN…")
        let old = oldPin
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
            await locked(refusal, app: app, gone: "That was the last try, so the backup is gone. You can set up Message Backup again.")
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
        step = .finished("Backup PIN changed. Your backup and its passkeys are unchanged"
            + (state?.cloud == true ? ", and it's still saved to iCloud Keychain. " : cloudSaved ? ". " : ". iCloud Keychain couldn't be saved to, so only your PIN locks it. ")
            + "Keep your new PIN somewhere safe: we can't reset it.")
    }

    func restore(app: AppModel) async {
        guard let typed = MessageCrypto.pin(pin) else { error = "Your Backup PIN is \(MessageCrypto.pinMin) or more digits."; return }
        step = .working("Checking your PIN…")
        do {
            try await app.account.openRecovery(pin: typed)
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_pin" {
            wrongPin(refusal, back: .enterPin)
            return
        } catch let refusal as MessageRefusal where refusal.reason == "locked" {
            await locked(refusal, app: app, gone: "That was the last try, so the backup is gone. Another device of yours can still approve this one, and you can set up Message Backup again.")
            return
        } catch {
            self.error = error.localizedDescription
            step = .enterPin
            return
        }
        pin = ""
        guard let done = await run("Unlocked", app: app) else { return }
        received(app: app)
        step = .finished(Self.result(.restored, done))
    }

    /// Waits for another device to approve this one. Once it starts sending, newest first, Start Reading lets the player in while the rest arrives: what can be read is fetched again as more comes, until it's done.
    func askForHistory(app: AppModel) {
        job?.cancel()
        receiving = nil
        readingNow = false
        job = Task {
            do {
                let asked = try await app.account.pairRequest()
                step = .showCode(asked.code)
                var until = Date().addingTimeInterval(TimeInterval(asked.seconds))
                var seen = -1
                while !Task.isCancelled, Date() < until {
                    try await Task.sleep(for: .seconds(readingNow ? 5 : 3))
                    guard let now = try? await app.account.pairState() else { continue }
                    if now.state == "sending" {
                        until = Date().addingTimeInterval(TimeInterval(asked.seconds))
                        receiving = Self.progress("Received", walked: now.done, total: now.total)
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
                guard !Task.isCancelled else { return }
                await app.account.pairCancel()
                receiving = nil
                error = readingNow ? "Your other device stopped sending messages. Restore again to get the rest." : "That code expired. Try again."
                if !readingNow { step = .menu }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                step = .menu
            }
        }
    }

    /// While the rest keeps arriving.
    func startReading(app: AppModel) {
        readingNow = true
        received(app: app)
        step = .finished("Your newest messages can be read now. The rest keep arriving while Messages is open.")
    }

    func find(app: AppModel) async {
        do {
            found = try await app.account.pairFind(code: code)
        } catch { self.error = error.localizedDescription }
    }

    func send(app: AppModel) async {
        let label = found?.label.isEmpty == false ? found!.label : "your new device"
        found = nil
        code = ""
        guard let done = await run("Sent", app: app) else { return }
        step = .finished(Self.result(.sent(label), done))
        offerBackup = state?.available == true && state?.set == false && BackupAsk.mayAsk(linked: true)
    }

    /// What it kept sealed goes and everything is fetched again.
    private func received(app: AppModel) {
        app.account.historyReceived()
        MessageCache.forgetAccount()
    }
}

struct MessageHistoryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var history = MessageHistoryModel()
    @State private var confirmingOff = false
    @State private var confirmingCloudOff = false
    @State private var removingPasskey: AccountAPI.BackupPasskey?
    @State private var removing: AccountAPI.MessageDevice?
    @State private var scanning = false
    private let start: MessageHistoryModel.Start
    private let onReceived: () -> Void

    init(start: MessageHistoryModel.Start = .menu, onReceived: @escaping () -> Void = {}) {
        self.start = start
        self.onReceived = onReceived
    }

    var body: some View {
        NavigationStack {
            Form { content }
                .navigationTitle("Encrypted Messages")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(history.step == .menu ? "Done" : "Cancel") {
                            if history.step == .menu { dismiss() } else { history.cancel(app: app) }
                        }
                    }
                }
                .task {
                    await history.load(app: app)
                    await history.begin(start, app: app)
                }
                .sheet(isPresented: $scanning) {
                    PairScannerSheet { code in
                        history.code = MessageCrypto.formatPairCode(code)
                        Task { await history.find(app: app) }
                    }
                }
                .interactiveDismissDisabled(isWorking)
                .alert("Couldn't Do That", isPresented: Binding(get: { history.error != nil }, set: { if !$0 { history.error = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(history.error ?? "")
                }
                .confirmationDialog("Turn Off Message Backup?", isPresented: $confirmingOff, titleVisibility: .visible) {
                    Button("Turn Off", role: .destructive) { Task { await history.turnOff(app: app) } }
                } message: {
                    Text("The backup is deleted, with its passkeys and iCloud Keychain copy. A new device will need one of your devices to approve it.")
                }
                .confirmationDialog("Stop Using \(removingPasskey.map { $0.name.isEmpty ? "This Passkey" : $0.name } ?? "")?",
                                    isPresented: Binding(get: { removingPasskey != nil }, set: { if !$0 { removingPasskey = nil } }),
                                    titleVisibility: .visible, presenting: removingPasskey) { passkey in
                    Button("Stop Using", role: .destructive) { Task { await history.removePasskey(passkey, app: app) } }
                } message: { _ in
                    Text("It won't restore your messages any more. It still signs you in.")
                }
                .confirmationDialog("Remove From iCloud Keychain?", isPresented: $confirmingCloudOff, titleVisibility: .visible) {
                    Button("Remove", role: .destructive) { Task { await history.cloudOff(app: app) } }
                } message: {
                    Text("It's removed from iCloud Keychain on all your Apple devices. Your Backup PIN still restores your messages.")
                }
                .confirmationDialog("Remove \(removing.map { $0.label.isEmpty ? "This Device" : $0.label } ?? "")?",
                                    isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                    titleVisibility: .visible, presenting: removing) { device in
                    Button("Remove", role: .destructive) { Task { await history.remove(device, app: app) } }
                } message: { _ in
                    Text("It stops getting your encrypted messages. If you didn't add it, change your password: someone may be signed in to your account.")
                }
                .confirmationDialog("Approve \(history.found?.label.isEmpty == false ? history.found!.label : "This Device")?",
                                    isPresented: Binding(get: { history.found != nil }, set: { if !$0 { history.found = nil } }),
                                    titleVisibility: .visible) {
                    Button("Approve") { Task { await history.send(app: app) } }
                    Button("Cancel", role: .cancel) { app.account.cancelHistory() }
                } message: {
                    Text("It will be able to read every encrypted message this \(AccountAPI.deviceLabel) can. Only approve a device that's yours.")
                }
        }
    }

    private var isWorking: Bool {
        if case .working = history.step { return true }
        return false
    }

    @ViewBuilder private var content: some View {
        switch history.step {
        case .menu: menu
        case .newPin(let changing): newPin(changing)
        case .currentPin: currentPin
        case .enterPin: enterPin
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
                    Button("Set Up Backup") {
                        history.offerBackup = false
                        history.step = .newPin(changing: false)
                    }
                    Button("Not Now") {
                        history.offerBackup = false
                        BackupAsk.declined()
                    }
                } header: {
                    Text("Skip This Step Next Time?")
                } footer: {
                    Text("Set a Backup PIN, and your next phone or computer can restore your encrypted messages on its own, without another device. We can't see your messages or reset the PIN.")
                }
            }
            Section {
                Button("Done") {
                    if history.offerBackup { BackupAsk.declined() }
                    history.reset()
                    onReceived()
                }
            }
        }
    }

    @ViewBuilder private var menu: some View {
        let state = history.state
        Section {
            Button("Restore Messages") { history.restoreMessages(app: app) }
                .disabled(state == nil)
        } header: {
            Text("This \(AccountAPI.deviceLabel)")
        } footer: {
            Text("If some messages can't be read here, restore them "
                + (history.cloudReady ? "from iCloud Keychain, with your Backup PIN or another device."
                    : history.canRestoreWithPasskey ? "with a passkey, your Backup PIN or another device."
                    : state?.set == true ? "with your Backup PIN or another device." : "by approving this \(AccountAPI.deviceLabel) on another device."))
        }
        Section {
            if let state, state.available {
                LabeledContent("Backup", value: state.set ? "On" : "Off")
                if state.set {
                    if !state.pin {
                        LabeledContent("Backup PIN", value: "Locked")
                    }
                    LabeledContent("iCloud Keychain", value: state.cloud ? (history.cloudReady ? "Saved" : "Saved, Not on This \(AccountAPI.deviceLabel)") : "Not Saved")
                    if state.cloud {
                        Button("Remove From iCloud Keychain") { confirmingCloudOff = true }
                    } else {
                        Button("Save to iCloud Keychain") { history.step = .cloudPin }
                    }
                    ForEach(state.passkeys) { passkey in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(passkey.name.isEmpty ? "Passkey" : passkey.name)
                                Text(passkey.created.map { "Passkey, added " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "Passkey")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove", role: .destructive) { removingPasskey = passkey }
                                .buttonStyle(.borderless)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if MessageHistoryModel.passkeysAvailable && state.pin && !state.accountPasskeys.isEmpty {
                        Button("Add a Passkey") { history.step = .passkeyPin }
                    }
                    Button("Change Backup PIN") { history.changePin() }
                    Button("Turn Off Message Backup", role: .destructive) { confirmingOff = true }
                } else {
                    Button("Set Up Backup") { history.step = .newPin(changing: false) }
                }
            } else if state != nil {
                Text("Message Backup isn't available right now.").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        } header: {
            Text("Message Backup")
        } footer: {
            if state?.set == true && state?.pin == false {
                Text("Too many wrong PINs locked your Backup PIN. A passkey or iCloud Keychain still restores your messages, and Change Backup PIN sets a new one.")
            } else {
                Text("Your encrypted messages are backed up, locked with a Backup PIN only you know, so a new device can restore them. We can't see your messages or reset the PIN. Save it to iCloud Keychain and your Apple devices on the same Apple ID can restore it without the PIN. A passkey you add can restore it anywhere you use that passkey."
                    + (state?.set == true && state?.accountPasskeys.isEmpty == true && MessageHistoryModel.passkeysAvailable ? " To add one, first add a passkey in Settings under Passkeys." : ""))
            }
        }
        if let devices = history.devices, !devices.isEmpty {
            Section {
                ForEach(devices) { device in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.label.isEmpty ? "Device" : device.label)
                            Text(device.current ? "This \(AccountAPI.deviceLabel)" : device.seen.map { "Last used " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "")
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
            } header: {
                Text("Your Devices")
            } footer: {
                Text("These can read your new encrypted messages.")
            }
        }
        Section {
            Button("Approve a Device With Its Code") { history.step = .enterCode }
        } footer: {
            Text("Getting a new device? Open Messages on it and choose Restore Messages. " + (PairScanner.hasCamera ? "Then scan the QR code it shows, or type its code." : "Then type the code it shows."))
        }
    }

    @ViewBuilder private func newPin(_ changing: Bool) -> some View {
        @Bindable var history = history
        Section {
            SecureField("New Backup PIN (\(MessageCrypto.newPinMin) or more digits)", text: $history.pin)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
            SecureField("Confirm PIN", text: $history.pinAgain)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
        } footer: {
            if history.keeping {
                Text((history.keepWithPasskey ? "You'll choose one of your backup's passkeys next. " : "") + "Your backup and its passkeys stay as they are. Keep your new PIN somewhere safe: we can't reset it.")
            } else if changing {
                Text("This makes a new backup from the messages this \(AccountAPI.deviceLabel) can read. Anything only your other devices could read isn't in it."
                    + (history.state?.otherCopies == true ? " Passkeys you added stop restoring it and need to be added again." : ""))
            } else {
                Text("Keep your PIN somewhere safe: we can't reset it.")
            }
        }
        Section {
            Toggle("Also Save to iCloud Keychain", isOn: $history.saveToICloud)
        } footer: {
            Text(MessageHistoryView.cloudNote)
        }
        Section {
            Button(changing ? "Change PIN" : "Set Up Backup") { history.perform { await history.setUp(app: app) } }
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
                Text("Your backup, its passkeys and its iCloud Keychain copy stay as they are. " + MessageHistoryModel.triesText(left, state: history.state))
            } else {
                Text("Your backup, its passkeys and its iCloud Keychain copy stay as they are.")
            }
        }
        Section {
            Button("Next") { history.step = .newPin(changing: true) }
                .disabled(MessageCrypto.pin(history.oldPin) == nil)
            if history.canRestoreWithPasskey {
                Button("Use a Passkey Instead") {
                    history.oldPin = ""
                    history.keepWithPasskey = true
                    history.step = .newPin(changing: true)
                }
            }
            Button("I Forgot It") {
                history.oldPin = ""
                history.keepWithPasskey = false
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
            Text("Restore Messages")
        } footer: {
            if let left = history.state?.attemptsLeft, left < MessageHistoryModel.tries {
                Text(MessageHistoryModel.triesText(left, state: history.state))
            } else {
                Text("The PIN you chose when you set up Message Backup.")
            }
        }
        Section {
            Button("Restore") { Task { await history.restore(app: app) } }
                .disabled(MessageCrypto.pin(history.pin) == nil)
            if history.canRestoreWithPasskey {
                Button("Use a Passkey Instead") { history.usePasskey(app: app) }
            }
            Button("Use Another Device Instead") { history.askForHistory(app: app) }
        }
    }

    static let cloudNote = "Your iPhone, iPad and Mac signed in to the same Apple ID can then restore your messages without the PIN, if iCloud Keychain is on. Anyone who shares this Apple ID could restore them too."

    @ViewBuilder private var cloudPin: some View {
        @Bindable var history = history
        Section {
            SecureField("Backup PIN", text: $history.pin)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
        } header: {
            Text("Save to iCloud Keychain")
        } footer: {
            Text("Enter your Backup PIN to unlock the backup on this \(AccountAPI.deviceLabel) and save it. " + MessageHistoryView.cloudNote)
        }
        Section {
            Button("Save to iCloud Keychain") { history.perform { await history.cloudOn(app: app) } }
                .disabled(MessageCrypto.pin(history.pin) == nil)
        }
    }

    @ViewBuilder private var passkeyPin: some View {
        @Bindable var history = history
        Section {
            SecureField("Backup PIN", text: $history.pin)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
        } header: {
            Text("Add a Passkey")
        } footer: {
            Text("Enter your Backup PIN, then choose one of your Empanadas.io passkeys. A wrong PIN uses one of your tries. The passkey can then restore your messages on any device where you use it, instead of your PIN, and so can anyone you share it with, for example in a shared password manager.")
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
                Text(history.receiving ?? "Waiting for your other device…")
            }
        } header: {
            Text("Restore Your Messages")
        } footer: {
            Text("Scan this with your phone, or open Messages on any device that can read your messages. It will ask you to approve this \(AccountAPI.deviceLabel). If it doesn't, open Message Settings there, then Encrypted Messages, then Approve a Device With Its Code.")
        }
        if history.receiving != nil {
            Section {
                Button("Start Reading") { history.startReading(app: app) }
            } footer: {
                Text("You can read your newest messages now, and the rest keep arriving.")
            }
        } else if history.state?.set == true {
            Section {
                if history.canRestoreWithPasskey {
                    Button("Use a Passkey") { history.usePasskey(app: app) }
                }
                if history.state?.pin == true {
                    Button("Use Backup PIN Instead") { history.usePin(app: app) }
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
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.body.monospaced())
        } footer: {
            if !PairScanner.hasCamera {
                Text("On your new device, open Messages and choose Restore Messages. Type the code it shows.")
            }
        }
        Section {
            Button("Next") { Task { await history.find(app: app) } }
                .disabled(MessageCrypto.pairCode(history.code) == nil)
        }
    }
}
