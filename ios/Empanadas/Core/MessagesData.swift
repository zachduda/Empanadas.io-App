import Foundation

/// dmPerson(). Presence only for a friend.
struct MessagePerson: Decodable, Equatable, Hashable {
    var playerID = ""
    var username = ""
    var pfp: String?
    var defaultPfp = false
    var relation: Relationship = .stranger
    /// "online", "idle" or "offline"; nil unless friends.
    var state: String?
    /// "Online", "Idle", "3 days ago"; nil unless friends.
    var label: String?

    enum CodingKeys: String, CodingKey {
        case username, pfp, relation, state, label
        case playerID = "id"
        case defaultPfp = "default_pfp"
    }

    init(playerID: String, username: String, pfp: String? = nil) {
        self.playerID = playerID
        self.username = username
        self.pfp = pfp
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        username = try c.decode(String.self, forKey: .username)
        playerID = c.lenient(.playerID, "")
        pfp = try? c.decodeIfPresent(String.self, forKey: .pfp)
        defaultPfp = c.lenient(.defaultPfp, false)
        relation = c.lenient(.relation, .stranger)
        state = try? c.decodeIfPresent(String.self, forKey: .state)
        label = try? c.decodeIfPresent(String.self, forKey: .label)
    }

    var pictureURL: URL? { SiteURLs.resolve(pfp) }
    var raw: String { PlayerID.raw(playerID) ?? playerID.lowercased() }
    var isOnline: Bool { state == "online" }

    /// How long who is online is worth showing: the site counts a player as online for ten minutes.
    static let presenceLife: TimeInterval = 600

    var withoutPresence: MessagePerson {
        var person = self
        person.state = nil
        person.label = nil
        return person
    }
}

struct MessageReactions: Decodable, Equatable, Hashable {
    struct Shared: Codable, Equatable, Hashable {
        var emoji: String
        /// Raw uuids.
        var who: [String]

        init(emoji: String, who: [String]) {
            self.emoji = emoji
            self.who = who
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            emoji = try c.decode(String.self, forKey: .emoji)
            who = c.lenient(.who, [Lenient<String>]()).compactMap { $0.value.flatMap(PlayerID.raw) }
        }
    }

    var mine: String?
    var theirs: String?
    /// In a group, everyone's: `theirs` is nil there. Nil between two players.
    var everyone: [Shared]?

    /// Until the site says otherwise.
    static let all = ["\u{1F44D}", "\u{2764}\u{FE0F}", "\u{1F602}", "\u{1F62E}", "\u{1F622}", "\u{1F525}"]

    /// The last one typed, if it is one: the site takes the same (dmReaction).
    static func emoji(in text: String) -> String? {
        guard let last = text.last else { return nil }
        let scalars = last.unicodeScalars
        guard let first = scalars.first, scalars.count <= 16 else { return nil }
        let isFlag = (0x1F1E6...0x1F1FF).contains(first.value)
        let drawn = scalars.contains { $0.value == 0xFE0F || $0.properties.isEmojiModifier }
        guard first.properties.isEmojiPresentation || (first.properties.isEmoji && drawn), !isFlag || scalars.count == 2 else { return nil }
        return String(last)
    }

    enum CodingKeys: String, CodingKey {
        case mine, theirs
        case everyone = "all"
    }

    init(mine: String? = nil, theirs: String? = nil, everyone: [Shared]? = nil) {
        self.mine = mine
        self.theirs = theirs
        self.everyone = everyone
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mine = (try? c.decodeIfPresent(String.self, forKey: .mine)) ?? nil
        theirs = (try? c.decodeIfPresent(String.self, forKey: .theirs)) ?? nil
        everyone = ((try? c.decodeIfPresent([Lenient<Shared>].self, forKey: .everyone)) ?? nil)?.compactMap(\.value).filter { !$0.who.isEmpty }
    }

    var isEmpty: Bool { mine == nil && theirs == nil && (everyone ?? []).isEmpty }

    /// Nil takes it off. `me`: the viewer's raw uuid.
    func reacting(_ emoji: String?, me: String?) -> MessageReactions {
        var out = self
        out.mine = emoji
        guard var all = everyone, let me else { return out }
        for index in all.indices { all[index].who.removeAll { $0 == me } }
        if let emoji {
            if let at = all.firstIndex(where: { $0.emoji == emoji }) { all[at].who.append(me) } else { all.append(Shared(emoji: emoji, who: [me])) }
        }
        out.everyone = all.filter { !$0.who.isEmpty }
        return out
    }
}

