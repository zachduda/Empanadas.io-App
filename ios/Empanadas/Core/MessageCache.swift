import Foundation

/// Kept on this device by account (MessageStore.owner), so Messages opens at once and reads offline. Written in the site's own words, so the same decoders read them back, with the text as this device opened it. Under OfflineStore's folder, readable only while unlocked; emptied at sign-out.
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

        func restored() -> [DirectMessage] {
            let unopened = Set(self.sealed), untracedIDs = Set(self.untraced)
            return messages.map { message in
                var message = message
                message.sealed = unopened.contains(message.id)
                message.untraced = untracedIDs.contains(message.id)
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
        write(thread, conversation(playerID), generation: generation)
    }

    static func forget(_ playerID: String) {
        guard let url = file(conversation(playerID)) else { return }
        memory[url] = nil
        decoded[url] = nil
        missing.insert(url)
        io.async { try? FileManager.default.removeItem(at: url) }
    }

    static func inbox() -> InboxCopy? {
        read(InboxCopy.self, "inbox")
    }

    static func save(_ inbox: InboxCopy, generation: Int) {
        write(inbox, "inbox", generation: generation)
    }

    /// SwiftUI makes the screens' models again each time it rebuilds them.
    private static var memory: [URL: Data] = [:]
    /// What `memory` decoded to, so a screen made again doesn't decode up to 500 messages again. Dropped whenever the copy changes.
    private static var decoded: [URL: Any] = [:]
    /// Files known not to exist, so a conversation with no copy doesn't go to the disk (and wait behind its writes) on every read. Only this type writes them.
    private static var missing: Set<URL> = []
    /// Writes and removals in order, off the main thread. Reads that must see the disk wait behind them.
    private static let io = DispatchQueue(label: "MessageCache.io", qos: .utility)

    private static func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let url = file(name) else { return nil }
        if let known = decoded[url] as? T { return known }
        if missing.contains(url) { return nil }
        if memory[url] == nil {
            memory[url] = io.sync { try? Data(contentsOf: url) }
            if memory[url] == nil {
                missing.insert(url)
                return nil
            }
        }
        guard let data = memory[url], let value = try? JSONDecoder().decode(T.self, from: data) else { return nil }
        decoded[url] = value
        return value
    }

    private static func write<T: Encodable & Sendable>(_ value: T, _ name: String, generation: Int) {
        guard generation == OfflineStore.generation, let folder, let url = file(name) else { return }
        // Read back from what was just given, not its encoding: the encoding (up to 500 messages) is made on the queue, off the main thread, and a read that must see the disk waits behind it.
        memory[url] = nil
        decoded[url] = value
        missing.remove(url)
        io.async {
            guard let data = try? JSONEncoder().encode(value) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: url, options: [.atomic, .completeFileProtection])
        }
    }

    /// This device can read more now (its history arrived).
    static func forgetAccount() {
        guard let folder else { return }
        // The index lives in this folder: let go of its file before it goes.
        MessageSearchIndex.release()
        memory = memory.filter { !$0.key.path.hasPrefix(folder.path) }
        decoded = decoded.filter { !$0.key.path.hasPrefix(folder.path) }
        missing = missing.filter { !$0.path.hasPrefix(folder.path) }
        // Waited for: the index may make its file again at once.
        io.sync { try? FileManager.default.removeItem(at: folder) }
    }

    static func clear() {
        memory = [:]
        decoded = [:]
        missing = []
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
        try c.encodeIfPresent(replyTo, forKey: .replyTo)
        try c.encode(reactions, forKey: .reactions)
        try c.encodeIfPresent(nonce, forKey: .nonce)
        if resealed { try c.encode(resealed, forKey: .resealed) }
        if late { try c.encode(late, forKey: .late) }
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
    }
}

extension Conversation: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(with, forKey: .with)
        try c.encode(last, forKey: .last)
        try c.encode(unread, forKey: .unread)
        try c.encode(canMessage, forKey: .canMessage)
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encodeIfPresent(muted, forKey: .muted)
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
