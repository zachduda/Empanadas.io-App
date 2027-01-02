import Foundation

/// A group, where a pair's other player would be: its id goes wherever a player's does (docs/MESSAGES.md on the site). Who is in it, and who wrote what, is by raw uuid.
struct MessageGroup: Decodable, Equatable {
    enum State: String, Codable { case member, left, removed }

    struct Member: Decodable, Equatable, Hashable, Identifiable {
        var person: MessagePerson
        var isMe = false
        var isOwner = false
        var isBlocked = false
        /// Has a device messages can be sealed for.
        var hasKeys = false

        var id: String { person.raw }

        enum CodingKeys: String, CodingKey {
            case me, owner, blocked
            case hasKeys = "has_keys"
        }

        init(person: MessagePerson, isMe: Bool = false, isOwner: Bool = false, isBlocked: Bool = false, hasKeys: Bool = true) {
            self.person = person
            self.isMe = isMe
            self.isOwner = isOwner
            self.isBlocked = isBlocked
            self.hasKeys = hasKeys
        }

        init(from decoder: Decoder) throws {
            person = try MessagePerson(from: decoder)
            let c = try decoder.container(keyedBy: CodingKeys.self)
            isMe = c.lenient(.me, false)
            isOwner = c.lenient(.owner, false)
            isBlocked = c.lenient(.blocked, false)
            hasKeys = c.lenient(.hasKeys, false)
        }
    }

    /// What the site allows, as the inbox last said. Nil until then, and from a site without groups.
    struct Limits: Codable, Equatable, Sendable {
        var max = 20
        var nameLength = 40

        enum CodingKeys: String, CodingKey {
            case max
            case nameLength = "name_length"
        }

        @MainActor static var known: Limits?
    }

    /// Besides the one who makes it.
    static let fewest = 2

    var id = ""
    /// As given: blank when it's called after who is in it.
    var name = ""
    var state = State.member
    var owner: String?
    var count = 0
    var max = 20
    /// Of `members` and `keys`: the site leaves both out while this is still right.
    var tag: String?
    /// The inbox names up to three, without the viewer.
    var members: [Member] = []
    var keys: [String: [MessageKeys.Device]] = [:]
    /// Everyone named so far, who has left too.
    var people: [String: MessagePerson] = [:]
    /// Every device each has been seen with.
    var devices: [String: Set<String>] = [:]
    /// Came with `members` and `keys`.
    var isWhole = false

    private struct Former: Decodable {
        var person: MessagePerson
        var devices: [String]

        enum CodingKeys: String, CodingKey { case devices }

        init(from decoder: Decoder) throws {
            person = try MessagePerson(from: decoder)
            devices = try decoder.container(keyedBy: CodingKeys.self).lenient(.devices, [])
        }
    }

    enum CodingKeys: String, CodingKey { case id, name, state, owner, count, max, tag, members, keys, people }

    init(id: String, name: String = "", members: [Member] = []) {
        self.id = id
        self.name = name
        self.members = members
        count = members.count
        owner = members.first(where: \.isOwner)?.id
        isWhole = true
        for member in members { people[member.id] = member.person }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(.id, "")
        name = c.lenient(.name, "")
        state = c.lenient(.state, .member)
        owner = ((try? c.decodeIfPresent(String.self, forKey: .owner)) ?? nil).flatMap(PlayerID.raw)
        count = c.lenient(.count, 0)
        max = c.lenient(.max, 20)
        tag = (try? c.decodeIfPresent(String.self, forKey: .tag)) ?? nil
        members = c.lenient(.members, [Lenient<Member>]()).compactMap(\.value)
        for (who, list) in c.lenient(.keys, [String: [Lenient<MessageKeys.Device>]]()) {
            keys[PlayerID.raw(who) ?? who] = list.compactMap(\.value)
        }
        isWhole = tag != nil && c.contains(.members)
        for former in c.lenient(.people, [Lenient<Former>]()).compactMap(\.value) {
            people[former.person.raw] = former.person
            devices[former.person.raw] = Set(former.devices)
        }
        for member in members { people[member.id] = member.person }
        for (who, list) in keys { devices[who, default: []].formUnion(list.map(\.device)) }
    }