/// dmMessage(). `read`: the recipient has read it. An encrypted one comes with its envelope in `cipher`, which AccountAPI opens into `text` (or marks `sealed` when this device can't).
struct DirectMessage: Decodable, Equatable, Identifiable, Hashable {
    var id = 0
    var fromMe = false
    var text = ""
    var sent: Date?
    var read = false
    var cipher: String?
    var edited: Date?
    var deleted = false
    /// Nil for someone else's.
    var editableUntil: Date?
    /// Encrypted, and not for this device (sent before it had a key).
    var sealed = false
    /// A note in the conversation, not a message: "e2ee_on", "e2ee_off", or what happened in a group ("group_added", MessageGroup.note).
    var kind: String?
    /// An "e2ee_on" note for encryption turned on by default, by neither player.
    var auto = false
    var replyTo: Int?
    var reactions = MessageReactions()
    /// The sending device's id for it, which its envelope (and any edit) is bound to.
    var nonce: String?
    /// In a group: who wrote it (the viewer too), as a raw uuid. Nil between two players.
    var sender: String?
    /// In a group: from someone the viewer blocked.
    var blocked = false
    /// Of a group's note: whom it is about, and the name given.
    var who: [String] = []
    var name: String?
    /// Opened, but sealed on a device that isn't one of the sender's that this device has seen listed (AccountAPI.thread): the site could have made it.
    var untraced = false
    /// Sent as plain text and sealed later, once encryption was on (the site checked it holds the words it had).
    var resealed = false
    /// Its envelope says so too (r: 1): sealed by its sender. Without, a reseal from an older client, by a device of either player.
    var late = false
    /// From its envelope alone, never the site's word (nor decoded: MessageCache keeps them apart).
    var photo: MessageCrypto.Photo?
    var photoBroken = false
    var stamp: MessageCrypto.Stamp?

    /// The same envelope keeps its untraced mark: a reaction's answer isn't checked against the devices.
    func keepingMark(of shown: DirectMessage) -> DirectMessage {
        var out = self
        if cipher != nil, cipher == shown.cipher { out.untraced = untraced || shown.untraced }
        return out
    }

    var encrypted: Bool { cipher != nil }
    var hasPhoto: Bool { (photo != nil || photoBroken) && !deleted && !sealed }

    enum CodingKeys: String, CodingKey {
        case id, text, sent, read, cipher, edited, deleted, kind, auto, reactions, nonce, resealed, late, sender, blocked, who, name
        case fromMe = "from_me"
        case editableUntil = "editable_until"
        case replyTo = "reply_to"
    }

    init(id: Int, fromMe: Bool, text: String, sent: Date?, read: Bool = false) {
        self.id = id
        self.fromMe = fromMe
        self.text = text
        self.sent = sent
        self.read = read
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        fromMe = c.lenient(.fromMe, false)
        text = c.lenient(.text, "")
        sent = Self.date(c, .sent)
        read = c.lenient(.read, false)
        cipher = (try? c.decodeIfPresent(String.self, forKey: .cipher)) ?? nil
        edited = Self.date(c, .edited)
        deleted = c.lenient(.deleted, false)
        editableUntil = Self.date(c, .editableUntil)
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil
        auto = c.lenient(.auto, false)
        replyTo = (try? c.decodeIfPresent(Int.self, forKey: .replyTo)) ?? nil
        reactions = c.lenient(.reactions, MessageReactions())
        nonce = (try? c.decodeIfPresent(String.self, forKey: .nonce)) ?? nil
        resealed = c.lenient(.resealed, false)
        late = c.lenient(.late, false)
        sender = ((try? c.decodeIfPresent(String.self, forKey: .sender)) ?? nil).flatMap(PlayerID.raw)
        blocked = c.lenient(.blocked, false)
        who = c.lenient(.who, [String]()).compactMap(PlayerID.raw)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
    }

