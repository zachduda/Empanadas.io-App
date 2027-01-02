import PhotosUI
import SwiftUI
import UIKit

struct ReplySwipe: Equatable {
    var id: Int?
    var offset: CGFloat = 0
}

// MARK: - A conversation

enum DeleteConversationText {
    static func message(_ name: String) -> String {
        String(localized: "Remove from My Messages hides it for you only. It comes back if you message \(name) again or they message you.") + "\n\n"
            + String(localized: "Delete My Messages Too also deletes everything you sent, for both of you. This can't be undone.")
    }
}

struct ConversationView: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.openURL) var openURL
    @Environment(\.dynamicTypeSize) var textSize
    @Environment(\.verticalSizeClass) var height
    @State var conversation: ConversationModel
    @State var screenID = UUID()
    @State var reporting: (message: DirectMessage, reason: ReportReason)?
    @State var reportNote = ""
    @State var offeringBlock = false
    @State var confirmingBlock = false
    @State var confirmingDelete = false
    @State var showingProfile = false
    @State var deleting: DirectMessage?
    @State var confirmingEncryption = false
    @State var verifyingFriend = false
    @State var gettingHistory = false
    @State var historyStart = MessageHistoryModel.Start.restore
    @State var historyHintSeen = false
    @State var askingCopy = false
    @State var reviewingCopy: MessageRestore.Theirs?
    @State var copyCodeTyped = ""
    @State var offeringBackup = false
    @State var backupOffered = false
    @State var offeringCloudRestore = false
    @State var devicesDetails: String?
    @State var reactingTo: DirectMessage?
    /// What comes in is scrolled to.
    @State var atEnd = true
    /// The pill that goes down to it says how many.
    @State var newBelow = 0
    @State var revealed: Int?
    /// Lets go by itself when the system takes the touch, which never reaches onEnded.
    @GestureState(resetTransaction: Transaction(animation: .snappy)) var swipe = ReplySwipe()
    @State var jumpTo: Int?
    /// Outlined for a moment, to tell which one it was.
    @State var jumpedTo: Int?
    /// The message to walk back to once it loads.
    @State var focus: Int?
    /// The message rows last built (timeline). A class, so filling it in while drawing isn't a state change.
    @State var timelineCache = TimelineCache()
    @State var choosingPhotos = false
    @State var chosenPhotos: [PhotosPickerItem] = []
    @State var takingPhoto = false
    @State var cameraNotAllowed = false
    @State var canPastePhoto = false
    @State var viewingPhoto: DirectMessage?
    @FocusState var typing: Bool

    init(id: String, name: String?, focus: Int? = nil) {
        _conversation = State(initialValue: ConversationModel(playerID: id, name: name))
        _focus = State(initialValue: focus)
    }

    var name: String { conversation.with?.username ?? String(localized: "them") }

    /// What timeline() last built, and what it was built from.
    final class TimelineCache {
        struct Key: Equatable {
            /// Opened again from the start is another model, whose revisions count from 0.
            var conversation: ObjectIdentifier
            var revision: Int
            var unreadFrom: Int?
            var revealed: Int?
            var encrypted: Bool
        }
        var key: Key?
        var rows: [Row] = []
        var lastSent: Date?
    }

    /// A run from the same player close together, drawn as one group.
    struct Grouping: Equatable {
        var joinsPrevious = false
        var joinsNext = false
        /// A run's are under its last.
        var notes: [MessageNote] = []
    }

    enum Row: Identifiable {
        case encrypted
        case devices(NewDevices)
        case unverified(theirs: Bool)
        case history
        case copy
        case day(Date)
        case gap(Date)
        case unread
        case event(DirectMessage)
        case message(DirectMessage, Grouping)
        case pending(PendingMessage)
        case newer
        case seen
        case typing

        var id: String {
            switch self {
            case .encrypted: "encrypted"
            case .devices: "devices"
            case .unverified: "unverified"
            case .history: "history"
            case .copy: "copy"
            case .day(let date): "day-\(date.timeIntervalSince1970)"
            case .gap(let date): "gap-\(date.timeIntervalSince1970)"
            case .unread: "unread"
            case .event(let message): "e-\(message.id)"
            case .message(let message, _): "m-\(message.id)"
            case .pending(let message): "p-\(message.id)"
            case .newer: "newer"
            case .seen: "seen"
            case .typing: "typing"
            }
        }
    }

    /// Not under a game, which leaves this screen "appeared": nothing read or polled for while it's up.
    var isShowing: Bool { scenePhase == .active && model.activeGame == nil }

    var screen: some View {
        offers
        .task(id: isShowing) {
            guard isShowing else { return }
            while !Task.isCancelled {
                // Until the site has answered (opened offline on the kept copy), the newest page.
                if conversation.isFresh {
                    await conversation.poll(app: model)
                } else {
                    await conversation.load(app: model)
                }
                try? await Task.sleep(for: PowerMode.paced(conversation.nextPoll(lowData: model.isLowDataMode)))
            }
        }
        .onChange(of: model.activeGame == nil) { _, closed in
            guard closed, model.openConversation == conversation.playerID else { return }
            conversation.appeared(app: model)
            takeUnsentReply()
        }
        .onChange(of: model.openConversationNudges) { _, _ in
            takeUnsentReply()
            conversation.noteActivity()
            Task { await conversation.poll(app: model) }
        }
    }

    func takeUnsentReply() {
        guard let reply = model.takeUnsentReply(for: conversation.playerID) else { return }
        conversation.restoreReply(reply.text, nonce: reply.nonce)
    }

    var body: some View {
        photoScreens
        .closesOnNavigation($verifyingFriend)
        .sheet(isPresented: $verifyingFriend) { VerifyFriendView(conversation: conversation, name: name).messagesCover() }
        .closesOnNavigation(Binding(get: { reactingTo != nil }, set: { if !$0 { reactingTo = nil } }))
        .sheet(item: $reactingTo) { message in
            ReactionPicker(mine: message.reactions.mine) { emoji in
                Task { await conversation.react(message, emoji: emoji, app: model) }
            }
        }
    }

    /// Whether they're online isn't known without a connection.
    private var person: MessagePerson {
        let person = conversation.with ?? MessagePerson(playerID: conversation.playerID, username: "")
        return model.isOnline && !conversation.offline ? person : person.withoutPresence
    }

    var titleView: some View {
        let sub = conversation.theyAreTyping ? String(localized: "typing\u{2026}") : PresenceWords.seen(person.label, state: person.state)
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(conversation.title)
                    .font(.headline)
                    .lineLimit(1)
                if conversation.isMuted {
                    Image(systemName: "bell.slash.fill")
                        .font(.caption)
                        .foregroundStyle(Palette.secondaryText)
                        .accessibilityLabel(conversation.muted?.text ?? String(localized: "Muted"))
                }
                if conversation.loaded && conversation.e2ee.on {
                    let verified = conversation.check == .verified
                    Image(systemName: verified ? "checkmark.shield.fill" : "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(Palette.secondaryText)
                        .accessibilityLabel(verified ? String(localized: "End-to-end encrypted and verified") : String(localized: "End-to-end encrypted"))
                }
            }
            if let sub, !sub.isEmpty {
                Text(sub)
                    .font(.caption2)
                    .foregroundStyle(conversation.theyAreTyping ? Palette.accent : Palette.secondaryText)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
        }
        .animation(.smooth, value: sub)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    var moreMenu: some View {
        Menu {
            Button { showingProfile = true } label: {
                Label("View Profile", systemImage: "person.crop.circle")
            }
            if conversation.canMessage { ChallengeButton(playerID: conversation.playerID) }
            if conversation.loaded {
                if conversation.isMuted {
                    Button { Task { await conversation.setMuted(nil, app: model) } } label: {
                        Label("Unmute", systemImage: "bell")
                        Text(conversation.muted?.text ?? String(localized: "Muted"))
                    }
                } else {
                    Menu {
                        ForEach(MuteLength.allCases) { length in
                            Button(length.title) { Task { await conversation.setMuted(length, app: model) } }
                        }
                    } label: {
                        Label("Mute Notifications", systemImage: "bell.slash")
                    }
                }
                // Neither can change it for the other once they can't message.
                if conversation.canMessage {
                    Button { confirmingEncryption = true } label: {
                        Label(conversation.e2ee.on ? String(localized: "Turn Off Encryption") : String(localized: "Turn On Encryption"),
                              systemImage: conversation.e2ee.on ? "lock.open" : "lock")
                    }
                    if conversation.e2ee.on {
                        Button { verifyingFriend = true } label: {
                            Label("Verify \(name)", systemImage: "checkmark.shield")
                            if conversation.check == .verified { Text("Verified") }
                        }
                    }
                }
                Button(role: .destructive) { confirmingDelete = true } label: {
                    Label("Delete Conversation", systemImage: "trash")
                }
                if conversation.blocked {
                    Button { Task { await conversation.setBlocked(false, app: model) } } label: {
                        Label("Unblock \(name)", systemImage: "hand.raised.slash")
                    }
                } else {
                    Button(role: .destructive) { confirmingBlock = true } label: {
                        Label("Block \(name)", systemImage: "hand.raised")
                    }
                }
            }
        } label: {
            PresenceAvatar(person: person, size: 30)
        }
        .accessibilityLabel("\(name), more")
        .disabled(conversation.working)
    }
}
