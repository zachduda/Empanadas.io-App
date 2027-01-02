import Foundation

/// Pushed on the Messages tab's inbox or on whichever tab showed a friend's profile (messagesDestinations()).
enum MessagesRoute: Hashable {
    /// The name is the title until the conversation loads.
    case conversation(id: String, name: String?)
    case message(id: String, name: String?, messageID: Int)
}

/// Asked for as it shows and every 20 seconds while it does (MessagesView), so a new message moves its conversation to the top.
@MainActor
@Observable
final class InboxModel {
    private(set) var inbox: Inbox? {
        didSet { rebuildShown() }
    }
    private(set) var isLoading = false
    private(set) var error: Error?
    private(set) var working: String?
    var actionError: String?
    /// Pages after the first (Show Older Conversations), kept across refreshes of the first page.
    private(set) var older: [Conversation] = [] {
        didSet { rebuildShown() }
    }
    private(set) var olderNext: Int?
    private(set) var olderMore = false
    /// Once an older page has come, even one with nothing new in it.
    @ObservationIgnored private var isPaged = false
    @ObservationIgnored private var olderAt = Date.distantPast
    private(set) var isLoadingOlder = false
    /// Another device of the viewer's asking for their messages.
    var approval: AccountAPI.PairAsk?
    var removedNote: String?
    /// Answered this launch: not asked about again.
    @ObservationIgnored private var answered: Set<String> = []
    /// Bumped by each change made here: an answer asked for before it doesn't know of it.
    @ObservationIgnored private var changes = 0
    /// Kept on this device, by MessageDrafts.conversation.
    private(set) var drafts: [String: String] = [:]
    private(set) var unsent: Set<String> = []
    private(set) var pinned = PinnedConversations.all() {
        didSet { rebuildShown() }
    }
    @ObservationIgnored private var lookedForPinned = false

    func isPinned(_ conversation: Conversation) -> Bool {
        pinned.contains(MessageDrafts.conversation(conversation.with.playerID))
    }

    func setPinned(_ conversation: Conversation, _ on: Bool) {
        let id = MessageDrafts.conversation(conversation.with.playerID)
        if on { pinned.insert(id) } else { pinned.remove(id) }
        PinnedConversations.save(pinned)
        Haptics.play("light")
    }

    /// One pinned long ago is on an older page: a few are read for it, once.
    private func findPinned(app: AppModel) async {
        guard !lookedForPinned, !pinned.isEmpty else { return }
        for _ in 0..<3 where hasMore && !pinned.isSubset(of: shown.map { MessageDrafts.conversation($0.with.playerID) }) {
            // Looked for again with the next refresh.
            guard await loadOlder(app: app, quietly: true) else { return }
        }
        lookedForPinned = true
    }

    func refreshKept() {
        let written = MessageDrafts.all(), waiting = UnsentMessages.notSent()
        if drafts != written { drafts = written }
        if unsent != waiting { unsent = waiting }
    }

    /// A conversation with a new message moves up into the first page.
    /// Worked out when either list changes, not on each read (the view and loadOlder both read it).
    private(set) var shown: [Conversation] = []

    private func rebuildShown() {
        let first = inbox?.conversations ?? []
        let ids = Set(first.map { PlayerID.raw($0.with.playerID) ?? $0.with.playerID })
        let all = first + older.filter { !ids.contains(PlayerID.raw($0.with.playerID) ?? $0.with.playerID) }
        shown = pinned.isEmpty ? all : all.filter(isPinned) + all.filter { !isPinned($0) }
    }

    /// Pushed off the first page by newer ones: they join the older pages, or they would be in neither.
    private func keepPushedOff(by fresh: Inbox) {
        guard isPaged || isLoadingOlder, fresh.hasMore, let edge = fresh.conversations.last?.last.id else { return }
        let still = Set(fresh.conversations.map(\.id))
        let pushed = (inbox?.conversations ?? []).filter { !still.contains($0.id) && $0.last.id < edge }
        guard !pushed.isEmpty else { return }
        let moved = Set(pushed.map(\.id))
        older = pushed + older.filter { !moved.contains($0.id) }
    }

    /// Only the first page is asked for again: who was online on the others is forgotten after a while.
    private func forgetOldPresence() {
        guard !olderAt.isFresh(for: MessagePerson.presenceLife), older.contains(where: { $0.with.state != nil }) else { return }
        older = older.map(\.withoutPresence)
    }

    var hasMore: Bool { isPaged ? olderMore : inbox?.hasMore == true }

