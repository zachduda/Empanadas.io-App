import Foundation

// Who's online and the boards, for the Friends and Leaderboard widgets. The app leaves what it last saw, as it does GamesSnapshot; between its visits the widgets ask the site themselves (WidgetSite).

protocol SocialSnapshot: Codable, Equatable, Sendable {
    var asOf: Date { get set }
}

extension SocialSnapshot {
    static func load(_ key: String, from defaults: UserDefaults? = GamesSnapshot.defaults) -> Self? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    /// Whether anything but the time is new, and so worth drawing again. One from before what's there (a saved dashboard, as the app opens) is let go.
    @discardableResult
    func save(_ key: String, to defaults: UserDefaults? = GamesSnapshot.defaults, now: Date = Date()) -> Bool {
        guard let defaults, let data = try? JSONEncoder().encode(self) else { return false }
        var before = Self.load(key, from: defaults)
        if let kept = before?.asOf, kept > asOf, kept <= now { return false }
        before?.asOf = asOf
        defaults.set(data, forKey: key)
        return before != self
    }
}

struct FriendsSnapshot: SocialSnapshot {
    struct Friend: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var name: String
        /// Nil for the site's default.
        var picture: URL?
        /// "online", "idle" or "offline".
        var state: String
        /// The site's words for it: "3 days ago".
        var label: String

        /// Online when it was read is only "40 minutes ago" once that was a while back.
        func seen(at now: Date, asOf: Date, locale: Locale = .autoupdatingCurrent) -> String {
            guard state != "offline", now.timeIntervalSince(asOf) >= FriendsSnapshot.current else {
                return PresenceWords.of(label, state: state, locale: locale)
            }
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            return formatter.localizedString(for: asOf, relativeTo: now).capitalizedFirst
        }
    }

    var total: Int
    var online: Int
    /// Last seen first.
    var friends: [Friend]
    var asOf: Date

    static let kind = "Friends"
    static let key = "widget.friends"
    static let limit = 8
    /// Longer ago than this, nobody can be said to be online.
    static let current: TimeInterval = 30 * 60

    func isCurrent(at now: Date) -> Bool {
        now.timeIntervalSince(asOf) < Self.current
    }

    static let findURL = URL(string: "empanadas-io://friends")!

    static func profileURL(_ id: String) -> URL {
        URL(string: "empanadas-io://profile/\(id)") ?? GamesSnapshot.homeURL
    }
}

struct BoardsSnapshot: SocialSnapshot {
    struct Row: Codable, Equatable, Identifiable, Sendable {
        var rank: Int
        var id: String
        var name: String
        var picture: URL?
        /// Nil on a private profile.
        var score: Int?
        var isYou = false
    }

    struct Board: Codable, Equatable, Sendable {
        /// The best ten, then the player, with whoever is either side of them, when they're further down.
        let rows: [Row]

        /// `own`: for a board that stops above them.
        init(_ all: [Row], own: Row? = nil) {
            let mine = all.firstIndex(where: \.isYou)
            var rows = all.enumerated()
                .filter { row in row.offset < 10 || mine.map { abs($0 - row.offset) < 2 } == true }
                .map(\.element)
            if mine == nil, let own { rows.append(own) }
            self.rows = rows
        }

        /// Nil when they aren't on it.
        var place: Int? { rows.first(where: \.isYou)?.rank }

        /// From the top, but always the player, and whoever is just ahead of them.
        func shown(_ count: Int) -> [Row] {
            guard let mine = rows.firstIndex(where: \.isYou), mine >= count else { return Array(rows.prefix(count)) }
            let last = min(rows.count - 1, count > 4 ? mine + 1 : mine)
            let near = rows[max(0, mine - 1)...last].filter { ($0.rank &- rows[mine].rank).magnitude < 2 }
            return (rows.prefix(max(0, count - near.count)) + near).suffix(count)
        }
    }

    /// By the site's name for it.
    var boards: [String: Board]
    var asOf: Date

    static let kind = "Leaderboard"

    static func key(friends: Bool) -> String {
        friends ? "widget.boards.friends" : "widget.boards"
    }

    /// The app's Advanced setting, as its boards were last asked for.
    static let showsZachKey = "widget.boards.zach"
}

/// A board as the widget names and colours it, from the games the app last wrote: one in early access only for those let in.
struct WidgetBoard: Equatable, Sendable {
    static let daily = "tower_daily"

    var id: String
    var title: String
    var systemImage: String
    var tint: UInt32

    static func all(_ games: [GamesSnapshot.Entry]) -> [WidgetBoard] {
        games.flatMap { game in
            let board = WidgetBoard(id: game.id, title: game.title, systemImage: game.systemImage, tint: game.tint)
            guard game.id == "tower" else { return [board] }
            return [board, WidgetBoard(id: daily, title: String(localized: "Daily Tower"), systemImage: game.systemImage, tint: game.tint)]
        }
    }

    static func url(_ id: String, friends: Bool) -> URL {
        URL(string: "empanadas-io://leaderboard/\(id)\(friends ? "?friends=1" : "")") ?? GamesSnapshot.homeURL
    }
}

/// When someone was last on, in the player's language: the site only says it in English ("Online", "3 days ago").
enum PresenceWords {
    static func of(_ label: String, state: String?, locale: Locale = .autoupdatingCurrent) -> String {
        switch state {
        case "online": return String(localized: "Online")
        case "idle": return String(localized: "Idle")
        default: return label.isEmpty || label == "Offline" ? String(localized: "Offline") : ago(label, locale: locale).capitalizedFirst
        }
    }

    /// Nil where the site doesn't say.
    static func seen(_ label: String?, state: String?) -> String? {
        guard let label, !label.isEmpty else { return nil }
        return of(label, state: state)
    }

    /// As it reads within a sentence.
    static func ago(_ label: String, locale: Locale = .autoupdatingCurrent) -> String {
        let parts = label.lowercased().split(separator: " ")
        guard parts.count == 3, parts[2] == "ago", let count = parts[0].hasPrefix("a") ? 1 : Int(parts[0]), count >= 0 else { return label }
        var ago = DateComponents()
        switch parts[1].hasSuffix("s") ? parts[1].dropLast() : parts[1] {
        case "second", "sec": ago.second = -count
        case "minute", "min": ago.minute = -count
        case "hour", "hr": ago.hour = -count
        case "day": ago.day = -count
        case "week", "wk": ago.weekOfMonth = -count
        case "month", "mo": ago.month = -count
        case "year", "yr": ago.year = -count
        default: return label
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        return formatter.localizedString(from: ago)
    }
}

extension String {
    /// For words that start a line: "hace 3 días" and "lunes" are lowercase in Spanish.
    var capitalizedFirst: String {
        prefix(1).uppercased() + dropFirst()
    }
}
