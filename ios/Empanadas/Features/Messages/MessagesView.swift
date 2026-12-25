import SwiftUI
import UIKit

extension View {
    /// profileDestinations() adds it, so every stack that shows a profile can show a conversation too.
    func messagesDestinations() -> some View {
        navigationDestination(for: MessagesRoute.self) { route in
            MessagesGate {
                switch route {
                case .conversation(let id, let name): ConversationView(id: id, name: name)
                case .message(let id, let name, let messageID): ConversationView(id: id, name: name, focus: messageID)
                }
            }
            // A friend's link only opens screens the app draws, never a page in the signed-in web sheet.
            .postLinks(webSheet: false)
            // Another picked beside the inbox takes this one's place in the stack: it starts over.
            .id(route)
            .modifier(HidesFirstBack())
        }
    }
}

private struct OpenMessagesKey: EnvironmentKey {
    static let defaultValue: (@MainActor (MessagesRoute) -> Void)? = nil
}

extension EnvironmentValues {
    /// Set where the inbox has the conversation beside it (MessagesTab): opens it there rather than over the inbox.
    var openMessages: (@MainActor (MessagesRoute) -> Void)? {
        get { self[OpenMessagesKey.self] }
        set { self[OpenMessagesKey.self] = newValue }
    }
}

private struct HidesFirstBack: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.openMessages) private var openMessages

    func body(content: Content) -> some View {
        content.navigationBarBackButtonHidden(openMessages != nil && model.messagesPath.count <= 1)
    }
}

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

/// The inbox, with the conversation beside it where there is room: a full-width iPad window, or a Mac.
struct MessagesTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var sideBySide: Bool { sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        MessagesGate(tab: .messages) {
            if sideBySide { split } else { stack }
        }
        .onChange(of: sideBySide, initial: true) { _, beside in model.messagesSideBySide = beside }
    }

    private var stack: some View {
        @Bindable var model = model
        return NavigationStack(path: $model.messagesPath) {
            destinations(MessagesView().glassNavigationBar())
        }
    }

    private var split: some View {
        @Bindable var model = model
        return NavigationSplitView(columnVisibility: .constant(.all)) {
            MessagesView()
                .glassNavigationBar()
                .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 420)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            NavigationStack(path: $model.messagesPath) {
                destinations(noneOpen)
            }
            .keepsSidewaysDrags()
        }
        .navigationSplitViewStyle(.balanced)
        .environment(\.openMessages) { route in
            var path = NavigationPath()
            path.append(route)
            model.messagesPath = path
        }
    }

    private var noneOpen: some View {
        ContentUnavailableView("No Conversation Open", systemImage: "bubble.left.and.bubble.right",
                               description: Text("Pick one to read it here."))
    }

    private func destinations(_ root: some View) -> some View {
        root
            .navigationDestination(for: WebLink.self) { link in
                WebDestination(url: link.url, title: link.title, interceptsRoutes: true)
            }
            .profileDestinations()
    }
}

