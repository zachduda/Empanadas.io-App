import SwiftUI

struct MessageHistoryView: View {
    enum Page: Hashable { case advanced }

    @Environment(AppModel.self) var app
    @Environment(\.dismiss) private var dismiss
    @State var history = MessageHistoryModel()
    @State private var path: [Page] = []
    @State var encrypt: Bool?
    @State var confirmingOff = false
    @State var confirmingPinOff = false
    @State var confirmingCloudOff = false
    @State var removingPasskey: AccountAPI.BackupPasskey?
    @State var removing: AccountAPI.MessageDevice?
    @State var scanning = false
    @State private var scanned = false
    @State var askingPhotoDays: Int?
    @State var confirmingClear = false
    @State var confirmingErase = false
    let start: MessageHistoryModel.Start
    /// The friend whose conversation this was opened from, who can be asked for their copy when no other device or backup can restore it.
    let friend: String?
    let onAskFriend: (() -> Void)?
    private let onReceived: () -> Void

    init(start: MessageHistoryModel.Start = .menu, friend: String? = nil, onAskFriend: (() -> Void)? = nil, onReceived: @escaping () -> Void = {}) {
        self.start = start
        self.friend = friend
        self.onAskFriend = onAskFriend
        self.onReceived = onReceived
    }

    // In parts: as one expression it is more than the compiler will type-check.
    var body: some View {
        storageDialogs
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
            // What it finds is asked about in a dialog, which may never show while the scanner is still closing.
            .sheet(isPresented: $scanning, onDismiss: {
                guard scanned else { return }
                scanned = false
                Task { await history.find(app: app) }
            }) {
                PairScannerSheet { code in
                    history.code = MessageCrypto.formatPairCode(code)
                    scanned = true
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
        return removing.label.isEmpty ? AccountAPI.unnamedDevice : removing.label
    }

    private var foundName: String {
        guard let found = history.found, !found.label.isEmpty else { return AccountAPI.unnamedDevice }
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

    private var storageDialogs: some View {
        deviceDialogs
            .confirmationDialog("Delete Photos After \(PhotoDays.title(askingPhotoDays ?? 0))?",
                                isPresented: Binding(get: { askingPhotoDays != nil }, set: { if !$0 { askingPhotoDays = nil } }),
                                titleVisibility: .visible, presenting: askingPhotoDays) { days in
                Button("Turn On", role: .destructive) { Task { await history.setPhotoDays(days, app: app) } }
            } message: { _ in
                Text("Photos you've sent that are already older than that are deleted now, with their captions, for both of you. This can't be undone.")
            }
            .confirmationDialog("Delete All Photos?", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("Delete All Photos", role: .destructive) { Task { await history.clearPhotos(app: app) } }
            } message: {
                Text("Every photo you've sent is deleted, with its caption, for both of you. Photos friends sent you stay. This can't be undone.")
            }
            .confirmationDialog("Erase All Messages?", isPresented: $confirmingErase, titleVisibility: .visible) {
                Button("Erase All Messages", role: .destructive) { eraseAll() }
            } message: {
                Text("Everything you've sent, to everyone, is deleted for both of you, and your inbox is emptied. What friends sent you stays with them, and shows again if you open the conversation. This can't be undone.")
            }
    }

    private func eraseAll() {
        Task {
            guard await history.eraseAll(app: app) else { return }
            dismiss()
            app.messagesErased += 1
        }
    }

    private var isWorking: Bool {
        if history.isClearing { return true }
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

    func finish() {
        if history.offerBackup { BackupAsk.declined() }
        history.needsReload = false
        history.reset()
        onReceived()
    }
}
