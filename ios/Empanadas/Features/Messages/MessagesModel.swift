import Foundation

/// A conversation, pushed on the Messages tab's inbox or on whichever tab
/// showed a friend's profile (messagesDestinations()).
enum MessagesRoute: Hashable {
    /// The name is the title until the conversation loads.
    case conversation(id: String, name: String?)
    /// A search result: the conversation, walked back to that message.
    case message(id: String, name: String?, messageID: Int)
}

/// State behind the inbox: the conversations, newest first, and the players
/// the viewer blocked. Asked for as it shows and every 20 seconds while it
/// does (MessagesView), so a new message moves its conversation to the top.
@MainActor
@Observable
final class InboxModel {
    private(set) var inbox: Inbox?
    private(set) var isLoading = false
    private(set) var error: Error?
    /// The player a block or unblock is being sent for.
    private(set) var working: String?
    var actionError: String?
    /// Conversations from the pages after the first (Show Older Conversations), kept across the
    /// first page's refreshes, and where the next page starts.
    private(set) var older: [Conversation] = []
    private(set) var olderNext: Int?
    private(set) var olderMore = false
    private(set) var isLoadingOlder = false

    /// The first page, then the older ones it doesn't have (a conversation with a new message
    /// moves up into the first page).
    var shown: [Conversation] {
        let first = inbox?.conversations ?? []
        let ids = Set(first.map { PlayerID.raw($0.with.playerID) ?? $0.with.playerID })
        return first + older.filter { !ids.contains(PlayerID.raw($0.with.playerID) ?? $0.with.playerID) }
    }

    /// Whether there are conversations still to show.
    var hasMore: Bool { older.isEmpty ? inbox?.hasMore == true : olderMore }

    func loadOlder(app: AppModel) async {
        guard !isLoadingOlder, let from = older.isEmpty ? inbox?.next : olderNext else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let page = try await app.account.conversations(before: from)
            let known = Set(shown.map { PlayerID.raw($0.with.playerID) ?? $0.with.playerID })
            let fresh = page.conversations.filter { !known.contains(PlayerID.raw($0.with.playerID) ?? $0.with.playerID) }
            older += fresh
            olderNext = page.next
            // A site from before pages answers the first page again: nothing new, so no more.
            olderMore = page.hasMore && !fresh.isEmpty
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// How often the inbox asks again while it shows.
    static let pollInterval: Duration = .seconds(20)

    /// The copy kept on this device first (MessageCache), until the site answers.
    init() {
        guard let copy = MessageCache.inbox() else { return }
        var saved = Inbox()
        saved.conversations = copy.conversations
        saved.hasMore = copy.hasMore
        saved.next = copy.next
        inbox = saved
    }

    func load(app: AppModel) async {
        guard app.session == .signedIn, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let generation = OfflineStore.generation
            let fresh = try await app.account.conversations()
            inbox = fresh
            error = nil
            if let settings = fresh.settings { MessageSettings.known = settings }
            MessageCache.save(.init(conversations: fresh.conversations, hasMore: fresh.hasMore, next: fresh.next),
                              generation: generation)
            app.setUnreadMessages(fresh.unread)
        } catch {
            guard !Task.isCancelled else { return }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            self.error = error
        }
    }

