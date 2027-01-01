import SwiftUI

/// How long the photos the viewer sent are kept, in days; 0 until they delete them. The site takes only these.
enum PhotoDays {
    static let choices = [0, 7, 30, 90, 365]

    static func title(_ days: Int) -> String {
        switch days {
        case 0: String(localized: "Never")
        case 365: String(localized: "1 Year")
        default: String(localized: "\(days) Days")
        }
    }
}

extension MessageHistoryView {
    /// main: the first page; else Advanced. A step other than the menu shows on the page it started from.
    @ViewBuilder func content(main: Bool) -> some View {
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
                    Text("Skip This Step Next Time?").foregroundStyle(Palette.secondaryText)
                } footer: {
                    Text("Turn on Message Backup, and your next phone or computer can restore your encrypted messages on its own, without another device.").foregroundStyle(Palette.secondaryText)
                }
            }
            Section {
                Button("Done") { finish() }
            }
        }
    }

    @ViewBuilder var menu: some View {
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
                Text(note).foregroundStyle(Palette.secondaryText)
            }
        } else if state != nil {
            Section { Text("Message Backup isn't available right now.").foregroundStyle(Palette.secondaryText) }
        } else if history.loadFailed {
            Section {
                Text(app.isOnline ? String(localized: "Message Backup couldn't be checked.") : String(localized: "You're offline. Message Backup can be checked once you're back online."))
                    .foregroundStyle(Palette.secondaryText)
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
            Text("This \(AccountAPI.deviceLabel)").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text("New here? Bring over your earlier messages.").foregroundStyle(Palette.secondaryText)
        }
        Section {
            NavigationLink("Advanced", value: Page.advanced)
        }
    }

    /// What few people need: encrypting new conversations, the backup's PIN, passkeys and iCloud Keychain copy, and devices.
    @ViewBuilder var advanced: some View {
        if let encrypt {
            Section {
                Toggle("Encrypt New Conversations", isOn: Binding(get: { encrypt }, set: { on in Task { await setEncrypt(on) } }))
            } header: {
                Text("Encryption").foregroundStyle(Palette.secondaryText)
            } footer: {
                Text("Off, new conversations aren't encrypted unless you or your friend turn it on in the conversation's menu.").foregroundStyle(Palette.secondaryText)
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
                Text("Message Backup").foregroundStyle(Palette.secondaryText)
            } footer: {
                if state.pinOff {
                    Text("Your passkey restores your messages instead.").foregroundStyle(Palette.secondaryText)
                } else if !state.pin {
                    Text("Too many wrong tries locked your PIN.").foregroundStyle(Palette.secondaryText)
                }
            }
            Section {
                ForEach(state.passkeys) { passkey in
                    EndsRow(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(passkey.name.isEmpty ? String(localized: "Passkey") : passkey.name)
                            Text(passkey.created.map { String(localized: "Added \($0.formatted(date: .abbreviated, time: .omitted))") } ?? String(localized: "Passkey"))
                                .font(.caption)
                                .foregroundStyle(Palette.secondaryText)
                        }
                    } trailing: {
                        Button("Remove", role: .destructive) { removingPasskey = passkey }
                            .buttonStyle(.borderless)
                    }
                    .accessibilityElement(children: .combine)
                }
                if MessageHistoryModel.passkeysAvailable && !state.accountPasskeys.isEmpty {
                    Button(state.passkeys.isEmpty ? String(localized: "Add a Passkey") : String(localized: "Add Another Passkey")) { history.startAddPasskey(app: app) }
                }
            } header: {
                Text("Passkeys").foregroundStyle(Palette.secondaryText)
            } footer: {
                Text(state.accountPasskeys.isEmpty && MessageHistoryModel.passkeysAvailable
                     ? String(localized: "To restore with a passkey instead of a PIN, first add one in Settings under Passkeys.")
                     : String(localized: "Restore with a passkey instead of a PIN.")).foregroundStyle(Palette.secondaryText)
            }
            Section {
                LabeledContent("iCloud Keychain", value: state.cloud ? (history.cloudReady ? String(localized: "Saved") : String(localized: "Saved, Not on This \(AccountAPI.deviceLabel)")) : String(localized: "Not Saved"))
                if state.cloud {
                    Button("Remove From iCloud Keychain", role: .destructive) { confirmingCloudOff = true }
                } else if state.pin || history.canRestoreWithPasskey {
                    Button("Save to iCloud Keychain") { history.startCloudOn(app: app) }
                }
            } footer: {
                Text(MessageHistoryView.cloudNote).foregroundStyle(Palette.secondaryText)
            }
            Section {
                Button("Turn Off Message Backup", role: .destructive) { confirmingOff = true }
            } footer: {
                Text("Deletes the backup. A new device can still restore from one you have.").foregroundStyle(Palette.secondaryText)
            }
        }
        Section {
            ForEach(history.devices ?? []) { device in
                EndsRow(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.label.isEmpty ? String(localized: "Device") : device.label)
                        Text(device.current ? String(localized: "This \(AccountAPI.deviceLabel)") : device.seen.map { String(localized: "Last used \($0.formatted(date: .abbreviated, time: .omitted))") } ?? "")
                            .font(.caption)
                            .foregroundStyle(Palette.secondaryText)
                    }
                } trailing: {
                    if !device.current {
                        Button("Remove", role: .destructive) { removing = device }
                            .buttonStyle(.borderless)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Button("Approve a Device") { history.step = .enterCode }
        } header: {
            Text("Your Devices").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text("When a new device of yours shows a code, approve it here.").foregroundStyle(Palette.secondaryText)
        }
        if let storage = history.storage { storageSections(storage) }
    }

    @ViewBuilder private func storageSections(_ storage: MessageStorage) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Photos You've Sent", value: storage.photos.formatted())
                ProgressView(value: storage.fraction)
                    .tint(storage.fraction >= 0.9 ? Color.red : Palette.accent)
                    .accessibilityHidden(true)
                Text("\(Self.size(storage.used)) of \(Self.size(storage.limit)) used")
                    .font(.caption)
                    .foregroundStyle(Palette.secondaryText)
            }
            .accessibilityElement(children: .combine)
            Picker("Delete Photos After", selection: Binding(get: { history.photoDays }, set: { choosePhotoDays($0) })) {
                ForEach(PhotoDays.choices, id: \.self) { days in
                    Text(PhotoDays.title(days)).tag(days)
                }
            }
            .menuUntilLargeText()
            .tint(Palette.secondaryText)
            Button("Delete All Photos", role: .destructive) { confirmingClear = true }
                .disabled(storage.photos == 0)
        } header: {
            Text("Storage").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text(storage.clearing > 0
                 ? String(localized: "\(Self.size(storage.clearing)) is from deleted photos, and frees up within 30 days.")
                 : String(localized: "Photos you've sent are deleted for both of you.")).foregroundStyle(Palette.secondaryText)
        }
        .disabled(history.isClearing)
        Section {
            Button("Erase All Messages", role: .destructive) { confirmingErase = true }
                .disabled(history.isClearing)
        } footer: {
            Text("Deletes everything you've sent, for both of you, and empties your inbox.").foregroundStyle(Palette.secondaryText)
        }
    }

    private static func size(_ bytes: Int) -> String {
        Int64(bytes).formatted(.byteCount(style: .file, allowedUnits: .mb, spellsOutZero: false))
    }

    /// Asks first when it would delete some now.
    private func choosePhotoDays(_ days: Int) {
        let was = history.photoDays
        guard days != was else { return }
        if days > 0 && (was == 0 || days < was) {
            askingPhotoDays = days
        } else {
            Task { await history.setPhotoDays(days, app: app) }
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

    @ViewBuilder var turnOn: some View {
        Section {
            Button("Use Passkey") { history.perform { await history.backupWithPasskey(app: app) } }
            Button("Use a PIN Instead") { history.step = .newPin(changing: false) }
        } header: {
            Text("Back Up Your Messages").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text("Use your passkey, and a new phone or computer can restore your encrypted messages with it. There's nothing else to remember.").foregroundStyle(Palette.secondaryText)
        }
    }

    @ViewBuilder func newPin(_ changing: Bool) -> some View {
        @Bindable var history = history
        let turningOn = history.state?.pinOff == true && history.keeping
        Section {
            SecureField("New Backup PIN (\(MessageCrypto.newPinMin) or more digits)", text: $history.pin)
                .keyboardType(.asciiCapableNumberPad)
                .textContentType(.oneTimeCode)
            SecureField("Confirm PIN", text: $history.pinAgain)
                .keyboardType(.asciiCapableNumberPad)
                .textContentType(.oneTimeCode)
        } header: {
            Text(turningOn ? String(localized: "Turn On Backup PIN") : history.keeping ? String(localized: "New Backup PIN") : String(localized: "Set a Backup PIN")).foregroundStyle(Palette.secondaryText)
        } footer: {
            if history.keeping {
                Text((history.keepWithPasskey ? String(localized: "You'll use your backup's passkey next.") + " " : "") + String(localized: "Your backup and its passkeys stay as they are. Keep your PIN somewhere safe: we can't reset it.")).foregroundStyle(Palette.secondaryText)
            } else if changing {
                Text(String(localized: "This makes a new backup from the messages this \(AccountAPI.deviceLabel) can read. Anything only your other devices could read isn't in it.")
                    + (history.state?.otherCopies == true ? " " + String(localized: "Passkeys you added stop restoring it and need to be added again.") : "")).foregroundStyle(Palette.secondaryText)
            } else {
                Text("You'll need it to restore your messages on a new device. We can't see it or reset it.").foregroundStyle(Palette.secondaryText)
            }
        }
        Section {
            Toggle("Also Save to iCloud Keychain", isOn: $history.saveToICloud)
        } footer: {
            Text(MessageHistoryView.cloudNote).foregroundStyle(Palette.secondaryText)
        }
        Section {
            Button(turningOn || !changing ? String(localized: "Turn On") : String(localized: "Change PIN")) { history.perform { await history.setUp(app: app) } }
                .disabled((MessageCrypto.pin(history.pin)?.count ?? 0) < MessageCrypto.newPinMin || history.pinAgain.isEmpty)
        }
    }

    @ViewBuilder var currentPin: some View {
        @Bindable var history = history
        Section {
            SecureField("Current Backup PIN", text: $history.oldPin)
                .keyboardType(.asciiCapableNumberPad)
                .textContentType(.oneTimeCode)
        } header: {
            Text("Change Backup PIN").foregroundStyle(Palette.secondaryText)
        } footer: {
            if let left = history.state?.attemptsLeft, left < MessageHistoryModel.tries {
                Text(String(localized: "Enter your current Backup PIN.") + " " + MessageHistoryModel.triesText(left, state: history.state)).foregroundStyle(Palette.secondaryText)
            } else {
                Text("Enter your current Backup PIN.").foregroundStyle(Palette.secondaryText)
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

    @ViewBuilder var enterPin: some View {
        @Bindable var history = history
        Section {
            SecureField("Backup PIN", text: $history.pin)
                .keyboardType(.asciiCapableNumberPad)
                .textContentType(.oneTimeCode)
        } header: {
            Text("Restore Your Messages").foregroundStyle(Palette.secondaryText)
        } footer: {
            if let left = history.state?.attemptsLeft, left < MessageHistoryModel.tries {
                Text(String(localized: "Enter your Backup PIN.") + " " + MessageHistoryModel.triesText(left, state: history.state)).foregroundStyle(Palette.secondaryText)
            } else {
                Text("Enter your Backup PIN.").foregroundStyle(Palette.secondaryText)
            }
        }
        Section {
            Button("Restore") { history.perform { await history.restore(app: app) } }
                .disabled(MessageCrypto.pin(history.pin) == nil)
            Button("Use Another Device") { history.askForHistory(app: app) }
        }
    }

    @ViewBuilder var restorePasskey: some View {
        Section {
            Button("Use Passkey") { history.perform { await history.restoreWithPasskey(app: app) } }
            Button("Use Another Device") { history.askForHistory(app: app) }
        } header: {
            Text("Restore Your Messages").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text("Use your passkey to restore your encrypted messages on this \(AccountAPI.deviceLabel).").foregroundStyle(Palette.secondaryText)
        }
    }

    static let cloudNote = String(localized: "Your iPhone, iPad and Mac signed in to the same Apple ID can then restore your messages without a passkey or PIN, if iCloud Keychain is on. Anyone who shares this Apple ID could restore them too.")

    @ViewBuilder var cloudPin: some View {
        @Bindable var history = history
        Section {
            SecureField("Backup PIN", text: $history.pin)
                .keyboardType(.asciiCapableNumberPad)
                .textContentType(.oneTimeCode)
        } header: {
            Text("Save to iCloud Keychain").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text(String(localized: "Enter your Backup PIN to unlock the backup on this \(AccountAPI.deviceLabel) and save it.") + " " + MessageHistoryView.cloudNote).foregroundStyle(Palette.secondaryText)
        }
        Section {
            Button("Save to iCloud Keychain") { history.perform { await history.cloudOn(app: app) } }
                .disabled(MessageCrypto.pin(history.pin) == nil)
        }
    }

    @ViewBuilder var passkeyPin: some View {
        @Bindable var history = history
        let first = history.state?.passkeys.isEmpty != false
        Section {
            SecureField("Backup PIN", text: $history.pin)
                .keyboardType(.asciiCapableNumberPad)
                .textContentType(.oneTimeCode)
        } header: {
            Text(first ? String(localized: "Use a Passkey Instead") : String(localized: "Add a Passkey")).foregroundStyle(Palette.secondaryText)
        } footer: {
            Text(first ? String(localized: "Enter your Backup PIN, then choose your passkey. After that your passkey restores your messages and your PIN is turned off.")
                 : String(localized: "Enter your Backup PIN first. A wrong PIN uses one of your tries. Anyone who can use the passkey, for example in a shared password manager, can restore your messages too.")).foregroundStyle(Palette.secondaryText)
        }
        Section {
            Button("Next") { history.perform { await history.addPasskey(app: app) } }
                .disabled(MessageCrypto.pin(history.pin) == nil)
        }
    }

    @ViewBuilder func showCode(_ code: String) -> some View {
        Section {
            if let link = MessageCrypto.pairLink(code) {
                PairQRCode(text: link)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
            Text(code)
                .font(.system(.largeTitle, design: .monospaced, weight: .bold))
                .textSelection(.enabled)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .accessibilityLabel(code.map(String.init).joined(separator: " "))
            HStack(spacing: 12) {
                ProgressView()
                Text(history.receiving ?? String(localized: "Waiting for your other device…"))
            }
        } header: {
            Text("Restore Your Messages").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text("Scan this with your phone, or open Messages on a device that can read your messages. It will ask you to approve this \(AccountAPI.deviceLabel). If it doesn't, open Message Settings there, then Security (Encrypted Messages on a computer), Advanced, and Approve a Device.").foregroundStyle(Palette.secondaryText)
        }
        if history.receiving != nil {
            Section {
                Button("Start Reading") { history.startReading(app: app) }
            } footer: {
                Text("You can read your newest messages now, and the rest keep arriving.").foregroundStyle(Palette.secondaryText)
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

    @ViewBuilder var enterCode: some View {
        @Bindable var history = history
        if PairScanner.hasCamera {
            Section {
                Button {
                    scanning = true
                } label: {
                    Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                }
            } footer: {
                Text("On your new device, open Messages and choose Restore Messages. Scan the QR code it shows, or type its code below.").foregroundStyle(Palette.secondaryText)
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
                Text("On your new device, open Messages and choose Restore Messages. Type the code it shows.").foregroundStyle(Palette.secondaryText)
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