    /// With what was known before: who was in it, and the members and keys the site left out.
    func following(_ before: MessageGroup?) -> MessageGroup {
        guard let before else { return self }
        var out = self
        if !isWhole {
            // One asked for before a change, answered after it: the change stands.
            if before.tag != tag { out = before }
            out.members = before.members
            out.keys = before.keys
            out.isWhole = before.isWhole
        }
        out.people = before.people.merging(people) { $1 }
        out.devices = before.devices.merging(devices) { $0.union($1) }
        return out
    }

    /// As a pair's: everyone else's are `theirs`.
    func sealedFor(me: String?) -> MessageKeys {
        MessageKeys(mine: keys[me ?? ""] ?? [], theirs: keys.filter { $0.key != me }.sorted { $0.key < $1.key }.flatMap(\.value))
    }

    var isMember: Bool { state == .member }
    var others: [Member] { members.filter { !$0.isMe } }
    func runs(_ raw: String?) -> Bool { isMember && owner != nil && owner == raw }
    var isFull: Bool { count >= max }
    /// Can't read what is sent until they have a device set up.
    var withoutKeys: [String] { others.filter { !$0.hasKeys }.map(\.person.username) }

    /// The viewer first, then who runs it, then by name.
    var listed: [Member] {
        members.sorted {
            if $0.isMe != $1.isMe { return $0.isMe }
            if $0.isOwner != $1.isOwner { return $0.isOwner }
            return $0.person.username.localizedCaseInsensitiveCompare($1.person.username) == .orderedAscending
        }
    }

    func name(of raw: String?) -> String {
        raw.flatMap { people[$0]?.username } ?? String(localized: "Someone")
    }

    var countText: String { String(localized: "\(count) people") }

    /// "Ana", "Ana and Ben", "Ana, Ben, and 2 others".
    static func list(_ names: [String], most: Int = 3) -> String {
        guard names.count > most else { return names.formatted(.list(type: .and)) }
        let left = names.count - most + 1
        return (names.prefix(most - 1) + [String(localized: "\(left) others")]).formatted(.list(type: .and))
    }

    /// What was said or done in it, in words. `who`: whom it was about, the viewer as nil.
    static func note(_ kind: String, fromMe: Bool, actor: String, who: [String?], name: String?) -> String? {
        let others = list(who.compactMap { $0 })
        let me = who.contains(nil)
        switch kind {
        case "group_created":
            return fromMe ? String(localized: "You made this group.") : String(localized: "\(actor) made this group.")
        case "group_added":
            if me { return others.isEmpty ? String(localized: "\(actor) added you.") : String(localized: "\(actor) added you and \(others).") }
            return fromMe ? String(localized: "You added \(others).") : String(localized: "\(actor) added \(others).")
        case "group_removed":
            if me { return String(localized: "\(actor) removed you.") }
            return fromMe ? String(localized: "You removed \(others).") : String(localized: "\(actor) removed \(others).")
        case "group_left":
            return fromMe ? String(localized: "You left.") : String(localized: "\(actor) left.")
        case "group_renamed":
            guard let name, !name.isEmpty else {
                return fromMe ? String(localized: "You took off the group's name.") : String(localized: "\(actor) took off the group's name.")
            }
            return fromMe ? String(localized: "You named the group \u{201C}\(name)\u{201D}.") : String(localized: "\(actor) named the group \u{201C}\(name)\u{201D}.")
        case "group_owner":
            return fromMe ? String(localized: "You run this group now.") : String(localized: "\(actor) runs this group now.")
        default:
            return nil
        }
    }

    func note(_ message: DirectMessage, me: String?) -> String? {
        message.kind.flatMap {
            Self.note($0, fromMe: message.fromMe, actor: name(of: message.sender),
                      who: message.who.map { $0 == me ? nil : name(of: $0) }, name: message.name)
        }
    }

    static func symbol(_ kind: String?) -> String? {
        switch kind {
        case "group_created": "person.2.fill"
        case "group_added": "person.badge.plus"
        case "group_removed": "person.badge.minus"
        case "group_left": "rectangle.portrait.and.arrow.right"
        case "group_renamed": "pencil"
        case "group_owner": "crown.fill"
        default: nil
        }
    }

