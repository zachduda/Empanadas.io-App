import Foundation

// Direct messages between friends, from /v2/app/messages.php (the site's v2/_messages.php and docs/MESSAGES.md). Lenient: a field the site adds or drops later must not cost the screen, and one bad row must not take the list with it.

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
    var isOnline: Bool { state == "online" }
}

struct MessageReactions: Decodable, Equatable, Hashable {
    var mine: String?
    var theirs: String?

    /// Until the site says otherwise.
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
    /// A note in the conversation, not a message: "e2ee_on" or "e2ee_off".
    var kind: String?
    /// An "e2ee_on" note for encryption turned on by default, by neither player.
    var auto = false
    var replyTo: Int?
    var reactions = MessageReactions()
    /// The sending device's id for it, which its envelope (and any edit) is bound to.
    var nonce: String?
    /// Opened, but sealed on a device that isn't one of the sender's that this device has seen listed (AccountAPI.thread): the site could have made it.
    var untraced = false
    /// Sent as plain text and sealed later, once encryption was on (the site checked it holds the words it had).
    var resealed = false
    /// Its envelope says so too (r: 1): sealed by its sender. Without, a reseal from an older client, by a device of either player.
    var late = false

    /// Shown as sent before encryption: the words were the site's to see.
    var beforeEncryption: Bool { (resealed || late) && !deleted && !sealed }

    var encrypted: Bool { cipher != nil }

    enum CodingKeys: String, CodingKey {
        case id, text, sent, read, cipher, edited, deleted, kind, auto, reactions, nonce, resealed, late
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
    }

