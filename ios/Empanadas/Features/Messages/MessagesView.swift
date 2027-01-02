import SwiftUI
import UIKit

/// A row of the inbox or its search.
private struct MessagesLink<Label: View>: View {
    @Environment(\.openMessages) private var openMessages
    let route: MessagesRoute
    @ViewBuilder let label: Label

    var body: some View {
        if let openMessages {
            Button { openMessages(route) } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: route) { label }
        }
    }
}

// MARK: - The inbox

struct MessagesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openMessages) private var openMessages
    @State private var inbox = InboxModel()
    @State private var searchShown = false
    @State private var showsPreviews = MessagePreviews.isOn
    @State private var composing = false
    @State private var muting: Conversation?
    @State private var deletingConversation: Conversation?
    @State private var leaving: Conversation?
    @State private var search = MessageSearchModel()
    @State private var query = ""
    @State private var showingHistory = false
    @State private var inboxHistoryStart = MessageHistoryModel.Start.menu
    @State private var approvalCode = ""
    @State private var confirmingNotMe: AccountAPI.PairAsk?
    @State private var showingAbout = false
    @State private var explainingVerify = false
    @State private var unreadOnly = false

    private var listContent: some View {
        List {
            if isSearching {
                SearchResults(search: search, pending: search.searched != MessageSearchModel.trimmed(query))
            } else {
                inboxRows
            }
        }
        .listStyle(.insetGrouped)
        .overlay { if !isSearching { placeholder } }
        .searchable(text: $query, isPresented: $searchShown, prompt: "Search Messages")
        .task(id: query) { await runSearch() }
        .navigationTitle("Messages")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { composing = true } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel("New Message")
                    .disabled(!model.isOnline)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { withAnimation(.smooth) { unreadOnly.toggle() } } label: {
                    Image(systemName: unreadOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("Unread Only")
                .accessibilityAddTraits(unreadOnly ? .isSelected : [])
                .disabled(inbox.shown.isEmpty)
            }
            ToolbarItem(placement: .topBarLeading) { settingsMenu }
        }
        .refreshable {
            await inbox.load(app: model)
            Haptics.play(inbox.error == nil ? "light" : "error")
        }
        .onChange(of: model.isOnline) { _, online in
            guard online else { return }
            Task { await inbox.load(app: model) }
            if isSearching, search.offline { Task { await runSearch() } }
        }
        // The inbox itself is asked for by the polling .task below, which starts again every time this appears.
        .onAppear { inbox.refreshKept() }
        // A conversation keeps its draft as it goes, after this is back.
        .onChange(of: model.openConversation) { _, _ in inbox.refreshKept() }
        // Read or sent beside it, or one came while it shows.
        .onChange(of: [model.conversationChanges, model.unreadMessages]) { _, _ in
            if openMessages != nil || isInFront { Task { await inbox.load(app: model) } }
        }
        .onChange(of: model.removedConversation, initial: true) { _, player in
            guard let player else { return }
            model.removedConversation = nil
            inbox.removed(player)
        }
        .onChange(of: model.messagesErased) { _, _ in
            inbox.erased()
            // After an answer from before it.
            Task { await inbox.load(app: model) }
        }
        .onChange(of: model.messagesAsk, initial: true) { _, ask in
            guard let ask else { return }
            model.messagesAsk = nil
            // After the sheets the same ask closed.
            Task {
                switch ask {
                case .compose: composing = true
                case .search: searchShown = true
                case .approve(let code):
                    inboxHistoryStart = .approve(code)
                    showingHistory = true
                case .verify:
                    // An alert asked for while a sheet is still closing may never show.
                    await Dialogs.closed()
                    explainingVerify = true
                }
            }
        }
    }

    /// Not under a conversation, another tab or a game: it loads when it is back.
    private var isInFront: Bool {
        scenePhase == .active && model.selectedTab == .messages && model.messagesPath.isEmpty && model.activeGame == nil
    }

    private func setLock(_ on: Bool) {
        if on, !model.messagesLock.isAvailable() {
            inbox.actionError = String(localized: "Set a passcode for this \(AccountAPI.deviceLabel) in the Settings app first.")
            return
        }
        Task { await model.messagesLock.setOn(on) }
    }

    private func isOpen(_ conversation: Conversation) -> Bool {
        openMessages != nil && model.openConversation.map { PlayerID.same($0, conversation.with.playerID) } == true
    }

    private func delete(_ conversation: Conversation, deleteMine: Bool) {
        if isOpen(conversation) { model.messagesPath = NavigationPath() }
        Task { await inbox.delete(conversation, deleteMine: deleteMine, app: model) }
    }

    private func runSearch() async {
        let q = MessageSearchModel.trimmed(query)
        guard !q.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        await search.search(q, app: model, people: inbox.shown)
    }

    // In pieces: one long chain is more than the type checker manages.
    private var listWithDialogs: some View {
        listContent
        .confirmationDialog(muting.map { String(localized: "Mute \($0.with.username)?") } ?? "", isPresented: Binding(
            get: { muting != nil },
            set: { if !$0 { muting = nil } }
        ), titleVisibility: .visible, presenting: muting) { conversation in
            ForEach(MuteLength.allCases) { length in
                Button(length.title) { Task { await inbox.setMuted(conversation, for: length, app: model) } }
            }
        } message: { _ in
            Text("You won't be notified of new messages. They still show here, and they're not told.")
        }
        .confirmationDialog(leaving.map { String(localized: "Leave \($0.with.username)?") } ?? "", isPresented: Binding(
            get: { leaving != nil },
            set: { if !$0 { leaving = nil } }
        ), titleVisibility: .visible, presenting: leaving) { conversation in
            Button("Leave Group", role: .destructive) {
                Task {
                    let wasOpen = isOpen(conversation)
                    await inbox.leave(conversation, app: model)
                    if wasOpen, inbox.actionError == nil { model.messagesPath = NavigationPath() }
                }
            }
        } message: { _ in
            Text(LeaveGroupText.message(runs: false))
        }
        .confirmationDialog(deletingConversation.map { DeleteConversationText.title($0.with.username, group: $0.group != nil) } ?? "", isPresented: Binding(
            get: { deletingConversation != nil },
            set: { if !$0 { deletingConversation = nil } }
        ), titleVisibility: .visible, presenting: deletingConversation) { conversation in
            Button("Remove from My Messages") {
                delete(conversation, deleteMine: false)
            }
            Button("Delete My Messages Too", role: .destructive) {
                delete(conversation, deleteMine: true)
            }
        } message: { conversation in
            Text(DeleteConversationText.message(conversation.with.username, group: conversation.group))
        }
    }

    private var refreshingList: some View {
        listWithDialogs
        // Not under a game: it starts over when the game closes.
        .task(id: scenePhase == .active && model.activeGame == nil) {
            guard scenePhase == .active, model.activeGame == nil else { return }
            await inbox.load(app: model)
            while !Task.isCancelled {
                try? await Task.sleep(for: PowerMode.paced(InboxModel.pollInterval))
                guard !Task.isCancelled else { return }
                guard model.isOnline, !model.isLowDataMode else { continue }
                await inbox.load(app: model)
            }
        }
        .onChange(of: model.pairAsked) { _, _ in
            inbox.askAgain()
            Task { await inbox.load(app: model) }
        }
        .closesOnNavigation($showingHistory)
        .closesOnNavigation($showingAbout)
        .closesOnNavigation($composing)
        .sheet(isPresented: $showingHistory) {
            MessageHistoryView(start: inboxHistoryStart) { showingHistory = false; Task { await inbox.load(app: model) } }
                .messagesCover()
        }
    }

    private var listWithPairing: some View {
        refreshingList
        .alert("New Device Wants Your Messages", isPresented: showsApproval, presenting: inbox.approval) { ask in
            TextField("XXXXX-XXXXX", text: $approvalCode)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Button("Approve") {
                inbox.answer(ask)
                inboxHistoryStart = .approve(approvalCode)
                approvalCode = ""
                showingHistory = true
            }
            Button("Not Me", role: .destructive) {
                approvalCode = ""
                inbox.answer(ask)
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    confirmingNotMe = ask
                }
            }
            Button("Later", role: .cancel) {
                approvalCode = ""
                inbox.answer(ask)
            }
        } message: { ask in
            Text(approvalMessage(ask))
        }
        .confirmationDialog(removeTitle, isPresented: Binding(get: { confirmingNotMe != nil }, set: { if !$0 { confirmingNotMe = nil } }),
                            titleVisibility: .visible, presenting: confirmingNotMe) { ask in
            Button("Remove It", role: .destructive) { Task { await inbox.notMe(ask, app: model) } }
        } message: { _ in
            Text("It's signed out and won't get your messages. If you didn't try to add a device, change your password: someone may have it.")
        }
        .alert("Scan It From Your Conversation", isPresented: $explainingVerify) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("To verify a friend, open your conversation with them, choose Verify in its menu, and scan their code from there.")
        }
        .alert("Removed", isPresented: Binding(get: { inbox.removedNote != nil }, set: { if !$0 { inbox.removedNote = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(inbox.removedNote ?? "")
        }
    }

    var body: some View {
        listWithPairing
        .fullScreenCover(isPresented: $showingAbout) {
            AboutMessagesView { showingAbout = false }
        }
        .sheet(isPresented: $composing) {
            NewMessageSheet { person in
                composing = false
                let route = MessagesRoute.conversation(id: person.playerID, name: person.username)
                if let openMessages { openMessages(route) } else { model.messagesPath.append(route) }
            }
            // A conversation opened from a profile in here is in the sheet's own stack, and needs its Back.
            .environment(\.openMessages, nil)
            .messagesCover()
        }
        .alert("Couldn't Do That", isPresented: Binding(
            get: { inbox.actionError != nil },
            set: { if !$0 { inbox.actionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(inbox.actionError ?? "")
        }
    }

    private var showsApproval: Binding<Bool> {
        Binding(get: { inbox.approval != nil && !showingHistory && confirmingNotMe == nil },
                set: { if !$0, let ask = inbox.approval { inbox.answer(ask) } })
    }

    private func approvalMessage(_ ask: AccountAPI.PairAsk) -> String {
        let device = ask.label.isEmpty ? String(localized: "A new device") : ask.label
        let message = String(localized: "“\(device)” is asking to read your encrypted messages. Enter the code it shows to approve.")
        guard PairScanner.hasCamera else { return message }
        return message + " " + String(localized: "Or leave it empty to scan its QR code.")
    }

    private var removeTitle: String {
        let label = confirmingNotMe.map { $0.label.isEmpty ? AccountAPI.unnamedDevice : $0.label } ?? ""
        return String(localized: "Remove \(label)?")
    }

    /// Turned off, nobody sees that from them and they don't see it from others. The rest is in Encrypted Messages.
    private var settingsMenu: some View {
        Menu {
            Section("Message Settings") {
                Toggle(isOn: Binding(get: { inbox.settings.readReceipts },
                                     set: { on in Task { await inbox.setSettings(readReceipts: on, app: model) } })) {
                    Label("Read Receipts", systemImage: "checkmark.message")
                }
                Toggle(isOn: Binding(get: { inbox.settings.typing },
                                     set: { on in Task { await inbox.setSettings(typing: on, app: model) } })) {
                    Label("Typing Status", systemImage: "ellipsis.message")
                }
            }
            .disabled(!model.isOnline || inbox.inbox == nil)
            Section("On This \(AccountAPI.deviceLabel)") {
                Toggle(isOn: Binding(get: { showsPreviews && !model.messagesLock.isOn }, set: { on in
                    showsPreviews = on
                    MessagePreviews.isOn = on
                })) {
                    Label("Show Messages in Notifications", systemImage: "text.bubble")
                }
                .disabled(model.messagesLock.isOn)
                Toggle(isOn: Binding(get: { model.messagesLock.isOn }, set: { on in setLock(on) })) {
                    Label("Require \(MessagesLock.method)", systemImage: "lock.shield")
                }
            }
            Section {
                Button {
                    inboxHistoryStart = .menu
                    showingHistory = true
                } label: {
                    Label {
                        Text("Security")
                    } icon: {
                        Image(systemName: "lock")
                    }
                    .accessibilityLabel("Message Security")
                }
                .disabled(!model.isOnline || inbox.inbox == nil)
                Button { showingAbout = true } label: {
                    Label {
                        Text("About")
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("About Messages")
                }
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .font(.subheadline)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .accessibilityLabel("Message Settings")
    }

    private var asksForNotifications: Bool {
        PushNotifications.shared.permission == .notAsked && inbox.inbox != nil
    }

    private var isEmpty: Bool {
        guard let data = inbox.inbox else { return false }
        return data.conversations.isEmpty && data.blocked.isEmpty
    }

    private var emptyInbox: some View {
        ContentUnavailableView {
            Label("Don't Be Shy!", systemImage: "bubble.left.and.bubble.right")
        } description: {
            Text("Find friends, play games, and chat it up!")
        } actions: {
            Button("New Message") { composing = true }
                .buttonStyle(.readableProminent)
                .disabled(!model.isOnline)
        }
    }

    @ViewBuilder private var inboxRows: some View {
        if asksForNotifications {
            Section {
                NotificationsCard()
            }
            if isEmpty {
                Section {
                    emptyInbox
                }
                .listRowBackground(Color.clear)
            }
        }
        if let data = inbox.inbox {
            if inbox.error != nil {
                Section {
                    Label(model.isOnline ? String(localized: "Weak Connection") : String(localized: "Unable to fetch new messages, here's what's available on this \(AccountAPI.deviceLabel)."),
                          systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
                        .font(.footnote)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
            if !data.conversations.isEmpty {
                Section {
                    ForEach(listed) { conversation in
                        conversationRow(conversation, asked: data.restoreAsks.contains(PlayerID.raw(conversation.with.playerID) ?? ""))
                    }
                    if unreadOnly && listed.isEmpty {
                        Text(inbox.hasMore ? String(localized: "No unread messages in your latest conversations.") : String(localized: "No unread messages."))
                            .foregroundStyle(Palette.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 16)
                    }
                    if inbox.hasMore {
                        Button {
                            Task { await inbox.loadOlder(app: model) }
                        } label: {
                            HStack {
                                Text("Show Older Conversations")
                                if inbox.isLoadingOlder {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(inbox.isLoadingOlder || !model.isOnline)
                    }
                }
            }
            if !data.blocked.isEmpty {
                Section {
                    ForEach(data.blocked, id: \.playerID) { person in
                        HStack(spacing: 12) {
                            Avatar(url: person.pictureURL, size: 36)
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 12) {
                                    Text(person.username)
                                    Spacer(minLength: 0)
                                    unblockButton(person)
                                }
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(person.username)
                                    unblockButton(person)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Blocked").foregroundStyle(Palette.secondaryText)
                } footer: {
                    Text(data.blocked.count == 1 ? String(localized: "You can't message this person while they are blocked.")
                                                 : String(localized: "You can't message these people while they are blocked.")).foregroundStyle(Palette.secondaryText)
                }
            }
        }
    }

    @ViewBuilder
    private func unblockButton(_ person: MessagePerson) -> some View {
        if inbox.working == person.playerID {
            ProgressView()
        } else {
            Button("Unblock") { Task { await inbox.unblock(person, app: model) } }
                .buttonStyle(.readableBordered)
                .controlSize(.small)
                .disabled(inbox.working != nil)
        }
    }

    /// The open one stays, or it would go from beside its conversation as it is read.
    private var listed: [Conversation] {
        unreadOnly ? inbox.shown.filter { $0.unread > 0 || isOpen($0) } : inbox.shown
    }

    private func conversationRow(_ conversation: Conversation, asked: Bool) -> some View {
        let kept = MessageDrafts.conversation(conversation.with.playerID)
        return MessagesLink(route: .conversation(id: conversation.with.playerID, name: conversation.with.username)) {
            ConversationRow(conversation: model.isOnline && inbox.error == nil ? conversation : conversation.withoutPresence, draft: inbox.drafts[kept], unsent: inbox.unsent.contains(kept),
                            asked: asked, pinned: inbox.isPinned(conversation))
        }
        .disabled(conversation.with.playerID.isEmpty)
        .listRowBackground(isOpen(conversation) ? Palette.accent.opacity(0.14) : nil)
        .contextMenu {
            if conversation.canMessage, conversation.group == nil { ChallengeButton(playerID: conversation.with.playerID) }
            readButton(conversation)
            pinButton(conversation)
            muteButton(conversation)
            if conversation.group?.isMember == true {
                Button(role: .destructive) { leaving = conversation } label: {
                    Label("Leave Group", systemImage: "rectangle.portrait.and.arrow.right")
                }
            }
            Button(role: .destructive) { deletingConversation = conversation } label: {
                Label("Delete Conversation", systemImage: "trash")
            }
        }
        .keepsSidewaysDrags()
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            // No destructive role: the row would go before the question is answered.
            Button { deletingConversation = conversation } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(.red)
            muteButton(conversation)
                .tint(.indigo)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            readButton(conversation)
                .tint(Palette.accent)
            pinButton(conversation)
                .tint(.orange)
        }
    }

    @ViewBuilder
    private func readButton(_ conversation: Conversation) -> some View {
        if conversation.unread > 0 {
            Button {
                Task { await inbox.markRead(conversation, app: model) }
            } label: {
                Label("Mark as Read", systemImage: "envelope.open")
            }
        } else {
            Button {
                // Left open, it would be read again.
                if isOpen(conversation) { model.messagesPath = NavigationPath() }
                Task { await inbox.markUnread(conversation, app: model) }
            } label: {
                Label("Mark as Unread", systemImage: "envelope.badge")
            }
        }
    }

    private func pinButton(_ conversation: Conversation) -> some View {
        let on = inbox.isPinned(conversation)
        return Button {
            withAnimation(.smooth) { inbox.setPinned(conversation, !on) }
        } label: {
            Label(on ? String(localized: "Unpin") : String(localized: "Pin"), systemImage: on ? "pin.slash" : "pin")
        }
    }

    @ViewBuilder
    private func muteButton(_ conversation: Conversation) -> some View {
        if conversation.isMuted {
            Button {
                Task { await inbox.setMuted(conversation, for: nil, app: model) }
            } label: {
                Label("Unmute", systemImage: "bell")
            }
        } else {
            Button { muting = conversation } label: {
                Label("Mute", systemImage: "bell.slash")
            }
        }
    }

    private var isSearching: Bool { !MessageSearchModel.trimmed(query).isEmpty }

    @ViewBuilder
    private var placeholder: some View {
        if inbox.inbox != nil {
            if isEmpty && !asksForNotifications {
                emptyInbox
            }
        } else if let error = inbox.error {
            ContentUnavailableView {
                Label(model.isOnline ? String(localized: "Couldn't Load Messages") : String(localized: "You're Offline"),
                      systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
            } description: {
                Text(model.isOnline ? error.localizedDescription : String(localized: "Your messages show up here once you're back online."))
            } actions: {
                if model.isOnline {
                    Button("Try Again") { Task { await inbox.load(app: model) } }
                        .buttonStyle(.readableProminent)
                }
            }
        } else {
            ProgressView()
                .controlSize(.large)
        }
    }
}

private struct ConversationRow: View {
    let conversation: Conversation
    var draft: String?
    var unsent = false
    var asked = false
    var pinned = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let stacked = textSize.isAccessibilitySize
        HStack(spacing: 12) {
            if let group = conversation.group {
                GroupAvatar(group: group, size: 46, ring: Color(uiColor: .secondarySystemGroupedBackground))
            } else {
                PresenceAvatar(person: conversation.with, size: 46, ring: Color(uiColor: .secondarySystemGroupedBackground))
            }
            VStack(alignment: .leading, spacing: 3) {
                NameAndTime {
                    HStack(alignment: .firstTextBaseline) {
                        WholeWords(conversation.with.username)
                            .font(.body.weight(.semibold))
                            .oneLineUntilLargeText()
                        if pinned {
                            Image(systemName: "pin.fill")
                                .font(.caption)
                                .foregroundStyle(Palette.secondaryText)
                                .accessibilityLabel("Pinned")
                        }
                        if conversation.isMuted {
                            Image(systemName: "bell.slash.fill")
                                .font(.caption)
                                .foregroundStyle(Palette.secondaryText)
                                .accessibilityLabel("Muted")
                        }
                    }
                } time: {
                    if let sent = conversation.last.sent {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(MessageTime.short(sent, now: context.date))
                        }
                    }
                }
                HStack(alignment: .top) {
                    if asked {
                        Text("Asked for your copy of your messages")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Palette.dangerText)
                            .lineLimit(stacked ? nil : 2)
                    } else if let draft, !draft.isEmpty, conversation.unread == 0 || conversation.markedUnread {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text("Draft: ")
                                .fontWeight(.semibold)
                                .foregroundStyle(Palette.dangerText)
                            Text(verbatim: draft.split(whereSeparator: \.isNewline).joined(separator: " "))
                                .foregroundStyle(Palette.secondaryText)
                        }
                        .font(.subheadline)
                        .lineLimit(1)
                    } else {
                        Text(verbatim: conversation.shownLast)
                            .font(.subheadline.weight(conversation.unread > 0 ? .semibold : .regular))
                            .foregroundStyle(conversation.unread > 0 ? Color.primary : Palette.secondaryText)
                            .lineLimit(stacked ? 3 : 2)
                    }
                    Spacer(minLength: 10)
                    if unsent {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(Palette.dangerText)
                            .accessibilityLabel("Message not sent")
                    }
                    if conversation.markedUnread {
                        Image(systemName: "circle.fill")
                            .font(.caption)
                            .foregroundStyle(conversation.isMuted ? Palette.quietBadge : Color.myBubble)
                            .accessibilityHidden(true)
                    } else if conversation.unread > 0 {
                        Text("\(conversation.unread)")
                            .font(.caption.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(conversation.isMuted ? Palette.quietBadge : Color.myBubble))
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityValue(unreadText)
    }

    private var unreadText: String {
        if conversation.markedUnread { return String(localized: "Marked unread") }
        return conversation.unread > 0 ? String(localized: "\(conversation.unread) unread") : ""
    }
}

/// The time under the name at the accessibility sizes, where beside it both break mid-word.
private struct NameAndTime<Name: View, Time: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let time: Time
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let stacked = textSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        layout {
            name
            if !stacked { Spacer(minLength: 6) }
            time
                .font(.caption)
                .foregroundStyle(Palette.secondaryText)
                .fixedSize(horizontal: !stacked, vertical: true)
        }
    }
}

/// Its own view, so typing only rebuilds it when the search it shows changes.
private struct SearchResults: View {
    @Environment(AppModel.self) private var model
    let search: MessageSearchModel
    let pending: Bool

    private var notes: [String] {
        var out: [String] = []
        if search.offline {
            out.append(model.isOnline ? String(localized: "Couldn't search on Empanadas.io. Showing encrypted messages found on this \(AccountAPI.deviceLabel).")
                                      : String(localized: "You're offline. Showing encrypted messages found on this \(AccountAPI.deviceLabel)."))
        }
        if search.moreFailed { out.append(String(localized: "Couldn't load more results. Try again.")) }
        if search.tooShort { out.append(String(localized: "Type a longer word to search every conversation.")) }
        if search.indexing { out.append(String(localized: "Still looking through encrypted conversations on this \(AccountAPI.deviceLabel)\u{2026}")) }
        if search.unsearchable > 0 { out.append(String(localized: "\(search.unsearchable) encrypted messages from before this \(AccountAPI.deviceLabel) had a key can't be searched here.")) }
        return out
    }

    var body: some View {
        if !search.hits.isEmpty {
            Section {
                ForEach(search.hits) { hit in
                    MessagesLink(route: .message(id: hit.person.playerID, name: hit.person.username, messageID: hit.id)) {
                        SearchHitRow(hit: hit, terms: search.terms)
                    }
                    .disabled(hit.person.playerID.isEmpty)
                }
                if search.hasMore {
                    Button {
                        Task { await search.loadMore(app: model) }
                    } label: {
                        HStack {
                            Text("More Results")
                            if search.isLoadingMore {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(search.isLoadingMore || !model.isOnline)
                }
            } footer: {
                if !notes.isEmpty { Text(notes.joined(separator: "\n")).foregroundStyle(Palette.secondaryText) }
            }
        } else if search.isSearching || pending {
            Section {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
        } else {
            Section {
                Text("No messages found.")
                    .foregroundStyle(Palette.secondaryText)
            } footer: {
                if !notes.isEmpty { Text(notes.joined(separator: "\n")).foregroundStyle(Palette.secondaryText) }
            }
        }
    }
}

private struct SearchHitRow: View {
    let hit: MessageSearchModel.Hit
    let terms: [String]
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let group = hit.group {
                GroupAvatar(group: group, size: 40, ring: Color(uiColor: .secondarySystemGroupedBackground))
            } else {
                Avatar(url: hit.person.pictureURL, size: 40)
            }
            VStack(alignment: .leading, spacing: 3) {
                NameAndTime {
                    WholeWords(hit.person.username)
                        .font(.body.weight(.semibold))
                        .oneLineUntilLargeText()
                } time: {
                    if let sent = hit.message.sent {
                        Text(MessageTime.short(sent, now: .now))
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if hit.onDevice {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(Palette.secondaryText)
                            .accessibilityLabel("Encrypted, found on this \(AccountAPI.deviceLabel)")
                    }
                    Text((hit.message.fromMe ? AttributedString(String(localized: "You: ")) : AttributedString(hit.writer.map { $0 + ": " } ?? ""))
                         + MessageSearchModel.marked(MessageText.line(hit.message.text), terms: terms))
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(textSize.isAccessibilitySize ? 3 : 2)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct PresenceAvatar: View {
    let person: MessagePerson
    var size: CGFloat = 40
    var ring = Color(uiColor: .systemBackground)

    var body: some View {
        Avatar(url: person.pictureURL, size: size)
            .overlay(alignment: .bottomTrailing) {
                if let state = person.state, state == "online" || state == "idle" {
                    PresenceDot(state: state)
                        .frame(width: size * 0.28, height: size * 0.28)
                        .overlay(Circle().stroke(ring, lineWidth: 2))
                        .accessibilityLabel(PresenceWords.seen(person.label, state: state) ?? PresenceDot.name(for: state))
                }
            }
    }
}

/// In the inbox, until they've answered the system's question.
private struct NotificationsCard: View {
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RowOrStack(spacing: 8) {
                Image(systemName: "bell.badge.fill")
                    .symbolRenderingMode(.multicolor)
                    .accessibilityHidden(true)
                Text("Know when friends message you")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.headline)
            Text("Get a notification for each new message, and reply right from it, even when the app is closed.")
                .font(.subheadline)
                .foregroundStyle(Palette.secondaryText)
            Button {
                asking = true
                Task {
                    await PushNotifications.shared.requestPermission()
                    asking = false
                }
            } label: {
                Text("Turn On Notifications")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.readableProminent)
            .disabled(asking)
            .padding(.top, 4)
        }
        .padding(.vertical, 8)
    }
}
