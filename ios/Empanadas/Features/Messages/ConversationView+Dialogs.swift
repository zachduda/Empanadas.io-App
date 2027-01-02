import SwiftUI
import UIKit

extension ConversationView {
    var offers: some View {
        framedList
        .task(id: conversation.loaded && conversation.e2ee.on) {
            guard conversation.loaded, conversation.e2ee.on, !backupOffered, BackupAsk.mayAsk(linked: false) else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, model.isOnline, let state = try? await model.account.recoveryState(), state.available, !state.set else { return }
            backupOffered = true
            offeringBackup = true
        }
        .alert(devicesTitle, isPresented: Binding(get: { devicesDetails != nil }, set: { if !$0 { devicesDetails = nil } })) {
            Button("Got It", role: .cancel) { conversation.dismissNewDevices(app: model) }
        } message: {
            Text(devicesDetails ?? "")
        }
        .task(id: conversation.loaded && hasSealed) {
            guard conversation.loaded, hasSealed, !historyHintSeen, model.isOnline,
                  let device = try? await model.account.ownMessageKey().device, CloudRestoreAsk.mayAsk(device: device),
                  await model.account.cloudRestoreReady(), !Task.isCancelled else { return }
            CloudRestoreAsk.asked(device: device)
            offeringCloudRestore = true
        }
        .alert("Restore Your Messages From iCloud Keychain?", isPresented: $offeringCloudRestore) {
            Button("Restore") {
                historyStart = .restore
                gettingHistory = true
            }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Your Message Backup is saved in iCloud Keychain, so this \(AccountAPI.deviceLabel) can unlock your older messages without your PIN.")
        }
        .alert("Keep These Messages If You Get a New Device?", isPresented: $offeringBackup) {
            Button("Turn On") {
                historyStart = .backup
                gettingHistory = true
            }
            Button("Not Now", role: .cancel) { BackupAsk.declined() }
        } message: {
            Text("Turn on Message Backup, and a new phone or computer can restore your encrypted messages.")
        }
    }

    var dialogs: some View {
        screen
        .confirmationDialog(conversation.e2ee.on ? String(localized: "Turn Off Encryption?") : String(localized: "Turn On Encryption?"),
                            isPresented: $confirmingEncryption, titleVisibility: .visible) {
            let on = !conversation.e2ee.on
            Button(on ? String(localized: "Turn On") : String(localized: "Turn Off"), role: on ? nil : .destructive) {
                Task { await conversation.setEncrypted(on, app: model) }
            }
        } message: {
            Text(conversation.e2ee.on
                 ? String(localized: "New messages between you and \(name) will be sent without encryption, for both of you. Messages already encrypted stay that way.")
                 : String(localized: "Only you and \(name) will be able to read messages here, on your own devices. Earlier messages are encrypted too. It's on for both of you."))
        }
        .confirmationDialog(conversation.consent?.isPlain == false ? String(localized: "Send to a New Device?") : String(localized: "Send Without Encryption?"),
                            isPresented: Binding(
            get: { conversation.consent != nil },
            set: { if !$0 { conversation.consent = nil } }
        ), titleVisibility: .visible, presenting: conversation.consent) { ask in
            if !ask.isPlain { Button("Verify Again") { verifyingFriend = true } }
            Button(ask.isPlain ? String(localized: "Send as Plain Text") : String(localized: "Send Anyway"), role: .destructive) {
                Task { await conversation.agree(to: ask, app: model) }
            }
        } message: { ask in
            Text(ask.isPlain
                 ? String(localized: "This conversation was end-to-end encrypted, but Empanadas.io now says encryption is off. If you didn't expect that, cancel and check with \(name). Plain text can be read by Empanadas.io.")
                 : String(localized: "Since you verified \(name), a device or backup that can read these messages was added. If neither of you added it, someone else did. Check with \(name) another way first."))
        }
        .confirmationDialog("Delete This Message?", isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { message in
            Button("Delete for Everyone", role: .destructive) {
                Task { await conversation.delete(message, app: model) }
            }
        } message: { _ in
            Text(group == nil ? String(localized: "It will be deleted for you and \(name).") : String(localized: "It will be deleted for everyone in the group."))
        }
        .confirmationDialog(DeleteConversationText.title(name, group: group != nil), isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Remove from My Messages") { deleteConversation(deleteMine: false) }
            Button("Delete My Messages Too", role: .destructive) { deleteConversation(deleteMine: true) }
        } message: {
            Text(DeleteConversationText.message(name, group: group))
        }
        .confirmationDialog(String(localized: "Leave \(name)?"), isPresented: $leaving, titleVisibility: .visible) {
            Button("Leave Group", role: .destructive) {
                Task {
                    conversation.actionError = await conversation.leave(app: model)
                    if conversation.removed { dismiss() }
                }
            }
        } message: {
            Text(LeaveGroupText.message(runs: group.map { $0.runs(model.account.me) && $0.count > 1 } ?? false))
        }
        .confirmationDialog("Block \(name)?", isPresented: $confirmingBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) {
                Task { await conversation.setBlocked(true, app: model) }
            }
        } message: {
            Text("You won't be able to message each other or send friend requests, and you'll no longer be friends. They won't be told.")
        }
    }

