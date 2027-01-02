import Foundation
import UIKit

@MainActor
enum MessageCache {
    static let limit = 500

    struct ThreadCopy: Codable {
        var with: MessagePerson
        var messages: [DirectMessage]
        /// The site has older ones than these.
        var hasMore: Bool
        var canMessage: Bool
        var reason: String?
        var e2ee: ConversationEncryption?
        var muted: ConversationMute? = nil
        /// The ids this device couldn't open, and those it couldn't trace.
        var sealed: [Int] = []
        var untraced: [Int] = []
        /// The site's `now` when this was its answer, to ask what changed since.
        var since: Date?
        /// What opens each photo, by message, and the messages whose photo is broken.
        var photos: [Int: MessageCrypto.Photo]?
        var brokenPhotos: [Int]?
        /// When and after what each says it was sent, by message.
        var stamps: [Int: MessageCrypto.Stamp]?
        var photoBytes: Int?
        var photosWebP: Bool?
        var group: MessageGroup?

        func restored() -> [DirectMessage] {
            let unopened = Set(self.sealed), untracedIDs = Set(self.untraced), broken = Set(brokenPhotos ?? [])
            return messages.map { message in
                var message = message
                message.sealed = unopened.contains(message.id)
                message.untraced = untracedIDs.contains(message.id)
                message.photo = photos?[message.id]
                message.photoBroken = broken.contains(message.id)
                message.stamp = stamps?[message.id]
                return message
            }
        }
    }

    struct InboxCopy: Codable {
        var conversations: [Conversation]
        var hasMore: Bool
        var next: Int?
    }

    private static var folder: URL? {
        guard let owner = MessageStore.owner else { return nil }
        return OfflineStore.directory.appending(path: "Messages/" + owner, directoryHint: .isDirectory)
    }

    static var root: URL { OfflineStore.directory.appending(path: "Messages", directoryHint: .isDirectory) }

    /// MessagePhotos' own files, sealed as they came.
    static var photos: URL? { folder?.appending(path: "photos", directoryHint: .isDirectory) }

    private static func file(_ name: String) -> URL? {
        folder?.appending(path: name + ".json", directoryHint: .notDirectory)
    }