    private static func date(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Date? {
        guard let seconds = (try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    var shownText: String {
        if deleted { return String(localized: "Message deleted") }
        if sealed { return String(localized: "\u{1F512} Can't be read on this device") }
        return MessageText.line(text)
    }

    /// Under its photo.
    var caption: String { MessageText.photoCaption(text) }

    /// By the site's clock (`serverNow`).
    func canEdit(serverNow: Date) -> Bool {
        guard kind == nil, fromMe, id > 0, !deleted, !sealed, !hasPhoto, let editableUntil else { return false }
        return serverNow < editableUntil
    }
}

/// Off until either player turns it on, then on for both. `by`: "me" or "them", whoever last changed it.
struct ConversationEncryption: Decodable, Equatable {
    var on = false
    var by: String?

    enum CodingKeys: String, CodingKey { case on, by }

    init(on: Bool = false, by: String? = nil) {
        self.on = on
        self.by = by
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        on = c.lenient(.on, false)
        by = (try? c.decodeIfPresent(String.self, forKey: .by)) ?? nil
    }
}

/// What the player shares while messaging (the site's dm_settings): Seen (read receipts) and the typing dots, both ways: turned off, nobody sees that from them and they don't see it from others. Encrypt turns encryption on in new conversations when both players have it on.
struct MessageSettings: Decodable, Equatable, Sendable {
    var readReceipts = true
    var typing = true
    /// nil from a site from before it.
    var encrypt: Bool? = true
    /// Photos the viewer sent are deleted after this many days; 0 keeps them.
    var photoDays = 0

    enum CodingKeys: String, CodingKey {
        case typing, encrypt
        case readReceipts = "read_receipts"
        case photoDays = "photo_days"
    }

    /// The viewer's, as the inbox last said: a conversation doesn't tell them about typing when they don't share it.
    @MainActor static var known = MessageSettings()

    init(readReceipts: Bool = true, typing: Bool = true, encrypt: Bool? = true, photoDays: Int = 0) {
        self.readReceipts = readReceipts
        self.typing = typing
        self.encrypt = encrypt
        self.photoDays = photoDays
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        readReceipts = c.lenient(.readReceipts, true)
        typing = c.lenient(.typing, true)
        encrypt = (try? c.decodeIfPresent(Bool.self, forKey: .encrypt)) ?? nil
        photoDays = c.lenient(.photoDays, 0)
    }
}

/// What the photos the viewer sent take up on the site, in bytes. `clearing`: the part of `used` that is deleted and frees up within 30 days.
struct MessageStorage: Decodable, Equatable, Sendable {
    let used: Int
    let limit: Int
    let photos: Int
    let clearing: Int

    var fraction: Double { limit > 0 ? min(1, max(0, Double(used) / Double(limit))) : 0 }
}

/// The site's answer to a look at the storage, and to clearing photos or everything. `storage` is nil from a site from before it.
struct StorageChange: Decodable, Sendable {
    let storage: MessageStorage?
    let settings: MessageSettings?
    let unread: Int?
}

struct SettingsChange: Decodable {
    let settings: MessageSettings
}

struct ConversationMute: Decodable, Equatable {
    var until: Date?

    enum CodingKeys: String, CodingKey { case until }

    init(until: Date? = nil) {
        self.until = until
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        until = (try? c.decodeIfPresent(Double.self, forKey: .until)).map { Date(timeIntervalSince1970: $0) }
    }

    /// One for a time runs out.
    func holds(at now: Date = Date()) -> Bool {
        until.map { $0 > now } ?? true
    }

    var text: String {
        guard let until else { return String(localized: "Muted") }
        let time = Calendar.current.isDateInToday(until)
            ? until.formatted(date: .omitted, time: .shortened)
            : until.formatted(date: .abbreviated, time: .shortened)
        return String(localized: "Muted until \(time)")
    }
}

/// As the site takes it (for=).
enum MuteLength: CaseIterable, Identifiable {
    case hour, eightHours, week, forever

    var id: Self { self }

    var title: String {
        switch self {
        case .hour: String(localized: "For 1 Hour")
        case .eightHours: String(localized: "For 8 Hours")
        case .week: String(localized: "For 1 Week")
        case .forever: String(localized: "Until I Turn It Back On")
        }
    }

    var field: String {
        switch self {
        case .hour: "3600"
        case .eightHours: String(8 * 3600)
        case .week: String(7 * 86400)
        case .forever: "forever"
        }
    }
}

struct MuteChange: Decodable {
    var muted: ConversationMute?

    enum CodingKeys: String, CodingKey { case muted }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        muted = (try? c.decodeIfPresent(ConversationMute.self, forKey: .muted)) ?? nil
    }
}

struct EncryptionChange: Decodable {
    var e2ee: ConversationEncryption
}

extension MessageKeys: Decodable {
    enum CodingKeys: String, CodingKey { case mine, theirs }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(mine: c.lenient(.mine, [Lenient<Device>]()).compactMap(\.value),
                  theirs: c.lenient(.theirs, [Lenient<Device>]()).compactMap(\.value))
    }
}

/// dmConversation().
struct Conversation: Decodable, Equatable, Identifiable {
    struct Last: Decodable, Equatable {
        var id = 0
        var fromMe = false
        var preview = ""
        var sent: Date?
        var read = false
        /// For AccountAPI to open into `preview`.
        var cipher: String?
        /// What the envelope is bound to, with who sent it.
        var nonce: String?
        var deleted = false
        /// Sealed later than it was sent.
        var resealed = false
        /// In a group, as a message's.
        var sender: String?
        var senderName: String?
        var blocked = false
        var kind: String?
        var who: [String] = []
        var whoNames: [String] = []
        var name: String?

