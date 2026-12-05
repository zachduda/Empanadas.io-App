import Foundation

// Direct messages between friends, from /v2/app/messages.php (the site's
// v2/_messages.php and docs/MESSAGES.md). Lenient, as the other answers are: a
// field the site adds or drops later must not cost the player the screen, and
// one bad row must not take the list with it.

/// The other player in a conversation (dmPerson()). Presence only for a friend.
struct MessagePerson: Decodable, Equatable, Hashable {
    /// Their profile id.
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
    var isOnline: Bool { state == "online" }
}

/// Each player's reaction to a message, as the site's dmReactions() allows.
struct MessageReactions: Decodable, Equatable, Hashable {
    var mine: String?
    var theirs: String?

    /// What a message can be reacted with, until the site says otherwise.
    static let all = ["\u{1F44D}", "\u{2764}\u{FE0F}", "\u{1F602}", "\u{1F62E}", "\u{1F622}", "\u{1F525}"]

    enum CodingKeys: String, CodingKey { case mine, theirs }

    init(mine: String? = nil, theirs: String? = nil) {
        self.mine = mine
        self.theirs = theirs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mine = (try? c.decodeIfPresent(String.self, forKey: .mine)) ?? nil
        theirs = (try? c.decodeIfPresent(String.self, forKey: .theirs)) ?? nil
    }

    var isEmpty: Bool { mine == nil && theirs == nil }
}

/// One message (dmMessage()). `read`: the one it was sent to has read it.
/// An encrypted one comes with its envelope in `cipher`, which AccountAPI
/// opens into `text` (or marks `sealed` when this device can't).
struct DirectMessage: Decodable, Equatable, Identifiable, Hashable {
    var id = 0
    var fromMe = false
    var text = ""
    var sent: Date?
    var read = false
    var cipher: String?
    var edited: Date?
    var deleted = false
    /// Until when the sender can edit it; nil for someone else's.
    var editableUntil: Date?
    /// Encrypted, and not for this device (sent before it had a key).
    var sealed = false
    /// Not a message but a note in the conversation: "e2ee_on" or "e2ee_off",
    /// one of them turned encryption on or off.
    var kind: String?
    /// The message this one answers.
    var replyTo: Int?
    var reactions = MessageReactions()
    /// The sending device's id for it, which its envelope is bound to (and an
    /// edit of it too).
    var nonce: String?
    /// Opened, but sealed on a device that isn't one of the sender's that this
    /// device has seen listed (AccountAPI.thread): the site could have made it.
    var untraced = false
    /// Sent as plain text and sealed later, once encryption was turned on, by a
    /// device of either player (the site checked it holds the words it had).
    var resealed = false

    var encrypted: Bool { cipher != nil }

    enum CodingKeys: String, CodingKey {
        case id, text, sent, read, cipher, edited, deleted, kind, reactions, nonce, resealed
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
        replyTo = (try? c.decodeIfPresent(Int.self, forKey: .replyTo)) ?? nil
        reactions = c.lenient(.reactions, MessageReactions())
        nonce = (try? c.decodeIfPresent(String.self, forKey: .nonce)) ?? nil
        resealed = c.lenient(.resealed, false)
    }