    private static func conversation(_ playerID: String) -> String {
        "with-" + (PlayerID.raw(playerID) ?? playerID.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    static func thread(_ playerID: String) -> ThreadCopy? {
        read(ThreadCopy.self, conversation(playerID))
    }

    static func save(_ thread: ThreadCopy, for playerID: String, generation: Int) {
        var thread = thread
        if thread.messages.count > limit {
            thread.messages.removeFirst(thread.messages.count - limit)
            thread.hasMore = true
        }
        let ids = Set(thread.messages.map(\.id))
        thread.sealed = thread.sealed.filter(ids.contains)
        thread.untraced = thread.untraced.filter(ids.contains)
        thread.photos = thread.photos?.filter { ids.contains($0.key) }
        thread.brokenPhotos = thread.brokenPhotos?.filter(ids.contains)
        thread.stamps = thread.stamps?.filter { ids.contains($0.key) }
        write(thread, conversation(playerID), generation: generation)
    }

    static func forget(_ playerID: String) {
        guard let url = file(conversation(playerID)) else { return }
        for (id, photo) in thread(playerID)?.photos ?? [:] { MessagePhotos.shared.forget(photo, in: id) }
        decoded.removeObject(forKey: url as NSURL)
        deferred[url] = nil
        missing.insert(url)
        io.async { try? FileManager.default.removeItem(at: url) }
    }

    /// Theirs, deleted for everyone: as the site will say once the conversation is next opened.
    static func remove(_ gone: MessagesGone) {
        guard let from = gone.from else { return }
        if var copy = thread(from) {
            let hit = Set(copy.messages.filter { !$0.fromMe && !$0.deleted && $0.kind == nil && gone.covers($0.id) }.map(\.id))
            for index in copy.messages.indices where hit.contains(copy.messages[index].id) {
                let id = copy.messages[index].id
                if let photo = copy.photos?[id] { MessagePhotos.shared.forget(photo, in: id) }
                copy.messages[index].text = ""
                copy.messages[index].cipher = nil
                copy.messages[index].deleted = true
                copy.messages[index].reactions = MessageReactions()
                copy.photos?[id] = nil
                copy.stamps?[id] = nil
            }
            copy.sealed.removeAll(where: hit.contains)
            copy.untraced.removeAll(where: hit.contains)
            copy.brokenPhotos?.removeAll(where: hit.contains)
            if !hit.isEmpty { save(copy, for: from, generation: OfflineStore.generation) }
        }
        if var listed = inbox(), let index = listed.conversations.firstIndex(where: { PlayerID.same($0.with.playerID, from) }) {
            let last = listed.conversations[index].last
            guard !last.fromMe, !last.deleted, gone.covers(last.id) else { return }
            listed.conversations[index].last.deleted = true
            listed.conversations[index].last.cipher = nil
            listed.conversations[index].last.preview = String(localized: "Message deleted")
            save(listed, generation: OfflineStore.generation)
        }
    }

    static func inbox() -> InboxCopy? {
        read(InboxCopy.self, "inbox")
    }

    static func save(_ inbox: InboxCopy, generation: Int) {
        write(inbox, "inbox", generation: generation)
    }

    /// A class so NSCache can hold any copy.
    private final class Decoded {
        let value: Any
        init(_ value: Any) { self.value = value }
    }

    /// What was read or written lately, so a screen made again (SwiftUI makes the screens' models again each time it rebuilds them) doesn't decode up to 500 messages again. Bounded: every conversation opened in a session was kept before. One let go is read from the disk again.
    private static let decoded: NSCache<NSURL, Decoded> = {
        let cache = NSCache<NSURL, Decoded>()
        cache.countLimit = 24
        return cache
    }()
    /// Files known not to exist, so a conversation with no copy doesn't go to the disk (and wait behind its writes) on every read. Only this type writes them.
    private static var missing: Set<URL> = []
    /// Writes made while the device was locked: the files are readable only while it is unlocked (complete protection, since they hold opened messages), so they wait for the unlock (flushDeferred).
    private static var deferred: [URL: (folder: URL, write: @Sendable () -> Data?)] = [:]
    private static var unlockWatch: Task<Void, Never>?
    /// Writes and removals in order, off the main thread. Reads that must see the disk wait behind them.
    private static let io = DispatchQueue(label: "MessageCache.io", qos: .utility)

    private static var canTouchFiles: Bool { UIApplication.shared.isProtectedDataAvailable }

    private static func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let url = file(name) else { return nil }
        if let known = decoded.object(forKey: url as NSURL)?.value as? T { return known }
        if missing.contains(url) { return nil }
        // Locked: the file can't be read, which says nothing about whether it is there. Not remembered as missing, or the copy would stay hidden after the unlock.
        guard canTouchFiles else { return nil }
        // Only a file with a write still queued waits for the queue: anything else is read at once, rather than behind other conversations' writes (each encoding up to 500 messages).
        let data = pendingWrites[url, default: 0] > 0
            ? io.sync(execute: { try? Data(contentsOf: url) })
            : try? Data(contentsOf: url)
        guard let data else {
            missing.insert(url)
            return nil
        }
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { return nil }
        decoded.setObject(Decoded(value), forKey: url as NSURL)
        return value
    }

    private static func write<T: Encodable & Sendable>(_ value: T, _ name: String, generation: Int) {
        guard generation == OfflineStore.generation, let folder, let url = file(name) else { return }
        // Read back from what was just given, not its encoding: the encoding (up to 500 messages) is made on the queue, off the main thread, and a read that must see the disk waits behind it.
        decoded.setObject(Decoded(value), forKey: url as NSURL)
        missing.remove(url)
        let encode: @Sendable () -> Data? = { try? JSONEncoder().encode(value) }
        guard canTouchFiles else {
            deferred[url] = (folder, encode)
            watchForUnlock()
            return
        }
        deferred[url] = nil
        store(encode, at: url, in: folder)
    }

    /// Writes queued and not yet done, by file (read).
    private static var pendingWrites: [URL: Int] = [:]

    private static func store(_ encode: @escaping @Sendable () -> Data?, at url: URL, in folder: URL) {
        pendingWrites[url, default: 0] += 1
        io.async {
            defer {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let left = pendingWrites[url, default: 1] - 1
                        pendingWrites[url] = left > 0 ? left : nil
                    }
                }
            }
            guard let data = encode() else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: url, options: [.atomic, .completeFileProtection])
        }
    }

    /// Once every write asked for so far is done.
    static func written() async {
        await withCheckedContinuation { done in io.async { done.resume() } }
    }

    private static func watchForUnlock() {
        guard unlockWatch == nil else { return }
        unlockWatch = Task { @MainActor in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.protectedDataDidBecomeAvailableNotification) {
                flushDeferred()
                if deferred.isEmpty { break }
            }
            unlockWatch = nil
        }
    }

    private static func flushDeferred() {
        guard canTouchFiles else { return }
        let waiting = deferred
        deferred = [:]
        for (url, item) in waiting { store(item.write, at: url, in: item.folder) }
    }

    /// This device can read more now (its history arrived).
    static func forgetAccount() {
        guard let folder else { return }
        // The index lives in this folder: let go of its file before it goes.
        MessageSearchIndex.release()
        decoded.removeAllObjects()
        missing = missing.filter { !$0.path.hasPrefix(folder.path) }
        deferred = deferred.filter { !$0.key.path.hasPrefix(folder.path) }
        // Waited for: the index may make its file again at once.
        io.sync { try? FileManager.default.removeItem(at: folder) }
    }

    static func clear() {
        MessagePhotos.shared.clear()
        decoded.removeAllObjects()
        missing = []
        deferred = [:]
        io.sync { try? FileManager.default.removeItem(at: root) }
    }
}