        enum CodingKeys: String, CodingKey {
            case id, preview, sent, read, cipher, deleted, nonce, resealed, sender, blocked, kind, who, name
            case fromMe = "from_me"
            case senderName = "sender_name"
            case whoNames = "who_names"
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.lenient(.id, 0)
            fromMe = c.lenient(.fromMe, false)
            preview = c.lenient(.preview, "")
            sent = (try? c.decodeIfPresent(Double.self, forKey: .sent)).map { Date(timeIntervalSince1970: $0) }
            read = c.lenient(.read, false)
            cipher = (try? c.decodeIfPresent(String.self, forKey: .cipher)) ?? nil
            nonce = (try? c.decodeIfPresent(String.self, forKey: .nonce)) ?? nil
            deleted = c.lenient(.deleted, false)
            resealed = c.lenient(.resealed, false)
            sender = ((try? c.decodeIfPresent(String.self, forKey: .sender)) ?? nil).flatMap(PlayerID.raw)
            senderName = (try? c.decodeIfPresent(String.self, forKey: .senderName)) ?? nil
            blocked = c.lenient(.blocked, false)
            kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil
            who = c.lenient(.who, [String]()).compactMap(PlayerID.raw)
            whoNames = c.lenient(.whoNames, [String]())
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
            if deleted { preview = String(localized: "Message deleted") }
        }
    }

    var with: MessagePerson
    var last = Last()
    var unread = 0
    /// Marked as unread by the player: `unread` is then 1, with nothing new in it.
    var markedUnread = false
    var canMessage = false
    var reason: String?
    /// No notifications, though it still counts as unread.
    var muted: ConversationMute?
    /// When it is one: `with` is then the group itself.
    var group: MessageGroup?

    var id: String { with.playerID.isEmpty ? with.username : with.playerID }

    var isMuted: Bool { muted?.holds() == true }

    var withoutPresence: Conversation {
        var conversation = self
        conversation.with = with.withoutPresence
        return conversation
    }

    enum CodingKeys: String, CodingKey {
        case with, last, unread, reason, muted, group
        case markedUnread = "marked_unread"
        case canMessage = "can_message"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        with = try c.decode(MessagePerson.self, forKey: .with)
        last = c.lenient(.last, Last())
        unread = max(0, c.lenient(.unread, 0))
        markedUnread = unread > 0 && c.lenient(.markedUnread, false)
        canMessage = c.lenient(.canMessage, false)
        reason = try? c.decodeIfPresent(String.self, forKey: .reason)
        muted = (try? c.decodeIfPresent(ConversationMute.self, forKey: .muted)) ?? nil
        group = (try? c.decodeIfPresent(MessageGroup.self, forKey: .group)) ?? nil
    }
}

struct Inbox: Decodable, Equatable {
    var conversations: [Conversation] = []
    var unread = 0
    /// To unblock.
    var blocked: [MessagePerson] = []
    var maxLength = MessageText.maxLength
    /// Blank in a copy kept on disk.
    var csrf = ""
    var me: String?
    /// With device=.
    var deviceKnown: Bool?
    /// More conversations after these, from `next` (?before=).
    var hasMore = false
    var next: Int?
    /// Nil from a site from before.
    var settings: MessageSettings?
    /// Other devices of the viewer's asking for their messages.
    var pairingWaiting = 0
    /// Players (raw uuids) asking for this player's copy of their conversation.
    var restoreAsks: Set<String> = []
    /// Nil from a site without groups.
    var groups: MessageGroup.Limits?

    enum CodingKeys: String, CodingKey {
        case conversations, unread, blocked, csrf, me, next, settings, groups
        case restoreAsks = "restore_asks"
        case pairingWaiting = "pairing_waiting"
        case maxLength = "max_length"
        case deviceKnown = "device_known"
        case hasMore = "has_more"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversations = Self.unique(c.lenient(.conversations, [Lenient<Conversation>]()).compactMap(\.value))
        unread = max(0, c.lenient(.unread, 0))
        blocked = c.lenient(.blocked, [Lenient<MessagePerson>]()).compactMap(\.value)
        maxLength = c.lenient(.maxLength, MessageText.maxLength)
        csrf = c.lenient(.csrf, "")
        me = (try? c.decodeIfPresent(String.self, forKey: .me)) ?? nil
        deviceKnown = (try? c.decodeIfPresent(Bool.self, forKey: .deviceKnown)) ?? nil
        hasMore = c.lenient(.hasMore, false)
        next = (try? c.decodeIfPresent(Int.self, forKey: .next)) ?? nil
        settings = (try? c.decodeIfPresent(MessageSettings.self, forKey: .settings)) ?? nil
        pairingWaiting = max(0, c.lenient(.pairingWaiting, 0))
        restoreAsks = Set(c.lenient(.restoreAsks, [String]()).compactMap(PlayerID.raw))
        groups = (try? c.decodeIfPresent(MessageGroup.Limits.self, forKey: .groups)) ?? nil
    }

