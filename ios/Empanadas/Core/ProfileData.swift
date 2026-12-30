import Foundation

/// The site's words, except "self", which Swift keeps for itself.
enum Relationship: String, Decodable, Equatable {
    case me = "self"
    case friends
    case outgoing
    case incoming
    /// Not `none`, which reads as Optional.none wherever one of these is optional.
    case stranger = "none"

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = Relationship(rawValue: raw) ?? .stranger
    }
}

/// As the site writes it ("ab12cd34-..."), or the 32 hex digits account_edit.php takes (uuid=).
enum PlayerID {
    /// Nil if it isn't one.
    static func raw(_ id: String) -> String? {
        let hex = id.replacingOccurrences(of: "-", with: "").lowercased()
        guard hex.count == 32, hex.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) })
        else { return nil }
        return hex
    }

    static func isValid(_ id: String) -> Bool {
        raw(id) != nil
    }

    static func same(_ a: String, _ b: String) -> Bool {
        guard let a = raw(a), let b = raw(b) else { return false }
        return a == b
    }
}

struct PlayerProfile: Decodable, Equatable {
    struct Presence: Decodable, Equatable {
        var state = "offline"
        var label = ""

        enum CodingKeys: String, CodingKey { case state, label }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            state = c.lenient(.state, "offline")
            label = c.lenient(.label, "")
        }
    }

    struct StarSign: Decodable, Equatable {
        var name = ""
        var symbol = ""
        var blurb = ""

        enum CodingKeys: String, CodingKey { case name, symbol, blurb }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = SiteNames.localized(c.lenient(.name, ""))
            symbol = c.lenient(.symbol, "")
            blurb = SiteNames.localized(c.lenient(.blurb, ""))
        }
    }

    struct Player: Decodable, Equatable {
        var id = ""
        var username = ""
        /// Usually a path.
        var pfp: String?
        var defaultPfp = false
        var isSelf = false
        var admin = false
        var supporter = false
        /// Friends only, and the viewer isn't one: nothing but the name, picture and badges.
        var isPrivate = false
        var emailVerified: Bool?
        /// The site's time zone.
        var memberSince: String?
        var days: Int?
        var presence: Presence?
        var bio: String?
        var starSign: StarSign?

        enum CodingKeys: String, CodingKey {
            case id, username, pfp, admin, supporter, days, presence, bio
            case defaultPfp = "default_pfp"
            case isSelf = "is_self"
            case isPrivate = "private"
            case emailVerified = "email_verified"
            case memberSince = "member_since"
            case starSign = "star_sign"
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            username = try c.decode(String.self, forKey: .username)
            id = c.lenient(.id, "")
            pfp = try? c.decodeIfPresent(String.self, forKey: .pfp)
            defaultPfp = c.lenient(.defaultPfp, false)
            isSelf = c.lenient(.isSelf, false)
            admin = c.lenient(.admin, false)
            supporter = c.lenient(.supporter, false)
            isPrivate = c.lenient(.isPrivate, false)
            emailVerified = try? c.decodeIfPresent(Bool.self, forKey: .emailVerified)
            memberSince = try? c.decodeIfPresent(String.self, forKey: .memberSince)
            days = try? c.decodeIfPresent(Int.self, forKey: .days)
            presence = try? c.decodeIfPresent(Presence.self, forKey: .presence)
            bio = (try? c.decodeIfPresent(String.self, forKey: .bio)).flatMap { $0.isEmpty ? nil : $0 }
            starSign = try? c.decodeIfPresent(StarSign.self, forKey: .starSign)
        }

        var pictureURL: URL? { SiteURLs.resolve(pfp) }

        var memberSinceMonth: String? {
            guard let memberSince, memberSince.count >= 7 else { return nil }
            let parts = memberSince.prefix(7).split(separator: "-").compactMap { Int($0) }
            guard parts.count == 2, (1...12).contains(parts[1]) else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
            guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 15)) else {
                return nil
            }
            return date.formatted(.dateTime.month(.wide).year())
        }
    }

    struct Experience: Decodable, Equatable {
        struct Part: Decodable, Equatable, Identifiable {
            var label = ""
            var xp = 0
            var percent = 0

            var id: String { label }

            enum CodingKeys: String, CodingKey { case label, xp, percent }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                label = SiteNames.localized(c.lenient(.label, ""))
                xp = c.lenient(.xp, 0)
                percent = c.lenient(.percent, 0)
            }
        }

        var total = 0
        var rank = ""
        var icon = ""
        var range = ""
        var next: Int?
        var nextRank: String?
        var progress = 0.0
        /// Biggest first.
        var breakdown: [Part] = []

        enum CodingKeys: String, CodingKey {
            case total, rank, icon, range, next, progress, breakdown
            case nextRank = "next_rank"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            total = c.lenient(.total, 0)
            rank = SiteNames.localized(c.lenient(.rank, ""))
            icon = c.lenient(.icon, "")
            range = SiteNames.localized(c.lenient(.range, ""))
            next = try? c.decodeIfPresent(Int.self, forKey: .next)
            nextRank = (try? c.decodeIfPresent(String.self, forKey: .nextRank)).map(SiteNames.localized)
            progress = c.lenient(.progress, 0.0)
            breakdown = c.lenient(.breakdown, [])
        }
    }

    struct Stats: Decodable, Equatable {
        struct Spin: Decodable, Equatable {
            var lifetime = 0
            var current = 0
            var ascends = 0
            var prestige = 0

            enum CodingKeys: String, CodingKey { case lifetime, current, ascends, prestige }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                lifetime = c.lenient(.lifetime, 0)
                current = c.lenient(.current, 0)
                ascends = c.lenient(.ascends, 0)
                prestige = c.lenient(.prestige, 0)
            }
        }

        /// Tower also counts streaks and perfect drops.
        struct Score: Decodable, Equatable {
            var high = 0
            var played = 0
            var recent = 0
            var bestStreak: Int?
            var perfects: Int?
            /// Goop's Galaxy's.
            var furthest: Int?
            var rats: Int?

            enum CodingKeys: String, CodingKey {
                case high, played, recent, perfects, furthest, rats
                case bestStreak = "best_streak"
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                high = c.lenient(.high, 0)
                played = c.lenient(.played, 0)
                recent = c.lenient(.recent, 0)
                bestStreak = try? c.decodeIfPresent(Int.self, forKey: .bestStreak)
                perfects = try? c.decodeIfPresent(Int.self, forKey: .perfects)
                furthest = try? c.decodeIfPresent(Int.self, forKey: .furthest)
                rats = try? c.decodeIfPresent(Int.self, forKey: .rats)
            }
        }

        struct Peppers: Decodable, Equatable {
            var current = 0
            /// Plus everything spent in the games.
            var lifetime = 0

            enum CodingKeys: String, CodingKey { case current, lifetime }

            init() {}

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                current = c.lenient(.current, 0)
                lifetime = c.lenient(.lifetime, 0)
            }
        }

        var spin: Spin?
        var flappy: Score?
        var tower: Score?
        var goop: Score?
        var peppers = Peppers()
        var pumpkins = 0

        enum CodingKeys: String, CodingKey {
            case spin, flappy, tower, goop, peppers, pumpkins
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            spin = try? c.decodeIfPresent(Spin.self, forKey: .spin)
            flappy = try? c.decodeIfPresent(Score.self, forKey: .flappy)
            tower = try? c.decodeIfPresent(Score.self, forKey: .tower)
            goop = try? c.decodeIfPresent(Score.self, forKey: .goop)
            peppers = c.lenient(.peppers, Peppers())
            pumpkins = c.lenient(.pumpkins, 0)
        }

        var hasPlayed: Bool { spin != nil || flappy != nil || tower != nil || goop != nil }
    }

    struct Friend: Decodable, Equatable, Identifiable {
        var username = ""
        var playerID = ""
        var pfp: String?
        var defaultPfp = false
        /// .incoming (to the profile's owner) or .outgoing (from them). Requests are only listed on your own.
        var relation: Relationship = .friends
        var state: String?
        var label: String?
        var isYou = false

        var id: String { playerID.isEmpty ? username : playerID }

        enum CodingKeys: String, CodingKey {
            case username, pfp, relation, state, label
            case playerID = "id"
            case defaultPfp = "default_pfp"
            case isYou = "is_you"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            username = c.lenient(.username, "")
            playerID = c.lenient(.playerID, "")
            pfp = try? c.decodeIfPresent(String.self, forKey: .pfp)
            defaultPfp = c.lenient(.defaultPfp, false)
            relation = c.lenient(.relation, .friends)
            state = try? c.decodeIfPresent(String.self, forKey: .state)
            label = try? c.decodeIfPresent(String.self, forKey: .label)
            isYou = c.lenient(.isYou, false)
        }

        init(_ friend: Dashboard.Friend) {
            username = friend.username
            playerID = friend.uuid
            pfp = friend.pfp
            defaultPfp = friend.defaultPfp
            state = friend.state
            label = friend.label
        }

        init(_ player: PlayerSearch.Result) {
            username = player.username
            playerID = player.playerID
            pfp = player.pfp
            defaultPfp = player.defaultPfp
        }

        var pictureURL: URL? { SiteURLs.resolve(pfp) }

        var withoutPresence: Friend {
            var friend = self
            friend.state = nil
            friend.label = nil
            return friend
        }
    }

    struct Friends: Decodable, Equatable {
        /// The list stops at a few hundred.
        var total = 0
        /// Only on their own profile.
        var pending = 0
        var list: [Friend] = []

        enum CodingKeys: String, CodingKey { case total, pending, list }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            total = c.lenient(.total, 0)
            pending = c.lenient(.pending, 0)
            list = c.lenient(.list, [Lenient<Friend>]()).compactMap(\.value)
        }

        var accepted: [Friend] { list.filter { $0.relation == .friends } }

        /// `query` anywhere in the name. By name, or whoever is online first and then by name.
        func accepted(matching query: String, onlineFirst: Bool) -> [Friend] {
            let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
            func rank(_ friend: Friend) -> Int {
                guard onlineFirst else { return 0 }
                return switch friend.state {
                case "online": 0
                case "idle": 1
                default: 2
                }
            }
            return accepted
                .filter { query.isEmpty || $0.username.localizedCaseInsensitiveContains(query) }
                .sorted { a, b in
                    let (x, y) = (rank(a), rank(b))
                    return x == y ? a.username.localizedCaseInsensitiveCompare(b.username) == .orderedAscending : x < y
                }
        }
        var incoming: [Friend] { list.filter { $0.relation == .incoming } }
        var outgoing: [Friend] { list.filter { $0.relation == .outgoing } }
    }

    private struct RelationshipInfo: Decodable {
        var state: Relationship = .stranger
        var acceptsRequests = true

        enum CodingKeys: String, CodingKey {
            case state
            case acceptsRequests = "accepts_requests"
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            state = c.lenient(.state, .stranger)
            acceptsRequests = c.lenient(.acceptsRequests, true)
        }
    }

    var player: Player
    var relationship: Relationship
    var acceptsRequests: Bool
    var xp: Experience?
    var stats: Stats?
    var friends: Friends?
    /// For the friend buttons and the bio. Blank in the copy kept on disk.
    var csrf: String

    enum CodingKeys: String, CodingKey {
        case relationship, xp, stats, friends, csrf
        case player = "profile"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        player = try c.decode(Player.self, forKey: .player)
        let info = c.lenient(.relationship, RelationshipInfo())
        relationship = player.isSelf ? .me : info.state
        acceptsRequests = info.acceptsRequests
        xp = try? c.decodeIfPresent(Experience.self, forKey: .xp)
        stats = try? c.decodeIfPresent(Stats.self, forKey: .stats)
        friends = try? c.decodeIfPresent(Friends.self, forKey: .friends)
        csrf = c.lenient(.csrf, "")
    }

    var isSelf: Bool { relationship == .me }

    var webURL: URL? {
        player.id.isEmpty ? nil : SiteURLs.playerProfile(id: player.id)
    }
}

