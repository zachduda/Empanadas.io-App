import SwiftUI

// Encrypted history on a new device: a device of the player's that can open a
// message seals its key again for another of theirs (AccountAPI.historyStep).
// Another device sends it, once the player types or scans the code this one shows, or
// the Message Recovery key does, unlocked with their PIN.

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

    var step: Step = .menu
    var state: AccountAPI.RecoveryState?
    var error: String?
    var pin = ""
    var pinAgain = ""
    var code = ""
    /// The device found for the code typed, waiting for a yes.
    var found: AccountAPI.PairAsk?
    @ObservationIgnored private var job: Task<Void, Never>?

    func load(app: AppModel) async {
        do { state = try await app.account.recoveryState() } catch { self.error = error.localizedDescription }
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

    /// Asks for batches until the job is done.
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
            step = .finished("Message Recovery is off.")
        } catch { self.error = error.localizedDescription }
    }

    func setUp(app: AppModel) async {
        guard let typed = MessageCrypto.pin(pin) else { error = "Use \(MessageCrypto.pinMin) or more digits."; return }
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
        guard let typed = MessageCrypto.pin(pin) else { error = "Your PIN is \(MessageCrypto.pinMin) or more digits."; return }
        step = .working("Checking your PIN…")
        do {
            try await app.account.openRecovery(pin: typed)
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_pin" {
            pin = ""
            state?.attemptsLeft = refusal.attemptsLeft
            error = "That's not your Recovery PIN." + (refusal.attemptsLeft.map { " " + ($0 == 1 ? "1 try" : "\($0) tries") + " left before the backup is deleted." } ?? "")
            step = .enterPin
            return
        } catch let refusal as MessageRefusal where refusal.reason == "locked" {
            pin = ""
            await load(app: app)
            step = .finished("That was the last try, so the backup is gone. You can still get your history from another device of yours, and turn Message Recovery on again.")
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
                        step = .finished("Your other device sent this \(AccountAPI.deviceLabel) your message history.")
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

    /// This device can read more now: what it kept sealed goes, and everything is fetched again.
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
    @State private var scanning = false
    private let onReceived: () -> Void

    init(onReceived: @escaping () -> Void = {}) {
        self.onReceived = onReceived
    }

    var body: some View {
        NavigationStack {
            Form { content }
                .navigationTitle("Message History")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(history.step == .menu ? "Done" : "Cancel") {
                            if history.step == .menu { dismiss() } else { history.cancel(app: app) }
                        }
                    }
                }
                .task { await history.load(app: app) }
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
                .confirmationDialog("Turn Off Message Recovery?", isPresented: $confirmingOff, titleVisibility: .visible) {
                    Button("Turn Off", role: .destructive) { Task { await history.turnOff(app: app) } }
                } message: {
                    Text("The backup is deleted. A new device will only be able to get your history from a device you still have.")
                }
                .confirmationDialog("Send Your History to \(history.found?.label.isEmpty == false ? history.found!.label : "This Device")?",
                                    isPresented: Binding(get: { history.found != nil }, set: { if !$0 { history.found = nil } }),
                                    titleVisibility: .visible) {
                    Button("Send History") { Task { await history.send(app: app) } }
                    Button("Cancel", role: .cancel) { app.account.cancelHistory() }
                } message: {
                    Text("It will be able to read every encrypted message this \(AccountAPI.deviceLabel) can. Only do this for a device that's yours.")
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
            if let state, state.available {
                if state.set {
                    Button("Change Recovery PIN") { history.step = .newPin(changing: true) }
                    Button("Turn Off Message Recovery", role: .destructive) { confirmingOff = true }
                } else {
                    Button("Turn On Message Recovery") { history.step = .newPin(changing: false) }
                }
            } else if state != nil {
                Text("Message Recovery isn't available right now.").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        } header: {
            Text("Message Recovery")
        } footer: {
            Text("Your encrypted messages are backed up, locked with a PIN only you know, so a new device can read them. After \(MessageHistoryModel.tries) wrong PINs the backup is deleted."
                + (state?.set == true ? " It's on." : ""))
        }
        Section {
            if state?.set == true {
                Button("Use Recovery PIN") { history.step = .enterPin }
            }
            Button("Use Another Device") { history.askForHistory(app: app) }
        } header: {
            Text("Get History on This \(AccountAPI.deviceLabel)")
        } footer: {
            Text("Encrypted messages sent before this \(AccountAPI.deviceLabel) had a key can be sealed again for it.")
        }
        Section {
            Button("Send History to a New Device") { history.step = .enterCode }
        } footer: {
            Text(PairScanner.hasCamera ? "Scan the QR code your new device shows, or type its code." : "Type the code your new device shows.")
        }
    }

    @ViewBuilder private func newPin(_ changing: Bool) -> some View {
        @Bindable var history = history
        Section {
            SecureField("New PIN (\(MessageCrypto.pinMin) or more digits)", text: $history.pin)
                .keyboardType(.numberPad)
                .textContentType(.newPassword)
            SecureField("Confirm PIN", text: $history.pinAgain)
                .keyboardType(.numberPad)
                .textContentType(.newPassword)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if changing {
                    Text("This makes a new backup from the messages this \(AccountAPI.deviceLabel) can read. Anything only your other devices could read isn't in it.")
                }
                let typed = MessageCrypto.pin(history.pin)
                if let typed, typed.count < MessageCrypto.pinSuggested {
                    Text("Short PINs are easier to guess. Your PIN only gets \(MessageHistoryModel.tries) tries, but if our servers were ever broken into, a PIN under \(MessageCrypto.pinSuggested) digits could be guessed.")
                        .foregroundStyle(Palette.warningText)
                }
            }
        }
        Section {
            Button(changing ? "Change PIN" : "Turn On") { Task { await history.setUp(app: app) } }
                .disabled(MessageCrypto.pin(history.pin) == nil || history.pinAgain.isEmpty)
        }
    }

    @ViewBuilder private var enterPin: some View {
        @Bindable var history = history
        Section {
            SecureField("Recovery PIN", text: $history.pin)
                .keyboardType(.numberPad)
                .textContentType(.password)
        } footer: {
            if let left = history.state?.attemptsLeft, left < MessageHistoryModel.tries {
                Text((left == 1 ? "1 try" : "\(left) tries") + " left before the backup is deleted.")
            } else {
                Text("The PIN you chose when you turned on Message Recovery.")
            }
        }
        Section {
            Button("Unlock") { Task { await history.restore(app: app) } }
                .disabled(MessageCrypto.pin(history.pin) == nil)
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
            Text("Scan or Type This Code on Your Other Device")
        } footer: {
            Text("On a device that can read your messages, open Messages, then Message Settings, then Send History to a New Device.")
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
                Text("On your new device, choose Get History, then Use Another Device. Scan the QR code it shows, or type its code below.")
            }
        }
        Section {
            TextField("XXXXX-XXXXX", text: $history.code)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.body.monospaced())
        } footer: {
            if !PairScanner.hasCamera {
                Text("On your new device, choose Get History, then Use Another Device. Type the code it shows.")
            }
        }
        Section {
            Button("Next") { Task { await history.find(app: app) } }
                .disabled(MessageCrypto.pairCode(history.code) == nil)
        }
    }
}