    /// The site can list a conversation twice, and SwiftUI shows rows with the same id twice. The first (newest) wins.
    static func unique(_ list: [Conversation]) -> [Conversation] {
        var seen: [String: Int] = [:]
        var out: [Conversation] = []
        for conversation in list {
            let key = PlayerID.raw(conversation.with.playerID) ?? conversation.id.lowercased()
            if let at = seen[key] {
                if conversation.unread > 0 {
                    out[at].markedUnread = conversation.markedUnread && (out[at].unread == 0 || out[at].markedUnread)
                }
                out[at].unread = max(out[at].unread, conversation.unread)
            } else {
                seen[key] = out.count
                out.append(conversation)
            }
        }
        return out
    }
}

/// A search's answer (?search=): what the site can read holding every word, newest first, a page at a time. `encrypted`: who the conversations it can't search are with, for this device to search (MessageSearchIndex).
struct MessageSearch: Decodable {
    struct Result: Decodable {
        var with: MessagePerson
        var message: DirectMessage
    }

    var terms: [String] = []
    var results: [Result] = []
    var hasMore = false
    var next: Int?
    /// No word long enough for the site's full-text index.
    var tooShort = false
    var encrypted: [String] = []
    var csrf = ""
    var me: String?

    enum CodingKeys: String, CodingKey {
        case terms, results, next, encrypted, csrf, me
        case hasMore = "has_more"
        case tooShort = "too_short"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        terms = c.lenient(.terms, [String]())
        results = c.lenient(.results, [Lenient<Result>]()).compactMap(\.value)
        hasMore = c.lenient(.hasMore, false)
        next = (try? c.decodeIfPresent(Int.self, forKey: .next)) ?? nil
        tooShort = c.lenient(.tooShort, false)
        encrypted = c.lenient(.encrypted, [String]()).compactMap(PlayerID.raw)
        csrf = c.lenient(.csrf, "")
        me = (try? c.decodeIfPresent(String.self, forKey: .me)) ?? nil
    }
}

struct NewDevices: Equatable, Sendable {
    var theirs = 0
    var mine = 0
    /// One this device set up isn't said.
    var theirsRecovery = false
    var mineRecovery = false
    /// In a group: whose, by raw uuid (`theirs` is how many they are).
    var who: [String] = []
}

/// Asks for a player's copy of a conversation (restore on the site): `mine` from this device, `theirs` from the other player's device for this player to answer.
struct MessageRestore: Decodable, Equatable {
    struct Mine: Decodable, Equatable {
        var state = "waiting"
        var device = ""
        var done = 0
        var total = 0
        var code: String { MessageCrypto.formatDeviceCode(MessageCrypto.deviceCode(device)) }

        enum CodingKeys: String, CodingKey { case state, device, progress }
        enum Progress: String, CodingKey { case done, total }

        init(state: String = "waiting", device: String = "") {
            self.state = state
            self.device = device
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            state = c.lenient(.state, "waiting")
            device = try c.decode(String.self, forKey: .device)
            if let p = try? c.nestedContainer(keyedBy: Progress.self, forKey: .progress) {
                done = max(0, p.lenient(.done, 0))
                total = max(0, p.lenient(.total, 0))
            }
        }
    }

    struct Theirs: Decodable, Equatable {
        var device: String
        var key: String
        var label = ""
        var created: Date?
        var started = false

        enum CodingKeys: String, CodingKey { case device, key, label, created, started }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            device = try c.decode(String.self, forKey: .device)
            key = try c.decode(String.self, forKey: .key)
            label = c.lenient(.label, "")
            created = ((try? c.decodeIfPresent(Double.self, forKey: .created)) ?? nil).map { Date(timeIntervalSince1970: $0) }
            started = c.lenient(.started, false)
        }
    }

    var mine: Mine?
    var theirs: Theirs?

    enum CodingKeys: String, CodingKey { case mine, theirs }

    init(mine: Mine? = nil, theirs: Theirs? = nil) {
        self.mine = mine
        self.theirs = theirs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mine = (try? c.decodeIfPresent(Mine.self, forKey: .mine)) ?? nil
        theirs = (try? c.decodeIfPresent(Theirs.self, forKey: .theirs)) ?? nil
    }
}

struct MessageThread: Decodable, Equatable {
    var with: MessagePerson
    var canMessage = false
    var reason: String?
    var blocked = false
    var messages: [DirectMessage] = []
    /// ?before=.
    var hasMore = false
    /// Below a page opened around a message, or a poll that reached its most.
    var hasNewer = false
    var seenUpTo = 0
    var maxLength = MessageText.maxLength
    var csrf = ""
    var keys = MessageKeys()
    var e2ee = ConversationEncryption()
    /// The next poll's `since`, and when an edit is still allowed.
    var now: Date?
    /// With `since`: edited or deleted since then.
    var changed: [DirectMessage] = []
    /// More changed than one answer holds: asked again with changed_before.
    var changedMore = false
    var seenAt: Date?
    var typing = false
    var reactions = MessageReactions.all
    /// Any other emoji too.
    var anyReaction = false
    var me: String?
    /// With device=.
    var deviceKnown: Bool?
    /// Devices of either player not said in the conversation yet (MessageDeviceBook), while encrypted; said since the site hands out the keys.
    var newDevices: NewDevices?
    /// With encryption on (VerifyFriendView).
    var check = MessageDeviceBook.Check.none
    /// Encrypted: earlier messages the site still has in plain text, for a device to seal (AccountAPI.sealHistory). Not on a poll.
    var plainLeft: Int?
    var muted: ConversationMute?
    /// Nil from a site from before, or a poll.
    var restore: MessageRestore?
    /// Every conversation's, once opening this one took off its mark as unread. Else nil.
    var unread: Int?
    /// The most a sealed photo can be: 0 with photos turned off, nil from a site from before them.
    var photoBytes: Int?
    /// Photos can be WebP, else JPEG alone.
    var photosWebP = false
    /// When it is one: `with` is then the group itself.
    var group: MessageGroup?
    /// In a group: how far each has read, and who is typing.
    var seen: [GroupSeen] = []
    var typingWho: [String] = []

