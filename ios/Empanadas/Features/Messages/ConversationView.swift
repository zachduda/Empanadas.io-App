import PhotosUI
import SwiftUI
import UIKit

struct ReplySwipe: Equatable {
    var id: Int?
    var offset: CGFloat = 0
}

// MARK: - A conversation

enum DeleteConversationText {
    static func title(_ name: String, group: Bool) -> String {
        group ? String(localized: "Delete \u{201C}\(name)\u{201D}?") : String(localized: "Delete Conversation with \(name)?")
    }

    static func message(_ name: String, group: MessageGroup? = nil) -> String {
        if let group {
            return (group.isMember ? String(localized: "Remove from My Messages hides it for you only. You stay in the group, and it comes back when someone writes.")
                    : String(localized: "Remove from My Messages hides it for you only.")) + "\n\n"
                + String(localized: "Delete My Messages Too also deletes everything you sent, for everyone. This can't be undone.")
        }
        return String(localized: "Remove from My Messages hides it for you only. It comes back if you message \(name) again or they message you.") + "\n\n"
            + String(localized: "Delete My Messages Too also deletes everything you sent, for both of you. This can't be undone.")
    }
}

struct ConversationView: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.openURL) var openURL
    @Environment(\.dynamicTypeSize) var textSize
    @State var conversation: ConversationModel
    @State var screenID = UUID()
    @State var reporting: (message: DirectMessage, reason: ReportReason)?
    @State var reportNote = ""
    @State var offeringBlock = false
    @State var confirmingBlock = false
    @State var confirmingDelete = false
    @State var showingProfile = false
    /// Someone in the group.
    @State var profile: MessageGroup.Member?
    @State var groupSheet: GroupSheet?
    @State var leaving = false
    /// Messages of someone blocked that were asked for (folded until then).
    @State var unfolded: Set<Int> = []
    /// After a report: who the message was from, in a group.
    @State var reported: MessagePerson?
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
    /// Just opened: kept at the newest while its rows and the bars around it find their sizes.
    @State var settling: Bool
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
        _settling = State(initialValue: focus == nil)
    }

    enum GroupSheet: String, Identifiable {
        case info, add
        var id: String { rawValue }
    }

    var name: String { conversation.with?.username ?? String(localized: "them") }
    var group: MessageGroup? { conversation.group }

    /// What timeline() last built, and what it was built from.
    final class TimelineCache {
        struct Key: Equatable {
            /// Opened again from the start is another model, whose revisions count from 0.
            var conversation: ObjectIdentifier
            var revision: Int
            var unreadFrom: Int?
            var revealed: Int?
            var encrypted: Bool
            var unfolded: Set<Int>
            var blocked: Set<String>
        }
        var key: Key?
        var rows: [Row] = []
        var lastSent: Date?
    }

    /// A run from the same player close together, drawn as one group.
    struct Grouping: Equatable {
        var joinsPrevious = false
        var joinsNext = false
        /// In a group: who wrote it, over the first of several and beside the last.
        var named = false
        var faced = false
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
        /// From someone blocked, one after another.
        case folded([DirectMessage])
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
            case .folded(let messages): "f-\(messages.first?.id ?? 0)"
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
        .closesOnNavigation(Binding(get: { groupSheet != nil }, set: { if !$0 { groupSheet = nil } }))
        .sheet(item: $groupSheet) { sheet in
            GroupInfoView(conversation: conversation, adding: sheet == .add) {
                groupSheet = nil
                dismiss()
            }
            // A conversation opened from a profile in here is in the sheet's own stack, and needs its Back.
            .environment(\.openMessages, nil)
            .messagesCover()
        }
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
        let sub = conversation.theyAreTyping ? (group == nil ? String(localized: "typing\u{2026}") : typingText)
            : group.map { $0.isMember ? $0.countText : "" } ?? PresenceWords.seen(person.label, state: person.state)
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
        .onTapGesture { if group != nil { groupSheet = .info } }
    }

    var moreMenu: some View {
        Menu {
            if let group {
                Button { groupSheet = .info } label: {
                    Label("Group Info", systemImage: "info.circle")
                }
                if group.isMember, !group.isFull {
                    Button { groupSheet = .add } label: {
                        Label("Add People…", systemImage: "person.badge.plus")
                    }
                    .disabled(!model.isOnline)
                }
            } else {
                Button { showingProfile = true } label: {
                    Label("View Profile", systemImage: "person.crop.circle")
                }
                if conversation.canMessage { ChallengeButton(playerID: conversation.playerID) }
            }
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
                if conversation.canMessage, group == nil {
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
                if group?.isMember == true {
                    Button(role: .destructive) { leaving = true } label: {
                        Label("Leave Group", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    .disabled(!model.isOnline)
                }
                Button(role: .destructive) { confirmingDelete = true } label: {
                    Label("Delete Conversation", systemImage: "trash")
                }
                if group == nil {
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
            }
        } label: {
            if let group {
                GroupAvatar(group: group, size: 30)
            } else {
                PresenceAvatar(person: person, size: 30)
            }
        }
        .accessibilityLabel("\(name), more")
        .disabled(conversation.working)
    }
}