    static func cleaned(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

extension Conversation {
    /// Its newest message as a line of the inbox.
    @MainActor var shownLast: String {
        if last.fromMe, last.kind == nil { return String(localized: "You: \(last.preview)") }
        guard group != nil else { return last.preview }
        if last.blocked { return String(localized: "Message from someone you blocked") }
        let writer = last.senderName ?? String(localized: "Someone")
        guard let kind = last.kind else { return writer + ": " + last.preview }
        guard last.whoNames.count == last.who.count else { return last.preview }
        let me = MessageStore.owner
        let who: [String?] = zip(last.who, last.whoNames).map { $0 == me ? nil : $1 }
        return MessageGroup.note(kind, fromMe: last.fromMe, actor: writer, who: who, name: last.name) ?? last.preview
    }
}

/// The site's answer to making a group or changing one.
struct GroupChange: Decodable {
    var with: MessagePerson
    var group: MessageGroup
    var canMessage: Bool
    var reason: String?
    var unread: Int?

    enum CodingKeys: String, CodingKey {
        case with, group, reason, unread
        case canMessage = "can_message"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        with = try c.decode(MessagePerson.self, forKey: .with)
        group = try c.decode(MessageGroup.self, forKey: .group)
        canMessage = c.lenient(.canMessage, false)
        reason = (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? nil
        unread = (try? c.decodeIfPresent(Int.self, forKey: .unread)) ?? nil
    }
}

/// How far someone in a group has read, for those who share it.
struct GroupSeen: Decodable, Equatable {
    var who: String
    var upTo: Int
    var at: Date?

    enum CodingKeys: String, CodingKey {
        case id, at
        case upTo = "up_to"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        who = PlayerID.raw(id) ?? id
        upTo = c.lenient(.upTo, 0)
        at = ((try? c.decodeIfPresent(Double.self, forKey: .at)) ?? nil).map { Date(timeIntervalSince1970: $0) }
    }
}

extension MessageRefusal {
    /// Where a group's refusal needs other words than a pair's. `who`: those it was about, by name. `change`: to the group, not a message in it.
    static func groupText(_ reason: String?, who: [String] = [], change: Bool = false, maxLength: Int = MessageText.maxLength) -> String {
        let names = MessageGroup.list(who)
        switch reason {
        case "no_keys", "no_photo_keys":
            return String(localized: "Nobody else in this group has a device set up for encrypted messages yet. They need to open Messages on the website or an updated app.")
        case "keys_changed": return String(localized: "Someone's devices changed. Try again.")
        case "not_found" where change: return String(localized: "That couldn't be found. Someone may have changed this group just now.")
        case "not_friends":
            return who.isEmpty ? String(localized: "You can only add friends.") : String(localized: "You can only add friends. Not a friend now: \(names).")
        case "unverified": return String(localized: "Verify your email address to use groups.")
        case "rate_limited" where change: return String(localized: "That's a lot at once. Try again in a minute.")
        case "left": return String(localized: "You left this group.")
        case "removed": return String(localized: "You were removed from this group.")
        case "alone": return String(localized: "Nobody else is in this group. Add someone to write here.")
        case "not_owner": return String(localized: "Only the group's owner can remove people.")
        case "too_few": return String(localized: "Pick two or more friends.")
        case "group_full": return String(localized: "This group has no room for that many people.")
        case "groups_full":
            return who.isEmpty ? String(localized: "You or someone you picked is in as many groups as anyone can be.")
                : String(localized: "Already in as many groups as anyone can be: \(names).")
        case "left_recently":
            return who.isEmpty ? String(localized: "They left this group less than a day ago. Try again tomorrow.")
                : String(localized: "Left this group less than a day ago: \(names). Try again tomorrow.")
        case "was_removed":
            return who.isEmpty ? String(localized: "Only the group's owner can add back someone they removed.")
                : String(localized: "Only the group's owner can add \(names) back.")
        default: return text(reason, maxLength: maxLength)
        }
    }

    /// A change to a group that didn't go through. `name`: of those it names, by raw uuid.
    static func groupChangeText(_ error: Error, name: (String) -> String?) -> String {
        if isUnknownAction(error) { return String(localized: "Groups need a moment to update. Try again later.") }
        guard let refusal = error as? MessageRefusal else { return error.localizedDescription }
        return groupText(refusal.reason, who: refusal.who.compactMap(name), change: true)
    }
}