enum MessageTime {
    /// As the website and desktop app write it: the time today, the weekday this week, the date before (with the year when not this one).
    static func short(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if now.timeIntervalSince(date) < 60 { return "Now" }
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day {
            if days == 1 { return "Yesterday" }
            if days < 7 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        }
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) {
            return date.formatted(.dateTime.month(.abbreviated).day().year())
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func gap(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func day(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) {
            return date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
        }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    static let gapAfter: TimeInterval = 15 * 60

    static func seen(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Seen" }
        let calendar = Calendar.current
        if now.timeIntervalSince(date) < 60 { return "Seen just now" }
        if calendar.isDate(date, inSameDayAs: now) { return "Seen " + date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Seen yesterday" }
        return "Seen " + date.formatted(.dateTime.month(.abbreviated).day())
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
    @State private var search = MessageSearchModel()
    @State private var query = ""
    @State private var showingHistory = false
    @State private var inboxHistoryStart = MessageHistoryModel.Start.menu
    @State private var approvalCode = ""
    @State private var confirmingNotMe: AccountAPI.PairAsk?
    @State private var showingAbout = false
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
        .refreshable { await inbox.load(app: model) }
        // The inbox itself is asked for by the polling .task below, which starts again every time this appears.
        .onAppear { inbox.refreshKept() }
        // A conversation keeps its draft as it goes, after this is back.
        .onChange(of: model.openConversation) { _, _ in inbox.refreshKept() }
        // Read or sent beside it.
        .onChange(of: [model.conversationChanges, model.unreadMessages]) { _, _ in
            if openMessages != nil { Task { await inbox.load(app: model) } }
        }
        .onChange(of: model.removedConversation, initial: true) { _, player in
            guard let player else { return }
            model.removedConversation = nil
            inbox.removed(player)
        }
        .onChange(of: model.messagesAsk, initial: true) { _, ask in
            guard let ask else { return }
            model.messagesAsk = nil
            // After the sheets the same ask closed.
            Task {
                switch ask {
                case .compose: composing = true
                case .search: searchShown = true
                }
            }
        }
    }

    private func setLock(_ on: Bool) {
        if on, !model.messagesLock.isAvailable() {
            inbox.actionError = "Set a passcode for this \(AccountAPI.deviceLabel) in the Settings app first."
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

    var body: some View {
        listContent
        .confirmationDialog(muting.map { "Mute \($0.with.username)?" } ?? "", isPresented: Binding(
            get: { muting != nil },
            set: { if !$0 { muting = nil } }
        ), titleVisibility: .visible, presenting: muting) { conversation in
            ForEach(MuteLength.allCases) { length in
                Button(length.title) { Task { await inbox.setMuted(conversation, for: length, app: model) } }
            }
        } message: { _ in
            Text("You won't be notified of new messages. They still show here, and they're not told.")
        }
        .confirmationDialog(deletingConversation.map { "Delete Conversation with \($0.with.username)?" } ?? "", isPresented: Binding(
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
            Text(DeleteConversationText.message(conversation.with.username))
        }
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
        }
        .alert("New Device Wants Your Messages",
               isPresented: Binding(get: { inbox.approval != nil && !showingHistory && confirmingNotMe == nil },
                                    set: { if !$0, let ask = inbox.approval { inbox.answer(ask) } }),
               presenting: inbox.approval) { ask in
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
            Text("“\(ask.label.isEmpty ? "A new device" : ask.label)” is asking to read your encrypted messages. Enter the code it shows to approve."
                + (PairScanner.hasCamera ? " Or leave it empty to scan its QR code." : ""))
        }
        .confirmationDialog("Remove \(confirmingNotMe.map { $0.label.isEmpty ? "This Device" : $0.label } ?? "")?",
                            isPresented: Binding(get: { confirmingNotMe != nil }, set: { if !$0 { confirmingNotMe = nil } }),
                            titleVisibility: .visible, presenting: confirmingNotMe) { ask in
            Button("Remove It", role: .destructive) { Task { await inbox.notMe(ask, app: model) } }
        } message: { _ in
            Text("It's signed out and won't get your messages. If you didn't try to add a device, change your password: someone may have it.")
        }
        .alert("Removed", isPresented: Binding(get: { inbox.removedNote != nil }, set: { if !$0 { inbox.removedNote = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(inbox.removedNote ?? "")
        }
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
                .buttonStyle(.borderedProminent)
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
                    Label(model.isOnline ? "Weak Connection" : "Unable to fetch new messages, here's what's available on this \(AccountAPI.deviceLabel).",
                          systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if !data.conversations.isEmpty {
                Section {
                    ForEach(listed) { conversation in
                        conversationRow(conversation, asked: data.restoreAsks.contains(PlayerID.raw(conversation.with.playerID) ?? ""))
                    }
                    if unreadOnly && listed.isEmpty {
                        Text("No unread messages\(inbox.hasMore ? " in your latest conversations" : "").")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 16)
                    }
                    if inbox.hasMore {
                        Button {
                            Task { await inbox.loadOlder(app: model) }
                        } label: {
                            HStack {
                                Text("Load Older Messages")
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
                            Text(person.username)
                                .oneLineUntilLargeText()
                            Spacer(minLength: 12)
                            if inbox.working == person.playerID {
                                ProgressView()
                            } else {
                                Button("Unblock") { Task { await inbox.unblock(person, app: model) } }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(inbox.working != nil)
                            }
                        }
                    }
                } header: {
                    Text("Blocked")
                } footer: {
                    Text("You can't message this person while they are blocked.")
                }
            }
        }
    }

    /// The open one stays, or it would go from beside its conversation as it is read.
    private var listed: [Conversation] {
        unreadOnly ? inbox.shown.filter { $0.unread > 0 || isOpen($0) } : inbox.shown
    }

    private func conversationRow(_ conversation: Conversation, asked: Bool) -> some View {
        let kept = MessageDrafts.conversation(conversation.with.playerID)
        return MessagesLink(route: .conversation(id: conversation.with.playerID, name: conversation.with.username)) {
            ConversationRow(conversation: conversation, draft: inbox.drafts[kept], unsent: inbox.unsent.contains(kept),
                            asked: asked, pinned: inbox.isPinned(conversation))
        }
        .disabled(conversation.with.playerID.isEmpty)
        .listRowBackground(isOpen(conversation) ? Color.accentColor.opacity(0.14) : nil)
        .contextMenu {
            if conversation.canMessage { ChallengeButton(playerID: conversation.with.playerID) }
            readButton(conversation)
            pinButton(conversation)
            muteButton(conversation)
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
                .tint(.accentColor)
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
        }
    }

    private func pinButton(_ conversation: Conversation) -> some View {
        let on = inbox.isPinned(conversation)
        return Button {
            withAnimation(.smooth) { inbox.setPinned(conversation, !on) }
        } label: {
            Label(on ? "Unpin" : "Pin", systemImage: on ? "pin.slash" : "pin")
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
                Label(model.isOnline ? "Couldn't Load Messages" : "You're Offline",
                      systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
            } description: {
                Text(model.isOnline ? error.localizedDescription : "Your messages show up here once you're back online.")
            } actions: {
                if model.isOnline {
                    Button("Try Again") { Task { await inbox.load(app: model) } }
                        .buttonStyle(.borderedProminent)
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

    var body: some View {
        HStack(spacing: 12) {
            PresenceAvatar(person: conversation.with, size: 46, ring: Color(uiColor: .secondarySystemGroupedBackground))
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(conversation.with.username)
                        .font(.body.weight(.semibold))
                        .oneLineUntilLargeText()
                    if pinned {
                        Image(systemName: "pin.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Pinned")
                    }
                    if conversation.isMuted {
                        Image(systemName: "bell.slash.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Muted")
                    }
                    Spacer(minLength: 6)
                    if let sent = conversation.last.sent {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(MessageTime.short(sent, now: context.date))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                HStack(alignment: .top) {
                    if asked {
                        Text("Asked for your copy of your messages")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    } else if let draft, !draft.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text("Draft: ")
                                .fontWeight(.semibold)
                                .foregroundStyle(.red)
                            Text(verbatim: draft.split(whereSeparator: \.isNewline).joined(separator: " "))
                                .foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                        .lineLimit(1)
                    } else {
                        Text(verbatim: (conversation.last.fromMe ? "You: " : "") + conversation.last.preview)
                            .font(.subheadline.weight(conversation.unread > 0 ? .semibold : .regular))
                            .foregroundStyle(conversation.unread > 0 ? Color.primary : Color.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 10)
                    if unsent {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                            .accessibilityLabel("Message not sent")
                    }
                    if conversation.unread > 0 {
                        Text("\(conversation.unread)")
                            .font(.caption.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(conversation.isMuted ? Color.secondary : Color.accentColor))
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityValue(conversation.unread > 0 ? "\(conversation.unread) unread" : "")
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
            out.append(model.isOnline ? "Couldn't search on Empanadas.io. Showing encrypted messages found on this \(AccountAPI.deviceLabel)."
                                      : "You're offline. Showing encrypted messages found on this \(AccountAPI.deviceLabel).")
        }
        if search.tooShort { out.append("Type a longer word to search every conversation.") }
        if search.indexing { out.append("Still looking through encrypted conversations on this \(AccountAPI.deviceLabel)\u{2026}") }
        if search.unsearchable == 1 { out.append("1 encrypted message from before this \(AccountAPI.deviceLabel) had a key can't be searched here.") }
        if search.unsearchable > 1 { out.append("\(search.unsearchable) encrypted messages from before this \(AccountAPI.deviceLabel) had a key can't be searched here.") }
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
                    .disabled(search.isLoadingMore)
                }
            } footer: {
                if !notes.isEmpty { Text(notes.joined(separator: "\n")) }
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
                    .foregroundStyle(.secondary)
            } footer: {
                if !notes.isEmpty { Text(notes.joined(separator: "\n")) }
            }
        }
    }
}

private struct SearchHitRow: View {
    let hit: MessageSearchModel.Hit
    let terms: [String]

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Avatar(url: hit.person.pictureURL, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(hit.person.username)
                        .font(.body.weight(.semibold))
                        .oneLineUntilLargeText()
                    Spacer(minLength: 6)
                    if let sent = hit.message.sent {
                        Text(MessageTime.short(sent, now: .now))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if hit.onDevice {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Encrypted, found on this \(AccountAPI.deviceLabel)")
                    }
                    Text((hit.message.fromMe ? AttributedString("You: ") : AttributedString())
                         + MessageSearchModel.marked(hit.message.text, terms: terms))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct PresenceAvatar: View {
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
                        .accessibilityLabel(person.label ?? state)
                }
            }
    }
}

/// In the inbox, until they've answered the system's question.
private struct NotificationsCard: View {
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Know when friends message you", systemImage: "bell.badge.fill")
                .font(.headline)
                .symbolRenderingMode(.multicolor)
            Text("Get a notification for each new message, and reply right from it, even when the app is closed.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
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
            .buttonStyle(.borderedProminent)
            .disabled(asking)
            .padding(.top, 4)
        }
        .padding(.vertical, 8)
    }
}

private struct ReplySwipe: Equatable {
    var id: Int?
    var offset: CGFloat = 0
}

// MARK: - New message

/// Friends first; under them, public-profile players who aren't friends, which open the profile (only friends can be messaged).
private struct NewMessageSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let pick: (MessagePerson) -> Void

    @State private var friends: [PlayerProfile.Friend]?
    @State private var error: Error?
    @State private var filter = ""
    @State private var others: [PlayerSearch.Result] = []
    @State private var searchedFor = ""
    @State private var profile: PlayerSearch.Result?

    private var shown: [PlayerProfile.Friend] {
        let list = friends ?? []
        let term = filter.trimmingCharacters(in: .whitespaces)
        return term.isEmpty ? list : list.filter { $0.username.localizedCaseInsensitiveContains(term) }
    }

    private var shownOthers: [PlayerSearch.Result] {
        searchedFor == filter.trimmingCharacters(in: .whitespaces) ? others : []
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(shown) { friend in
                        Button {
                            pick(MessagePerson(playerID: friend.playerID, username: friend.username, pfp: friend.pfp))
                        } label: {
                            HStack(spacing: 12) {
                                Avatar(url: friend.pictureURL, size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(friend.username)
                                        .font(.brand(.body, .bold))
                                        .foregroundStyle(Color.primary)
                                    if let label = friend.label {
                                        HStack(spacing: 5) {
                                            if let dot = Self.dot(for: friend.state) {
                                                Circle()
                                                    .fill(dot)
                                                    .frame(width: 7, height: 7)
                                            }
                                            Text(label)
                                        }
                                        .font(.caption)
                                        .foregroundStyle(Color.secondary)
                                    }
                                }
                            }
                        }
                        .disabled(friend.playerID.isEmpty)
                    }
                }
                if !shownOthers.isEmpty {
                    Section {
                        ForEach(shownOthers) { player in
                            Button { profile = player } label: {
                                HStack(spacing: 12) {
                                    Avatar(url: player.pictureURL, size: 40)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(player.username)
                                            .font(.brand(.body, .bold))
                                            .foregroundStyle(Color.primary)
                                        Text(Self.note(for: player.relation))
                                            .font(.caption)
                                            .foregroundStyle(Color.secondary)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .disabled(player.playerID.isEmpty)
                        }
                    } header: {
                        Text("Other Players")
                    } footer: {
                        Text("You can message players once you're friends.")
                    }
                }
            }
            .navigationDestination(item: $profile) { player in
                ProfileView(id: player.playerID, name: player.username)
            }
            .profileDestinations()
            .task(id: filter) {
                let term = filter.trimmingCharacters(in: .whitespaces)
                guard let query = PlayerSearch.term(term) else {
                    others = []
                    searchedFor = term
                    return
                }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                let found = (try? await model.account.searchPlayers(query))?.results ?? []
                guard !Task.isCancelled else { return }
                let friendIDs = Set((friends ?? []).map { PlayerID.raw($0.playerID) ?? $0.playerID })
                others = found.filter { player in
                    !player.isPrivate && player.relation != .me && player.relation != .friends
                        && !friendIDs.contains(PlayerID.raw(player.playerID) ?? player.playerID)
                }
                searchedFor = term
            }
            .overlay {
                if friends == nil, let error {
                    ContentUnavailableView {
                        Label("Couldn't Load Your Friends", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error.localizedDescription)
                    } actions: {
                        Button("Try Again") { Task { await loadFriends() } }
                            .buttonStyle(.borderedProminent)
                    }
                } else if friends == nil {
                    ProgressView()
                } else if friends?.isEmpty == true && filter.isEmpty {
                    ContentUnavailableView("No Friends Yet", systemImage: "person.2",
                                           description: Text("Once you have friends, you can message them here. Search for players above."))
                } else if shown.isEmpty && shownOthers.isEmpty && searchedFor == filter.trimmingCharacters(in: .whitespaces) {
                    ContentUnavailableView.search(text: filter)
                }
            }
            .searchable(text: $filter, prompt: "Search friends and players")
            .navigationTitle("New Message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task { await loadFriends() }
        }
    }

    private func loadFriends() async {
        error = nil
        do {
            let own = try await model.account.profile()
            friends = (own.friends?.accepted ?? [])
                .sorted { $0.username.localizedCaseInsensitiveCompare($1.username) == .orderedAscending }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error
        }
    }

    private static func dot(for state: String?) -> Color? {
        switch state {
        case "online": Palette.online
        case "idle": Palette.idle
        default: nil
        }
    }

    private static func note(for relation: Relationship) -> String {
        switch relation {
        case .outgoing: "Friend request sent"
        case .incoming: "Wants to be friends"
        default: "Not a friend yet"
        }
    }
}

// MARK: - A conversation

enum DeleteConversationText {
    static func message(_ name: String) -> String {
        "Remove from My Messages hides it for you only. It comes back if you message \(name) again or they message you.\n\n"
            + "Delete My Messages Too also deletes everything you sent, for both of you. This can't be undone."
    }
}

struct ConversationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var conversation: ConversationModel
    @State private var screenID = UUID()
    @State private var reporting: (message: DirectMessage, reason: ReportReason)?
    @State private var reportNote = ""
    @State private var offeringBlock = false
    @State private var confirmingBlock = false
    @State private var confirmingDelete = false
    @State private var showingProfile = false
    @State private var deleting: DirectMessage?
    @State private var confirmingEncryption = false
    @State private var gettingHistory = false
    @State private var historyStart = MessageHistoryModel.Start.restore
    @State private var historyHintSeen = false
    @State private var askingCopy = false
    @State private var reviewingCopy: MessageRestore.Theirs?
    @State private var copyCodeTyped = ""
    @State private var offeringBackup = false
    @State private var backupOffered = false
    @State private var offeringCloudRestore = false
    @State private var devicesDetails: String?
    @State private var reactingTo: DirectMessage?
    /// What comes in is scrolled to.
    @State private var atEnd = true
    /// The pill that goes down to it says how many.
    @State private var newBelow = 0
    @State private var revealed: Int?
    /// Lets go by itself when the system takes the touch, which never reaches onEnded.
    @GestureState(resetTransaction: Transaction(animation: .snappy)) private var swipe = ReplySwipe()
    @State private var jumpTo: Int?
    /// The message to walk back to once it loads.
    @State private var focus: Int?
    /// The message rows last built (timeline). A class, so filling it in while drawing isn't a state change.
    @State private var timelineCache = TimelineCache()
    @FocusState private var typing: Bool

    init(id: String, name: String?, focus: Int? = nil) {
        _conversation = State(initialValue: ConversationModel(playerID: id, name: name))
        _focus = State(initialValue: focus)
    }

    private var name: String { conversation.with?.username ?? "them" }

    /// What timeline() last built, and what it was built from.
    private final class TimelineCache {
        struct Key: Equatable {
            /// Opened again from the start is another model, whose revisions count from 0.
            var conversation: ObjectIdentifier
            var revision: Int
            var unreadFrom: Int?
            var revealed: Int?
        }
        var key: Key?
        var rows: [Row] = []
        var lastSent: Date?
    }

    /// A run from the same player close together, drawn as one group.
    private struct Grouping: Equatable {
        var joinsPrevious = false
        var joinsNext = false
    }

    private enum Row: Identifiable {
        case encrypted
        case devices(NewDevices)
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

    /// The other player's ask for this player's copy, unless put off.
    private var pendingAsk: MessageRestore.Theirs? {
        guard let ask = conversation.restore?.theirs, !conversation.laterCopies.contains(ask.device) else { return nil }
        return ask
    }

    private var ownAsk: MessageRestore.Mine? {
        guard let mine = conversation.restore?.mine, mine.state != "done",
              !(mine.state == "declined" && conversation.laterCopies.contains("declined:" + mine.device)) else { return nil }
        return mine
    }

    private func copyHeadline() -> String {
        if let progress = conversation.copyProgress { return "Sending your copy to \(name): " + progress }
        if let ask = pendingAsk {
            return name + (ask.started ? " is still waiting for the rest of your copy of these messages."
                : " is on a new device and asked for your copy of these messages.")
        }
        guard let mine = ownAsk else { return "" }
        switch mine.state {
        case "sending": return MessageHistoryModel.progress("\(name) is sending their copy: received", walked: mine.done, total: mine.total)
        case "declined": return "\(name) didn't send their copy."
        default: return "Asked \(name) for their copy. Read them this code by call or in person, so they know it is this \(AccountAPI.deviceLabel): \(mine.code)"
        }
    }

    private func copyWarning(_ ask: MessageRestore.Theirs) -> String {
        let when = ask.created.map { " " + $0.formatted(.relative(presentation: .named)) } ?? ""
        return "\(name) asked\(when) from \u{201C}\(ask.label.isEmpty ? "a new device" : ask.label)\u{201D}. It will be able to read every message between you that this \(AccountAPI.deviceLabel) can. Your other conversations aren't included.\n\n"
            + "Only send it if you know \(name) got a new device. Anyone signed in to their account can ask.\n\n"
            + "Call or meet \(name) and have them read you the 16-character code shown where they asked, then type it here."
    }

    private func joins(_ a: DirectMessage?, _ b: DirectMessage?) -> Bool {
        guard let a, let b, a.kind == nil, b.kind == nil, a.fromMe == b.fromMe, let first = a.sent, let second = b.sent,
              second.timeIntervalSince(first) < 120, Calendar.current.isDate(first, inSameDayAs: second),
              a.edited == nil, !a.deleted, !b.deleted, !a.untraced, b.replyTo == nil, a.reactions.isEmpty,
              b.id != conversation.unreadFrom, revealed != a.id else { return false }
        return true
    }

    private var hasSealed: Bool {
        conversation.messages.contains(where: { $0.sealed && !$0.deleted })
    }

    private var rows: [Row] {
        var out: [Row] = []
        // One notice at a time: an ask for this player's copy, their own ask, what can't be read here, then devices that changed.
        let copy = conversation.loaded && (pendingAsk != nil || ownAsk != nil || conversation.copyProgress != nil)
        let restore = !copy && conversation.loaded && !historyHintSeen && hasSealed
        if conversation.loaded && conversation.e2ee.on {
            out.append(.encrypted)
            if !copy && !restore, let fresh = conversation.newDevices { out.append(.devices(fresh)) }
        }
        if copy { out.append(.copy) } else if restore { out.append(.history) }
        let (messageRows, previous) = timeline()
        out += messageRows
        let calendar = Calendar.current
        if let first = conversation.pending.first, previous.map({ !calendar.isDate($0, inSameDayAs: first.at) }) ?? true {
            out.append(.day(first.at))
        }
        out += conversation.pending.map { Row.pending($0) }
        if conversation.hasNewer { out.append(.newer) }
        if conversation.seenMessageID != nil { out.append(.seen) }
        if conversation.theyAreTyping && !conversation.hasNewer { out.append(.typing) }
        return out
    }

    /// The messages' rows (days, gaps, the unread line, grouping) and the last one's time. Built again only when the messages, the unread line or the message shown revealed change: the screen is drawn again for much else (scrolling to the end, the keyboard, the pill), and each time walked every message.
    private func timeline() -> (rows: [Row], lastSent: Date?) {
        // Read every time, so the screen goes on following the messages whether or not the cache is used.
        let all = conversation.messages
        let key = TimelineCache.Key(conversation: ObjectIdentifier(conversation), revision: conversation.revision,
                                    unreadFrom: conversation.unreadFrom, revealed: revealed)
        if timelineCache.key == key { return (timelineCache.rows, timelineCache.lastSent) }
        var out: [Row] = []
        let calendar = Calendar.current
        var previous: Date?
        for (index, message) in all.enumerated() {
            if let sent = message.sent {
                if previous.map({ !calendar.isDate($0, inSameDayAs: sent) }) ?? true {
                    out.append(.day(sent))
                } else if let last = previous, sent.timeIntervalSince(last) > MessageTime.gapAfter {
                    out.append(.gap(sent))
                }
            }
            if message.id == conversation.unreadFrom { out.append(.unread) }
            if message.kind == nil {
                let before = index > 0 ? all[index - 1] : nil
                let after = index + 1 < all.count ? all[index + 1] : nil
                out.append(.message(message, Grouping(joinsPrevious: joins(before, message), joinsNext: joins(message, after))))
            } else {
                out.append(.event(message))
            }
            if let sent = message.sent { previous = sent }
        }
        timelineCache.key = key
        timelineCache.rows = out
        timelineCache.lastSent = previous
        return (out, previous)
    }

    /// Down to the newest: how many came while scrolled up, else just the arrow.
    @ViewBuilder
    private func latestButton(_ proxy: ScrollViewProxy) -> some View {
        if newBelow > 0 || (!atEnd && !conversation.messages.isEmpty) {
            Button {
                newBelow = 0
                Task {
                    if conversation.hasNewer { await conversation.showLatest(app: model) }
                    withAnimation(.smooth) { proxy.scrollTo("end", anchor: .bottom) }
                }
            } label: {
                if newBelow > 0 {
                    Label(newBelow == 1 ? "New Message" : "\(newBelow) New Messages", systemImage: "arrow.down")
                        .font(.footnote.weight(.semibold))
                } else {
                    Image(systemName: "arrow.down")
                        .font(.footnote.weight(.bold))
                        .accessibilityLabel("Latest Messages")
                }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    if conversation.hasMore {
                        if conversation.olderFailed {
                            Button("Couldn't Load Earlier Messages. Try Again") {
                                Task { await conversation.loadOlder(app: model) }
                            }
                            .font(.footnote)
                            .padding(.vertical, 8)
                        } else {
                            ProgressView()
                                .padding(.vertical, 8)
                                .task(id: conversation.messages.first?.id) { await conversation.loadOlder(app: model) }
                        }
                    }
                    ForEach(rows) { row in
                        rowView(row)
                    }
                    Color.clear.frame(height: 1).id("end")
                        .onAppear {
                            atEnd = true
                            newBelow = 0
                        }
                        .onDisappear { atEnd = false }
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .readableWidth(ReadableWidth.narrow)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .overlay { placeholder }
            .overlay(alignment: .bottom) {
                latestButton(proxy)
            }
            .animation(.smooth, value: newBelow > 0)
            .animation(.smooth, value: atEnd)
            // Scrolled to at the end, or yours; further up, the pill says so.
            .onChange(of: conversation.messages.last?.id) { old, new in
                if conversation.takeQuietAppend() { return }
                // An older page in its place (a jump): nothing came.
                if let old, let new, new < old { return }
                if atEnd || conversation.messages.last?.fromMe == true {
                    withAnimation(.smooth) { proxy.scrollTo("end", anchor: .bottom) }
                } else {
                    let after = old ?? Int.max
                    let came = conversation.messages.filter { !$0.fromMe && $0.kind == nil && $0.id > after }.count
                    newBelow += max(1, came)
                }
            }
            // One on its way (sent from the box): scroll to it. One landing or deleted leaves the reader where they are.
            .onChange(of: conversation.pending.count) { was, now in
                guard now > was else { return }
                withAnimation(.smooth) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: typing) { _, focused in
                if focused { withAnimation(.smooth) { proxy.scrollTo("end", anchor: .bottom) } }
            }
            // Its page (around=), else earlier pages until it is there (at most 60, for a site before around=), then scrolled to.
            .task(id: conversation.loaded) {
                guard let target = focus, conversation.loaded else { return }
                let found = await conversation.reveal(target, app: model)
                var pages = 0
                while found == .gone, conversation.message(target) == nil, conversation.hasMore, !conversation.olderFailed, pages < 60, !Task.isCancelled {
                    if conversation.isLoadingOlder {
                        try? await Task.sleep(for: .milliseconds(150))
                        continue
                    }
                    await conversation.loadOlder(app: model)
                    pages += 1
                }
                focus = nil
                try? await Task.sleep(for: .milliseconds(100))
                jumpTo = target
            }
            .onChange(of: jumpTo) { _, id in
                guard let id else { return }
                jumpTo = nil
                Task {
                    let showing = conversation.message(id) != nil
                    switch await conversation.reveal(id, app: model) {
                    case .shown:
                        if !showing { try? await Task.sleep(for: .milliseconds(100)) }
                        withAnimation(.smooth) { proxy.scrollTo("m-\(id)", anchor: .center) }
                    case .gone: conversation.actionError = "That message isn't here any more."
                    case .unreachable: conversation.actionError = "Couldn't load that message. Check your connection and try again."
                    }
                }
            }
        }
    }

    // In parts: as one expression it is more than the compiler will type-check.
    private var watchedList: some View {
        messageList
        .onAppear {
            conversation.appeared(app: model)
            model.openConversation = conversation.playerID
            model.openConversationScreen = screenID
            PushNotifications.shared.conversationOpened(with: conversation.playerID)
            takeUnsentReply()
        }
        .onDisappear {
            conversation.disappeared(app: model)
            if model.openConversationScreen == screenID { model.openConversation = nil }
        }
        .onChange(of: model.isOnline) { _, online in
            if online { conversation.sendWaiting(app: model) }
        }
        .onChange(of: conversation.messages.last?.id) { _, _ in model.conversationChanges += 1 }
        .onChange(of: conversation.messages.count) { _, _ in
            PushNotifications.shared.conversationOpened(with: conversation.playerID)
        }
        .onChange(of: conversation.composerEpoch) { _, _ in
            guard typing else { return }
            typing = false
            Task { @MainActor in typing = true }
        }
        .onChange(of: conversation.draft) { _, _ in
            conversation.noteActivity()
            conversation.draftChanged(app: model)
        }
    }

    private var framedList: some View {
        watchedList
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .safeAreaInset(edge: .top, spacing: 0) {
            if conversation.offline && conversation.loaded {
                Label("Couldn't reach Empanadas.io. Showing what's saved on this \(AccountAPI.deviceLabel).", systemImage: "wifi.slash")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.bar)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.smooth, value: conversation.offline)
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { titleView }
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
        }
        .navigationDestination(isPresented: $showingProfile) {
            ProfileView(id: conversation.playerID, name: conversation.with?.username)
        }
    }

    private var offers: some View {
        framedList
        .task(id: conversation.loaded && conversation.e2ee.on) {
            guard conversation.loaded, conversation.e2ee.on, !backupOffered, BackupAsk.mayAsk(linked: false) else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, model.isOnline, let state = try? await model.account.recoveryState(), state.available, !state.set else { return }
            backupOffered = true
            offeringBackup = true
        }
        .alert(devicesTitle, isPresented: Binding(get: { devicesDetails != nil }, set: { if !$0 { devicesDetails = nil } })) {
            Button("Got It") { conversation.dismissNewDevices() }
            Button("OK", role: .cancel) {}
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

    /// Not under a game, which leaves this screen "appeared": nothing read or polled for while it's up.
    private var isShowing: Bool { scenePhase == .active && model.activeGame == nil }

    private var screen: some View {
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

    private func takeUnsentReply() {
        guard let reply = model.takeUnsentReply(for: conversation.playerID) else { return }
        conversation.restoreReply(reply.text, nonce: reply.nonce)
    }

    private var dialogs: some View {
        screen
        .confirmationDialog(conversation.e2ee.on ? "Turn Off Encryption?" : "Turn On Encryption?",
                            isPresented: $confirmingEncryption, titleVisibility: .visible) {
            let on = !conversation.e2ee.on
            Button(on ? "Turn On" : "Turn Off", role: on ? nil : .destructive) {
                Task { await conversation.setEncrypted(on, app: model) }
            }
        } message: {
            Text(conversation.e2ee.on
                 ? "New messages between you and \(name) will be sent without encryption, for both of you. Messages already encrypted stay that way."
                 : "Only you and \(name) will be able to read messages here, on your own devices. Earlier messages are encrypted too. It's on for both of you.")
        }
        .confirmationDialog("Send Without Encryption?", isPresented: Binding(
            get: { conversation.plainAsk != nil },
            set: { if !$0 { conversation.plainAsk = nil } }
        ), titleVisibility: .visible) {
            Button("Send as Plain Text", role: .destructive) {
                Task { await conversation.sendPlain(app: model) }
            }
        } message: {
            Text("This conversation was end-to-end encrypted, but Empanadas.io now says encryption is off. If you didn't expect that, cancel and check with \(name). Plain text can be read by Empanadas.io.")
        }
        .confirmationDialog("Delete This Message?", isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { message in
            Button("Delete for Everyone", role: .destructive) {
                Task { await conversation.delete(message, app: model) }
            }
        } message: { _ in
            Text("It will be deleted for you and \(name).")
        }
        .confirmationDialog("Delete Conversation with \(name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Remove from My Messages") { deleteConversation(deleteMine: false) }
            Button("Delete My Messages Too", role: .destructive) { deleteConversation(deleteMine: true) }
        } message: {
            Text(DeleteConversationText.message(name))
        }
        .confirmationDialog("Block \(name)?", isPresented: $confirmingBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) {
                Task { await conversation.setBlocked(true, app: model) }
            }
        } message: {
            Text("You won't be able to message each other or send friend requests, and you'll no longer be friends. They won't be told.")
        }
    }

    private func deleteConversation(deleteMine: Bool) {
        Task {
            if await conversation.deleteConversation(deleteMine: deleteMine, app: model) { dismiss() }
        }
    }

    /// A friend's copy of this conversation (MessageRestore).
    private var copyAlerts: some View {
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

    private var alerts: some View {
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
                    if filed && !conversation.blocked { offeringBlock = true }
                }
            }
            Button("Cancel", role: .cancel) { reportNote = "" }
        } message: { target in
            Text("Report it as \(target.reason.title.lowercased())? We'll take a look, and \(name) won't know who reported it.")
        }
        .alert("Thanks for Telling Us", isPresented: $offeringBlock) {
            Button("Block \(name)", role: .destructive) {
                Task { await conversation.setBlocked(true, app: model) }
            }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Do you want to block \(name) too? You won't be able to message each other.")
        }
        .closesOnNavigation($gettingHistory)
        .sheet(isPresented: $gettingHistory) {
            MessageHistoryView(start: historyStart, friend: conversation.canMessage && hasSealed ? name : nil, onAskFriend: {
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

    var body: some View {
        alerts
        .closesOnNavigation(Binding(get: { reactingTo != nil }, set: { if !$0 { reactingTo = nil } }))
        .sheet(item: $reactingTo) { message in
            ReactionPicker(mine: message.reactions.mine) { emoji in
                Task { await conversation.react(message, emoji: emoji, app: model) }
            }
        }
    }

    private var titleView: some View {
        let sub = conversation.theyAreTyping ? "typing\u{2026}" : conversation.with?.label
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(conversation.title)
                    .font(.headline)
                    .lineLimit(1)
                if conversation.isMuted {
                    Image(systemName: "bell.slash.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(conversation.muted?.text ?? "Muted")
                }
                if conversation.loaded && conversation.e2ee.on {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("End-to-end encrypted")
                }
            }
            if let sub, !sub.isEmpty {
                Text(sub)
                    .font(.caption2)
                    .foregroundStyle(conversation.theyAreTyping ? Color.accentColor : Color.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
        }
        .animation(.smooth, value: sub)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var moreMenu: some View {
        Menu {
            Button { showingProfile = true } label: {
                Label("View Profile", systemImage: "person.crop.circle")
            }
            if conversation.canMessage { ChallengeButton(playerID: conversation.playerID) }
            if conversation.loaded {
                if conversation.isMuted {
                    Button { Task { await conversation.setMuted(nil, app: model) } } label: {
                        Label("Unmute", systemImage: "bell")
                        Text(conversation.muted?.text ?? "Muted")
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
                        Label(conversation.e2ee.on ? "Turn Off Encryption" : "Turn On Encryption",
                              systemImage: conversation.e2ee.on ? "lock.open" : "lock")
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
            PresenceAvatar(person: conversation.with ?? MessagePerson(playerID: conversation.playerID, username: ""), size: 30)
        }
        .accessibilityLabel("\(name), more")
        .disabled(conversation.working)
    }

    @ViewBuilder
    private func rowView(_ row: Row) -> some View {
        switch row {
        case .encrypted:
            Label(encryptionNote, systemImage: "lock.fill")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 6)
        case .devices(let fresh):
            VStack(spacing: 12) {
                Label(devicesHeadline(fresh), systemImage: "lock.trianglebadge.exclamationmark")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                HStack {
                    Button("Details") { devicesDetails = devicesNote(fresh) }
                    Button("Got It") { conversation.dismissNewDevices() }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.bottom, 6)
            .accessibilityElement(children: .contain)
        case .history:
            VStack(spacing: 12) {
                Label("Some messages here can't be read on this \(AccountAPI.deviceLabel) yet.",
                      systemImage: "lock.rotation")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                HStack {
                    Button("Restore") {
                        historyStart = .restore
                        gettingHistory = true
                    }
                    Button("Not Now") { historyHintSeen = true }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.bottom, 6)
        case .copy:
            VStack(spacing: 12) {
                Label(copyHeadline(), systemImage: "clock.arrow.circlepath")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                HStack {
                    if conversation.copyProgress != nil {
                        ProgressView().controlSize(.small)
                    } else if let ask = pendingAsk {
                        Button("Review") { reviewingCopy = ask }
                        Button("Later") { conversation.copyLater(ask.device) }
                    } else if let mine = ownAsk, mine.state == "declined" {
                        Button("OK") { conversation.copyLater("declined:" + mine.device) }
                    } else if let mine = ownAsk, mine.state != "sending" {
                        Button("Cancel") { Task { await conversation.cancelAsk(app: model) } }
                    }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .disabled(conversation.working)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background((pendingAsk != nil ? Color.orange : Color.secondary).opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.bottom, 6)
        case .event(let message):
            Label(eventText(message), systemImage: message.kind == "e2ee_on" ? "lock.fill" : "lock.open.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
        case .day(let date):
            HStack(spacing: 10) {
                VStack { Divider() }
                Text(MessageTime.day(date))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .layoutPriority(1)
                VStack { Divider() }
            }
            .padding(.top, 16)
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)
        case .gap(let date):
            Text(MessageTime.gap(date))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 12)
                .padding(.bottom, 4)
        case .unread:
            HStack(spacing: 10) {
                VStack { Divider().overlay(Color.red.opacity(0.5)) }
                Text("New Messages")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.red)
                    .layoutPriority(1)
                VStack { Divider().overlay(Color.red.opacity(0.5)) }
            }
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
        case .message(let message, let grouping):
            VStack(alignment: message.fromMe ? .trailing : .leading, spacing: 4) {
                if let replyTo = message.replyTo, !message.deleted {
                    quote(replyTo, fromMe: message.fromMe)
                }
                Bubble(text: message.shownText, fromMe: message.fromMe, sent: message.sent, faded: false, sender: name,
                       muted: message.deleted || message.sealed,
                       highlighted: conversation.editing?.id == message.id,
                       joinsPrevious: grouping.joinsPrevious, joinsNext: grouping.joinsNext)
                    .onTapGesture(count: 2) { heart(message) }
                    .onTapGesture {
                        withAnimation(.snappy) { revealed = revealed == message.id ? nil : message.id }
                    }
                    .contextMenu { messageActions(message) }
                    .accessibilityActions { voiceOverActions(message) }
                if revealed == message.id, let sent = message.sent {
                    Text(sent.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
                if !message.deleted && !message.reactions.isEmpty {
                    reactionsView(message)
                }
                if message.untraced {
                    Label(untracedNote(message), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.untraced)
                        .multilineTextAlignment(message.fromMe ? .trailing : .leading)
                        .frame(maxWidth: 300, alignment: message.fromMe ? .trailing : .leading)
                        .padding(.horizontal, 8)
                }
                if message.edited != nil && !message.deleted {
                    Text("Edited")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: message.fromMe ? .trailing : .leading)
            .offset(x: swipe.id == message.id ? swipe.offset : 0)
            .overlay(alignment: message.fromMe ? .trailing : .leading) {
                if swipe.id == message.id && abs(swipe.offset) > 12 {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .foregroundStyle(.secondary)
                        .opacity(min(1, abs(swipe.offset) / Self.swipeToReply))
                        .accessibilityHidden(true)
                }
            }
            .simultaneousGesture(replySwipe(message))
            .padding(.top, grouping.joinsPrevious ? -2 : 4)
        case .pending(let message):
            VStack(alignment: .trailing, spacing: 4) {
                if let replyTo = message.replyTo {
                    quote(replyTo, fromMe: true)
                }
                Bubble(text: message.text, fromMe: true, sent: message.at, faded: message.failed == nil || message.waiting == true, sender: name,
                       status: message.waiting == true ? "Reconnecting..." : message.failed == nil ? "Sending" : "Not Sent",
                       failed: message.failed != nil && message.waiting != true)
                    .contextMenu { pendingActions(message) }
                    .accessibilityActions { pendingActions(message) }
                if let failed = message.failed {
                    VStack(alignment: .trailing, spacing: 8) {
                        Label(failed, systemImage: message.waiting == true ? "wifi.slash" : "exclamationmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(message.waiting == true ? Color.secondary : Color.red)
                            .multilineTextAlignment(.trailing)
                        HStack(spacing: 10) {
                            Button("Delete", role: .destructive) { conversation.discard(message) }
                                .buttonStyle(.bordered)
                            Button(message.stale == true ? "Send" : "Try Again") { conversation.retry(message, app: model) }
                                .buttonStyle(.borderedProminent)
                        }
                        .font(.caption.weight(.semibold))
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }
                    .padding(.top, 4)
                    .padding(.trailing, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .newer:
            Button {
                Task { await conversation.showLatest(app: model) }
            } label: {
                Label("Show Latest Messages", systemImage: "arrow.down")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        case .seen:
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Label(MessageTime.seen(conversation.seenAt, now: context.date), systemImage: "checkmark")
            }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 4)
        case .typing:
            TypingBubble()
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("\(name) is typing")
        }
    }

    /// Toward the middle.
    private static let swipeToReply: CGFloat = 56

    private func replySwipe(_ message: DirectMessage) -> some Gesture {
        DragGesture(minimumDistance: 16)
            .updating($swipe) { value, swipe, _ in
                guard let reach = replyReach(message, value.translation) else { return }
                if abs(swipe.offset) < Self.swipeToReply && reach >= Self.swipeToReply { Haptics.play("light") }
                swipe = ReplySwipe(id: message.id, offset: message.fromMe ? -reach : reach)
            }
            .onEnded { value in
                guard let reach = replyReach(message, value.translation), reach >= Self.swipeToReply else { return }
                conversation.startReplying(message)
                typing = true
            }
    }

    /// Theirs to the right, the viewer's to the left. Nil for a scroll, or a message that can't be replied to.
    private func replyReach(_ message: DirectMessage, _ translation: CGSize) -> CGFloat? {
        let toward = message.fromMe ? -translation.width : translation.width
        guard conversation.canMessage, message.id > 0, !message.deleted,
              toward > 0, abs(translation.width) > abs(translation.height) * 1.5 else { return nil }
        return min(72, toward)
    }

    private func heart(_ message: DirectMessage) {
        guard conversation.canMessage && !message.deleted else { return }
        let love = "\u{2764}\u{FE0F}"
        Task { await conversation.react(message, emoji: message.reactions.mine == love ? "" : love, app: model) }
    }

    /// With the viewer's own when it isn't one of the usual.
    private func choices(for message: DirectMessage) -> [String] {
        guard let mine = message.reactions.mine, !conversation.reactionChoices.contains(mine) else { return conversation.reactionChoices }
        return conversation.reactionChoices + [mine]
    }

    @ViewBuilder
    private func messageActions(_ message: DirectMessage) -> some View {
        if conversation.canMessage && !message.deleted {
            Button {
                conversation.startReplying(message)
                typing = true
            } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
            }
            Picker("React", selection: Binding(
                get: { message.reactions.mine ?? "" },
                set: { emoji in Task { await conversation.react(message, emoji: emoji, app: model) } }
            )) {
                ForEach(choices(for: message), id: \.self) { emoji in
                    Text(verbatim: emoji).tag(emoji)
                }
            }
            .pickerStyle(.palette)
            if conversation.anyReaction {
                Button { reactingTo = message } label: {
                    Label("More Reactions…", systemImage: "face.smiling")
                }
            }
            if let mine = message.reactions.mine {
                Button {
                    Task { await conversation.react(message, emoji: "", app: model) }
                } label: {
                    Label("Take Off \(mine)", systemImage: "xmark.circle")
                }
            }
        }
        if !message.deleted && !message.sealed {
            Button {
                UIPasteboard.general.string = message.text
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            ForEach(Array(MessageLinks.urls(in: message.text).prefix(3)), id: \.self) { url in
                Button {
                    openURL(url)
                } label: {
                    Label("Open \(url.host() ?? "Link")", systemImage: "safari")
                }
            }
        }
        if message.fromMe && !message.deleted {
            if conversation.canEdit(message) {
                Button {
                    conversation.startEditing(message)
                    typing = true
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
            }
            Button(role: .destructive) { deleting = message } label: {
                Label("Delete…", systemImage: "trash")
            }
        }
        // The site kept it a while for that.
        if !message.fromMe && message.id > 0 && (message.deleted || !message.sealed) {
            Menu {
                ForEach(ReportReason.allCases) { reason in
                    Button(reason.title) { reporting = (message, reason) }
                }
            } label: {
                Label("Report…", systemImage: "exclamationmark.bubble")
            }
        }
    }

    @ViewBuilder
    private func pendingActions(_ message: PendingMessage) -> some View {
        Button {
            UIPasteboard.general.string = message.text
        } label: {
            Label("Copy", systemImage: "doc.on.doc")
        }
        if message.failed != nil {
            Button { conversation.retry(message, app: model) } label: {
                Label(message.stale == true ? "Send" : "Try Again", systemImage: "arrow.clockwise")
            }
            Button(role: .destructive) { conversation.discard(message) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func untracedNote(_ message: DirectMessage) -> String {
        if message.fromMe { return "Can't be traced to one of your devices." }
        return "Can't be traced to one of \(name)'s devices. If that's unexpected, check with \(name)."
    }

    @ViewBuilder
    private func voiceOverActions(_ message: DirectMessage) -> some View {
        if message.sent != nil {
            Button(revealed == message.id ? "Hide Time" : "Show Time") {
                withAnimation(.snappy) { revealed = revealed == message.id ? nil : message.id }
            }
        }
        if conversation.canMessage && !message.deleted {
            Button("Reply") {
                conversation.startReplying(message)
                typing = true
            }
            if conversation.anyReaction { Button("More Reactions") { reactingTo = message } }
            ForEach(choices(for: message), id: \.self) { emoji in
                Button(message.reactions.mine == emoji ? "Take off \(emoji)" as String : "React \(emoji)" as String) {
                    Task { await conversation.react(message, emoji: message.reactions.mine == emoji ? "" : emoji, app: model) }
                }
            }
        }
        if !message.deleted && !message.sealed {
            Button("Copy") { UIPasteboard.general.string = message.text }
            ForEach(Array(MessageLinks.urls(in: message.text).prefix(3)), id: \.self) { url in
                Button("Open \(url.host() ?? "Link")") { openURL(url) }
            }
        }
        if message.fromMe && !message.deleted {
            if conversation.canEdit(message) {
                Button("Edit") {
                    conversation.startEditing(message)
                    typing = true
                }
            }
            Button("Delete") { deleting = message }
        }
        if !message.fromMe && message.id > 0 && (message.deleted || !message.sealed) {
            ForEach(ReportReason.allCases) { reason in
                Button("Report as \(reason.title)") { reporting = (message, reason) }
            }
        }
    }

    private func quote(_ id: Int, fromMe: Bool) -> some View {
        let target = conversation.message(id)
        let who = target.map { $0.fromMe ? "You" : name } ?? "Reply"
        let words = target.map { $0.shownText.split(whereSeparator: \.isNewline).joined(separator: " ") } ?? "An earlier message"
        return Button { jumpTo = id } label: {
            VStack(alignment: .leading, spacing: 1) {
                Label(who, systemImage: "arrowshape.turn.up.left.fill")
                    .font(.caption2.weight(.semibold))
                Text(verbatim: words)
                    .font(.caption)
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 280, alignment: fromMe ? .trailing : .leading)
        .accessibilityLabel(Text(verbatim: "Replying to \(who): \(words)"))
        .accessibilityHint("Shows the message this answers")
    }

    /// Tapping the viewer's takes it off; theirs adds the same.
    private func reactionsView(_ message: DirectMessage) -> some View {
        let r = message.reactions
        let both = r.mine != nil && r.mine == r.theirs
        return HStack(spacing: 4) {
            if both, let emoji = r.mine {
                reactionPill(message, emoji: emoji, mine: true, count: 2)
            } else {
                if let emoji = r.theirs { reactionPill(message, emoji: emoji, mine: false, count: 1) }
                if let emoji = r.mine { reactionPill(message, emoji: emoji, mine: true, count: 1) }
            }
        }
        .padding(.horizontal, 8)
    }

    private func reactionPill(_ message: DirectMessage, emoji: String, mine: Bool, count: Int) -> some View {
        let who = count > 1 ? "You and \(name)" : (mine ? "You" : name)
        return Button {
            Task { await conversation.react(message, emoji: mine ? "" : emoji, app: model) }
        } label: {
            HStack(spacing: 2) {
                Text(verbatim: emoji)
                if count > 1 {
                    Text("\(count)").font(.caption2.weight(.bold))
                }
            }
            .font(.footnote)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(mine ? Color.accentColor.opacity(0.18) : Color(uiColor: .tertiarySystemFill), in: Capsule())
            .overlay(Capsule().strokeBorder(Color(uiColor: .systemBackground), lineWidth: 2))
        }
        .buttonStyle(.plain)
        // Taking your own off always works, as the site allows; adding theirs needs the box.
        .disabled(!mine && !conversation.canMessage)
        .accessibilityLabel("\(who) reacted \(emoji)")
        .accessibilityHint(mine ? "Takes your reaction off" : "Adds the same reaction")
    }

    private func devicesHeadline(_ fresh: NewDevices) -> String {
        fresh.theirs > 0 && !fresh.theirsRecovery ? name + (fresh.theirs == 1 ? " has a new device." : " has new devices.") : name + "'s devices changed."
    }

    private var devicesTitle: String {
        guard let fresh = conversation.newDevices else { return "New Device" }
        return fresh.theirsRecovery && fresh.theirs == 0 ? "Backup Turned On" : "New Device"
    }

    /// The site hands out the keys, so a new device of theirs is said, not taken without a word.
    private func devicesNote(_ fresh: NewDevices) -> String {
        var parts: [String] = []
        if fresh.theirs > 0 {
            parts.append(name + (fresh.theirs == 1 ? " has a new device" : " has \(fresh.theirs) new devices") + ". New messages are encrypted for " + (fresh.theirs == 1 ? "it" : "them") + " too.")
        }
        if fresh.theirsRecovery { parts.append(name + " turned on Message Backup, so new messages are also encrypted for their backup.") }
        return parts.joined(separator: " ") + " If that's unexpected, check with \(name) before sending anything private."
    }

    private func eventText(_ message: DirectMessage) -> String {
        if message.auto { return "Messages here are end-to-end encrypted." }
        let who = message.fromMe ? "You" : name
        return message.kind == "e2ee_on"
            ? "\(who) turned on end-to-end encryption."
            : "\(who) turned off end-to-end encryption."
    }

    private var encryptionNote: String {
        let who = switch conversation.e2ee.by ?? "" {
        case "me": " (you turned it on)"
        case "them": " (\(name) turned it on)"
        default: ""
        }
        let left = conversation.plainLeft
        let progress = left > 0 ? " Encrypting earlier messages (\(left) left)…" : left < 0 ? " Encrypting earlier messages…" : ""
        return "End-to-end encryption is on\(who). New messages can only be read by you and \(name).\(progress)"
    }

    @ViewBuilder
    private var placeholder: some View {
        if !conversation.loaded {
            if let error = conversation.error {
                ContentUnavailableView {
                    Label(model.isOnline ? "Couldn't Load This Conversation" : "You're Offline",
                          systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
                } description: {
                    Text(model.isOnline ? error.localizedDescription : "Messages show up here once you're back online.")
                } actions: {
                    if model.isOnline {
                        Button("Try Again") { Task { await conversation.load(app: model) } }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                ProgressView()
                    .controlSize(.large)
            }
        } else if conversation.messages.isEmpty && conversation.pending.isEmpty {
            ContentUnavailableView {
                Label(conversation.canMessage ? "Say Hi to \(name)" : "Don't be shy!", systemImage: "hand.wave")
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        @Bindable var conversation = conversation
        if conversation.loaded && !conversation.canMessage {
            Text(MessageRefusal.text(conversation.reason, name: conversation.with?.username ?? "",
                                     maxLength: conversation.maxLength))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding()
                .background(.bar)
        } else if conversation.loaded {
            VStack(alignment: .trailing, spacing: 8) {
                if let replying = conversation.replying {
                    composerBar(cancelLabel: "Cancel Reply", cancel: { conversation.stopReplying() }) {
                        Image(systemName: "arrowshape.turn.up.left")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "Replying to \(replying.fromMe ? "yourself" : name)")
                                .fontWeight(.semibold)
                            Text(verbatim: replying.shownText.split(whereSeparator: \.isNewline).joined(separator: " "))
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                    }
                }
                if conversation.editing != nil {
                    composerBar(cancelLabel: "Cancel Edit", cancel: { conversation.stopEditing() }) {
                        Label("Editing Message", systemImage: "pencil")
                            .fontWeight(.semibold)
                            .foregroundStyle(.orange)
                    }
                }
                HStack(alignment: .bottom, spacing: 10) {
                    TextField("Message \(name)", text: $conversation.draft, axis: .vertical)
                        .lineLimit(1...6)
                        .focused($typing)
                        .id(conversation.composerEpoch)
                        .onKeyPress(.return, phases: .down) { press in
                            guard !press.modifiers.contains(.shift), !press.modifiers.contains(.option) else { return .ignored }
                            if conversation.canSend && (model.isOnline || conversation.editing == nil) {
                                conversation.send(app: model)
                            }
                            return .handled
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(uiColor: .secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    Button {
                        conversation.send(app: model)
                    } label: {
                        Image(systemName: conversation.editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                            .font(.largeTitle)
                            .symbolRenderingMode(.hierarchical)
                    }
                    .padding(.bottom, 4)
                    .disabled(!conversation.canSend || (!model.isOnline && conversation.editing != nil))
                    .accessibilityLabel(conversation.editing == nil ? "Send" : "Save Edit")
                }
                if let left = conversation.charactersLeft {
                    Text("\(left)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(left < 0 ? Color.red : Color.secondary)
                        .padding(.trailing, 58)
                        .accessibilityLabel(left < 0 ? "\(-left) characters over" : "\(left) characters left")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .readableWidth(ReadableWidth.narrow)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
    }

    /// What the next send does (a reply, an edit), with a button to call it off.
    private func composerBar<Content: View>(cancelLabel: String, cancel: @escaping () -> Void,
                                            @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            content()
            Spacer(minLength: 12)
            Button(action: cancel) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(cancelLabel)
        }
        .font(.caption)
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .padding(.vertical, 2)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private extension Color {
    /// Deep enough in dark mode for white words (the dark accent, #5B7CFA, is 3.7:1 under white).
    static let myBubble = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0x3A / 255, green: 0x57 / 255, blue: 0xD8 / 255, alpha: 1)
        : UIColor(red: 0x37 / 255, green: 0x56 / 255, blue: 0xE9 / 255, alpha: 1) })

    /// Dark enough to read on white, light enough on black.
    static let untraced = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 1, green: 0xC8 / 255, blue: 0x61 / 255, alpha: 1)
        : UIColor(red: 0x8A / 255, green: 0x4F / 255, blue: 0, alpha: 1) })
}

private struct TypingBubble: View {
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var up = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .frame(width: 7, height: 7)
                    .opacity(up ? 0.9 : 0.35)
                    .offset(y: up ? -2 : 1)
                    .animation(calm ? nil : .easeInOut(duration: 0.5).repeatForever().delay(Double(index) * 0.15), value: up)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear { up = !calm && !PowerMode.isLow }
    }
}

private struct Bubble: View {
    let text: String
    let fromMe: Bool
    let sent: Date?
    let faded: Bool
    let sender: String
    /// Deleted, or not for this device: an outline in place of the bubble.
    var muted = false
    var highlighted = false
    /// For VoiceOver.
    var status: String?
    /// As the website and desktop app show it.
    var failed = false
    /// The corners between them tuck in.
    var joinsPrevious = false
    var joinsNext = false

    private var bigEmoji: Bool { !muted && MessageText.isEmojiOnly(text) }

    private var shape: UnevenRoundedRectangle {
        let big: CGFloat = 18, small: CGFloat = 6
        return UnevenRoundedRectangle(topLeadingRadius: !fromMe && joinsPrevious ? small : big,
                                      bottomLeadingRadius: !fromMe && joinsNext ? small : big,
                                      bottomTrailingRadius: fromMe && joinsNext ? small : big,
                                      topTrailingRadius: fromMe && joinsPrevious ? small : big,
                                      style: .continuous)
    }

    private var fill: Color {
        if muted { return .clear }
        if failed { return Color.red.opacity(0.16) }
        return fromMe ? Color.myBubble : Color(uiColor: .secondarySystemBackground)
    }

    var body: some View {
        HStack {
            if fromMe { Spacer(minLength: 48) }
            if bigEmoji {
                Text(verbatim: text)
                    .font(.system(.largeTitle))
                    .padding(.vertical, 2)
                    .overlay {
                        if highlighted {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.orange, lineWidth: 2)
                                .padding(-4)
                        }
                    }
                    .opacity(faded ? 0.6 : 1)
            } else {
                bubble
            }
            if !fromMe { Spacer(minLength: 48) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((fromMe ? "You" : sender) + ": " + text)
        .accessibilityValue([status, sent.map { $0.formatted(date: .abbreviated, time: .shortened) }].compactMap { $0 }.joined(separator: ", "))
    }

    private var bubble: some View {
        Text(muted ? AttributedString(text) : MessageLinks.attributed(text))
            .italic(muted)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .foregroundStyle(muted ? Color.secondary : (fromMe && !failed ? Color.white : Color.primary))
            .tint(fromMe && !failed ? Color.white : Color.accentColor)
            .background(fill, in: shape)
            .overlay {
                if muted {
                    shape.stroke(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                } else if highlighted {
                    shape.stroke(Color.orange, lineWidth: 2)
                }
            }
            .opacity(faded ? 0.6 : 1)
    }
}
