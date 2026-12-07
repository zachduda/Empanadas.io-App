import SwiftUI

// Message Settings > Encrypted Messages: this device, the Message Backup and the player's devices. A device that can open a message seals its key again for another of theirs (AccountAPI.historyStep): one it approves with the code the other shows, or the backup key unlocked with the Backup PIN.

@MainActor
@Observable
final class MessageHistoryModel {
    enum Step: Equatable {
        case menu
        case newPin(changing: Bool)
        case enterPin
        case showCode(String)
        case enterCode
        case working(String)
        case finished(String)
    }

    static let tries = 10

    /// approve: the code another device shows, or empty to scan or type it.
    enum Start { case menu, restore, backup, approve(String) }

    var step: Step = .menu
    var state: AccountAPI.RecoveryState?
    var devices: [AccountAPI.MessageDevice]?
    var error: String?
    var pin = ""
    var pinAgain = ""
    var code = ""
    var found: AccountAPI.PairAsk?
    @ObservationIgnored private var job: Task<Void, Never>?

    func load(app: AppModel) async {
        do {
            state = try await app.account.recoveryState()
        } catch {
            self.error = error.localizedDescription
            return
        }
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

    /// The Backup PIN when there is a backup, otherwise another device approves this one.
    func restoreMessages(app: AppModel) {
        if state?.set == true { step = .enterPin } else { askForHistory(app: app) }
    }

    func remove(_ device: AccountAPI.MessageDevice, app: AppModel) async {
        do {
            try await app.account.forgetDevice(device.device)
            devices?.removeAll { $0.device == device.device }
            Haptics.play("light")
        } catch { self.error = error.localizedDescription }
    }

    func cancel(app: AppModel) {
        job?.cancel()
        job = nil
        if case .showCode = step { Task { await app.account.pairCancel() } }
        app.account.cancelHistory()
        reset()
    }

    func reset() {
        pin = ""
        pinAgain = ""
        code = ""
        found = nil
        step = .menu
    }

    private static func count(_ n: Int) -> String { n == 1 ? "1 message" : "\(n.formatted()) messages" }

    private func run(_ verb: String, app: AppModel) async -> AccountAPI.HistoryProgress? {
        step = .working("Starting…")
        while !Task.isCancelled {
            do {
                let progress = try await app.account.historyStep()
                step = .working(verb + " " + Self.count(progress.granted) + "…")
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

    func setUp(app: AppModel) async {
        guard let typed = MessageCrypto.pin(pin), typed.count >= MessageCrypto.newPinMin else { error = "Use \(MessageCrypto.newPinMin) or more digits."; return }
        guard MessageCrypto.pin(pinAgain) == typed else { error = "The PINs don't match."; return }
        step = .working("Locking the backup with your PIN…")
        do {
            try await app.account.setUpRecovery(pin: typed)
        } catch {
            self.error = error.localizedDescription
            step = .menu
            return
        }
        pin = ""
        pinAgain = ""
        guard let done = await run("Backed up", app: app) else { return }
        await load(app: app)
        step = .finished((done.granted > 0 ? Self.count(done.granted) + " backed up. " : "")
            + "New messages are backed up as they arrive. Keep your PIN somewhere safe: we can't reset it.")
    }

    func restore(app: AppModel) async {
        guard let typed = MessageCrypto.pin(pin) else { error = "Your Backup PIN is \(MessageCrypto.pinMin) or more digits."; return }
        step = .working("Checking your PIN…")
        do {
            try await app.account.openRecovery(pin: typed)
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_pin" {
            pin = ""
            state?.attemptsLeft = refusal.attemptsLeft
            error = "That's not your Backup PIN." + (refusal.attemptsLeft.map { " " + ($0 == 1 ? "1 try" : "\($0) tries") + " left before the backup is deleted." } ?? "")
            step = .enterPin
            return
        } catch let refusal as MessageRefusal where refusal.reason == "locked" {
            pin = ""
            await load(app: app)
            step = .finished("That was the last try, so the backup is gone. Another device of yours can still approve this one, and you can set up Message Backup again.")
            return
        } catch {
            self.error = error.localizedDescription
            step = .enterPin
            return
        }
        pin = ""
        guard let done = await run("Unlocked", app: app) else { return }
        received(app: app)
        step = .finished(Self.count(done.granted) + " can be read here now."
            + (done.unopenable > 0 ? " " + Self.count(done.unopenable) + " were sent before your backup had them, and can't be." : ""))
    }

    func askForHistory(app: AppModel) {
        job?.cancel()
        job = Task {
            do {
                let asked = try await app.account.pairRequest()
                step = .showCode(asked.code)
                let until = Date().addingTimeInterval(TimeInterval(asked.seconds))
                while !Task.isCancelled, Date() < until {
                    try await Task.sleep(for: .seconds(3))
                    let now = (try? await app.account.pairState()) ?? "waiting"
                    if now == "done" {
                        await app.account.pairCancel()
                        received(app: app)
                        step = .finished("Approved. Your messages can be read on this \(AccountAPI.deviceLabel) now.")
                        return
                    }
                    if now != "waiting" { break }
                }
                guard !Task.isCancelled else { return }
                await app.account.pairCancel()
                error = "That code expired. Try again."
                step = .menu
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                step = .menu
            }
        }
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
        step = .finished(Self.count(done.granted) + " can be read on " + label + " now.")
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
                    Text("The backup is deleted. A new device will need one of your devices to approve it.")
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
        case .enterPin: enterPin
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
            Section {
                Button("Done") {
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
                + (state?.set == true ? "with your Backup PIN or another device." : "by approving this \(AccountAPI.deviceLabel) on another device."))
        }
        Section {
            if let state, state.available {
                LabeledContent("Backup", value: state.set ? "On" : "Off")
                if state.set {
                    Button("Change Backup PIN") { history.step = .newPin(changing: true) }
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
            Text("Your encrypted messages are backed up, locked with a Backup PIN only you know, so a new device can restore them. We can't see your messages or reset the PIN. After \(MessageHistoryModel.tries) wrong PINs the backup is deleted.")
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
                .textContentType(.newPassword)
            SecureField("Confirm PIN", text: $history.pinAgain)
                .keyboardType(.numberPad)
                .textContentType(.newPassword)
        } footer: {
            if changing {
                Text("This makes a new backup from the messages this \(AccountAPI.deviceLabel) can read. Anything only your other devices could read isn't in it.")
            } else {
                Text("Keep your PIN somewhere safe: we can't reset it.")
            }
        }
        Section {
            Button(changing ? "Change PIN" : "Set Up Backup") { Task { await history.setUp(app: app) } }
                .disabled((MessageCrypto.pin(history.pin)?.count ?? 0) < MessageCrypto.newPinMin || history.pinAgain.isEmpty)
        }
    }

    @ViewBuilder private var enterPin: some View {
        @Bindable var history = history
        Section {
            SecureField("Backup PIN", text: $history.pin)
                .keyboardType(.numberPad)
                .textContentType(.password)
        } header: {
            Text("Restore Messages")
        } footer: {
            if let left = history.state?.attemptsLeft, left < MessageHistoryModel.tries {
                Text((left == 1 ? "1 try" : "\(left) tries") + " left before the backup is deleted.")
            } else {
                Text("The PIN you chose when you set up Message Backup.")
            }
        }
        Section {
            Button("Restore") { Task { await history.restore(app: app) } }
                .disabled(MessageCrypto.pin(history.pin) == nil)
            Button("Use Another Device Instead") { history.askForHistory(app: app) }
        }
    }

    private func showCode(_ code: String) -> some View {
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
                Text("Waiting for your other device…")
            }
        } header: {
            Text("Approve This \(AccountAPI.deviceLabel)")
        } footer: {
            Text("Open Messages on a device that can read your messages. It will ask you for this code. If it doesn't, open Message Settings there, then Encrypted Messages, then Approve a Device With Its Code.")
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
