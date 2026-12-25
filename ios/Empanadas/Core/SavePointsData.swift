import Foundation


/// The numbers a save point is listed by, and the account's now (gameHistoryStats() on the site). Nil for a game with no save and for peppers when not known.
struct SaveStats: Decodable, Equatable, Sendable {
    var prestige = 0
    var ascensions = 0
    var manualSpins = 0
    var peppers: Int?
    var flappyBest: Int?
    var towerBest: Int?
    var goopBest: Int?

    enum CodingKeys: String, CodingKey {
        case prestige, ascensions, peppers
        case manualSpins = "manual_spins"
        case flappyBest = "flappy_best"
        case towerBest = "tower_best"
        case goopBest = "goop_best"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        prestige = c.lenient(.prestige, 0)
        ascensions = c.lenient(.ascensions, 0)
        manualSpins = c.lenient(.manualSpins, 0)
        peppers = try? c.decodeIfPresent(Int.self, forKey: .peppers)
        flappyBest = try? c.decodeIfPresent(Int.self, forKey: .flappyBest)
        towerBest = try? c.decodeIfPresent(Int.self, forKey: .towerBest)
        goopBest = try? c.decodeIfPresent(Int.self, forKey: .goopBest)
    }

    subscript(stat: SaveStat) -> Int? {
        switch stat {
        case .prestige: prestige
        case .ascensions: ascensions
        case .manualSpins: manualSpins
        case .peppers: peppers
        case .flappyBest: flappyBest
        case .towerBest: towerBest
        case .goopBest: goopBest
        }
    }
}

enum SaveStat: CaseIterable, Identifiable {
    case prestige
    case ascensions
    case manualSpins
    case peppers
    case flappyBest
    case towerBest
    case goopBest

    var id: Self { self }

    var label: String {
        switch self {
        case .prestige: String(localized: "Prestige")
        case .ascensions: String(localized: "Ascensions")
        case .manualSpins: String(localized: "Manual spins")
        case .peppers: String(localized: "Peppers")
        case .flappyBest: String(localized: "Flappy best")
        case .towerBest: String(localized: "Tower best")
        case .goopBest: String(localized: "Goop's Galaxy best")
        }
    }

    /// Part of the Spin Game's save. A save point holding only the Spin Game leaves the others as they are.
    var isSpin: Bool {
        switch self {
        case .prestige, .ascensions, .manualSpins: true
        case .peppers, .flappyBest, .towerBest, .goopBest: false
        }
    }
}

enum SaveTrend: Equatable {
    case higher
    case lower
    case same

    /// A game with no save counts as 0, as on the web (gdTrend()).
    init(_ value: Int?, now: Int?) {
        let then = value ?? 0, current = now ?? 0
        self = then > current ? .higher : (then < current ? .lower : .same)
    }
}

struct SavePoint: Decodable, Identifiable, Equatable {
    var id: Int
    /// game_history.date, "2026-10-17 21:18:11", in the site's time.
    var date = ""
    /// The site's own wording, "Oct 17, 2026 9:18 PM", for when `date` cannot be read.
    var label = ""
    var ago = ""
    var stats = SaveStats()
    /// Holds the whole account (Flappy, Tower and the pepper balance as well as the Spin Game). Older rows hold the Spin Game only.
    var full = false
    /// False for one from before an anti-cheat reset, which the site will not put back.
    var restorable = true

    enum CodingKeys: String, CodingKey { case id, date, label, ago, full, restorable }

    init(id: Int) {
        self.id = id
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        date = c.lenient(.date, "")
        label = c.lenient(.label, "")
        ago = c.lenient(.ago, "")
        full = c.lenient(.full, false)
        restorable = c.lenient(.restorable, true)
        stats = (try? SaveStats(from: decoder)) ?? SaveStats()
    }

    var savedAt: Date? { Self.siteDate(date) }

    /// Points from before Goop's Galaxy leave it as it is.
    func changes(_ stat: SaveStat) -> Bool {
        stat == .goopBest ? full && stats.goopBest != nil : full || stat.isSpin
    }

    static func siteDate(_ text: String) -> Date? {
        let parts = text.split { $0 == "-" || $0 == " " || $0 == ":" }.map { Int($0) }
        guard parts.count == 6, let year = parts[0], let month = parts[1], let day = parts[2],
              let hour = parts[3], let minute = parts[4], let second = parts[5],
              (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour),
              (0...59).contains(minute), (0...59).contains(second) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar.date(from: DateComponents(year: year, month: month, day: day,
                                                  hour: hour, minute: minute, second: second))
    }
}

struct SavePointsPage: Decodable, Equatable {
    var current = SaveStats()
    var points: [SavePoint] = []
    /// Where the next page starts (?before=), or nil at the oldest.
    var before: Int?

    enum CodingKeys: String, CodingKey { case current, points, more, before }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        current = c.lenient(.current, SaveStats())
        points = c.lenient(.points, [LenientSavePoint]()).compactMap(\.point)
        let more = c.lenient(.more, false)
        before = more ? (try? c.decodeIfPresent(Int.self, forKey: .before)) : nil
    }

    private struct LenientSavePoint: Decodable {
        let point: SavePoint?

        init(from decoder: Decoder) throws {
            point = try? SavePoint(from: decoder)
        }
    }
}

struct RestoredSave: Decodable, Equatable, Sendable {
    var full = false
    /// What it replaced was kept as a new save point. False when the newest save point was already exactly that.
    var backup = false
    var current = SaveStats()

    enum CodingKeys: String, CodingKey { case full, backup, current }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        full = c.lenient(.full, false)
        backup = c.lenient(.backup, false)
        current = c.lenient(.current, SaveStats())
    }
}

/// gdFailText() in the site's dashboard-v2_2.js.
enum SavePointsReason {
    static func message(_ reason: String) -> String {
        switch reason {
        case "unavailable": String(localized: "Accounts are under maintenance right now. Try again in a little while.")
        case "no_point": String(localized: "That save point couldn't be found. Refresh the list and try again.")
        case "anti_cheat": String(localized: "That save point is from before an anti-cheat reset, so it can't be restored.")
        case _ where reason.contains(" "): reason
        default: String(localized: "Something went wrong on our end. Try again in a moment.")
        }
    }

    static func cooldown(_ seconds: Int) -> String {
        let seconds = max(1, seconds)
        return seconds == 1 ? String(localized: "You just restored a save. Give it 1 more second and try again.")
                : String(localized: "You just restored a save. Give it \(seconds) more seconds and try again.")
    }
}