    /// Every message was erased from the sheet over it: closes once that is out of the way.
    func closeErased() {
        conversation.erased()
        gettingHistory = false
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            dismiss()
        }
    }

    func deleteConversation(deleteMine: Bool) {
        Task {
            if await conversation.deleteConversation(deleteMine: deleteMine, app: model) { dismiss() }
        }
    }

    /// A friend's copy of this conversation (MessageRestore).
    var copyAlerts: some View {
        dialogs
        .alert("Ask \(name) for Their Copy?", isPresented: $askingCopy) {
            Button("Ask") { Task { await conversation.askForCopy(app: model) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(name) will be asked to send the messages here that their device can read to this \(AccountAPI.deviceLabel). Only the messages between the two of you, and only if they agree.")
        }
        .alert("Send Your Copy to \(name)?", isPresented: Binding(
            get: { reviewingCopy != nil },
            set: { if !$0 { reviewingCopy = nil } }
        ), presenting: reviewingCopy) { ask in
            TextField("XXXX-XXXX-XXXX-XXXX", text: $copyCodeTyped)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Button("Send My Copy") {
                let code = copyCodeTyped
                copyCodeTyped = ""
                Task { await conversation.sendCopy(ask, code: code, app: model) }
            }
            Button("Decline", role: .destructive) {
                copyCodeTyped = ""
                Task { await conversation.declineCopy(ask, app: model) }
            }
            Button("Later", role: .cancel) {
                copyCodeTyped = ""
                conversation.copyLater(ask.device)
            }
        } message: { ask in
            Text(copyWarning(ask))
        }
        .alert(conversation.copyNote ?? "", isPresented: Binding(
            get: { conversation.copyNote != nil },
            set: { if !$0 { conversation.copyNote = nil } }
        )) {
            Button("OK", role: .cancel) {}
        }
        .onChange(of: conversation.copyArrived) { before, now in
            // Back to 0 is the new one taking the old one's place.
            guard now > before else { return }
            let old = conversation
            conversation = old.reopened(app: model)
            conversation.carry(from: old)
            Task { await conversation.load(app: model) }
        }
    }

    var alerts: some View {
        copyAlerts
        .alert("Report This Message?", isPresented: Binding(
            get: { reporting != nil },
            set: { if !$0 { reporting = nil } }
        ), presenting: reporting) { target in
            TextField("Anything to add? (optional)", text: $reportNote)
            Button("Report", role: .destructive) {
                let note = reportNote
                reportNote = ""
                Task {
                    let filed = await conversation.report(target.message, reason: target.reason, note: note, app: model)
                    reported = target.message.sender.flatMap { group?.people[$0] }
                    if filed && !conversation.blocked && !conversation.isBlocked(target.message) { offeringBlock = true }
                }
            }
            Button("Cancel", role: .cancel) { reportNote = "" }
        } message: { target in
            let name = conversation.writer(of: target.message)
            Text(target.message.hasPhoto
                 ? String(localized: "Report it as \(target.reason.title.lowercased())? We'll take a look, at the photo too, and \(name) won't know who reported it.")
                 : String(localized: "Report it as \(target.reason.title.lowercased())? We'll take a look, and \(name) won't know who reported it."))
        }
        .alert("Thanks for Telling Us", isPresented: $offeringBlock) {
            Button("Block \(reported?.username ?? name)", role: .destructive) {
                Task { await conversation.setBlocked(true, reported?.raw, app: model) }
            }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Do you want to block \(reported?.username ?? name) too? You won't be able to message each other.")
        }
        .onChange(of: model.messagesErased) { _, _ in closeErased() }
        .closesOnNavigation($gettingHistory)
        .sheet(isPresented: $gettingHistory) {
            MessageHistoryView(start: historyStart, friend: conversation.canMessage && hasSealed && group == nil ? name : nil, onAskFriend: {
                gettingHistory = false
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    askingCopy = true
                }
            }) {
                gettingHistory = false
                historyHintSeen = true
                conversation = conversation.reopened(app: model)
                Task { await conversation.load(app: model) }
            }
            .messagesCover()
        }
        .alert("Couldn't Do That", isPresented: Binding(
            get: { conversation.actionError != nil },
            set: { if !$0 { conversation.actionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(conversation.actionError ?? "")
        }
    }
}