    private static func date(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Date? {
        guard let seconds = (try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    var shownText: String {
        if deleted { return "Message deleted" }
        if sealed { return "\u{1F512} Can't be read on this device" }
        return text
    }

    /// By the site's clock (`serverNow`).
    func canEdit(serverNow: Date) -> Bool {
        guard kind == nil, fromMe, id > 0, !deleted, !sealed, let editableUntil else { return false }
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

    enum CodingKeys: String, CodingKey {
        case typing, encrypt
        case readReceipts = "read_receipts"
    }

    /// The viewer's, as the inbox last said: a conversation doesn't tell them about typing when they don't share it.
    @MainActor static var known = MessageSettings()

    init(readReceipts: Bool = true, typing: Bool = true, encrypt: Bool? = true) {
        self.readReceipts = readReceipts
        self.typing = typing
        self.encrypt = encrypt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        readReceipts = c.lenient(.readReceipts, true)
        typing = c.lenient(.typing, true)
        encrypt = (try? c.decodeIfPresent(Bool.self, forKey: .encrypt)) ?? nil
    }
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
        guard let until else { return "Muted" }
        let time = Calendar.current.isDateInToday(until)
            ? until.formatted(date: .omitted, time: .shortened)
            : until.formatted(date: .abbreviated, time: .shortened)
        return "Muted until " + time
    }
}

/// As the site takes it (for=).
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

/// Both players' (GET ?with=).
struct MessageKeys: Decodable, Equatable {
    struct Device: Decodable, Equatable, Hashable {
        var device: String
        var key: String
        /// Listed beside its devices.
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
    /// The site's words: not_friends, blocked, unavailable.
    var reason: String?
    /// No notifications, though it still counts as unread.
    var muted: ConversationMute?

    var id: String { with.playerID.isEmpty ? with.username : with.playerID }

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

    enum CodingKeys: String, CodingKey {
        case conversations, unread, blocked, csrf, me, next, settings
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
    }

    /// The site can list a conversation twice, and SwiftUI shows rows with the same id twice. The first (newest) wins.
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
    var me: String?
    /// With device=.
    var deviceKnown: Bool?
    /// Devices of either player this device hadn't seen (AccountAPI), while encrypted; said in the conversation since the site hands out the keys.
    var newDevices: NewDevices?
    /// Encrypted: earlier messages the site still has in plain text, for a device to seal (AccountAPI.sealHistory). Not on a poll.
    var plainLeft: Int?
    var muted: ConversationMute?
    /// Nil from a site from before, or a poll.
    var restore: MessageRestore?

    enum CodingKeys: String, CodingKey {
        case with, reason, blocked, messages, csrf, keys, now, changed, e2ee, typing, reactions, me, muted, restore
        case plainLeft = "plain_left"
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
        me = (try? c.decodeIfPresent(String.self, forKey: .me)) ?? nil
        deviceKnown = (try? c.decodeIfPresent(Bool.self, forKey: .deviceKnown)) ?? nil
        plainLeft = (try? c.decodeIfPresent(Int.self, forKey: .plainLeft)) ?? nil
        muted = (try? c.decodeIfPresent(ConversationMute.self, forKey: .muted)) ?? nil
        restore = c.contains(.restore) ? c.lenient(.restore, MessageRestore()) : nil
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
    /// The site's reason: not_friends, blocked, unavailable, unverified, rate_limited, too_long, empty, not_found, self, no_keys, keys_changed, too_late, deleted, encryption_required, invalid.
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
    /// With locked: a passkey or iCloud Keychain still opens the backup, so only the PIN stopped working.
    var kept = false

    static let reasons: Set<String> = [
        "not_friends", "blocked", "unavailable", "unverified", "rate_limited", "too_long", "empty", "not_found", "self",
        "no_keys", "keys_changed", "too_late", "deleted", "encryption_required", "invalid",
        "wrong_pin", "locked", "recovery_unavailable", "nothing", "declined", "answered", "encryption_off", "wrong_code", "wrong_key", "not_passkey",
    ]

    /// The box goes. Only the site saying no (403): "unavailable" with a 5xx (a site from before server_error) is its own trouble and a retry away.
    var closesConversation: Bool {
        ["not_friends", "blocked", "unavailable", "unverified"].contains(reason) && (status ?? 403) == 403
    }

    /// The site won't take this message as it is, so it isn't resent by itself: the box went, or the words were refused.
    var isFinal: Bool {
        closesConversation || ["too_long", "empty", "invalid", "self", "not_found"].contains(reason)
    }

    static func == (a: MessageRefusal, b: MessageRefusal) -> Bool {
        a.reason == b.reason && a.name == b.name && a.maxLength == b.maxLength
    }

    var errorDescription: String? {
        if reason == "locked" && kept { return "Too many wrong PINs, so your PIN no longer opens the backup. A passkey or iCloud Keychain still does." }
        return Self.text(reason, name: name, maxLength: maxLength)
    }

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
        case "encryption_off": return "Not sent: encryption was turned off."
        case "wrong_code": return "That isn't the code on the device that asked. Don't send your copy unless it matches."
        case "wrong_pin": return "That's not your Backup PIN."
        case "locked": return "That was the last try, so your message backup was deleted."
        case "recovery_unavailable": return "Message Backup isn't available right now."
        case "nothing": return "This device can already read everything here."
        case "declined": return "They said no to sending their copy. You can ask again tomorrow."
        case "answered": return "That was already answered."
        case "wrong_key": return "That passkey doesn't match. Try another, or use your Backup PIN."
        case "not_passkey": return "That passkey isn't on your account. Add it in Settings under Passkeys first."
        case "invalid": return "That message couldn't be sent. Try again."
        default: return "You can't message \(who)."
        }
    }
}

/// dmReportReasons().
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

enum MessageText {
    /// One to three emoji and nothing else: shown large, without a bubble. Spaces between are fine; digits and symbols that only can be emoji ("1", "#", "©") are not.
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

    /// DM_MAX_LENGTH; the site says so with each answer too.
    static let maxLength = 1000

    /// As the site tidies it (dmBody()): Unix line ends, tab as a space, no trailing spaces, at most one blank line in a row, nothing around it. The site has the last word on the rest.
    static func cleaned(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
        out = withoutControls(out)
        // At most four combining marks on a character, as dmBody() keeps them.
        out = out.replacingOccurrences(of: "(\\p{M}{4})\\p{M}+", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: "[ \u{00A0}]+\n", with: "\n", options: .regularExpression)
        out = out.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// No control characters but the line break, none that reorder text around them (a message could read as something else), none of the invisible breaks that hide inside words from search (zero-width space, word joiner, Mongolian vowel separator), as dmBody() leaves it.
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

    /// dmVisible(): not only spaces, marks, format characters or letters that draw nothing (Hangul fillers, blank Braille), which make an empty bubble.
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

    /// The site can't tidy what it can't read, so the reader does, and cuts it at the longest the site would take.
    static func shown(_ text: String) -> String {
        let out = cleaned(text)
        guard !out.isEmpty else { return "\u{2026}" }
        let scalars = Array(out.unicodeScalars)
        guard scalars.count > maxLength else { return out }
        var cut = String.UnicodeScalarView()
        cut.append(contentsOf: scalars.prefix(maxLength - 1))
        return String(String(cut).reversed().drop(while: \.isWhitespace).reversed()) + "\u{2026}"
    }

    /// The site counts Unicode scalars (mb_strlen), not the grapheme clusters String.count gives (an emoji with a skin tone is two).
    static func length(_ text: String) -> Int {
        cleaned(text).unicodeScalars.count
    }

    static func canSend(_ text: String) -> Bool {
        isVisible(cleaned(text))
    }

    /// As the site cuts it, never half of one.
    static func prefix(_ text: String, scalars: Int) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: text.unicodeScalars.prefix(max(0, scalars)))
        return String(view)
    }

    /// Kept across retries so the site stores it once: 32 hex digits.
    static func nonce() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func isNonce(_ value: String) -> Bool {
        (8...32).contains(value.count) && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

enum MessageLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func urls(in text: String) -> [URL] {
        matches(in: text).map(\.url)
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