    private static func date(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Date? {
        guard let seconds = (try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// What the bubble says.
    var shownText: String {
        if deleted { return "Message deleted" }
        if sealed { return "\u{1F512} Can't be read on this device" }
        return text
    }

    /// Still the sender's to edit, by the site's clock (`serverNow`).
    func canEdit(serverNow: Date) -> Bool {
        guard kind == nil, fromMe, id > 0, !deleted, !sealed, let editableUntil else { return false }
        return serverNow < editableUntil
    }
}

/// Whether a conversation is end-to-end encrypted: off until either player
/// turns it on, then on for both. `by`: "me" or "them", whoever last changed it.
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

/// The viewer muted a conversation (POST action=mute): its messages don't notify until `until`
/// (nil: until it is turned off). Only theirs: the other player isn't told. Nil where a
/// conversation isn't muted.
/// What the player shares while messaging (the site's dm_settings): Seen
/// (read receipts) and the typing dots, both ways: turned off, nobody sees
/// that from them, and they don't see it from others.
struct MessageSettings: Decodable, Equatable, Sendable {
    var readReceipts = true
    var typing = true

    enum CodingKeys: String, CodingKey {
        case typing
        case readReceipts = "read_receipts"
    }

    /// The viewer's, as the inbox last said: a conversation doesn't tell them
    /// typing when they don't share it.
    @MainActor static var known = MessageSettings()

    init(readReceipts: Bool = true, typing: Bool = true) {
        self.readReceipts = readReceipts
        self.typing = typing
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        readReceipts = c.lenient(.readReceipts, true)
        typing = c.lenient(.typing, true)
    }
}

/// action=settings's answer.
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

    /// Still muted: one for a time runs out.
    func holds(at now: Date = Date()) -> Bool {
        until.map { $0 > now } ?? true
    }

    /// As the screens say it: until when, or just muted.
    var text: String {
        guard let until else { return "Muted" }
        let time = Calendar.current.isDateInToday(until)
            ? until.formatted(date: .omitted, time: .shortened)
            : until.formatted(date: .abbreviated, time: .shortened)
        return "Muted until " + time
    }
}

/// How long a conversation can be muted for, as the site takes it (for=).
enum MuteLength: CaseIterable, Identifiable {
    case hour, eightHours, week, forever

    var id: Self { self }

    var title: String {
        switch self {
        case .hour: "For 1 Hour"
        case .eightHours: "For 8 Hours"
        case .week: "For 1 Week"
        case .forever: "Until I Turn It Back On"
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

/// POST action=mute: the conversation's mute now.
struct MuteChange: Decodable {
    var muted: ConversationMute?

    enum CodingKeys: String, CodingKey { case muted }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        muted = (try? c.decodeIfPresent(ConversationMute.self, forKey: .muted)) ?? nil
    }
}

/// POST action=e2ee: the conversation's encryption now.
struct EncryptionChange: Decodable {
    var e2ee: ConversationEncryption
}

/// Every device a message is sealed for: both players' (GET ?with=).
struct MessageKeys: Decodable, Equatable {
    struct Device: Decodable, Equatable, Hashable {
        var device: String
        var key: String
        /// The account's Message Recovery key, listed beside its devices.
        var recovery: Bool? = nil
    }

    var mine: [Device] = []
    var theirs: [Device] = []

    var all: [Device] { mine + theirs }

    enum CodingKeys: String, CodingKey { case mine, theirs }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mine = c.lenient(.mine, [Lenient<Device>]()).compactMap(\.value)
        theirs = c.lenient(.theirs, [Lenient<Device>]()).compactMap(\.value)
    }
}

/// One row of the inbox (dmConversation()).
struct Conversation: Decodable, Equatable, Identifiable {
    struct Last: Decodable, Equatable {
        var id = 0
        var fromMe = false
        var preview = ""
        var sent: Date?
        var read = false
        /// The last message's envelope, for AccountAPI to open into `preview`.
        var cipher: String?
        /// What the envelope is bound to, with who sent it.
        var nonce: String?
        var deleted = false

        enum CodingKeys: String, CodingKey {
            case id, preview, sent, read, cipher, deleted, nonce
            case fromMe = "from_me"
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
            if deleted { preview = "Message deleted" }
        }
    }

    var with: MessagePerson
    var last = Last()
    var unread = 0
    var canMessage = false
    /// Why not, in the site's words: not_friends, blocked, unavailable.
    var reason: String?
    /// The viewer muted it: no notifications, though it still counts as unread.
    var muted: ConversationMute?

    var id: String { with.playerID.isEmpty ? with.username : with.playerID }

    /// Muted, and the mute hasn't run out.
    var isMuted: Bool { muted?.holds() == true }

    enum CodingKeys: String, CodingKey {
        case with, last, unread, reason, muted
        case canMessage = "can_message"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        with = try c.decode(MessagePerson.self, forKey: .with)
        last = c.lenient(.last, Last())
        unread = max(0, c.lenient(.unread, 0))
        canMessage = c.lenient(.canMessage, false)
        reason = try? c.decodeIfPresent(String.self, forKey: .reason)
        muted = (try? c.decodeIfPresent(ConversationMute.self, forKey: .muted)) ?? nil
    }
}

/// GET /v2/app/messages.php: the inbox.
struct Inbox: Decodable, Equatable {
    var conversations: [Conversation] = []
    var unread = 0
    /// Players the viewer blocked, to unblock.
    var blocked: [MessagePerson] = []
    var maxLength = MessageText.maxLength
    /// The session's token. Blank in a copy kept on disk.
    var csrf = ""
    /// The account's uuid, as envelopes name players.
    var me: String?
    /// With device=: whether the site has this device's key.
    var deviceKnown: Bool?
    /// More conversations after these, from `next` (?before=).
    var hasMore = false
    var next: Int?
    /// What the viewer shares while messaging; nil from a site from before.
    var settings: MessageSettings?

    enum CodingKeys: String, CodingKey {
        case conversations, unread, blocked, csrf, me, next, settings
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
    }

    /// One row per player: the site can list a conversation twice, and
    /// SwiftUI shows rows with the same id twice too. The first (newest) wins.
    static func unique(_ list: [Conversation]) -> [Conversation] {
        var seen: [String: Int] = [:]
        var out: [Conversation] = []
        for conversation in list {
            let key = PlayerID.raw(conversation.with.playerID) ?? conversation.id.lowercased()
            if let at = seen[key] {
                out[at].unread = max(out[at].unread, conversation.unread)
            } else {
                seen[key] = out.count
                out.append(conversation)
            }
        }
        return out
    }
}

/// Devices a conversation's messages are sealed for that this device hadn't
/// seen before (AccountAPI's book of them): said in the conversation, since
/// the site is the one handing out the keys.
/// A search's answer (?search=): what the site can read holding every word,
/// newest first, a page at a time. `encrypted`: who the conversations it can't
/// search are with, for this device to search (MessageSearchIndex).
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
    /// A Message Recovery key appeared (one this device set up isn't said).
    var theirsRecovery = false
    var mineRecovery = false
}

/// GET /v2/app/messages.php?with=<id>: one conversation, oldest first.
struct MessageThread: Decodable, Equatable {
    var with: MessagePerson
    var canMessage = false
    var reason: String?
    /// The viewer blocked them.
    var blocked = false
    var messages: [DirectMessage] = []
    /// Older messages remain (?before=).
    var hasMore = false
    /// Newer messages remain that this answer doesn't hold: below a page
    /// opened around a message, or a poll that reached its most.
    var hasNewer = false
    /// The newest of the viewer's messages the other player has read.
    var seenUpTo = 0
    var maxLength = MessageText.maxLength
    var csrf = ""
    /// Both players' devices, to seal the next message for.
    var keys = MessageKeys()
    var e2ee = ConversationEncryption()
    /// The site's clock when it answered: the next poll's `since`, and when
    /// an edit is still allowed.
    var now: Date?
    /// With `since`: messages edited or deleted since then.
    var changed: [DirectMessage] = []
    /// When the other player read the newest of the viewer's they have read.
    var seenAt: Date?
    /// The other player is typing to the viewer now.
    var typing = false
    /// What a message can be reacted with.
    var reactions = MessageReactions.all
    /// The account's uuid, as envelopes name players.
    var me: String?
    /// With device=: whether the site has this device's key.
    var deviceKnown: Bool?
    /// Devices of either player this device hadn't seen (AccountAPI), while
    /// the conversation is encrypted.
    var newDevices: NewDevices?
    /// Encrypted: earlier messages the site still has in plain text, for a
    /// device to seal (AccountAPI.sealHistory). Not on a poll.
    var plainLeft: Int?
    /// The viewer muted it (nil: not muted).
    var muted: ConversationMute?

    enum CodingKeys: String, CodingKey {
        case with, reason, blocked, messages, csrf, keys, now, changed, e2ee, typing, reactions, me, muted
        case plainLeft = "plain_left"
        case canMessage = "can_message"
        case hasMore = "has_more"
        case hasNewer = "has_newer"
        case seenUpTo = "seen_up_to"
        case maxLength = "max_length"
        case seenAt = "seen_at"
        case deviceKnown = "device_known"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        with = try c.decode(MessagePerson.self, forKey: .with)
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
        me = (try? c.decodeIfPresent(String.self, forKey: .me)) ?? nil
        deviceKnown = (try? c.decodeIfPresent(Bool.self, forKey: .deviceKnown)) ?? nil
        plainLeft = (try? c.decodeIfPresent(Int.self, forKey: .plainLeft)) ?? nil
        muted = (try? c.decodeIfPresent(ConversationMute.self, forKey: .muted)) ?? nil
    }
}

/// GET ?with=&plain=1: the oldest messages still in plain text once a
/// conversation is encrypted, and how many are left.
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

/// POST action=seal_history: which were taken, why the rest weren't (by id),
/// and how many are still plain text.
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

/// One step of sealing a conversation's earlier messages: how many are left,
/// where the next step starts, and whether that's all for now.
struct HistorySealing: Equatable {
    var plainLeft: Int
    var after: Int
    var done: Bool
}

/// POST action=edit or delete: the message as it is now.
struct ChangedMessage: Decodable {
    var message: DirectMessage
}

/// POST action=send: the message as the site stored it.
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

/// What the site may say a message can't be sent for, and what the screens
/// say instead.
struct MessageRefusal: LocalizedError, Equatable {
    /// The site's reason: not_friends, blocked, unavailable, unverified,
    /// rate_limited, too_long, empty, not_found, self, no_keys, keys_changed,
    /// too_late, deleted, encryption_required, invalid.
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
    /// The HTTP status it came with, when it came from the site.
    var status: Int?

    static let reasons: Set<String> = [
        "not_friends", "blocked", "unavailable", "unverified", "rate_limited", "too_long", "empty", "not_found", "self",
        "no_keys", "keys_changed", "too_late", "deleted", "encryption_required", "invalid",
        "wrong_pin", "locked", "recovery_unavailable",
    ]

    /// The other player can't be sent anything from here on (the box goes).
    /// Only the site saying no (403): "unavailable" with a 5xx, from a site
    /// from before server_error, is its own trouble and a retry away.
    var closesConversation: Bool {
        ["not_friends", "blocked", "unavailable", "unverified"].contains(reason) && (status ?? 403) == 403
    }

    /// The site won't take this message as it is, so it isn't sent again by itself next time: the
    /// box went, or the words themselves were refused.
    var isFinal: Bool {
        closesConversation || ["too_long", "empty", "invalid", "self", "not_found"].contains(reason)
    }

    static func == (a: MessageRefusal, b: MessageRefusal) -> Bool {
        a.reason == b.reason && a.name == b.name && a.maxLength == b.maxLength
    }

    var errorDescription: String? {
        Self.text(reason, name: name, maxLength: maxLength)
    }

    /// The words for a reason, about `name` ("them" without one).
    static func text(_ reason: String?, name: String = "", maxLength: Int = MessageText.maxLength) -> String {
        let who = name.isEmpty ? "them" : name
        switch reason {
        case "not_friends": return "You can only message friends. Add \(who) as a friend to message them."
        case "blocked": return "You blocked \(who). Unblock them to send a message."
        case "unavailable": return "You can't message \(who) right now."
        case "unverified": return "Verify your email address to send messages."
        case "rate_limited": return "You're sending messages too quickly. Wait a minute and try again."
        case "too_long": return "That message is too long. Keep it under \(maxLength.formatted()) characters."
        case "empty": return "Type a message first."
        case "not_found": return "That couldn't be found."
        case "self": return "You can't message yourself."
        case "no_keys": return (name.isEmpty ? "They have" : name + " has") + " no device set up for encrypted messages right now. They need to open Messages on the website or an updated app, or you can turn encryption off."
        case "keys_changed": return "Their devices changed. Try again."
        case "too_late": return "Messages can only be edited for a minute after they're sent."
        case "deleted": return "That message was deleted."
        case "encryption_required": return "This conversation is end-to-end encrypted now. Try again."
        case "wrong_pin": return "That's not your Recovery PIN."
        case "locked": return "That was the last try, so your message backup was deleted."
        case "recovery_unavailable": return "Message Recovery isn't available right now."
        case "invalid": return "That message couldn't be sent. Try again."
        default: return "You can't message \(who)."
        }
    }
}

/// What a report can say is wrong with a message (dmReportReasons()).
enum ReportReason: String, CaseIterable, Identifiable {
    case spam
    case harassment
    case inappropriate
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spam: "Spam"
        case .harassment: "Harassment or Bullying"
        case .inappropriate: "Inappropriate Content"
        case .other: "Something Else"
        }
    }
}