extension Relationship: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

extension MessagePerson: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(playerID, forKey: .playerID)
        try c.encode(username, forKey: .username)
        try c.encodeIfPresent(pfp, forKey: .pfp)
        try c.encode(defaultPfp, forKey: .defaultPfp)
        try c.encode(relation, forKey: .relation)
        try c.encodeIfPresent(state, forKey: .state)
        try c.encodeIfPresent(label, forKey: .label)
    }
}

extension MessageReactions: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(mine, forKey: .mine)
        try c.encodeIfPresent(theirs, forKey: .theirs)
        try c.encodeIfPresent(everyone, forKey: .everyone)
    }
}

extension DirectMessage: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(fromMe, forKey: .fromMe)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(sent?.timeIntervalSince1970, forKey: .sent)
        try c.encode(read, forKey: .read)
        try c.encodeIfPresent(cipher, forKey: .cipher)
        try c.encodeIfPresent(edited?.timeIntervalSince1970, forKey: .edited)
        try c.encode(deleted, forKey: .deleted)
        try c.encodeIfPresent(editableUntil?.timeIntervalSince1970, forKey: .editableUntil)
        try c.encodeIfPresent(kind, forKey: .kind)
        if auto { try c.encode(auto, forKey: .auto) }
        try c.encodeIfPresent(replyTo, forKey: .replyTo)
        try c.encode(reactions, forKey: .reactions)
        try c.encodeIfPresent(nonce, forKey: .nonce)
        if resealed { try c.encode(resealed, forKey: .resealed) }
        if late { try c.encode(late, forKey: .late) }
        try c.encodeIfPresent(sender, forKey: .sender)
        if blocked { try c.encode(blocked, forKey: .blocked) }
        if !who.isEmpty { try c.encode(who, forKey: .who) }
        try c.encodeIfPresent(name, forKey: .name)
    }
}

extension Conversation.Last: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(fromMe, forKey: .fromMe)
        try c.encode(preview, forKey: .preview)
        try c.encodeIfPresent(sent?.timeIntervalSince1970, forKey: .sent)
        try c.encode(read, forKey: .read)
        try c.encode(deleted, forKey: .deleted)
        try c.encodeIfPresent(nonce, forKey: .nonce)
        try c.encodeIfPresent(sender, forKey: .sender)
        try c.encodeIfPresent(senderName, forKey: .senderName)
        if blocked { try c.encode(blocked, forKey: .blocked) }
        try c.encodeIfPresent(kind, forKey: .kind)
        if !who.isEmpty { try c.encode(who, forKey: .who) }
        if !whoNames.isEmpty { try c.encode(whoNames, forKey: .whoNames) }
        try c.encodeIfPresent(name, forKey: .name)
    }
}

extension Conversation: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(with, forKey: .with)
        try c.encode(last, forKey: .last)
        try c.encode(unread, forKey: .unread)
        try c.encode(markedUnread, forKey: .markedUnread)
        try c.encode(canMessage, forKey: .canMessage)
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encodeIfPresent(muted, forKey: .muted)
        try c.encodeIfPresent(group, forKey: .group)
    }
}

/// Without `tag` and `keys`: nothing is sent from a copy, and the next answer brings them.
extension MessageGroup: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(state, forKey: .state)
        try c.encodeIfPresent(owner, forKey: .owner)
        try c.encode(count, forKey: .count)
        try c.encode(max, forKey: .max)
        try c.encode(members, forKey: .members)
        let listed = Set(members.map(\.id))
        try c.encode(people.filter { !listed.contains($0.key) }.sorted { $0.key < $1.key }.map(\.value.withoutPresence), forKey: .people)
    }
}

extension MessageGroup.Member: Encodable {
    func encode(to encoder: Encoder) throws {
        try person.withoutPresence.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isMe, forKey: .me)
        try c.encode(isOwner, forKey: .owner)
        try c.encode(isBlocked, forKey: .blocked)
        try c.encode(hasKeys, forKey: .hasKeys)
    }
}

extension ConversationMute: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(until?.timeIntervalSince1970, forKey: .until)
    }
}

extension ConversationEncryption: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(on, forKey: .on)
        try c.encodeIfPresent(by, forKey: .by)
    }
}