    /// False when it couldn't.
    @discardableResult
    func loadOlder(app: AppModel, quietly: Bool = false) async -> Bool {
        guard !isLoadingOlder, let from = isPaged ? olderNext : inbox?.next else { return false }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let page = try await app.account.conversations(before: from)
            let known = Set(shown.map { PlayerID.raw($0.with.playerID) ?? $0.with.playerID })
            let fresh = page.conversations.filter { !known.contains(PlayerID.raw($0.with.playerID) ?? $0.with.playerID) }
            isPaged = true
            olderNext = page.next
            // Conversations already here can fill a page with more behind it.
            olderMore = page.hasMore && page.next.map { $0 < from } == true
            olderAt = Date()
            older += fresh
            return true
        } catch {
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            if !quietly { actionError = error.localizedDescription }
            return false
        }
    }

    static let pollInterval: Duration = .seconds(20)

    /// Starts from the copy kept on this device (MessageCache) until the site answers.
    init() {
        guard let copy = MessageCache.inbox() else { return }
        var saved = Inbox()
        saved.conversations = copy.conversations.map(\.withoutPresence)
        saved.hasMore = copy.hasMore
        saved.next = copy.next
        inbox = saved
        rebuildShown()
    }

    func load(app: AppModel) async {
        guard app.session == .signedIn, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let generation = OfflineStore.generation
            var asked = changes
            var fresh = try await app.account.conversations()
            while asked != changes {
                asked = changes
                fresh = try await app.account.conversations()
            }
            keepPushedOff(by: fresh)
            forgetOldPresence()
            inbox = fresh
            error = nil
            if let settings = fresh.settings { MessageSettings.known = settings }
            MessageGroup.Limits.known = fresh.groups
            MessageCache.save(.init(conversations: fresh.conversations, hasMore: fresh.hasMore, next: fresh.next),
                              generation: generation)
            app.setUnreadMessages(fresh.unread)
            if !MessagesLock.isChosen {
                Spotlight.show(.chat, fresh.conversations.map { .init(playerID: $0.with.playerID, name: $0.with.username) }, complete: !fresh.hasMore)
            }
            await findPinned(app: app)
            Task {
                await UnsentMessages.sendWaiting(app: app)
                refreshKept()
            }
        } catch {
            guard !Task.isCancelled else { return }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            self.error = error
            return
        }
        if (inbox?.pairingWaiting ?? 0) > 0, approval == nil, let asks = try? await app.account.pairAsks() {
            approval = asks.first { !answered.contains($0.device) }
        }
    }

    /// A device that asked again (its notification): asked about again even after Later.
    func askAgain() {
        answered.removeAll()
    }

    func answer(_ ask: AccountAPI.PairAsk) {
        answered.insert(ask.device)
        if approval?.device == ask.device { approval = nil }
    }

    func notMe(_ ask: AccountAPI.PairAsk, app: AppModel) async {
        answer(ask)
        do {
            try await app.account.forgetDevice(ask.device)
            Haptics.play("success")
            removedNote = String(localized: "If that wasn't you, change your password: someone may have it.")
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    func setMuted(_ conversation: Conversation, for length: MuteLength?, app: AppModel) async {
        do {
            let muted = try await app.account.muteConversation(conversation.with.playerID, for: length)
            changes += 1
            Haptics.play("light")
            if var current = inbox, let index = current.conversations.firstIndex(where: { $0.id == conversation.id }) {
                current.conversations[index].muted = muted
                inbox = current
            }
            if let index = older.firstIndex(where: { $0.id == conversation.id }) { older[index].muted = muted }
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = MessageRefusal.changeText(error)
        }
    }

    /// Hidden until a newer message or it is opened again; `deleteMine` also deletes everything the viewer sent in it, for both.
    func delete(_ conversation: Conversation, deleteMine: Bool, app: AppModel) async {
        do {
            let unread = try await app.account.hideConversation(conversation.with.playerID, deleteMine: deleteMine)
            changes += 1
            Haptics.play("success")
            if var current = inbox {
                current.conversations.removeAll { $0.id == conversation.id }
                inbox = current
                MessageCache.save(.init(conversations: current.conversations, hasMore: current.hasMore, next: current.next),
                                  generation: OfflineStore.generation)
            }
            older.removeAll { $0.id == conversation.id }
            unpin(conversation.with.playerID)
            Spotlight.remove(.chat, conversation.with.playerID)
            if deleteMine { MessageCache.forget(conversation.with.playerID) }
            UnsentMessages.forget(conversation.with.playerID)
            MessageDrafts.save("", for: conversation.with.playerID)
            refreshKept()
            PushNotifications.shared.conversationOpened(with: conversation.with.playerID)
            app.setUnreadMessages(unread)
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    /// Out of a group, which then leaves the list.
    func leave(_ conversation: Conversation, app: AppModel) async {
        do {
            let unread = try await app.account.leaveGroup(conversation.with.playerID)
            Haptics.play("success")
            app.leftGroup(conversation.with.playerID)
            app.setUnreadMessages(unread)
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = MessageRefusal.groupChangeText(error) { _ in nil }
        }
    }

    /// Everything was erased (MessageHistoryModel.eraseAll).
    func erased() {
        changes += 1
        if var current = inbox {
            current.conversations = []
            current.hasMore = false
            current.next = nil
            inbox = current
        }
        older = []
        olderNext = nil
        olderMore = false
        isPaged = false
        pinned = []
        refreshKept()
    }

    /// Deleted from inside the conversation.
    func removed(_ playerID: String) {
        changes += 1
        if var current = inbox {
            current.conversations.removeAll { PlayerID.same($0.with.playerID, playerID) }
            inbox = current
            MessageCache.save(.init(conversations: current.conversations, hasMore: current.hasMore, next: current.next),
                              generation: OfflineStore.generation)
        }
        older.removeAll { PlayerID.same($0.with.playerID, playerID) }
        unpin(playerID)
        Spotlight.remove(.chat, playerID)
        refreshKept()
    }

    private func unpin(_ playerID: String) {
        guard pinned.remove(MessageDrafts.conversation(playerID)) != nil else { return }
        PinnedConversations.save(pinned)
    }

    func markRead(_ conversation: Conversation, app: AppModel) async {
        do {
            let unread = try await app.account.markMessagesRead(from: conversation.with.playerID)
            setUnread(conversation, 0)
            PushNotifications.shared.conversationRead(with: conversation.with.playerID)
            app.setUnreadMessages(unread)
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    func markUnread(_ conversation: Conversation, app: AppModel) async {
        do {
            let unread = try await app.account.markConversationUnread(conversation.with.playerID)
            setUnread(conversation, 1, marked: true)
            app.setUnreadMessages(unread)
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = MessageRefusal.changeText(error)
        }
    }

    private func setUnread(_ conversation: Conversation, _ count: Int, marked: Bool = false) {
        changes += 1
        Haptics.play("light")
        if var current = inbox, let index = current.conversations.firstIndex(where: { $0.id == conversation.id }) {
            current.conversations[index].unread = count
            current.conversations[index].markedUnread = marked
            inbox = current
        }
        if let index = older.firstIndex(where: { $0.id == conversation.id }) {
            older[index].unread = count
            older[index].markedUnread = marked
        }
    }

    var settings: MessageSettings { inbox?.settings ?? MessageSettings.known }

    func setSettings(readReceipts: Bool? = nil, typing: Bool? = nil, encrypt: Bool? = nil, app: AppModel) async {
        do {
            let fresh = try await app.account.messageSettings(readReceipts: readReceipts, typing: typing, encrypt: encrypt)
            changes += 1
            Haptics.play("light")
            if var current = inbox {
                current.settings = fresh
                inbox = current
            }
            MessageSettings.known = fresh
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = MessageRefusal.isUnknownAction(error)
                ? String(localized: "Message settings aren't available yet. Try again later.") : error.localizedDescription
        }
    }

    func unblock(_ person: MessagePerson, app: AppModel) async {
        guard working == nil else { return }
        working = person.playerID
        defer { working = nil }
        do {
            try await app.account.setBlocked(person.playerID, false)
            changes += 1
            Haptics.play("success")
            await load(app: app)
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }
}

struct PendingMessage: Identifiable, Equatable, Codable {
    let nonce: String
    let text: String
    /// Written, or last tried again by hand.
    var at: Date
    /// Why it waits for the player.
    var failed: String?
    var replyTo: Int?
    /// Written longer ago than ConversationModel.staleUnsent: waits to be sent by hand.
    var stale: Bool?
    /// The site's reason for refusing it for good (MessageRefusal.isFinal): kept to read or delete, not resent by itself.
    var refused: String?
    /// Why it hasn't gone yet, though it will by itself (sendWaiting).
    var waiting: String?
    /// The refusal the player was asked about (Consent), and whether it goes as plain text since they agreed to that.
    var asked: String?
    var plainOk: Bool?
    /// What opens its photo, whose sealed bytes are in UnsentPhotos.
    var photo: MessageCrypto.Photo?
    /// The site's id for the photo once it is up. Only on the kept copy (UnsentMessages).
    var uploaded: String?

    var id: String { nonce }
}

/// Which account the kept messages (UnsentMessages, MessageDrafts) belong to (its uuid), so one account's never go out or show as another's. Until known they are kept unscoped and move to the account once it is.
enum MessageStore {
    static let ownerKey = "messagesAccount"

    static var owner: String? {
        UserDefaults.standard.string(forKey: ownerKey).flatMap(PlayerID.raw)
    }

    /// What was kept before it was by account belonged to the account signed in then, as sign-out clears them.
    @MainActor
    static func noteOwner(_ uuid: String?) {
        guard let uuid, let raw = PlayerID.raw(uuid), raw != owner else { return }
        UserDefaults.standard.set(raw, forKey: ownerKey)
        MessagePreviews.sync()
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

    /// At sign-out.
    @MainActor
    static func forget() {
        MessageKeptFile.removeAll()
        UnsentPhotos.clear()
        PhotoDraft.clear()
        UserDefaults.standard.removeObject(forKey: ownerKey)
    }
}

/// A file of their own in OfflineStore's folder, out of backups and preferences, locked by the passcode until first unlock. Read once into memory; what UserDefaults held before is moved over on first use.
@MainActor
enum MessageKeptFile {
    private static var memory: [String: Data]?
    /// Writes made while the file was unreadable (before the first unlock after a restart): laid over it once it can be read, rather than lost.
    private static var deferred: [String: Data?] = [:]

    private static var url: URL {
        OfflineStore.directory.appending(path: "messages-kept.json", directoryHint: .notDirectory)
    }

    private static func load() -> [String: Data] {
        if let memory { return memory }
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return adopt([:])
        }
        // There but unreadable now (before the first unlock after a restart): asked again next time, and nothing written over it meanwhile (set() holds on to what it is given).
        guard let raw = try? Data(contentsOf: url) else { return [:] }
        // Read but damaged: started over, or nothing would be kept again until a sign-out.
        return adopt((try? JSONDecoder().decode([String: Data].self, from: raw)) ?? [:])
    }

    /// The file's contents, with what was set while it couldn't be read on top.
    private static func adopt(_ all: [String: Data]) -> [String: Data] {
        memory = all
        guard !deferred.isEmpty else { return all }
        var merged = all
        for (key, value) in deferred { merged[key] = value }
        deferred = [:]
        write(merged)
        return merged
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

    /// A copy UserDefaults held, taken out of it.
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
        if memory == nil { return deferred[key] ?? nil }
        if all[key] == nil, let old = legacy(key) {
            all[key] = old
            write(all)
        }
        return all[key]
    }

    static func set(_ data: Data?, for key: String) {
        var all = load()
        if memory == nil {
            deferred.updateValue(data, forKey: key)
            return
        }
        if all[key] == data { return }
        all[key] = data
        write(all)
    }

    /// From the disk the next time, as after a launch (the tests).
    static func reread() { memory = nil }

    /// Including what UserDefaults still held.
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
            deferred = [:]
            return
        }
        write(kept.filter { !MessageStore.isKept($0.key) })
    }
}

/// Kept by account (MessageStore) and conversation until the site has them or they're deleted. Cleared at sign-out (AppModel).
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
            PendingMessage(nonce: $0.nonce, text: $0.text, at: $0.at, replyTo: $0.replyTo, refused: $0.refused, photo: $0.photo, uploaded: $0.uploaded)
        }
    }

    static func keep(_ message: PendingMessage, for playerID: String) {
        var list = load(playerID)
        // In its place: they go again in the order they are kept.
        let index = list.firstIndex { $0.nonce == message.nonce }
        let kept = PendingMessage(nonce: message.nonce, text: message.text, at: message.at, replyTo: message.replyTo,
                                  refused: message.refused, photo: message.photo, uploaded: index.flatMap { list[$0].uploaded })
        if let index { list[index] = kept } else { list.append(kept) }
        save(list, for: playerID)
    }

    static func drop(_ message: PendingMessage, for playerID: String) {
        save(load(playerID).filter { $0.nonce != message.nonce }, for: playerID)
        if message.photo != nil { UnsentPhotos.drop(message.nonce) }
    }

    private static func uploaded(_ message: PendingMessage, for playerID: String) -> String? {
        load(playerID).first { $0.nonce == message.nonce }?.uploaded
    }

    /// Its photo is still to go up.
    static func isLarge(_ message: PendingMessage, for playerID: String) -> Bool {
        message.photo != nil && uploaded(message, for: playerID) == nil
    }

    private static func note(upload: String?, of message: PendingMessage, for playerID: String) {
        var list = load(playerID)
        guard let index = list.firstIndex(where: { $0.nonce == message.nonce }) else { return }
        list[index].uploaded = upload
        save(list, for: playerID)
    }

    /// Photos on their way, by nonce: a conversation left or opened meanwhile waits for the same one rather than sending it again.
    private static var going: [String: Task<SentMessage, Error>] = [:]

    static func send(_ message: PendingMessage, to playerID: String, plainOk: Bool = false, app: AppModel) async throws -> SentMessage {
        guard let photo = message.photo else {
            // Sent and the app left at once: it still goes, rather than when the app is next opened.
            let time = BackgroundTime()
            defer { time.end() }
            return try await app.account.sendMessage(to: playerID, text: message.text, nonce: message.nonce, replyTo: message.replyTo, plainOk: plainOk)
        }
        if let already = going[message.nonce] { return try await already.value }
        let task = Task {
            defer { going[message.nonce] = nil }
            return try await send(message, photo, to: playerID, app: app)
        }
        going[message.nonce] = task
        return try await task.value
    }

    /// It goes up first, once: after a lost connection only its message goes again. The site lets go of one it has waited a day for, and then it goes up again.
    private static func send(_ message: PendingMessage, _ photo: MessageCrypto.Photo, to playerID: String, app: AppModel) async throws -> SentMessage {
        let time = BackgroundTime()
        defer { time.end() }
        let generation = OfflineStore.generation
        guard let sealed = await UnsentPhotos.data(message.nonce) else { throw MessageRefusal(reason: "photo_lost") }
        var upload = uploaded(message, for: playerID)
        var again = true
        while true {
            do {
                if upload == nil {
                    upload = try await app.account.uploadPhoto(sealed, to: playerID)
                    // Signed out or deleted while it went up.
                    guard generation == OfflineStore.generation, load(playerID).contains(where: { $0.nonce == message.nonce }) else { throw CancellationError() }
                    note(upload: upload, of: message, for: playerID)
                }
                let sent = try await app.account.sendMessage(to: playerID, text: message.text, nonce: message.nonce, replyTo: message.replyTo,
                                                             photo: (id: upload ?? "", opens: photo))
                if generation == OfflineStore.generation { MessagePhotos.shared.keep(sealed, in: sent.message.id) }
                return sent
            } catch let refusal as MessageRefusal where refusal.reason == "photo_gone" && again {
                again = false
                upload = nil
                note(upload: nil, of: message, for: playerID)
            } catch let refusal as MessageRefusal where refusal.reason == "no_keys" {
                throw MessageRefusal(reason: "no_photo_keys")
            }
        }
    }

    /// Conversations with one the site refused or that has waited longer than a send takes.
    static func notSent(now: Date = Date()) -> Set<String> {
        Set(all().filter { $0.value.contains { $0.refused != nil || !$0.at.isFresh(for: 15, now: now) } }.keys)
    }

    /// Between tries while the site is in trouble; after them it waits for the player.
    static var pauses: [TimeInterval] = [5, 15, 45]
    static let longestPause = 300

    /// How long until a message that failed goes again by itself. Nil for one that doesn't, or not on a clock (no connection).
    static func pause(after error: Error, _ message: PendingMessage, tries: Int) -> TimeInterval? {
        guard message.at.timeIntervalSinceNow > -ConversationModel.staleUnsent else { return nil }
        let refusal = error as? MessageRefusal
        if refusal?.reason == "rate_limited" || (error as? AccountError) == .rateLimited {
            let wait = max(1, refusal?.retryAfter ?? 60)
            return wait <= longestPause ? TimeInterval(wait) : nil
        }
        switch error {
        case AccountError.server, AccountError.unavailable: break
        default: guard (500...599).contains(refusal?.status ?? 0) else { return nil }
        }
        return tries < pauses.count ? pauses[tries] : nil
    }

    private static var isSending = false

    /// Those that waited or were cut off, in the order written; one that goes again by itself holds those after it. The open conversation sends its own (ConversationModel.sendWaiting). The same nonce, so one the site did get isn't stored twice.
    static func sendWaiting(app: AppModel) async {
        guard !isSending, app.session == .signedIn, app.isOnline else { return }
        isSending = true
        defer { isSending = false }
        let generation = OfflineStore.generation
        for player in all().keys.sorted() {
            var passed = Set<String>(), tries = 0
            while app.openConversation.map(conversation) != player, let message = load(player).first(where: {
                $0.refused == nil && !passed.contains($0.nonce) && $0.at.timeIntervalSinceNow > -ConversationModel.staleUnsent
            }) {
                do {
                    _ = try await send(message, to: player, app: app)
                    guard generation == OfflineStore.generation else { return }
                    drop(message, for: player)
                    tries = 0
                } catch {
                    guard generation == OfflineStore.generation else { return }
                    if (error as? MessageRefusal)?.isFinal == true {
                        var refused = message
                        refused.refused = (error as? MessageRefusal)?.reason
                        keep(refused, for: player)
                    } else if let seconds = pause(after: error, message, tries: tries) {
                        tries += 1
                        try? await Task.sleep(for: .seconds(seconds))
                        guard generation == OfflineStore.generation, app.session == .signedIn, app.isOnline else { return }
                    } else if error is MessageRefusal || error is CancellationError {
                        passed.insert(message.nonce)
                    } else {
                        return
                    }
                }
            }
        }
    }

    /// What waits for a friend, ahead of a reply typed on a notification. Throws at one that would hold the reply back too. A photo still to go up stays, with what follows it: a reply has only seconds.
    static func sendFirst(to playerID: String, app: AppModel) async throws {
        let generation = OfflineStore.generation
        for message in load(playerID) where message.refused == nil && message.at.timeIntervalSinceNow > -ConversationModel.staleUnsent {
            if isLarge(message, for: playerID) { return }
            do {
                _ = try await send(message, to: playerID, app: app)
                guard generation == OfflineStore.generation else { throw CancellationError() }
                drop(message, for: playerID)
            } catch let refusal as MessageRefusal where pause(after: refusal, message, tries: 0) == nil {
                guard refusal.isFinal else { continue }
                var refused = message
                refused.refused = refusal.reason
                keep(refused, for: playerID)
            }
        }
    }

    static func clear() {
        MessageStore.forget()
    }

    static func forget(_ playerID: String) {
        for message in load(playerID) where message.photo != nil { UnsentPhotos.drop(message.nonce) }
        save([], for: playerID)
    }

    static func forgetAll() {
        for player in all().keys { forget(player) }
    }

    private static func save(_ list: [PendingMessage], for playerID: String) {
        var everything = all()
        everything[conversation(playerID)] = list.isEmpty ? nil : list
        MessageKeptFile.set(everything.isEmpty ? nil : (try? JSONEncoder().encode(everything)), for: MessageStore.key(Self.key))
    }
}

/// On this device alone, and gone at sign-out.
enum PinnedConversations {
    private static let key = "messages.pinned"

    static func all() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    static func save(_ ids: Set<String>) {
        UserDefaults.standard.set(ids.sorted(), forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// Kept by account (MessageStore) and conversation until sent or cleared. Cleared at sign-out (AppModel).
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

    /// While signed in, unlike clear().
    static func forgetAll() {
        MessageKeptFile.set(nil, for: MessageStore.key(Self.key))
    }

    static func clear() {
        MessageStore.forget()
    }
}

/// Asks for what's new every few seconds while it shows (ConversationView), and marks what the other player sent read once it's on screen.
@MainActor
@Observable
final class ConversationModel {
    let playerID: String
    private(set) var with: MessagePerson?
    /// When it is one: `with` is then the group itself.
    private(set) var group: MessageGroup?
    /// In a group: how far each has read, and who is typing (raw uuids).
    private(set) var seen: [GroupSeen] = []
    private(set) var typers: [String] = []
    private(set) var messages: [DirectMessage] = [] {
        didSet {
            revision &+= 1
            scheduleSave()
        }
    }
    /// Bumped with every change to `messages`, so the screen can tell its rows are still current without comparing them all (ConversationView.timeline). Not observed: `messages` is.
    @ObservationIgnored private(set) var revision = 0
    private(set) var pending: [PendingMessage] = []
    /// Kept on this device, or on the site.
    private(set) var hasMore = false
    /// Below a page opened around a message (showAround), until polls fill it in or showLatest.
    private(set) var hasNewer = false
    /// Filled in below a jump back: not news, so the conversation neither scrolls to them nor counts them as new.
    @ObservationIgnored private var quietAppend = false
    /// Kept on this device (MessageCache) and not shown yet, oldest first: shown a page at a time as the top comes into view.
    @ObservationIgnored private var stored: [DirectMessage] = []
    /// Older than the oldest here, shown or stored.
    @ObservationIgnored private var siteHasMore = false
    /// Bumped when another page takes the place of what shows (replaceWindow): an answer asked for before then doesn't belong with it.
    @ObservationIgnored private var window = 0
    /// To a kept message, before the site first answered: what shows stays even if the newest page doesn't meet it (merge).
    @ObservationIgnored private var jumpedBack = false
    /// The site's `now` when the copy kept on this device was its answer.
    @ObservationIgnored private var cachedSince: Date?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var savingDraft: Task<Void, Never>?
    @ObservationIgnored private var sealing: Task<Void, Never>?
    static let pageSize = 50
    private(set) var seenUpTo = 0
    private(set) var canMessage = false
    /// not_friends, blocked, unavailable, unverified; of a group left, removed, alone.
    private(set) var reason: String?
    private(set) var blocked = false
    private(set) var e2ee = ConversationEncryption()
    /// On, or off since this device saw it on and the viewer hasn't sent plain text: what comes in plain text is said to.
    private(set) var expectsEncryption = false
    /// For the viewer alone.
    private(set) var muted: ConversationMute?
    var isMuted: Bool { muted?.holds() == true }
    private(set) var maxLength = MessageText.maxLength
    /// The most the site takes: nil until it says, 0 while photos are off.
    private(set) var photoBytes: Int?
    private(set) var photosWebP = false
    /// Theirs that can open a photo, as far as the site has said.
    private(set) var hasTheirKeys = true
    let photos: PhotoDraft
    var takesPhotos: Bool { canMessage && (photoBytes ?? 0) > 0 }
    private(set) var isLoading = false
    private(set) var isLoadingOlder = false
    /// Still there, behind Try Again.
    private(set) var olderFailed = false
    private(set) var error: Error?
    private(set) var working = false
    var draft = ""
    /// Bumped after a send so the field is rebuilt: iOS can keep the old text on screen when it is cleared during autocorrect or dictation.
    private(set) var composerEpoch = 0
    var actionError: String?
    /// Asked before it goes: as plain text, where the site says encryption is off but this device saw it on ("encryption_off"), or to a device added since the friend was verified ("devices_changed").
    var consent: Consent?

    struct Consent {
        enum What {
            case send
            case edit(DirectMessage, String)
        }

        static let reasons = ["encryption_off", "devices_changed"]
        let reason: String
        let what: What
        var isPlain: Bool { reason == "encryption_off" }
    }

    /// Whether the viewer verified them, and whether their devices are still the same.
    private(set) var check = MessageDeviceBook.Check.none
    /// While it still can be.
    private(set) var editing: DirectMessage?
    private(set) var replying: DirectMessage?
    private(set) var theyAreTyping = false
    private(set) var seenAt: Date?
    private(set) var reactionChoices = MessageReactions.all
    private(set) var anyReaction = false
    private var typingSentAt: Date?
    private var draftBeforeEdit = ""
    /// Put back by the app (after an edit, a reply from a notification), not typed: the other player isn't told the viewer is typing.
    @ObservationIgnored private var quietDraft: String?
    /// A line goes above it.
    private(set) var unreadFrom: Int?
    private(set) var newDevices: NewDevices?
    /// Asks for a copy of this conversation, either way (MessageRestore).
    private(set) var restore: MessageRestore?
    /// Asks put off with Later, or a decline seen, by device: not shown again while this is open.
    private(set) var laterCopies: Set<String> = []
    /// While this device sends its copy to theirs.
    private(set) var copyProgress: String?
    /// Their copy brought more here: opened again from the start (ConversationView).
    private(set) var copyArrived = 0
    var copyNote: String?
    @ObservationIgnored private var copySeen: Int?
    @ObservationIgnored private var copyOpenedAt = Date.distantPast
    /// One after another, so the site stores them in the order they were written.
    @ObservationIgnored private var sending: Task<Void, Never>?
    /// Nothing goes until then, or without a time until there is a connection.
    @ObservationIgnored private var held: (until: Date?, words: String)?
    @ObservationIgnored private var resuming: Task<Void, Never>?
    /// Of the first in line, while the site is in trouble.
    @ObservationIgnored private var tries = 0
    /// Times in a row its photo was lost on the way though there is a connection.
    @ObservationIgnored private var lost = 0
    /// Sent from further up: the latest messages show first.
    @ObservationIgnored private var latestFirst = false
    @ObservationIgnored private var skew: TimeInterval = 0
    /// A poll asks what changed since.
    @ObservationIgnored private var since: Date?
    /// How far the site's answers reach, which a poll asks from. Not the newest held: a message just sent can be newer than one of theirs that hasn't come yet.
    @ObservationIgnored private var reached: Int?
    /// Sent from here while this has been open: a page asked for before one of them went doesn't have it.
    @ObservationIgnored private var sentHere: Set<Int> = []
    /// Up to which one is being marked read now.
    @ObservationIgnored private var markingRead: Int?
    /// A failed reply from a notification, put back in the box: sent unchanged it keeps its nonce, so one the site did get isn't stored twice.
    @ObservationIgnored private var unsentReply: (text: String, nonce: String)?

    /// When an edit is still allowed.
    var serverNow: Date { Date().addingTimeInterval(skew) }

    /// Every few seconds while lively, less often the longer it has been quiet. A notification for it asks at once (AppModel.openConversationNudges).
    static let pollInterval: Duration = .seconds(4)

    static func pollInterval(quietFor quiet: TimeInterval) -> Duration {
        if quiet < 30 { return pollInterval }
        if quiet < 120 { return .seconds(8) }
        return .seconds(15)
    }

    /// A message either way, an edit, a reaction, them typing, or the viewer typing.
    @ObservationIgnored private var activeAt = Date()

    var nextPoll: Duration { Self.pollInterval(quietFor: Date().timeIntervalSince(activeAt)) }

    func nextPoll(lowData: Bool) -> Duration {
        lowData ? Self.pollInterval(quietFor: .infinity) : nextPoll
    }

    func noteActivity() {
        activeAt = Date()
    }
    /// Waits to be sent by hand rather than arriving out of the blue.
    static let staleUnsent: TimeInterval = 600
    /// After a sign-out nothing is sent or kept from here: it would go to, or as, whoever signs in next.
    @ObservationIgnored private let opened = OfflineStore.generation
    private var isCurrent: Bool { opened == OfflineStore.generation }

    init(playerID: String, name: String?) {
        self.playerID = playerID
        photos = PhotoDraft.of(playerID)
        if let name { with = MessagePerson(playerID: playerID, username: name) }
        draft = MessageDrafts.load(playerID)
        if let copy = MessageCache.thread(playerID) {
            with = copy.since?.isFresh(for: MessagePerson.presenceLife) == true ? copy.with : copy.with.withoutPresence
            group = copy.group
            canMessage = copy.canMessage
            reason = copy.reason
            e2ee = copy.e2ee ?? ConversationEncryption()
            expectsEncryption = seenEncrypted
            muted = copy.muted
            photoBytes = copy.photoBytes
            photosWebP = copy.photosWebP ?? false
            let all = copy.restored()
            messages = Array(all.suffix(Self.pageSize))
            stored = Array(all.dropLast(Self.pageSize))
            siteHasMore = copy.hasMore
            cachedSince = copy.since
            hasMore = !stored.isEmpty || siteHasMore
            loaded = true
        }
    }

    private var seenEncrypted: Bool {
        guard !e2ee.on else { return true }
        guard let account = MessageKeychain.sessionAccount, let raw = PlayerID.raw(playerID) else { return false }
        return MessageDeviceBook.wasEncrypted(account: account, player: raw)
    }

    /// The first page, or the copy kept on this device.
    private(set) var loaded = false
    /// What shows is what was kept.
    private(set) var offline = false
    /// Encrypted: earlier messages the site still has in plain text, sealed from here as it opens (sealHistory). -1: some may be, not counted yet.
    private(set) var plainLeft = 0
    @ObservationIgnored private var sealingHistory = false
    /// Only then is what they sent marked read.
    @ObservationIgnored private var isVisible = false
    private(set) var isFresh = false

    var title: String { with?.username ?? String(localized: "Messages") }

    /// In a group: from someone the viewer blocked.
    func isBlocked(_ message: DirectMessage) -> Bool {
        guard !message.fromMe, message.kind == nil, let group else { return false }
        return group.members.first { $0.id == message.sender }?.isBlocked ?? message.blocked
    }

    /// Who wrote it, by name.
    func writer(of message: DirectMessage) -> String {
        group.map { $0.name(of: message.sender) } ?? title
    }

    private func words(for refusal: MessageRefusal) -> String {
        group == nil ? MessageRefusal.text(refusal.reason, name: with?.username ?? "", maxLength: maxLength)
            : MessageRefusal.groupText(refusal.reason, maxLength: maxLength)
    }

    /// Photos picked, and not set aside by an edit.
    var isSendingPhotos: Bool { editing == nil && !photos.items.isEmpty }

    var canSend: Bool {
        guard MessageText.length(draft) <= longest else { return false }
        return isSendingPhotos ? canMessage && photos.isReady : (canMessage || editing != nil) && MessageText.canSend(draft)
    }

    private var longest: Int {
        isSendingPhotos ? maxLength - MessageText.photoMark.unicodeScalars.count : maxLength
    }

    var charactersLeft: Int? {
        let left = longest - MessageText.length(draft)
        return left < 100 ? left : nil
    }

    var seenMessageID: Int? {
        // Not a deleted one: the site doesn't count those as seen. Only at the newest.
        guard pending.isEmpty, !hasNewer, let newest = messages.last(where: { $0.kind == nil && !$0.deleted }), newest.fromMe,
              seenUpTo >= newest.id || seen.contains(where: { $0.upTo >= newest.id }) else { return nil }
        return newest.id
    }

    /// Who in the group has read it.
    func readers(of id: Int) -> [GroupSeen] {
        seen.filter { $0.upTo >= id }
    }

    func load(app: AppModel) async {
        guard app.session == .signedIn, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let asked = window
            let thread = try await app.account.thread(with: playerID)
            answered()
            app.setUnreadMessages(thread.unread)
            // Jumped somewhere else meanwhile (showAround): that stays, and polls fill in from there.
            if window == asked {
                let kept = merge(thread)
                // This page doesn't say what changed in the ones above it.
                cachedSince = cachedSince ?? since
                apply(thread)
                if let newest = thread.messages.last?.id, let reached, reached < newest { hasNewer = true }
                // Kept until the site answers: a failed ask is made again by the next poll, from the same time.
                if kept, let catchUp = cachedSince,
                   let changes = try? await app.account.thread(with: playerID, after: reached, since: catchUp), window == asked {
                    cachedSince = nil
                    replaceAll(changes.changed)
                    let known = Set(messages.map(\.id))
                    let newer = changes.messages.filter { !known.contains($0.id) }
                    if !newer.isEmpty { messages = (messages + newer).sorted { $0.id < $1.id } }
                    noteReached(changes.messages)
                }
                scheduleSave()
                if unreadFrom == nil {
                    unreadFrom = messages.first(where: { !$0.fromMe && !$0.read && $0.kind == nil && !$0.deleted && !isBlocked($0) })?.id ?? 0
                }
            }
            resendUnsent(app: app)
            if e2ee.on && plainLeft != 0 { startSealing(app: app) }
            await markRead(app: app)
        } catch {
            guard !Task.isCancelled else { return }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            guard loaded else {
                self.error = error
                return
            }
            offline = AccountError.isOutage(error) || !app.isOnline
            update(\.theyAreTyping, false)
            // On the kept copy they would seem gone until the site answers.
            if (error as? AccountError) != .signedOut { resendUnsent(app: app) }
        }
    }

    private func answered() {
        loaded = true
        isFresh = true
        offline = false
        error = nil
    }

    /// Quiet: a poll that fails is tried again by the next.
    func poll(app: AppModel) async {
        guard isFresh, app.session == .signedIn, !isLoading else { return }
        guard app.isOnline else { return update(\.theyAreTyping, false) }
        do {
            let asked = cachedSince ?? since
            let from = reached
            let thread = try await app.account.thread(with: playerID, after: from, since: asked)
            // Answered from somewhere else since (another poll, or a jump): this one's messages may not meet what shows.
            guard reached == from else { return }
            noteReached(thread.messages)
            cachedSince = nil
            let fillingIn = hasNewer
            offline = false
            apply(thread)
            replaceAll(thread.changed)
            let known = Set(messages.map(\.id))
            let fresh = thread.messages.filter { !known.contains($0.id) }
            if !fresh.isEmpty || !thread.changed.isEmpty || theyAreTyping { noteActivity() }
            if !fresh.isEmpty {
                quietAppend = fillingIn
                // One assignment: each change to the array saves and notifies.
                messages = (messages + fresh).sorted { $0.id < $1.id }
                if fresh.contains(where: { !$0.fromMe && !isBlocked($0) }) && !fillingIn { Haptics.play("light") }
                dropArrived()
            }
            // The site answered, though the system may never have said the connection went or came back.
            sendWaiting(app: app)
            await watchCopy(app: app)
            if e2ee.on && plainLeft != 0 && !sealingHistory { startSealing(app: app) }
            // Each time, not only for a new one: the last ask may not have reached the site. Nothing is sent when all of it is read.
            await markRead(app: app)
        } catch is CancellationError {
            // The screen went or the app went to the back: not a sign of being offline.
        } catch {
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            if AccountError.isOutage(error) { offline = true }
            update(\.theyAreTyping, false)
        }
    }

    private func noteReached(_ page: [DirectMessage]) {
        guard let newest = page.last?.id else { return }
        reached = max(reached ?? 0, newest)
    }

    func loadOlder(app: AppModel) async {
        // One for a page that no longer shows, or cut off: this one goes after it rather than not at all.
        while isLoadingOlder {
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { return }
        }
        guard hasMore else { return }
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
            // The window was replaced meanwhile (showAround, showLatest): this page no longer sits above it.
            guard messages.first?.id == oldest.id else { return }
            let known = Set(messages.map(\.id))
            messages = thread.messages.filter { !known.contains($0.id) } + messages
            siteHasMore = thread.hasMore
            hasMore = thread.hasMore
            olderFailed = false
            dropArrived()
        } catch is CancellationError {
            // Scrolled away before the answer: the next time the top shows, it asks again.
        } catch {
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            guard messages.first?.id == oldest.id else { return }
            olderFailed = true
        }
    }

    /// Runs wanted: one that comes during another is made after it.
    @ObservationIgnored private var unlocks = 0

    /// More can be read here now: what is locked is asked for again, newest first as it arrives, and opened where it is.
    func unlockArrived(app: AppModel) async {
        guard isFresh else { return }
        unlocks += 1
        guard unlocks == 1 else { return }
        while unlocks > 0 {
            unlocks = 1
            await unlockLocked(app: app)
            unlocks -= 1
        }
    }

    private func unlockLocked(app: AppModel) async {
        var below = Int.max
        while let newest = (stored + messages).last(where: { $0.sealed && !$0.deleted && $0.id < below })?.id {
            guard let page = try? await app.account.thread(with: playerID, before: newest + 1), let oldest = page.messages.first?.id else { return }
            let locked = Set((stored + messages).filter(\.sealed).map(\.id))
            let opened = page.messages.filter { locked.contains($0.id) && !$0.sealed }
            // The rest hasn't come yet.
            guard !opened.isEmpty else { return }
            replaceAll(opened)
            below = oldest
        }
    }

    /// Asked once.
    func takeQuietAppend() -> Bool {
        defer { quietAppend = false }
        return quietAppend
    }

    @ObservationIgnored private var shownLatest = false

    enum Reveal { case shown, gone, unreachable }

    /// Gets a message among those that show: kept on this device, else from the site.
    func reveal(_ id: Int, app: AppModel) async -> Reveal {
        if message(id) == nil, let index = stored.firstIndex(where: { $0.id == id }) {
            // With a few above it, and all below it.
            let page = Array(stored[max(0, index - Self.pageSize / 2)...])
            stored.removeLast(page.count)
            messages = page + messages
            hasMore = !stored.isEmpty || siteHasMore
        }
        if message(id) != nil {
            if !isFresh { jumpedBack = true }
            return .shown
        }
        guard hasMore || hasNewer || !isFresh else { return .gone }
        do {
            return try await showAround(id, app: app) ? .shown : .gone
        } catch {
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            return .unreachable
        }
    }

    /// Replaces what shows: the rest of the conversation is still above it and, unless it reaches the newest, below it (hasNewer). False when the site answered without it (or predates around=).
    func showAround(_ id: Int, app: AppModel) async throws -> Bool {
        let thread = try await app.account.thread(with: playerID, around: id)
        app.setUnreadMessages(thread.unread)
        guard thread.messages.contains(where: { $0.id == id }) else { return false }
        // Loaded meanwhile.
        guard message(id) == nil else { return true }
        replaceWindow(thread)
        return true
    }

    func showLatest(app: AppModel) async {
        guard let thread = try? await app.account.thread(with: playerID) else {
            actionError = String(localized: "Couldn't load the latest messages.")
            return
        }
        let was = messages.last?.id
        replaceWindow(thread)
        shownLatest = messages.last?.id != was
        await markRead(app: app)
    }

    /// Scrolled to, rather than counted as new. Asked once.
    func takeShownLatest() -> Bool {
        defer { shownLatest = false }
        return shownLatest
    }

    private func replaceWindow(_ thread: MessageThread) {
        window += 1
        jumpedBack = false
        // First, for hasNewer: only the newest is kept (scheduleSave).
        apply(thread)
        let kept = thread.hasNewer ? nil : keptCopy(above: thread.messages)
        stored = kept?.messages ?? []
        messages = thread.messages + (thread.hasNewer ? [] : sent(since: thread.messages))
        siteHasMore = kept?.hasMore ?? thread.hasMore
        hasMore = !stored.isEmpty || siteHasMore
        // The next poll asks what changed in the kept ones meanwhile.
        if let kept { cachedSince = kept.since }
        olderFailed = false
        reached = thread.messages.last?.id
        answered()
        dropArrived()
    }

    /// From before a jump back, when they meet the newest page: saving that page alone would lose them.
    private func keptCopy(above page: [DirectMessage]) -> (messages: [DirectMessage], hasMore: Bool, since: Date)? {
        guard let oldest = page.first?.id, let copy = MessageCache.thread(playerID), let since = copy.since else { return nil }
        let all = copy.restored()
        // As merge: one sent from here doesn't show that the two meet.
        let known = all.filter { !sentHere.contains($0.id) }
        guard let first = known.first?.id, let last = known.last?.id, first < oldest, oldest <= last else { return nil }
        return (all.filter { $0.id < oldest }, copy.hasMore, since)
    }

    private func apply(_ thread: MessageThread) {
        update(\.hasNewer, thread.hasNewer)
        update(\.with, thread.with)
        update(\.canMessage, thread.canMessage)
        update(\.reason, thread.reason)
        update(\.blocked, thread.blocked)
        update(\.seenUpTo, thread.seenUpTo)
        update(\.seenAt, thread.seenAt)
        update(\.group, thread.group)
        update(\.seen, thread.seen)
        update(\.typers, thread.typingWho)
        update(\.theyAreTyping, thread.canMessage && thread.typing)
        update(\.muted, thread.muted)
        update(\.reactionChoices, thread.reactions)
        update(\.anyReaction, thread.anyReaction)
        update(\.maxLength, thread.maxLength)
        if let bytes = thread.photoBytes {
            update(\.photoBytes, bytes)
            update(\.photosWebP, thread.photosWebP)
        }
        update(\.hasTheirKeys, thread.keys.theirs.contains { $0.recovery != true })
        let wasOn = e2ee.on
        update(\.e2ee, thread.e2ee)
        update(\.expectsEncryption, seenEncrypted)
        update(\.check, thread.check)
        if let left = thread.plainLeft { update(\.plainLeft, left) }
        if e2ee.on && !wasOn {
            // By either player: there may be more to seal now.
            sealPausedUntil = .distantPast
            if thread.plainLeft == nil && thread.group == nil { plainLeft = -1 }
        }
        update(\.newDevices, thread.newDevices)
        if let asks = thread.restore { update(\.restore, asks) }
        if let now = thread.now {
            since = now
            skew = now.timeIntervalSinceNow
        }
    }

    private func update<T: Equatable>(_ key: ReferenceWritableKeyPath<ConversationModel, T>, _ value: T) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    /// The kept ones older than it stay when the two meet, else only the page. Returns whether any kept ones stayed.
    private func merge(_ thread: MessageThread) -> Bool {
        let fresh = thread.messages
        reached = fresh.last?.id
        // Without what was sent from here meanwhile: that is newest of all, and would make a copy from long ago seem to meet the page, with a gap between them.
        let known = (stored + messages).filter { !sentHere.contains($0.id) }, late = sent(since: fresh)
        let stays = jumpedBack
        jumpedBack = false
        if let oldest = fresh.first?.id, let first = known.first?.id, let last = known.last?.id,
           first <= oldest, oldest <= last {
            stored = stored.filter { $0.id < oldest }
            messages = messages.filter { $0.id < oldest } + fresh + late
            hasMore = !stored.isEmpty || siteHasMore
            return true
        }
        if stays, let last = known.last, let oldest = fresh.first?.id, last.id < oldest {
            // From the last of theirs: one sent just before the viewer's own may not have come.
            reached = (known.last { !$0.fromMe } ?? last).id
            return false
        }
        stored = []
        messages = fresh + late
        siteHasMore = thread.hasMore
        hasMore = thread.hasMore
        return false
    }

    private func sent(since page: [DirectMessage]) -> [DirectMessage] {
        guard !sentHere.isEmpty else { return [] }
        let newest = page.last?.id ?? 0
        return messages.filter { sentHere.contains($0.id) && $0.id > newest }
    }

    private func scheduleSave() {
        // What is kept is the newest.
        guard with != nil, !removed, !hasNewer else { return }
        let generation = OfflineStore.generation
        saving?.cancel()
        // Holds on to this model, so what came just before leaving is kept too.
        saving = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            save(generation: generation)
        }
    }

    private func save(generation: Int) {
        // Jumped back meanwhile: what is kept stays the newest.
        guard let with, !hasNewer else { return }
        let all = stored + messages
        guard !all.isEmpty || isFresh else { return }
        let copy = MessageCache.ThreadCopy(with: with, messages: all, hasMore: siteHasMore, canMessage: canMessage,
                                           reason: reason, e2ee: e2ee, muted: muted,
                                           sealed: all.filter(\.sealed).map(\.id),
                                           untraced: all.filter(\.untraced).map(\.id), since: cachedSince ?? since,
                                           photos: Dictionary(all.compactMap { message in message.photo.map { (message.id, $0) } }, uniquingKeysWith: { $1 }),
                                           brokenPhotos: all.filter(\.photoBroken).map(\.id),
                                           stamps: Dictionary(all.compactMap { message in message.stamp.map { (message.id, $0) } }, uniquingKeysWith: { $1 }),
                                           photoBytes: photoBytes, photosWebP: photosWebP, group: group)
        MessageCache.save(copy, for: playerID, generation: generation)
    }

    /// Several at once (a poll's changes): the shown ones are changed in a copy and put back once.
    private func replaceAll(_ changed: [DirectMessage]) {
        guard !changed.isEmpty else { return }
        var copy = messages
        var touched = false
        for message in changed {
            if message.deleted { forgetPhoto(message.id) }
            if let index = stored.firstIndex(where: { $0.id == message.id }) {
                stored[index] = message.keepingMark(of: stored[index])
                scheduleSave()
            } else if let index = copy.firstIndex(where: { $0.id == message.id }) {
                copy[index] = message.keepingMark(of: copy[index])
                touched = true
                if message.deleted { letGo(of: message.id) }
            }
        }
        if touched { messages = copy }
    }

    private func forgetPhoto(_ id: Int) {
        guard let photo = (messages + stored).first(where: { $0.id == id })?.photo else { return }
        MessagePhotos.shared.forget(photo, in: id)
    }

    private func replace(_ message: DirectMessage) {
        if message.deleted { forgetPhoto(message.id) }
        if let index = stored.firstIndex(where: { $0.id == message.id }) {
            stored[index] = message.keepingMark(of: stored[index])
            scheduleSave()
            return
        }
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        messages[index] = message.keepingMark(of: messages[index])
        if message.deleted { letGo(of: message.id) }
    }

    /// Deleted: no longer edited or answered.
    private func letGo(of id: Int) {
        if editing?.id == id { stopEditing() }
        if replying?.id == id { replying = nil }
    }

    private func markRead(app: AppModel) async {
        guard isVisible, app.activeGame == nil, let newest = messages.last(where: { !$0.fromMe && !$0.read }), markingRead != newest.id else { return }
        markingRead = newest.id
        defer { if markingRead == newest.id { markingRead = nil } }
        // Nil from a site that doesn't say how many are left, which has still marked them.
        let unread: Int?
        do { unread = try await app.account.markMessagesRead(from: playerID, upTo: newest.id) } catch { return }
        // One assignment: each change to the array saves and notifies.
        var updated = messages
        for index in updated.indices where !updated[index].fromMe && updated[index].id <= newest.id {
            updated[index].read = true
        }
        messages = updated
        app.setUnreadMessages(unread)
    }

    func appeared(app: AppModel) {
        isVisible = true
        Task { await markRead(app: app) }
    }

    /// Not read while hidden, and their three dots go now rather than 6 seconds later.
    func disappeared(app: AppModel) {
        isVisible = false
        if savingDraft != nil { saveDraftNow() }
        sealing?.cancel()
        sealing = nil
        guard typingSentAt != nil else { return }
        typingSentAt = nil
        let id = playerID
        Task { try? await app.account.setTyping(false, to: id) }
    }

    /// What is in line, one at a time, in the order written. One that goes again by itself holds those after it; one waiting for the player doesn't.
    func sendWaiting(app: AppModel) {
        guard sending == nil, !removed, pending.contains(where: { $0.failed == nil }) else { return }
        if held?.until.map({ $0 <= Date() }) ?? app.isOnline { held = nil }
        if held == nil, !app.isOnline { held = (nil, Self.offlineNote) }
        noteWaiting()
        guard held == nil else { return }
        // Holds on to this model, so one sent just before leaving still goes.
        sending = Task {
            while held == nil, isCurrent, !removed, let next = pending.first(where: { $0.failed == nil }) {
                if latestFirst {
                    latestFirst = false
                    if hasNewer { await showLatest(app: app) }
                }
                await deliver(next, app: app)
            }
            sending = nil
        }
    }

    func backOnline(app: AppModel) {
        lost = 0
        if held?.words == Self.offlineNote { held = nil }
        sendWaiting(app: app)
    }

    private static var offlineNote: String { String(localized: "Waiting for a connection. It sends once you're back online.") }

    private func noteWaiting() {
        for index in pending.indices where pending[index].failed == nil && pending[index].waiting != held?.words {
            pending[index].waiting = held?.words
        }
    }

    private func hold(for pause: TimeInterval?, _ words: String, app: AppModel) {
        held = (pause.map { Date().addingTimeInterval($0) }, words)
        noteWaiting()
        resuming?.cancel()
        guard let pause else { return }
        resuming = Task {
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled, isCurrent else { return }
            held = nil
            if isVisible { sendWaiting(app: app) } else { await UnsentMessages.sendWaiting(app: app) }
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
        let text = MessageText.cleaned(draft)
        let going: [PendingMessage]
        if isSendingPhotos {
            going = photos.take().enumerated().map { index, ready in
                // The words and the reply go with the first.
                let words = index == 0 && MessageText.isVisible(text) ? text : ""
                let message = PendingMessage(nonce: MessageText.nonce(), text: MessageText.photoWords(words), at: Date(),
                                             replyTo: index == 0 ? replying?.id : nil, photo: ready.photo)
                UnsentPhotos.keep(ready.sealed, message.nonce)
                MessagePhotos.shared.remember(ready.preview, for: ready.photo)
                return message
            }
        } else {
            let nonce = replying == nil && unsentReply?.text == text ? unsentReply?.nonce : nil
            going = [PendingMessage(nonce: nonce ?? MessageText.nonce(), text: text, at: Date(), replyTo: replying?.id)]
        }
        unsentReply = nil
        draft = ""
        composerEpoch += 1
        replying = nil
        typingSentAt = nil
        unreadFrom = 0
        savingDraft?.cancel()
        savingDraft = nil
        MessageDrafts.save("", for: playerID)
        pending += going
        for message in going { UnsentMessages.keep(message, for: playerID) }
        gatherUnsent()
        if hasNewer { latestFirst = true }
        sendWaiting(app: app)
    }

    func attach(_ pictures: [PhotoDraft.Picture]) {
        guard takesPhotos else { return }
        guard hasTheirKeys else { return photoProblem(words(for: MessageRefusal(reason: "no_photo_keys"))) }
        photos.add(pictures, maxBytes: photoBytes, webp: photosWebP) { [weak self] in self?.photoProblem($0) }
    }

    /// Once the picker or camera has closed: an alert asked for before then may never show.
    private func photoProblem(_ words: String) {
        Task {
            await Dialogs.closed()
            actionError = words
        }
    }

    func retry(_ message: PendingMessage, app: AppModel) {
        guard let index = pending.firstIndex(where: { $0.id == message.id }) else { return }
        pending[index].failed = nil
        pending[index].asked = nil
        pending[index].stale = nil
        // By hand, so it may go by itself again, from here or once this is closed (UnsentMessages.sendWaiting).
        pending[index].refused = nil
        pending[index].at = Date()
        UnsentMessages.keep(pending[index], for: playerID)
        held = nil
        sendWaiting(app: app)
    }

    func dismissNewDevices(app: AppModel) {
        newDevices = nil
        app.account.tookNotice(ofNewDevices: playerID)
    }

    func copyLater(_ device: String) {
        laterCopies.insert(device)
    }

    /// The same conversation opened again from the start, in this one's place: on screen if this is.
    func reopened(app: AppModel) -> ConversationModel {
        let visible = isVisible
        disappeared(app: app)
        // Nothing more is kept from this one.
        saving?.cancel()
        removed = true
        let next = ConversationModel(playerID: playerID, name: with?.username)
        next.isVisible = visible
        next.replying = replying
        next.unsentReply = unsentReply
        return next
    }

    /// What was put off and the note to show stay.
    func carry(from old: ConversationModel) {
        laterCopies = old.laterCopies
        copyNote = old.copyNote
    }

    /// Asks the other player for their copy of this conversation.
    func askForCopy(app: AppModel) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let mine = try await app.account.restoreAsk(playerID)
            restore = MessageRestore(mine: mine ?? MessageRestore.Mine(), theirs: restore?.theirs)
            copySeen = nil
            Haptics.play("success")
            copyNote = String(localized: "Asked \(title). Their copy shows up here once they send it.")
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    func cancelAsk(app: AppModel) async {
        do {
            try await app.account.restoreCancel(playerID)
            restore?.mine = nil
        } catch {
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    /// While their copy arrives, opened again at most every 30 seconds so what can be read now shows; once it has all come, the ask goes.
    private func watchCopy(app: AppModel) async {
        guard let asked = restore?.mine else { return }
        let finished = asked.state == "done"
        let moved = copySeen.map { $0 != asked.done } ?? false
        copySeen = asked.done
        guard finished || (moved && !copyOpenedAt.isFresh(for: 30) && messages.contains(where: { $0.sealed && !$0.deleted })) else { return }
        restore?.mine = nil
        copyOpenedAt = Date()
        if finished {
            try? await app.account.restoreCancel(playerID)
            copyNote = String(localized: "\(title) sent their copy. Messages they could read are here now.")
        }
        app.account.historyReceived()
        MessageCache.forget(playerID)
        MessageSearchIndex.walkAgain(player: playerID)
        copyArrived += 1
    }

    func declineCopy(_ ask: MessageRestore.Theirs, app: AppModel) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            try await app.account.restoreDecline(playerID, device: ask.device)
            restore?.theirs = nil
            Haptics.play("success")
            copyNote = String(localized: "Declined. \(title) can ask again tomorrow.")
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    /// Seals what this device opens here for the device of theirs that asked, newest first.
    func sendCopy(_ ask: MessageRestore.Theirs, code: String, app: AppModel) async {
        guard copyProgress == nil, !app.account.historyBusy else {
            actionError = AccountAPI.historyBusyText
            return
        }
        copyProgress = String(localized: "Starting…")
        defer { copyProgress = nil }
        var dropped = 0
        do {
            try await app.account.restoreStart(playerID, device: ask.device, code: code)
            let raw = PlayerID.raw(playerID)
            while !Task.isCancelled, app.account.historyRestoring == raw {
                do {
                    let step = try await app.account.historyStep()
                    dropped = 0
                    copyProgress = MessageHistoryModel.progress(String(localized: "Sent"), walked: step.walked, total: step.total)
                    guard step.done else { continue }
                    restore?.theirs = nil
                    Haptics.play("success")
                    copyNote = MessageHistoryModel.result(.copy(title), step)
                    return
                } catch AccountError.rateLimited {
                    try? await Task.sleep(for: .seconds(20))
                } catch let refusal as MessageRefusal where refusal.reason == "rate_limited" {
                    try? await Task.sleep(for: .seconds(20))
                } catch AccountError.network where dropped < MessageHistoryModel.patience {
                    dropped += 1
                    copyProgress = String(localized: "Waiting for a connection…")
                    try? await Task.sleep(for: .seconds(2 * dropped))
                }
            }
            if app.account.historyRestoring == raw { app.account.cancelHistory() }
        } catch is CancellationError {
        } catch {
            if app.account.historyRestoring == PlayerID.raw(playerID) { app.account.cancelHistory() }
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    func agree(to ask: Consent, app: AppModel) async {
        consent = nil
        if !ask.isPlain {
            app.account.takeNewDevices(playerID)
            check = app.account.check(of: playerID)
            dismissNewDevices(app: app)
        }
        switch ask.what {
        case .send:
            release(ask.reason)
            sendWaiting(app: app)
            await sending?.value
        case .edit(let message, let text):
            if editing?.id == message.id { stopEditing() }
            await saveEdit(message, text: text, app: app, plainOk: ask.isPlain)
        }
    }

    /// Each that was refused for it goes again.
    private func release(_ reason: String) {
        for index in pending.indices where pending[index].asked == reason {
            pending[index].asked = nil
            pending[index].failed = nil
            if reason == "encryption_off" { pending[index].plainOk = true }
        }
    }

    /// `devices`: what the code that matched was made of. Nil takes it back.
    func setVerified(_ devices: MessageDeviceBook.Verified?, app: AppModel) {
        app.account.setVerified(playerID, devices)
        check = app.account.check(of: playerID)
        guard devices != nil else { return }
        dismissNewDevices(app: app)
        release("devices_changed")
        sendWaiting(app: app)
    }

    /// New devices of the viewer's own, not the friend's.
    func takeOwnDevices(app: AppModel) {
        app.account.takeNewDevices(playerID)
        check = app.account.check(of: playerID)
        dismissNewDevices(app: app)
        release("devices_changed")
        sendWaiting(app: app)
    }

    func discard(_ message: PendingMessage) {
        pending.removeAll { $0.id == message.id }
        UnsentMessages.drop(message, for: playerID)
    }

    /// Those the site has, though its answer was lost or is still on its way: shown once, and not sent again.
    private func dropArrived() {
        let arrived = Set((stored + messages).filter(\.fromMe).compactMap(\.nonce))
        for message in pending + UnsentMessages.load(playerID) where arrived.contains(message.nonce) { discard(message) }
    }

    private func resendUnsent(app: AppModel) {
        gatherUnsent()
        sendWaiting(app: app)
    }

    /// Those kept from before too, in the order written.
    private func gatherUnsent() {
        dropArrived()
        let stale = Date().addingTimeInterval(-Self.staleUnsent)
        let kept = UnsentMessages.load(playerID).map { saved -> PendingMessage in
            if let shown = pending.first(where: { $0.nonce == saved.nonce }) { return shown }
            var message = saved
            if let refused = saved.refused {
                message.failed = words(for: MessageRefusal(reason: refused))
                message.stale = true
            } else if saved.at < stale {
                message.failed = String(localized: "Not sent yet.")
                message.stale = true
            }
            return message
        }
        pending = kept + pending.filter { shown in !kept.contains { $0.nonce == shown.nonce } }
    }

    private func deliver(_ message: PendingMessage, app: AppModel) async {
        guard app.isOnline else {
            hold(for: nil, Self.offlineNote, app: app)
            return
        }
        do {
            let sent = try await UnsentMessages.send(message, to: playerID, plainOk: message.plainOk == true, app: app)
            guard isCurrent else { return }
            tries = 0
            lost = 0
            UnsentMessages.drop(message, for: playerID)
            pending.removeAll { $0.id == message.id }
            sentHere.insert(sent.message.id)
            // One the site had already may be older than what shows, and comes with its page.
            let isOlder = hasMore && sent.message.id < messages.first?.id ?? 0
            if !isOlder, !messages.contains(where: { $0.id == sent.message.id }) {
                messages = (messages + [sent.message]).sorted { $0.id < $1.id }
            }
            Haptics.play("light")
        } catch {
            // Deleted while its photo went up.
            guard isCurrent, pending.contains(where: { $0.id == message.id }) else { return }
            if (error as? AccountError) == .network {
                // A photo doesn't go up again with every answer from the site.
                let waits = app.isOnline && UnsentMessages.isLarge(message, for: playerID)
                hold(for: waits ? UnsentMessages.pauses[min(lost, UnsentMessages.pauses.count - 1)] : nil, Self.offlineNote, app: app)
                lost += 1
                return
            }
            let refusal = error as? MessageRefusal
            if let pause = UnsentMessages.pause(after: error, message, tries: tries) {
                let tooMany = refusal?.reason == "rate_limited" || (error as? AccountError) == .rateLimited
                if !tooMany { tries += 1 }
                hold(for: pause, tooMany ? String(localized: "You're sending messages too quickly. It sends by itself in a moment.")
                    : String(localized: "Something went wrong on our end. Trying again soon."), app: app)
                return
            }
            tries = 0
            Haptics.play("error")
            let asks = refusal.map { Consent.reasons.contains($0.reason) } == true
            if asks, consent == nil { consent = Consent(reason: refusal?.reason ?? "", what: .send) }
            if let refusal, refusal.closesConversation {
                canMessage = false
                reason = refusal.reason
            }
            if let changed = refusal?.group { group = changed }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            let words = refusal.map(words(for:)) ?? error.localizedDescription
            if let index = pending.firstIndex(where: { $0.id == message.id }) {
                pending[index].failed = words
                pending[index].refused = refusal?.isFinal == true ? refusal?.reason : nil
                if asks { pending[index].asked = refusal?.reason }
                UnsentMessages.keep(pending[index], for: playerID)
            }
        }
    }

    // MARK: - Replies, reactions and typing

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

    /// Reactions on their way, by message: which was asked last, and what the site had before.
    @ObservationIgnored private var reacting: [Int: (ticket: Int, before: MessageReactions)] = [:]

    /// Put back if the site says no. Of two in a row, only the last one's answer shows.
    func react(_ message: DirectMessage, emoji: String, app: AppModel) async {
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        let ticket = (reacting[message.id]?.ticket ?? 0) + 1
        reacting[message.id] = (ticket, reacting[message.id]?.before ?? messages[index].reactions)
        messages[index].reactions = messages[index].reactions.reacting(emoji.isEmpty ? nil : emoji, me: app.account.me)
        Haptics.play("light")
        do {
            let updated = try await app.account.react(to: message.id, with: playerID, emoji: emoji)
            guard reacting[message.id]?.ticket == ticket else {
                reacting[message.id]?.before = updated.reactions
                return
            }
            reacting[message.id] = nil
            replace(updated)
        } catch {
            guard let asked = reacting[message.id], asked.ticket == ticket else { return }
            reacting[message.id] = nil
            Haptics.play("error")
            if let index = messages.firstIndex(where: { $0.id == message.id }) { messages[index].reactions = asked.before }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = (error as? MessageRefusal).map(words(for:))
                ?? error.localizedDescription
        }
    }

    /// Kept a moment after the last keystroke rather than on each: the kept file is rewritten whole.
    private func scheduleDraftSave() {
        savingDraft?.cancel()
        savingDraft = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            self.saveDraftNow()
        }
    }

    private func saveDraftNow() {
        savingDraft?.cancel()
        savingDraft = nil
        guard isCurrent, editing == nil else { return }
        MessageDrafts.save(draft, for: playerID)
    }

    /// Kept as a draft; the other player is told the viewer is typing (at most every few seconds), or that they stopped once it's empty.
    func draftChanged(app: AppModel) {
        guard editing == nil else { return }
        scheduleDraftSave()
        if let quiet = quietDraft {
            quietDraft = nil
            if quiet == draft { return }
        }
        guard canMessage, app.isOnline else { return }
        let typed = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Not shared (Message Settings): the site would drop it anyway.
        if typed && !MessageSettings.known.typing { return }
        if typed {
            if typingSentAt?.isFresh(for: 3) == true { return }
            typingSentAt = Date()
        } else {
            guard typingSentAt != nil else { return }
            typingSentAt = nil
        }
        let id = playerID
        Task { try? await app.account.setTyping(typed, to: id) }
    }

    // MARK: - End-to-end encryption

    func setEncrypted(_ on: Bool, app: AppModel) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            e2ee = try await app.account.setEncrypted(on, with: playerID)
            // Here too: the poll is skipped while the conversation loads.
            update(\.expectsEncryption, seenEncrypted)
            sealPausedUntil = .distantPast
            Haptics.play("success")
            await poll(app: app)
            if on {
                plainLeft = -1
                startSealing(app: app)
            }
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = (error as? MessageRefusal).map(words(for:))
                ?? error.localizedDescription
        }
    }

    /// Stopped when the conversation goes off screen (disappeared): the next open or poll carries on.
    private func startSealing(app: AppModel) {
        guard !sealingHistory else { return }
        sealing?.cancel()
        sealing = Task { await sealHistory(app: app) }
    }

    /// By whichever device of either opens it next, a batch at a time (AccountAPI.sealHistory). The sealed ones come back as changed on a poll.
    func sealHistory(app: AppModel) async {
        guard !sealingHistory, e2ee.on, app.isOnline, Date() >= sealPausedUntil else { return }
        sealingHistory = true
        defer { sealingHistory = false }
        var after = 0
        for _ in 0..<200 {
            guard e2ee.on, !Task.isCancelled else { return }
            guard let step = try? await app.account.sealHistory(with: playerID, after: after) else {
                // Not "none left": the next poll tries again. Only the unknown count (-1) is shown as nothing to wait for.
                return
            }
            plainLeft = step.plainLeft
            if step.done {
                // What is left isn't this device's to seal (the other player's, or refused). Going through all of it again with each poll would change nothing.
                if step.plainLeft > 0 { sealPausedUntil = Date().addingTimeInterval(Self.sealRest) }
                break
            }
            // Refused again from the same place (the keys keep changing): each round reseals the whole batch, so it waits a while rather than ask again at once, here or from the next poll.
            if step.after == after {
                sealPausedUntil = Date().addingTimeInterval(Self.sealPause)
                return
            }
            after = step.after
        }
    }

    @ObservationIgnored private var sealPausedUntil = Date.distantPast
    private static let sealPause: TimeInterval = 60
    private static let sealRest: TimeInterval = 600

    // MARK: - Editing and deleting the viewer's own

    func canEdit(_ message: DirectMessage) -> Bool {
        message.canEdit(serverNow: serverNow)
    }

    func startEditing(_ message: DirectMessage) {
        guard canEdit(message) else {
            actionError = MessageRefusal.text("too_late")
            return
        }
        replying = nil
        if savingDraft != nil { saveDraftNow() }
        if editing == nil { draftBeforeEdit = draft }
        editing = message
        draft = message.text
    }

    func restoreDraft(_ text: String, nonce: String? = nil) {
        unsentReply = nonce.map { (text, $0) }
        quietDraft = text
        draft = text
    }

    /// One written on a notification that didn't send. Goes after anything already typed, and waits for an edit to be done.
    func restoreReply(_ text: String, nonce: String?) {
        if editing != nil {
            draftBeforeEdit = Self.joined(draftBeforeEdit, text)
        } else if MessageText.cleaned(draft).isEmpty {
            restoreDraft(text, nonce: nonce)
        } else if draft != text {
            restoreDraft(Self.joined(draft, text))
        }
    }

    private static func joined(_ typed: String, _ reply: String) -> String {
        MessageText.cleaned(typed).isEmpty ? reply : typed + "\n" + reply
    }

    func stopEditing() {
        guard editing != nil else { return }
        editing = nil
        quietDraft = draftBeforeEdit
        draft = draftBeforeEdit
        draftBeforeEdit = ""
    }

    private func saveEdit(_ message: DirectMessage, text: String, app: AppModel, plainOk: Bool = false) async {
        guard text != message.text, let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        messages[index].text = text
        do {
            let updated = try await app.account.editMessage(message.id, with: playerID, text: text, encrypted: message.encrypted,
                                                            nonce: message.nonce, stamp: message.stamp, plainOk: plainOk)
            replace(updated)
            Haptics.play("light")
        } catch {
            Haptics.play("error")
            if let index = messages.firstIndex(where: { $0.id == message.id }) { messages[index].text = message.text }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            if let reason = (error as? MessageRefusal)?.reason, Consent.reasons.contains(reason) {
                consent = Consent(reason: reason, what: .edit(message, text))
            } else {
                actionError = (error as? MessageRefusal).map(words(for:))
                    ?? error.localizedDescription
            }
            // Being edited again already: its box has the words.
            guard editing?.id != message.id else { return }
            if editing == nil, let fresh = self.message(message.id), canEdit(fresh) {
                // What was in the box comes back once this is done.
                startEditing(fresh)
                restoreDraft(text)
            } else {
                restoreReply(text, nonce: nil)
            }
        }
    }

    @ObservationIgnored private var deleting: Set<Int> = []

    func delete(_ message: DirectMessage, app: AppModel) async {
        guard deleting.insert(message.id).inserted else { return }
        defer { deleting.remove(message.id) }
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

    /// See InboxModel.delete. Nothing more is saved for it after.
    private(set) var removed = false

    /// Everything was erased (MessageHistoryModel.eraseAll): nothing here is kept or sent any more.
    func erased() {
        removed = true
        saving?.cancel()
        savingDraft?.cancel()
        savingDraft = nil
        pending = []
        photos.clear()
        draft = ""
    }

    func deleteConversation(deleteMine: Bool, app: AppModel) async -> Bool {
        guard !working else { return false }
        working = true
        defer { working = false }
        do {
            let unread = try await app.account.hideConversation(playerID, deleteMine: deleteMine)
            Haptics.play("success")
            pending = []
            UnsentMessages.forget(playerID)
            photos.clear()
            draft = ""
            MessageDrafts.save("", for: playerID)
            if deleteMine {
                removed = true
                saving?.cancel()
                MessageCache.forget(playerID)
            }
            PushNotifications.shared.conversationOpened(with: playerID)
            app.removedConversation = playerID
            app.setUnreadMessages(unread)
            return true
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
            return false
        }
    }

    // MARK: - Groups

    /// What went wrong, or nil once the group is as asked. `names`: of those it asks about who aren't in it yet.
    func change(app: AppModel, names: [String: String] = [:], _ ask: @MainActor (AccountAPI, String) async throws -> GroupChange) async -> String? {
        guard !working else { return nil }
        working = true
        defer { working = false }
        do {
            let change = try await ask(app.account, playerID)
            with = change.with
            group = change.group
            canMessage = change.canMessage
            reason = change.reason
            scheduleSave()
            Haptics.play("success")
            app.conversationChanges += 1
            // For its note.
            Task { await poll(app: app) }
            return nil
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            if let changed = (error as? MessageRefusal)?.group { group = changed }
            let known = group
            return MessageRefusal.groupChangeText(error) { names[$0] ?? known?.people[$0]?.username }
        }
    }

    /// Nil once out of it.
    func leave(app: AppModel) async -> String? {
        guard !working else { return nil }
        working = true
        defer { working = false }
        do {
            let unread = try await app.account.leaveGroup(playerID)
            Haptics.play("success")
            erased()
            app.leftGroup(playerID)
            app.setUnreadMessages(unread)
            return nil
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            return MessageRefusal.groupChangeText(error) { _ in nil }
        }
    }

    // MARK: - Mute

    /// For the viewer alone.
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
            actionError = MessageRefusal.changeText(error)
        }
    }

    // MARK: - Block and report

    /// `person`: someone in the group, else the other player.
    func setBlocked(_ block: Bool, _ person: String? = nil, app: AppModel) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let unread = try await app.account.setBlocked(person ?? playerID, block)
            Haptics.play("success")
            app.setUnreadMessages(unread)
            app.friendsChanged()
            await load(app: app)
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    /// Asks to be friends, or says yes to theirs.
    func befriend(app: AppModel) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            if with?.relation == .incoming {
                try await app.account.answerFriendRequest(from: playerID, accept: true)
                PushNotifications.shared.friendRequestAnswered(from: playerID)
            } else {
                try await app.account.addFriend(playerID)
            }
            Haptics.play("success")
            app.friendsChanged()
            await load(app: app)
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
        }
    }

    func report(_ message: DirectMessage, reason: ReportReason, note: String, app: AppModel) async -> Bool {
        do {
            try await app.account.reportMessage(message, from: playerID, reason: reason, note: note)
            Haptics.play("success")
            return true
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            actionError = error.localizedDescription
            return false
        }
    }
}