/// A message as the site will keep it, and the device's id for one.
enum MessageText {
    /// One to three emoji and nothing else: shown large, without a bubble, as
    /// other messaging apps do. Spaces between them are fine; digits and
    /// symbols that only can be emoji ("1", "#", "©") are not.
    static func isEmojiOnly(_ text: String) -> Bool {
        let marks = text.filter { !$0.isWhitespace }
        guard (1...3).contains(marks.count) else { return false }
        return marks.allSatisfy { character in
            let scalars = character.unicodeScalars
            guard let first = scalars.first else { return false }
            if first.properties.isEmojiPresentation { return true }
            // Text-default emoji made emoji by what follows: VS16, a skin tone, a keycap, a ZWJ sequence.
            return first.properties.isEmoji && scalars.count > 1
                && scalars.dropFirst().contains { $0.value == 0xFE0F || $0.value == 0x20E3 || $0.value == 0x200D || $0.properties.isEmojiModifier }
        }
    }

    /// The most a message holds (DM_MAX_LENGTH); the site says so with each
    /// answer too.
    static let maxLength = 1000

    /// Tidied as the site tidies it (dmBody()), for counting and sending:
    /// Unix line ends, a tab as a space, no spaces at the end of a line, at
    /// most one blank line in a row, nothing around it. The site has the last
    /// word on the rest.
    static func cleaned(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
        // At most four combining marks on a character, as dmBody() keeps them.
        out = out.replacingOccurrences(of: "(\\p{M}{4})\\p{M}+", with: "$1", options: .regularExpression)
        out = withoutControls(out)
        out = out.replacingOccurrences(of: "[ \u{00A0}]+\n", with: "\n", options: .regularExpression)
        out = out.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// No control characters but the line break, none of the ones that
    /// reorder the text around them (they can make a message read as
    /// something else), and none of the invisible breaks that hide inside
    /// words from search (zero-width space, word joiner, Mongolian vowel
    /// separator), as dmBody() leaves it.
    static func withoutControls(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let drop = v == 0xFEFF || (v <= 0x1F && v != 0x0A) || (0x7F...0x9F).contains(v)
                || (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v)
                || v == 0x200B || v == 0x2060 || v == 0x180E
            if !drop { scalars.append(scalar) }
        }
        return String(scalars)
    }