    private struct Photos: Decodable {
        var maxBytes: Int
        var webp: Bool?
        enum CodingKeys: String, CodingKey { case maxBytes = "max_bytes", webp }
    }

    enum CodingKeys: String, CodingKey {
        case with, reason, blocked, messages, csrf, keys, now, changed, e2ee, typing, reactions, me, muted, restore, photos, unread, group, seen
        case typingWho = "typing_who"
        case plainLeft = "plain_left"
        case anyReaction = "any_reaction"
        case canMessage = "can_message"
        case hasMore = "has_more"
        case hasNewer = "has_newer"
        case seenUpTo = "seen_up_to"
        case maxLength = "max_length"
        case seenAt = "seen_at"
        case deviceKnown = "device_known"
        case changedMore = "changed_more"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        with = try c.decode(MessagePerson.self, forKey: .with)
        changedMore = c.lenient(.changedMore, false)
        canMessage = c.lenient(.canMessage, false)
        reason = try? c.decodeIfPresent(String.self, forKey: .reason)
        blocked = c.lenient(.blocked, false)
        messages = c.lenient(.messages, [Lenient<DirectMessage>]()).compactMap(\.value)
        hasMore = c.lenient(.hasMore, false)
        hasNewer = c.lenient(.hasNewer, false)
        seenUpTo = c.lenient(.seenUpTo, 0)
        maxLength = c.lenient(.maxLength, MessageText.maxLength)
        csrf = c.lenient(.csrf, "")
        keys = c.lenient(.keys, MessageKeys())
        e2ee = c.lenient(.e2ee, ConversationEncryption())
        now = (try? c.decodeIfPresent(Double.self, forKey: .now)).map { Date(timeIntervalSince1970: $0) }
        changed = c.lenient(.changed, [Lenient<DirectMessage>]()).compactMap(\.value)
        seenAt = (try? c.decodeIfPresent(Double.self, forKey: .seenAt)).map { Date(timeIntervalSince1970: $0) }
        typing = c.lenient(.typing, false)
        let offered = c.lenient(.reactions, [String]())
        reactions = offered.isEmpty ? MessageReactions.all : offered
        anyReaction = c.lenient(.anyReaction, false)
        me = (try? c.decodeIfPresent(String.self, forKey: .me)) ?? nil
        deviceKnown = (try? c.decodeIfPresent(Bool.self, forKey: .deviceKnown)) ?? nil
        plainLeft = (try? c.decodeIfPresent(Int.self, forKey: .plainLeft)) ?? nil
        muted = (try? c.decodeIfPresent(ConversationMute.self, forKey: .muted)) ?? nil
        restore = c.contains(.restore) ? c.lenient(.restore, MessageRestore()) : nil
        let photos = (try? c.decodeIfPresent(Photos.self, forKey: .photos)) ?? nil
        photoBytes = c.contains(.photos) ? photos?.maxBytes ?? 0 : nil
        photosWebP = photos?.webp ?? false
        unread = (try? c.decodeIfPresent(Int.self, forKey: .unread)) ?? nil
        group = (try? c.decodeIfPresent(MessageGroup.self, forKey: .group)) ?? nil
        seen = c.lenient(.seen, [Lenient<GroupSeen>]()).compactMap(\.value)
        typingWho = c.lenient(.typingWho, [String]()).compactMap(PlayerID.raw)
    }
}

/// Once a conversation is encrypted: the oldest messages still plain, and how many are left.
struct PlainBatch: Decodable {
    var plain: [DirectMessage] = []
    var plainLeft = 0
    var e2ee = ConversationEncryption()
    var keys = MessageKeys()
    var csrf = ""
    var me: String?

    enum CodingKeys: String, CodingKey {
        case plain, e2ee, keys, csrf, me
        case plainLeft = "plain_left"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plain = c.lenient(.plain, [Lenient<DirectMessage>]()).compactMap(\.value)
        plainLeft = c.lenient(.plainLeft, 0)
        e2ee = c.lenient(.e2ee, ConversationEncryption())
        keys = c.lenient(.keys, MessageKeys())
        csrf = c.lenient(.csrf, "")
        me = (try? c.decodeIfPresent(String.self, forKey: .me)) ?? nil
    }
}

