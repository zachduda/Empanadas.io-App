import SwiftUI

/// The code both friends compare, so neither takes the site's word for whose devices can read their messages.
struct VerifyFriendView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let conversation: ConversationModel
    let name: String
    @State private var found: FriendCode?
    @State private var problem: String?
    @State private var scanning = false
    @State private var scanned: String?
    @State private var mismatch = false
    @State private var unchecked = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let found {
                        comparing(found)
                    } else if let problem {
                        ContentUnavailableView {
                            Label("Couldn't Get the Code", systemImage: "lock.trianglebadge.exclamationmark")
                        } description: {
                            Text(problem)
                        } actions: {
                            Button("Try Again") { Task { await load() } }
                                .buttonStyle(.readableProminent)
                        }
                    } else {
                        ProgressView().controlSize(.large).padding(.vertical, 80)
                    }
                }
                .padding(20)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Verify \(name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await load() }
            .closesOnNavigation($scanning)
            // An alert asked for while the scanner is still closing may never show.
            .sheet(isPresented: $scanning, onDismiss: { compare() }) {
                PairScannerSheet(friend: name) { scanned = $0 }
            }
            .alert("The Codes Don't Match", isPresented: $mismatch) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Make sure \(name) has this same screen open for you, then scan again. If they still don't match, don't send anything private here.")
            }
            .alert("Couldn't Check the Codes", isPresented: $unchecked) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check your connection, then scan \(name)'s code again.")
            }
        }
    }

    @ViewBuilder
    private func comparing(_ found: FriendCode) -> some View {
        let verified = conversation.check == .verified
        if verified {
            Label("Verified", systemImage: "checkmark.shield.fill")
                .font(.headline)
                .foregroundStyle(Palette.successText)
        }
        Text(verified
             ? String(localized: "You'll be asked before a message goes to a new device of \(name)'s or yours.")
             : String(localized: "Open this same screen on \(name)'s device. If the codes match, nobody else can read your messages, not even Empanadas.io. Compare them in person or on a call, not in a message."))
            .font(.subheadline)
            .multilineTextAlignment(.center)
        PairQRCode(text: MessageCrypto.verifyLink(found.code))
        VStack(spacing: 6) {
            Text(MessageCrypto.formatDeviceCode(String(found.code.prefix(MessageCrypto.deviceCodeLength))))
            Text(MessageCrypto.formatDeviceCode(String(found.code.dropFirst(MessageCrypto.deviceCodeLength))))
        }
        .font(.title3.monospaced().weight(.semibold))
        .lineLimit(1)
        .shrinksToFitWidth(0.5)
        .speechSpellsOutCharacters()
        .accessibilityElement(children: .combine)
        if PairScanner.hasCamera {
            Button { scanning = true } label: {
                Label("Scan \(name)'s Code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
            }
            .buttonStyle(.readableProminent)
            .controlSize(.large)
        }
        if verified {
            Button("Remove Verification", role: .destructive) { conversation.setVerified(nil, app: model) }
        } else {
            Button { verify(found) } label: {
                Text("The Codes Match").frame(maxWidth: .infinity)
            }
            .buttonStyle(.readableBordered)
            .controlSize(.large)
        }
    }

    /// Whether the site answered: what shows stays when it doesn't.
    @discardableResult
    private func load() async -> Bool {
        problem = nil
        do {
            let found = try await model.account.friendCode(conversation.playerID)
            if found.code.isEmpty { problem = MessageRefusal.text("no_keys", name: name) }
            self.found = found.code.isEmpty ? nil : found
            return true
        } catch {
            guard !Task.isCancelled, found == nil else { return false }
            problem = (error as? MessageRefusal).map { MessageRefusal.text($0.reason, name: name) } ?? error.localizedDescription
            return false
        }
    }

    /// Against the devices listed now: one may have come or gone since this opened.
    private func compare() {
        guard let code = scanned else { return }
        scanned = nil
        Task {
            guard await load() else {
                unchecked = true
                return
            }
            // None now: the screen says so.
            guard let found else { return }
            if found.code == code { verify(found) } else { mismatch = true }
        }
    }

    private func verify(_ found: FriendCode) {
        Haptics.play("success")
        conversation.setVerified(found.devices, app: model)
    }
}