    /// Whether a message shows anything (dmVisible()): not only spaces,
    /// marks, format characters or the letters that draw nothing (Hangul
    /// fillers, the blank Braille pattern), which make an empty bubble.
    static func isVisible(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .spaceSeparator, .lineSeparator, .paragraphSeparator, .control, .format,
                 .nonspacingMark, .spacingMark, .enclosingMark:
                return false
            default:
                return ![0x3164, 0x115F, 0x1160, 0xFFA0, 0x2800].contains(scalar.value)
            }
        }
    }

    /// An encrypted message as it is shown: the site can't tidy what it
    /// can't read, so the reader does, and cuts it at the longest the site
    /// would have taken.
    static func shown(_ text: String) -> String {
        let out = cleaned(text)
        guard !out.isEmpty else { return "\u{2026}" }
        let scalars = Array(out.unicodeScalars)
        guard scalars.count > maxLength else { return out }
        var cut = String.UnicodeScalarView()
        cut.append(contentsOf: scalars.prefix(maxLength - 1))
        return String(String(cut).reversed().drop(while: \.isWhitespace).reversed()) + "\u{2026}"
    }

    /// How long the site counts a message as: characters, which for the site
    /// are Unicode scalars (mb_strlen), not the grapheme clusters
    /// String.count gives (one emoji with a skin tone is two of them).
    static func length(_ text: String) -> Int {
        cleaned(text).unicodeScalars.count
    }

    /// Something to send: there is something to see once tidied.
    static func canSend(_ text: String) -> Bool {
        isVisible(cleaned(text))
    }

    /// The first `scalars` code points of `text`, as the site cuts it (never
    /// half of one).
    static func prefix(_ text: String, scalars: Int) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: text.unicodeScalars.prefix(max(0, scalars)))
        return String(view)
    }

    /// The device's id for one message, kept across its retries so the site
    /// stores it once: 32 hex digits.
    static func nonce() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func isNonce(_ value: String) -> Bool {
        (8...32).contains(value.count) && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

/// Web addresses in a message: drawn as links, and offered in its menu.
enum MessageLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// The http and https addresses in the words, in order.
    static func urls(in text: String) -> [URL] {
        matches(in: text).map(\.url)
    }

    /// The words with each address a link, underlined.
    static func attributed(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        for match in matches(in: text) {
            guard let range = Range(match.range, in: out) else { continue }
            out[range].link = match.url
            out[range].underlineStyle = .single
        }
        return out
    }

    /// As the website and the desktop app link them: written with http://,
    /// https:// or www. (a bare name like example.com stays text), and never
    /// one with a name before an @ (https://good.com@evil.com), which reads
    /// as another site.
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