/// Which were taken, why the rest weren't (by id), and how many are still plain.
struct SealedHistory: Decodable {
    var sealed: [Int] = []
    var refused: [String: String] = [:]
    var plainLeft = 0
    var keys = MessageKeys()

    enum CodingKeys: String, CodingKey {
        case sealed, refused, keys
        case plainLeft = "plain_left"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sealed = c.lenient(.sealed, [Int]())
        refused = c.lenient(.refused, [String: String]())
        plainLeft = c.lenient(.plainLeft, 0)
        keys = c.lenient(.keys, MessageKeys())
    }
}

struct HistorySealing: Equatable {
    var plainLeft: Int
    var after: Int
    var done: Bool
}

struct ChangedMessage: Decodable {
    var message: DirectMessage
}

struct UploadedPhoto: Decodable {
    /// What its message names it by.
    var photo: String
}

struct SentMessage: Decodable {
    var message: DirectMessage
    /// The nonce had been used: this is the message stored the first time.
    var duplicate = false

    enum CodingKeys: String, CodingKey { case message, duplicate }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        message = try c.decode(DirectMessage.self, forKey: .message)
        duplicate = c.lenient(.duplicate, false)
    }
}

struct MessageRefusal: LocalizedError, Equatable {
    let reason: String
    var name = ""
    var maxLength = MessageText.maxLength
    /// With keys_changed, no_keys and encryption_required: the devices there are now.
    var keys: MessageKeys?
    /// With encryption_required: the conversation was turned on meanwhile.
    var e2ee: ConversationEncryption?
    /// With encryption_required: the message being edited was encrypted, so the edit must be.
    var sealed = false
    /// With wrong_pin: tries left before the backup is deleted.
    var attemptsLeft: Int?
    var status: Int?
    /// With rate_limited: seconds until there is room for one more.
    var retryAfter: Int?
    /// With locked: a passkey or iCloud Keychain still opens the backup, so only the PIN stopped working.
    var kept = false
    /// About a group: said in its words (groupText).
    var inGroup = false
    /// The group as it is now.
    var group: MessageGroup?
    /// Whom it was about, by raw uuid.
    var who: [String] = []

    static let reasons: Set<String> = [
        "not_friends", "blocked", "unavailable", "unverified", "rate_limited", "too_long", "empty", "not_found", "self",
        "no_keys", "keys_changed", "too_late", "deleted", "encryption_required", "invalid",
        "wrong_pin", "locked", "recovery_unavailable", "nothing", "declined", "answered", "encryption_off", "wrong_code", "wrong_key", "not_passkey",
        "last_copy", "no_other_copy",
        "photos_off", "too_large", "photo_limit", "photos_full", "photo_gone", "not_editable",
        "left", "removed", "alone", "not_owner", "too_few", "group_full", "groups_full", "left_recently", "was_removed",
    ]

    /// The box goes. Only the site saying no (403): "unavailable" with a 5xx (a site from before server_error) is its own trouble and a retry away.
    var closesConversation: Bool {
        ["not_friends", "blocked", "unavailable", "unverified", "left", "removed", "alone"].contains(reason) && (status ?? 403) == 403
    }

    /// The site won't take this message as it is, so it isn't resent by itself: the box went, or the words were refused.
    var isFinal: Bool {
        closesConversation || ["too_long", "empty", "invalid", "self", "not_found", "too_large", "photo_gone", "photo_lost"].contains(reason)
    }

    static func == (a: MessageRefusal, b: MessageRefusal) -> Bool {
        a.reason == b.reason && a.name == b.name && a.maxLength == b.maxLength
    }

    var errorDescription: String? {
        if reason == "locked" && kept { return String(localized: "Too many wrong PINs, so your PIN no longer opens the backup. A passkey or iCloud Keychain still does.") }
        return inGroup ? Self.groupText(reason, maxLength: maxLength) : Self.text(reason, name: name, maxLength: maxLength)
    }

    /// Muting or marking a conversation: the same reasons, but nothing was being sent.
    static func changeText(_ error: Error) -> String {
        if isUnknownAction(error) { return String(localized: "Messages need a moment to update. Try again later.") }
        if (error as? MessageRefusal)?.reason == "rate_limited" { return String(localized: "That's a lot at once. Try again in a minute.") }
        return error.localizedDescription
    }

    /// From a site from before what was asked. Not one of `reasons`, so it comes as messagesBody's default.
    static func isUnknownAction(_ error: Error) -> Bool {
        (error as? AccountError) == .unavailable("unknown_action")
    }