struct FriendsPage: Decodable, Equatable {
    /// Of all of them, whatever was searched for.
    var total = 0
    var online = 0
    /// Unix time the order goes by: the next pages are asked for with it.
    var at = 0
    var hasMore = false
    var friends: [PlayerProfile.Friend] = []

    enum CodingKeys: String, CodingKey {
        case total, online, at, friends
        case hasMore = "has_more"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = c.lenient(.total, 0)
        online = c.lenient(.online, 0)
        at = c.lenient(.at, 0)
        hasMore = c.lenient(.hasMore, false)
        friends = c.lenient(.friends, [Lenient<PlayerProfile.Friend>]()).compactMap(\.value)
    }
}

struct PlayerSearch: Decodable, Equatable {
    struct Result: Decodable, Equatable, Hashable, Identifiable {
        var playerID = ""
        var username = ""
        var pfp: String?
        var defaultPfp = false
        var admin = false
        var supporter = false
        var vip = false
        var isPrivate = false
        var relation: Relationship = .stranger
        var acceptsRequests = true

        var id: String { playerID.isEmpty ? username : playerID }

        enum CodingKeys: String, CodingKey {
            case username, pfp, admin, supporter, vip, relation
            case playerID = "id"
            case defaultPfp = "default_pfp"
            case isPrivate = "private"
            case acceptsRequests = "accepts_requests"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            username = try c.decode(String.self, forKey: .username)
            playerID = c.lenient(.playerID, "")
            pfp = try? c.decodeIfPresent(String.self, forKey: .pfp)
            defaultPfp = c.lenient(.defaultPfp, false)
            admin = c.lenient(.admin, false)
            supporter = c.lenient(.supporter, false)
            vip = c.lenient(.vip, false)
            isPrivate = c.lenient(.isPrivate, false)
            relation = c.lenient(.relation, .stranger)
            acceptsRequests = c.lenient(.acceptsRequests, true)
        }

        var pictureURL: URL? { SiteURLs.resolve(pfp) }
    }

    var query = ""
    var page = 0
    var hasMore = false
    var results: [Result] = []

    enum CodingKeys: String, CodingKey {
        case query, page, results
        case hasMore = "has_more"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        query = c.lenient(.query, "")
        page = c.lenient(.page, 0)
        hasMore = c.lenient(.hasMore, false)
        results = c.lenient(.results, [Lenient<Result>]()).compactMap(\.value)
    }

    /// 2 to 16 characters once the ones it strips are out. Nil when it would refuse.
    static func term(_ text: String) -> String? {
        var term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for stripped in ["'", "\"", ",", ";", "<", ">", "%", "&", "*", "__"] {
            term = term.replacingOccurrences(of: stripped, with: "")
        }
        term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        return (2...16).contains(term.utf8.count) ? term : nil
    }
}

/// A malformed one is dropped alone.
struct Lenient<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

/// What the site sends in English from a fixed list (accountXp, xpRank and starSignBlurb there), in the player's language when the catalog has it.
enum SiteNames {
    static func localized(_ name: String) -> String { Bundle.main.localizedString(forKey: name, value: name, table: nil) }
}