    /// A conversation muted (or unmuted, `nil`) from a swipe in the inbox.
    func setMuted(_ conversation: Conversation, for length: MuteLength?, app: AppModel) async {
        do {
            let muted = try await app.account.muteConversation(conversation.with.playerID, for: length)
            Haptics.play("light")
            if var current = inbox, let index = current.conversations.firstIndex(where: { $0.id == conversation.id }) {
                current.conversations[index].muted = muted
                inbox = current
            }
            if let index = older.firstIndex(where: { $0.id == conversation.id }) { older[index].muted = muted }
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    /// A conversation out of the inbox until a newer message or it is opened again; `deleteMine`
    /// also deletes everything the viewer sent in it, for both of them.
    func delete(_ conversation: Conversation, deleteMine: Bool, app: AppModel) async {
        do {
            let unread = try await app.account.hideConversation(conversation.with.playerID, deleteMine: deleteMine)
            Haptics.play("success")
            if var current = inbox {
                current.conversations.removeAll { $0.id == conversation.id }
                inbox = current
                MessageCache.save(.init(conversations: current.conversations, hasMore: current.hasMore, next: current.next),
                                  generation: OfflineStore.generation)
            }
            older.removeAll { $0.id == conversation.id }
            if deleteMine { MessageCache.forget(conversation.with.playerID) }
            PushNotifications.shared.conversationOpened(with: conversation.with.playerID)
            app.setUnreadMessages(unread)
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    /// Everything in a conversation marked read, from a swipe in the inbox.
    func markRead(_ conversation: Conversation, app: AppModel) async {
        do {
            let unread = try await app.account.markMessagesRead(from: conversation.with.playerID)
            Haptics.play("light")
            if var current = inbox, let index = current.conversations.firstIndex(where: { $0.id == conversation.id }) {
                current.conversations[index].unread = 0
                inbox = current
            }
            if let index = older.firstIndex(where: { $0.id == conversation.id }) { older[index].unread = 0 }
            PushNotifications.shared.conversationOpened(with: conversation.with.playerID)
            app.setUnreadMessages(unread)
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    /// What the viewer shares while messaging, as the site last said.
    var settings: MessageSettings { inbox?.settings ?? MessageSettings.known }

    /// Read receipts or the typing indicator on or off (nil leaves one as it is).
    func setSettings(readReceipts: Bool? = nil, typing: Bool? = nil, app: AppModel) async {
        do {
            let fresh = try await app.account.messageSettings(readReceipts: readReceipts, typing: typing)
            Haptics.play("light")
            if var current = inbox {
                current.settings = fresh
                inbox = current
            }
            MessageSettings.known = fresh
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = (error as? MessageRefusal)?.reason == "unknown_action"
                ? "Message settings aren't available yet. Try again later." : error.localizedDescription
        }
    }

    func unblock(_ person: MessagePerson, app: AppModel) async {
        guard working == nil else { return }
        working = person.playerID
        defer { working = nil }
        do {
            try await app.account.setBlocked(person.playerID, false)
            Haptics.play("success")
            await load(app: app)
        } catch {
            Haptics.play("error")
            actionError = error.localizedDescription
        }
    }
}

/// A message on its way: shown at once, greyed until the site has it, and
/// with Try Again (under the same nonce, so the site keeps it once) if it
/// didn't go.
struct PendingMessage: Identifiable, Equatable, Codable {
    let nonce: String
    let text: String
    let at: Date
    var failed: String?
    /// The message it answers.
    var replyTo: Int?
    /// Written longer ago than ConversationModel.staleUnsent: waits to be sent by hand.
    var stale: Bool?
    /// The site's reason for refusing it for good (MessageRefusal.isFinal): kept to read or
    /// delete, but not sent again by itself.
    var refused: String?
    /// Not sent for want of a connection: it goes by itself once there is one (sendWaiting).
    var waiting: Bool?

    var id: String { nonce }
}

/// Which account the messages kept on this device (UnsentMessages,
/// MessageDrafts) are, as the site and the dashboard say (its uuid): each is
/// kept under it, so one account's never go out or show as another's. Until
/// an account is known they are kept as before, and move to it once it is.
enum MessageStore {
    static let ownerKey = "messagesAccount"

    static var owner: String? {
        UserDefaults.standard.string(forKey: ownerKey).flatMap(PlayerID.raw)
    }

    /// The signed-in account, from an answer. What was kept before they were
    /// by account was the account signed in then, as sign-out clears them.
    @MainActor
    static func noteOwner(_ uuid: String?) {
        guard let uuid, let raw = PlayerID.raw(uuid), raw != owner else { return }
        UserDefaults.standard.set(raw, forKey: ownerKey)
        for base in [UnsentMessages.key, MessageDrafts.key] {
            if let old = MessageKeptFile.data(base) {
                if MessageKeptFile.data(base + "." + raw) == nil { MessageKeptFile.set(old, for: base + "." + raw) }
                MessageKeptFile.set(nil, for: base)
            }
        }
    }

    static func key(_ base: String) -> String {
        owner.map { base + "." + $0 } ?? base
    }

    static func isKept(_ name: String) -> Bool {
        [UnsentMessages.key, MessageDrafts.key].contains { name == $0 || name.hasPrefix($0 + ".") }
    }

    /// Every account's, and whose they were: at sign-out.
    @MainActor
    static func forget() {
        MessageKeptFile.removeAll()
        UserDefaults.standard.removeObject(forKey: ownerKey)
    }
}

/// Where drafts and unsent messages are kept (MessageDrafts, UnsentMessages):
/// a file of their own in OfflineStore's folder, out of backups and the app's
/// preferences, locked by the passcode until the device is first unlocked.
/// Read once into memory. What UserDefaults held from before is moved over
/// the first time it is asked for.
@MainActor
enum MessageKeptFile {
    private static var memory: [String: Data]?

    private static var url: URL {
        OfflineStore.directory.appending(path: "messages-kept.json", directoryHint: .notDirectory)
    }

    private static func load() -> [String: Data] {
        if let memory { return memory }
        guard FileManager.default.fileExists(atPath: url.path()) else {
            memory = [:]
            return [:]
        }
        // There but not readable now (before the first unlock after a restart): asked again
        // next time, and nothing written over it meanwhile.
        guard let raw = try? Data(contentsOf: url), let all = try? JSONDecoder().decode([String: Data].self, from: raw) else { return [:] }
        memory = all
        return all
    }

    private static func write(_ all: [String: Data]) {
        guard memory != nil else { return }
        memory = all
        if all.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// From before: a copy UserDefaults held, taken out of it.
    private static func legacy(_ key: String) -> Data? {
        let defaults = UserDefaults.standard
        guard let old = defaults.object(forKey: key) else { return nil }
        defaults.removeObject(forKey: key)
        if let data = old as? Data { return data }
        if let drafts = old as? [String: String] { return try? JSONEncoder().encode(drafts) }
        return nil
    }

    static func data(_ key: String) -> Data? {
        var all = load()
        if all[key] == nil, let old = legacy(key) {
            all[key] = old
            write(all)
        }
        return all[key]
    }

    static func set(_ data: Data?, for key: String) {
        var all = load()
        if all[key] == data { return }
        all[key] = data
        write(all)
    }

    /// Every account's, and what UserDefaults still held from before.
    static func removeAll() {
        let defaults = UserDefaults.standard
        for name in defaults.dictionaryRepresentation().keys where MessageStore.isKept(name) {
            defaults.removeObject(forKey: name)
        }
        let kept = load()
        if memory == nil {
            // Unreadable now: gone all the same, at a sign-out.
            try? FileManager.default.removeItem(at: url)
            memory = [:]
            return
        }
        write(kept.filter { !MessageStore.isKept($0.key) })
    }
}

/// Messages not sent yet, kept on this device by account (MessageStore) and
/// conversation until the site has them or they're deleted, so closing the app
/// doesn't lose them. Cleared at sign-out (AppModel).
@MainActor
enum UnsentMessages {
    nonisolated static let key = "unsentMessages"

    private static func all() -> [String: [PendingMessage]] {
        guard let data = MessageKeptFile.data(MessageStore.key(Self.key)),
              let decoded = try? JSONDecoder().decode([String: [PendingMessage]].self, from: data) else { return [:] }
        return decoded
    }

    private static func conversation(_ playerID: String) -> String {
        PlayerID.raw(playerID) ?? playerID.lowercased()
    }

    static func load(_ playerID: String) -> [PendingMessage] {
        (all()[conversation(playerID)] ?? []).map {
            PendingMessage(nonce: $0.nonce, text: $0.text, at: $0.at, replyTo: $0.replyTo, refused: $0.refused)
        }
    }

    static func keep(_ message: PendingMessage, for playerID: String) {
        var list = load(playerID).filter { $0.nonce != message.nonce }
        list.append(PendingMessage(nonce: message.nonce, text: message.text, at: message.at, replyTo: message.replyTo,
                                   refused: message.refused))
        save(list, for: playerID)
    }

    static func drop(_ message: PendingMessage, for playerID: String) {
        save(load(playerID).filter { $0.nonce != message.nonce }, for: playerID)
    }

    static func clear() {
        MessageStore.forget()
    }

    private static func save(_ list: [PendingMessage], for playerID: String) {
        var everything = all()
        everything[conversation(playerID)] = list.isEmpty ? nil : list
        MessageKeptFile.set(everything.isEmpty ? nil : (try? JSONEncoder().encode(everything)), for: MessageStore.key(Self.key))
    }
}

/// What was typed and not sent yet, by account (MessageStore) and
/// conversation, kept on this device until it is sent or cleared. Cleared at
/// sign-out (AppModel).
@MainActor
enum MessageDrafts {
    nonisolated static let key = "messageDrafts"

    static func all() -> [String: String] {
        MessageKeptFile.data(MessageStore.key(Self.key)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    static func conversation(_ playerID: String) -> String {
        PlayerID.raw(playerID) ?? playerID.lowercased()
    }

    static func load(_ playerID: String) -> String {
        all()[conversation(playerID)] ?? ""
    }

    static func save(_ text: String, for playerID: String) {
        var everything = all()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        everything[conversation(playerID)] = trimmed.isEmpty ? nil : String(text.prefix(MessageText.maxLength + 200))
        MessageKeptFile.set(everything.isEmpty ? nil : (try? JSONEncoder().encode(everything)), for: MessageStore.key(Self.key))
    }

    static func clear() {
        MessageStore.forget()
    }
}

/// State behind one conversation: its messages, oldest first, what the viewer
/// is typing, and the messages on their way. Asks for what's new every few
/// seconds while it shows (ConversationView), and marks what the other player
/// sent read once it's on screen.
@MainActor
@Observable
final class ConversationModel {
    let playerID: String
    private(set) var with: MessagePerson?
    private(set) var messages: [DirectMessage] = [] {
        didSet { scheduleSave() }
    }
    private(set) var pending: [PendingMessage] = []
    /// Older messages to show: kept on this device, or on the site.
    private(set) var hasMore = false
    /// Newer messages the site has that aren't here: below a page opened
    /// around a message (showAround), until polls fill it in or showLatest.
    private(set) var hasNewer = false
    /// Messages a poll just filled in below a jump back: not news, so the
    /// conversation neither scrolls to them nor counts them as new.
    @ObservationIgnored private var quietAppend = false
    /// Older messages kept on this device (MessageCache) and not shown yet,
    /// oldest first: shown a page at a time as the top comes into view.
    @ObservationIgnored private var stored: [DirectMessage] = []
    /// The site has older ones than the oldest here, shown or stored.
    @ObservationIgnored private var siteHasMore = false
    /// The site's `now` when the copy kept on this device was its answer.
    @ObservationIgnored private var cachedSince: Date?
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// How many kept messages are shown at once, and added as the top shows.
    static let pageSize = 50
    private(set) var seenUpTo = 0
    private(set) var canMessage = false
    /// Why not: not_friends, blocked, unavailable, unverified.
    private(set) var reason: String?
    /// The viewer blocked them.
    private(set) var blocked = false
    /// End-to-end encryption, the same for both of them.
    private(set) var e2ee = ConversationEncryption()
    /// The viewer muted it: its messages don't notify (for the viewer alone).
    private(set) var muted: ConversationMute?
    var isMuted: Bool { muted?.holds() == true }
    private(set) var maxLength = MessageText.maxLength
    private(set) var isLoading = false
    private(set) var isLoadingOlder = false
    /// The last try at older messages failed: they are still there, behind Try Again.
    private(set) var olderFailed = false
    private(set) var error: Error?
    /// A block, unblock or report under way.
    private(set) var working = false
    var draft = ""
    var actionError: String?
    /// One of the viewer's own being edited in the box, while it still can be.
    private(set) var editing: DirectMessage?
    /// The message the next one answers.
    private(set) var replying: DirectMessage?
    /// The other player is typing.
    private(set) var theyAreTyping = false
    /// When the other player read the viewer's newest they have read.
    private(set) var seenAt: Date?
    /// What a message can be reacted with.
    private(set) var reactionChoices = MessageReactions.all
    /// When the site was last told the viewer is typing.
    private var typingSentAt: Date?
    /// What was in the box before an edit took it, put back after.
    private var draftBeforeEdit = ""
    /// Words put back in the box by the app (after an edit, a reply from a notification), not
    /// typed: the other player isn't told the viewer is typing for them.
    @ObservationIgnored private var quietDraft: String?
    /// Their first message the viewer hadn't read when it opened: a line goes above it.
    private(set) var unreadFrom: Int?
    /// Devices that appeared since this device last looked, while it is encrypted.
    private(set) var newDevices: NewDevices?
    /// The messages on their way, one after another, so the site stores them in
    /// the order they were written.
    @ObservationIgnored private var sending: Task<Void, Never>?
    /// The site's clock minus this device's, from the last answer.
    private var skew: TimeInterval = 0
    /// The last answer's `now`: a poll asks what changed since.
    private var since: Date?

    /// Now, by the site's clock: when an edit is still allowed.
    var serverNow: Date { Date().addingTimeInterval(skew) }

    /// How often an open conversation asks for what's new: every few seconds
    /// while it's lively, less often the longer it has been quiet. A
    /// notification for it asks at once (AppModel.openConversationNudges).
    static let pollInterval: Duration = .seconds(4)

    static func pollInterval(quietFor quiet: TimeInterval) -> Duration {
        if quiet < 30 { return pollInterval }
        if quiet < 120 { return .seconds(8) }
        return .seconds(15)
    }

    /// When something last happened here: a message either way, an edit,
    /// a reaction, them typing, or the viewer typing.
    @ObservationIgnored private var activeAt = Date()

    var nextPoll: Duration { Self.pollInterval(quietFor: Date().timeIntervalSince(activeAt)) }

    func noteActivity() {
        activeAt = Date()
    }
    /// An unsent message older than this waits to be sent by hand rather than
    /// arriving out of the blue.
    static let staleUnsent: TimeInterval = 600

    init(playerID: String, name: String?) {
        self.playerID = playerID
        if let name { with = MessagePerson(playerID: playerID, username: name) }
        draft = MessageDrafts.load(playerID)
        if let copy = MessageCache.thread(playerID) {
            with = copy.with
            canMessage = copy.canMessage
            reason = copy.reason
            e2ee = copy.e2ee ?? ConversationEncryption()
            muted = copy.muted
            let all = copy.restored()
            messages = Array(all.suffix(Self.pageSize))
            stored = Array(all.dropLast(Self.pageSize))
            siteHasMore = copy.hasMore
            cachedSince = copy.since
            hasMore = !stored.isEmpty || siteHasMore
            loaded = true
        }
    }

    /// Something to show: the first page, or the copy kept on this device.
    private(set) var loaded = false
    /// The site couldn't be reached last time it was asked, and what shows is what was kept.
    private(set) var offline = false
    /// Encrypted: earlier messages the site still has in plain text, sealed from
    /// here as it opens (sealHistory). -1: some may be, not counted yet.
    private(set) var plainLeft = 0
    @ObservationIgnored private var sealingHistory = false
    /// On screen (not under a profile pushed over it): only then is what they sent marked read.
    @ObservationIgnored private var isVisible = false
    /// The site has answered since this opened.
    private(set) var isFresh = false

    var title: String { with?.username ?? "Messages" }

    /// What the box can send now: something, and not too much.
    var canSend: Bool {
        let length = MessageText.length(draft)
        return (canMessage || editing != nil) && MessageText.canSend(draft) && length <= maxLength
    }

    /// Shown under the box as the limit nears.
    var charactersLeft: Int? {
        let left = maxLength - MessageText.length(draft)
        return left < 100 ? left : nil
    }

    /// The viewer's newest message, when the other player has read it.
    var seenMessageID: Int? {
        // Not a deleted one: the site doesn't count those as seen. Only at the newest.
        guard pending.isEmpty, !hasNewer, let newest = messages.last(where: { $0.kind == nil && !$0.deleted }), newest.fromMe, seenUpTo >= newest.id else { return nil }
        return newest.id
    }

    /// The newest page.
    func load(app: AppModel) async {
        guard app.session == .signedIn, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let thread = try await app.account.thread(with: playerID)
            let kept = merge(thread)
            apply(thread)
            loaded = true
            isFresh = true
            offline = false
            error = nil
            // What was edited or deleted among the kept ones since they were kept.
            if kept, let catchUp = cachedSince {
                cachedSince = nil
                if let changes = try? await app.account.thread(with: playerID, after: messages.last?.id, since: catchUp) {
                    for message in changes.changed { replace(message) }
                    let known = Set(messages.map(\.id))
                    let newer = changes.messages.filter { !known.contains($0.id) }
                    if !newer.isEmpty { messages = (messages + newer).sorted { $0.id < $1.id } }
                }
            }
            scheduleSave()
            if unreadFrom == nil {
                unreadFrom = messages.first(where: { !$0.fromMe && !$0.read && $0.kind == nil && !$0.deleted })?.id ?? 0
            }
            resendUnsent(app: app)
            if e2ee.on && plainLeft != 0 { Task { await sealHistory(app: app) } }
            await markRead(app: app)
        } catch {
            guard !Task.isCancelled else { return }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            if messages.isEmpty { self.error = error } else { offline = (error as? AccountError) == .network || !app.isOnline }
        }
    }

    /// What's new since the newest message shown, and whether they've read
    /// the viewer's. Quiet: a poll that fails is tried again by the next.
    func poll(app: AppModel) async {
        guard isFresh, app.session == .signedIn, app.isOnline, !isLoading else { return }
        do {
            let thread = try await app.account.thread(with: playerID, after: messages.last?.id, since: since)
            // Below a jump back, a poll fills in what is between (up to its most at a time).
            let fillingIn = hasNewer
            offline = false
            apply(thread)
            for message in thread.changed { replace(message) }
            let known = Set(messages.map(\.id))
            let fresh = thread.messages.filter { !known.contains($0.id) }
            if !fresh.isEmpty || !thread.changed.isEmpty || theyAreTyping { noteActivity() }
            if e2ee.on && plainLeft != 0 && !sealingHistory { Task { await sealHistory(app: app) } }
            if !fresh.isEmpty {
                quietAppend = fillingIn
                messages.append(contentsOf: fresh)
                messages.sort { $0.id < $1.id }
                if fresh.contains(where: { !$0.fromMe }) && !fillingIn { Haptics.play("light") }
                await markRead(app: app)
            }
        } catch {
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            if (error as? AccountError) == .network { offline = true }
        }
    }

    /// The page before the oldest shown, as the top comes into view.
    func loadOlder(app: AppModel) async {
        guard hasMore, !isLoadingOlder else { return }
        if !stored.isEmpty {
            let page = stored.suffix(Self.pageSize)
            stored.removeLast(page.count)
            messages = Array(page) + messages
            hasMore = !stored.isEmpty || siteHasMore
            return
        }
        guard siteHasMore, let oldest = messages.first else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let thread = try await app.account.thread(with: playerID, before: oldest.id)
            let known = Set(messages.map(\.id))
            messages = thread.messages.filter { !known.contains($0.id) } + messages
            siteHasMore = thread.hasMore
            hasMore = thread.hasMore
            olderFailed = false
        } catch is CancellationError {
            // Scrolled away before the answer: the next time the top shows, it asks again.
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            // Still more to load: Try Again asks.
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            olderFailed = true
        }
    }

    /// Whether what a poll just added filled in below a jump back (asked once).
    func takeQuietAppend() -> Bool {
        defer { quietAppend = false }
        return quietAppend
    }

    /// The page with message `id` in the middle (around=), in place of what
    /// shows: the rest of the conversation is still above it and, unless it
    /// reaches the newest, below it (hasNewer). False when the site didn't
    /// answer with it (or is from before around=).
    func showAround(_ id: Int, app: AppModel) async -> Bool {
        guard let thread = try? await app.account.thread(with: playerID, around: id),
              thread.messages.contains(where: { $0.id == id }) else { return false }
        stored = []
        hasNewer = thread.hasNewer
        messages = thread.messages
        siteHasMore = thread.hasMore
        hasMore = thread.hasMore
        olderFailed = false
        apply(thread)
        return true
    }

    /// Back to the newest page after a jump back, so what is sent or comes
    /// next follows on from it.
    func showLatest(app: AppModel) async {
        guard let thread = try? await app.account.thread(with: playerID) else {
            actionError = "Couldn't load the latest messages."
            return
        }
        stored = []
        hasNewer = false
        messages = thread.messages
        siteHasMore = thread.hasMore
        hasMore = thread.hasMore
        apply(thread)
        scheduleSave()
        await markRead(app: app)
    }

    private func apply(_ thread: MessageThread) {
        hasNewer = thread.hasNewer
        with = thread.with
        canMessage = thread.canMessage
        reason = thread.reason
        blocked = thread.blocked
        seenUpTo = thread.seenUpTo
        seenAt = thread.seenAt
        theyAreTyping = thread.canMessage && thread.typing
        muted = thread.muted
        reactionChoices = thread.reactions
        maxLength = thread.maxLength
        let wasOn = e2ee.on
        e2ee = thread.e2ee
        if let left = thread.plainLeft { plainLeft = left }
        // Turned on (by either of them): what was sent before gets sealed from here too.
        if e2ee.on && !wasOn && thread.plainLeft == nil { plainLeft = -1 }
        if let fresh = thread.newDevices { newDevices = fresh }
        if let now = thread.now {
            since = now
            skew = now.timeIntervalSinceNow
        }
    }

    /// The newest page, after what was kept on this device: the kept ones
    /// older than it stay when the two meet, else only the page. Whether
    /// any kept ones stayed.
    private func merge(_ thread: MessageThread) -> Bool {
        let fresh = thread.messages
        let known = stored + messages
        if let oldest = fresh.first?.id, let first = known.first?.id, let last = known.last?.id,
           first <= oldest, oldest <= last {
            stored = stored.filter { $0.id < oldest }
            messages = messages.filter { $0.id < oldest } + fresh
            hasMore = !stored.isEmpty || siteHasMore
            return true
        }
        stored = []
        messages = fresh
        siteHasMore = thread.hasMore
        hasMore = thread.hasMore
        return false
    }

    private func scheduleSave() {
        // Not while a page from the middle shows: what is kept is the newest.
        guard with != nil, !removed, !hasNewer else { return }
        let generation = OfflineStore.generation
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            self.save(generation: generation)
        }
    }

    private func save(generation: Int) {
        guard let with else { return }
        let all = stored + messages
        guard !all.isEmpty || isFresh else { return }
        let copy = MessageCache.ThreadCopy(with: with, messages: all, hasMore: siteHasMore, canMessage: canMessage,
                                           reason: reason, e2ee: e2ee, muted: muted,
                                           sealed: all.filter(\.sealed).map(\.id),
                                           untraced: all.filter(\.untraced).map(\.id), since: since ?? cachedSince)
        MessageCache.save(copy, for: playerID, generation: generation)
    }

    /// An edit or delete, from this device or the other side's.
    private func replace(_ message: DirectMessage) {
        if let index = stored.firstIndex(where: { $0.id == message.id }) {
            stored[index] = message
            scheduleSave()
            return
        }
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        var message = message
        // A reaction's answer isn't checked against the devices: the same envelope keeps its mark.
        if message.cipher != nil, message.cipher == messages[index].cipher { message.untraced = message.untraced || messages[index].untraced }
        messages[index] = message
        if message.deleted, editing?.id == message.id { stopEditing() }
    }

    /// Marks what they sent read, once it's been seen here.
    private func markRead(app: AppModel) async {
        guard isVisible, let newest = messages.last(where: { !$0.fromMe && !$0.read }) else { return }
        guard let unread = try? await app.account.markMessagesRead(from: playerID, upTo: newest.id) else { return }
        for index in messages.indices where !messages[index].fromMe && messages[index].id <= newest.id {
            messages[index].read = true
        }
        app.setUnreadMessages(unread)
    }

    /// On screen again (back from their profile, or opened): what came meanwhile is read now.
    func appeared(app: AppModel) {
        isVisible = true
        Task { await markRead(app: app) }
    }

    /// Off screen: not read while hidden, and their three dots go now rather than 6 seconds later.
    func disappeared(app: AppModel) {
        isVisible = false
        guard typingSentAt != nil else { return }
        typingSentAt = nil
        let id = playerID
        Task { try? await app.account.setTyping(false, to: id) }
    }

    /// Back online: what waited for a connection goes, in order.
    func sendWaiting(app: AppModel) {
        for index in pending.indices where pending[index].waiting == true {
            pending[index].waiting = nil
            pending[index].failed = nil
            enqueue(pending[index], app: app)
        }
    }

    // MARK: - Sending

    func send(app: AppModel) {
        guard canSend else { return }
        noteActivity()
        if let editing {
            let text = MessageText.cleaned(draft)
            stopEditing()
            Task { await saveEdit(editing, text: text, app: app) }
            return
        }
        let message = PendingMessage(nonce: MessageText.nonce(), text: MessageText.cleaned(draft), at: Date(), replyTo: replying?.id)
        draft = ""
        replying = nil
        typingSentAt = nil
        unreadFrom = 0
        MessageDrafts.save("", for: playerID)
        pending.append(message)
        UnsentMessages.keep(message, for: playerID)
        // After a jump back, the newest page first, so it lands after what came before it.
        if hasNewer {
            Task {
                await showLatest(app: app)
                enqueue(message, app: app)
            }
        } else {
            enqueue(message, app: app)
        }
    }

    func retry(_ message: PendingMessage, app: AppModel) {
        guard let index = pending.firstIndex(where: { $0.id == message.id }) else { return }
        pending[index].failed = nil
        pending[index].stale = nil
        pending[index].waiting = nil
        let again = pending[index]
        enqueue(again, app: app)
    }

    /// The devices note was read.
    func dismissNewDevices() {
        newDevices = nil
    }

    /// After the one before it, sent or not.
    private func enqueue(_ message: PendingMessage, app: AppModel) {
        let previous = sending
        sending = Task { [weak self] in
            await previous?.value
            await self?.deliver(message, app: app)
        }
    }

    /// Takes a message that didn't go back off the screen.
    func discard(_ message: PendingMessage) {
        pending.removeAll { $0.id == message.id }
        UnsentMessages.drop(message, for: playerID)
    }

    /// What didn't go last time, tried again under the same nonce (so the site
    /// keeps it once), once the conversation has loaded.
    private func resendUnsent(app: AppModel) {
        let stale = Date().addingTimeInterval(-Self.staleUnsent)
        let waiting = UnsentMessages.load(playerID).filter { saved in !pending.contains { $0.nonce == saved.nonce } }
            .map { saved -> PendingMessage in
                var message = saved
                message.waiting = nil
                if let refused = saved.refused {
                    message.failed = MessageRefusal.text(refused, name: with?.username ?? "", maxLength: maxLength)
                    message.stale = true
                } else if saved.at < stale {
                    message.failed = "Not sent yet."
                    message.stale = true
                }
                return message
            }
        pending += waiting
        for message in waiting where message.stale != true {
            enqueue(message, app: app)
        }
    }

    private func deliver(_ message: PendingMessage, app: AppModel) async {
        // Offline: it waits, and goes once the connection is back (sendWaiting).
        guard app.isOnline else {
            markWaiting(message)
            return
        }
        do {
            let sent = try await app.account.sendMessage(to: playerID, text: message.text, nonce: message.nonce, replyTo: message.replyTo)
            UnsentMessages.drop(message, for: playerID)
            pending.removeAll { $0.id == message.id }
            if !messages.contains(where: { $0.id == sent.message.id }) {
                messages.append(sent.message)
                messages.sort { $0.id < $1.id }
            }
            Haptics.play("light")
        } catch {
            if (error as? AccountError) == .network {
                markWaiting(message)
                return
            }
            Haptics.play("error")
            let refusal = error as? MessageRefusal
            if let refusal, refusal.closesConversation {
                canMessage = false
                reason = refusal.reason
            }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            let words = refusal.map { MessageRefusal.text($0.reason, name: with?.username ?? "", maxLength: maxLength) }
                ?? error.localizedDescription
            if let index = pending.firstIndex(where: { $0.id == message.id }) {
                pending[index].failed = words
                // Refused for good: kept to read or delete, not sent again by itself next time.
                pending[index].refused = refusal?.isFinal == true ? refusal?.reason : nil
                UnsentMessages.keep(pending[index], for: playerID)
            }
        }
    }

    private func markWaiting(_ message: PendingMessage) {
        guard let index = pending.firstIndex(where: { $0.id == message.id }) else { return }
        pending[index].failed = "Waiting for a connection. It sends once you're back online."
        pending[index].waiting = true
        UnsentMessages.keep(pending[index], for: playerID)
    }

    // MARK: - Replies, reactions and typing

    /// The message a reply answers, when it's loaded.
    func message(_ id: Int) -> DirectMessage? {
        messages.first { $0.id == id }
    }

    func startReplying(_ message: DirectMessage) {
        guard canMessage, message.id > 0, !message.deleted else { return }
        stopEditing()
        replying = message
    }

    func stopReplying() {
        replying = nil
    }

    /// The viewer's reaction, or "" to take it off. Shown at once, put back if the site says no.
    func react(_ message: DirectMessage, emoji: String, app: AppModel) async {
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        let before = messages[index].reactions
        messages[index].reactions.mine = emoji.isEmpty ? nil : emoji
        Haptics.play("light")
        do {
            let updated = try await app.account.react(to: message.id, with: playerID, emoji: emoji)
            replace(updated)
        } catch {
            Haptics.play("error")
            if let index = messages.firstIndex(where: { $0.id == message.id }) { messages[index].reactions = before }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = (error as? MessageRefusal).map { MessageRefusal.text($0.reason, name: with?.username ?? "") }
                ?? error.localizedDescription
        }
    }

    /// The box changed: kept as a draft, and the other player told the viewer is typing (at most
    /// every few seconds), or that they stopped once it's empty.
    func draftChanged(app: AppModel) {
        guard editing == nil else { return }
        MessageDrafts.save(draft, for: playerID)
        if let quiet = quietDraft {
            quietDraft = nil
            if quiet == draft { return }
        }
        guard canMessage, app.isOnline else { return }
        let typed = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Not shared (Message Settings): the site would drop it anyway.
        if typed && !MessageSettings.known.typing { return }
        if typed {
            if let sent = typingSentAt, Date().timeIntervalSince(sent) < 3 { return }
            typingSentAt = Date()
        } else {
            guard typingSentAt != nil else { return }
            typingSentAt = nil
        }
        let id = playerID
        Task { try? await app.account.setTyping(typed, to: id) }
    }

    // MARK: - End-to-end encryption

    /// On or off for both of them.
    func setEncrypted(_ on: Bool, app: AppModel) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            e2ee = try await app.account.setEncrypted(on, with: playerID)
            Haptics.play("success")
            // The note it left in the conversation.
            await poll(app: app)
            if on {
                plainLeft = -1
                Task { await sealHistory(app: app) }
            }
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = (error as? MessageRefusal).map { MessageRefusal.text($0.reason, name: with?.username ?? "") }
                ?? error.localizedDescription
        }
    }

    /// Once it's encrypted, what was sent before as plain text is sealed too, by
    /// whichever device of either of them opens it next, a batch at a time
    /// (AccountAPI.sealHistory). The sealed ones come back as changed on a poll.
    func sealHistory(app: AppModel) async {
        guard !sealingHistory, e2ee.on, app.isOnline else { return }
        sealingHistory = true
        defer { sealingHistory = false }
        var after = 0
        for _ in 0..<200 {
            guard e2ee.on, !Task.isCancelled else { return }
            guard let step = try? await app.account.sealHistory(with: playerID, after: after) else {
                // Asked again the next time it opens, when the count comes with it.
                plainLeft = max(plainLeft, 0)
                return
            }
            plainLeft = step.plainLeft
            after = step.after
            if step.done { break }
        }
    }

    // MARK: - Editing and deleting the viewer's own

    func canEdit(_ message: DirectMessage) -> Bool {
        message.canEdit(serverNow: serverNow)
    }

    /// Puts one of the viewer's own in the box to change it.
    func startEditing(_ message: DirectMessage) {
        guard canEdit(message) else {
            actionError = MessageRefusal.text("too_late")
            return
        }
        replying = nil
        if editing == nil { draftBeforeEdit = draft }
        editing = message
        draft = message.text
    }

    /// Puts words in the box without telling the other player the viewer is typing.
    func restoreDraft(_ text: String) {
        quietDraft = text
        draft = text
    }

    func stopEditing() {
        guard editing != nil else { return }
        editing = nil
        quietDraft = draftBeforeEdit
        draft = draftBeforeEdit
        draftBeforeEdit = ""
    }

    private func saveEdit(_ message: DirectMessage, text: String, app: AppModel) async {
        guard text != message.text, let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        messages[index].text = text
        do {
            let updated = try await app.account.editMessage(message.id, with: playerID, text: text, encrypted: message.encrypted,
                                                            nonce: message.nonce)
            replace(updated)
            Haptics.play("light")
        } catch {
            Haptics.play("error")
            if let index = messages.firstIndex(where: { $0.id == message.id }) { messages[index].text = message.text }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = (error as? MessageRefusal).map { MessageRefusal.text($0.reason, name: with?.username ?? "") }
                ?? error.localizedDescription
            // Not lost: back in the box, to edit again while it still can be, or send as a new one.
            if editing == nil && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let fresh = messages.first(where: { $0.id == message.id }), canEdit(fresh) { startEditing(fresh) }
                restoreDraft(text)
            }
        }
    }

    /// Deleted for both of them.
    func delete(_ message: DirectMessage, app: AppModel) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let updated = try await app.account.deleteMessage(message.id)
            replace(updated)
            Haptics.play("success")
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    // MARK: - Delete the conversation

    /// Deleted from the inbox (see InboxModel.delete). Nothing more is saved for it after.
    private(set) var removed = false

    /// True when the site has it, and the conversation should close.
    func deleteConversation(deleteMine: Bool, app: AppModel) async -> Bool {
        guard !working else { return false }
        working = true
        defer { working = false }
        do {
            let unread = try await app.account.hideConversation(playerID, deleteMine: deleteMine)
            Haptics.play("success")
            if deleteMine {
                removed = true
                saving?.cancel()
                MessageCache.forget(playerID)
            }
            PushNotifications.shared.conversationOpened(with: playerID)
            app.setUnreadMessages(unread)
            return true
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
            return false
        }
    }

    // MARK: - Mute

    /// Its notifications muted for a while or until turned off (`nil` unmutes), for the viewer only.
    func setMuted(_ length: MuteLength?, app: AppModel) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            muted = try await app.account.muteConversation(playerID, for: length)
            scheduleSave()
            Haptics.play("success")
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    // MARK: - Block and report

    func setBlocked(_ block: Bool, app: AppModel) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let unread = try await app.account.setBlocked(playerID, block)
            Haptics.play("success")
            app.setUnreadMessages(unread)
            // Blocking ends the friendship: profiles and Home say so.
            app.friendsChanged()
            await load(app: app)
        } catch {
            Haptics.play("error")
            actionError = error.localizedDescription
        }
    }

    /// Files the message as a report. True when the site has it.
    func report(_ message: DirectMessage, reason: ReportReason, note: String, app: AppModel) async -> Bool {
        guard !working else { return false }
        working = true
        defer { working = false }
        do {
            // The site can't read it: the report carries it as this device opened it.
            try await app.account.reportMessage(message.id, reason: reason, note: note,
                                                text: message.encrypted && !message.sealed ? message.text : "")
            Haptics.play("success")
            return true
        } catch {
            Haptics.play("error")
            actionError = error.localizedDescription
            return false
        }
    }
}