    static func text(_ reason: String?, name: String = "", maxLength: Int = MessageText.maxLength) -> String {
        let who = name.isEmpty ? String(localized: "them") : name
        switch reason {
        case "not_friends": return String(localized: "You can only message friends. Add \(who) as a friend to message them.")
        case "blocked": return String(localized: "You blocked \(who). Unblock them to send a message.")
        case "unavailable": return String(localized: "You can't message \(who) right now.")
        case "unverified": return String(localized: "Verify your email address to send messages.")
        case "rate_limited": return String(localized: "You're sending messages too quickly. Wait a minute and try again.")
        case "too_long": return String(localized: "That message is too long. Keep it under \(maxLength.formatted()) characters.")
        case "empty": return String(localized: "Type a message first.")
        case "not_found": return String(localized: "That couldn't be found.")
        case "self": return String(localized: "You can't message yourself.")
        case "no_keys": return name.isEmpty ? String(localized: "They have no device set up for encrypted messages right now. They need to open Messages on the website or an updated app, or you can turn encryption off.")
            : String(localized: "\(name) has no device set up for encrypted messages right now. They need to open Messages on the website or an updated app, or you can turn encryption off.")
        case "no_photo_keys": return String(localized: "Photos are always encrypted, and \(who) has no device set up for that yet. They need to open Messages on the website or an updated app.")
        case "photos_off": return String(localized: "Photos can't be sent right now.")
        case "too_large": return String(localized: "That picture is too big to send.")
        case "photo_limit": return String(localized: "You've sent a lot of photos today. Try again tomorrow.")
        case "photos_full": return String(localized: "There's no room for more of your photos. Deleting some you've sent makes room after 30 days.")
        case "photo_gone": return String(localized: "That photo couldn't be sent. Try again.")
        case "photo_lost": return String(localized: "That photo isn't on this device any more.")
        case "not_editable": return String(localized: "Messages with a photo can't be changed, only deleted.")
        case "keys_changed": return String(localized: "Their devices changed. Try again.")
        case "too_late": return String(localized: "Messages can only be edited for a minute after they're sent.")
        case "deleted": return String(localized: "That message was deleted.")
        case "encryption_required": return String(localized: "This conversation is end-to-end encrypted now. Try again.")
        case "encryption_off": return String(localized: "Not sent: encryption was turned off.")
        case "devices_changed": return String(localized: "Not sent: a device was added since you verified \(who).")
        case "wrong_code": return String(localized: "That isn't the code on the device that asked. Don't send your copy unless it matches.")
        case "wrong_pin": return String(localized: "That's not your Backup PIN.")
        case "locked": return String(localized: "That was the last try, so your message backup was deleted.")
        case "recovery_unavailable": return String(localized: "Message Backup isn't available right now.")
        case "nothing": return String(localized: "This device can already read everything here.")
        case "declined": return String(localized: "They said no to sending their copy. You can ask again tomorrow.")
        case "answered": return String(localized: "That was already answered.")
        case "wrong_key": return String(localized: "That passkey doesn't match. Try another, or use your Backup PIN.")
        case "not_passkey": return String(localized: "That passkey isn't on your account. Add it in Settings under Passkeys first.")
        case "last_copy": return String(localized: "This is the only way left to restore your messages. Turn on your Backup PIN first, or turn off Message Backup.")
        case "no_other_copy": return String(localized: "Add a passkey first, so something still restores your messages.")
        case "not_synced": return String(localized: "That passkey is saved only on this device, so it couldn't restore your messages on a new one.")
        case "invalid": return String(localized: "That message couldn't be sent. Try again.")
        case "left", "removed", "alone", "not_owner": return groupText(reason)
        default: return String(localized: "You can't message \(who).")
        }
    }
}

/// dmReportReasons().
enum ReportReason: String, CaseIterable, Identifiable {
    case spam
    case harassment
    case inappropriate
    case harmful
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spam: String(localized: "Spam")
        case .harassment: String(localized: "Harassment or Bullying")
        case .inappropriate: String(localized: "Inappropriate Content")
        case .harmful: String(localized: "Harmful or Abusive Content")
        case .other: String(localized: "Something Else")
        }
    }
}

enum MessageLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func urls(in text: String) -> [URL] {
        var seen = Set<URL>()
        return matches(in: text).map(\.url).filter { seen.insert($0).inserted }
    }

    static func attributed(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        for match in matches(in: text) {
            guard let range = Range(match.range, in: out) else { continue }
            out[range].link = match.url
            out[range].underlineStyle = .single
        }
        return out
    }

    /// As the website and desktop app link them: http://, https:// or www. (a bare example.com stays text), never one with a name before an @ (https://good.com@evil.com), which reads as another site.
    private static func matches(in text: String) -> [(url: URL, range: Range<String.Index>)] {
        guard let detector, !text.isEmpty else { return [] }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let url = match.url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  url.user == nil, url.password == nil,
                  let range = Range(match.range, in: text) else { return nil }
            let written = text[range].lowercased()
            guard written.hasPrefix("http://") || written.hasPrefix("https://") || written.hasPrefix("www.") else { return nil }
            return (url, range)
        }
    }
}
