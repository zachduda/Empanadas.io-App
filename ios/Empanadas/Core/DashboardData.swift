import Foundation

extension KeyedDecodingContainer {
    func lenient<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

struct Dashboard: Decodable, Equatable {
    struct Account: Decodable, Equatable {
        var username = ""
        var uuid = ""
        /// Usually a path on the site.
        var pfp: String?
        var hasCustomPfp = false
        var emailVerified = true
        var days = 0

        enum CodingKeys: String, CodingKey {
            case username, uuid, pfp, days
            case hasCustomPfp = "has_custom_pfp"
            case emailVerified = "email_verified"
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            username = try c.decode(String.self, forKey: .username)
            uuid = c.lenient(.uuid, "")
            pfp = try? c.decodeIfPresent(String.self, forKey: .pfp)
            hasCustomPfp = c.lenient(.hasCustomPfp, false)
            emailVerified = c.lenient(.emailVerified, true)
            days = c.lenient(.days, 0)
        }
    }

    struct Spin: Decodable, Equatable {
        var lifetime = 0
        var prestige = 0
        var ascends = 0
        var spins = 0
        /// Towards ascending at prestige 100, 0...100.
        var progress = 0.0
        var achievements: [String] = []

        enum CodingKeys: String, CodingKey { case lifetime, prestige, ascends, spins, progress, achievements }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            lifetime = c.lenient(.lifetime, 0)
            prestige = c.lenient(.prestige, 0)
            ascends = c.lenient(.ascends, 0)
            spins = c.lenient(.spins, 0)
            progress = c.lenient(.progress, 0.0)
            achievements = c.lenient(.achievements, [String]())
        }
    }

    /// A best, the last round, and how many were played.
    struct Score: Decodable, Equatable {
        var high = 0
        var recent = 0
        var played = 0
        /// 0...100.
        var progress = 0.0
        /// Goop's Galaxy's highest level reached.
        var furthest = 0

        enum CodingKeys: String, CodingKey { case high, recent, played, progress, furthest }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            high = c.lenient(.high, 0)
            recent = c.lenient(.recent, 0)
            played = c.lenient(.played, 0)
            progress = c.lenient(.progress, 0.0)
            furthest = c.lenient(.furthest, 0)
        }
    }

    struct Experience: Decodable, Equatable {
        var total = 0
        var rank = ""
        var icon = ""
        /// Nil at the top rank.
        var next: Int?
        var nextRank: String?
        /// 0...100.
        var progress = 0.0

        enum CodingKeys: String, CodingKey {
            case total, rank, icon, next, progress
            case nextRank = "next_rank"
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            total = c.lenient(.total, 0)
            rank = SiteNames.localized(c.lenient(.rank, ""))
            icon = c.lenient(.icon, "")
            next = try? c.decodeIfPresent(Int.self, forKey: .next)
            nextRank = (try? c.decodeIfPresent(String.self, forKey: .nextRank)).map(SiteNames.localized)
            progress = min(100, max(0, c.lenient(.progress, 0.0)))
        }
    }

    struct Friend: Decodable, Equatable, Identifiable {
        var username = ""
        var uuid = ""
        var pfp: String?
        var defaultPfp = false
        var state = "offline"
        var label = ""

        var id: String { uuid.isEmpty ? username : uuid }

        enum CodingKeys: String, CodingKey {
            case username, uuid, pfp, state, label
            case defaultPfp = "default_pfp"
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            username = c.lenient(.username, "")
            uuid = c.lenient(.uuid, "")
            pfp = try? c.decodeIfPresent(String.self, forKey: .pfp)
            defaultPfp = c.lenient(.defaultPfp, false)
            state = c.lenient(.state, "offline")
            label = c.lenient(.label, "")
        }
    }

    struct Friends: Decodable, Equatable {
        var total = 0
        var online = 0
        var pending = 0
        var list: [Friend] = []

        enum CodingKeys: String, CodingKey { case total, online, pending, list }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            total = c.lenient(.total, 0)
            online = c.lenient(.online, 0)
            pending = c.lenient(.pending, 0)
            list = c.lenient(.list, [])
        }
    }

    /// Lifetime spins at the end of it.
    struct SpinDay: Decodable, Equatable {
        /// In the site's time zone.
        var date: String
        var spins: Int
    }

    struct Daily: Decodable, Equatable {
        struct Day: Decodable, Equatable, Identifiable {
            var day = 1
            var reward = 0
            var done = false
            var today = false

            var id: Int { day }

            enum CodingKeys: String, CodingKey { case day, reward, done, today }

            init(day: Int, reward: Int, done: Bool, today: Bool) {
                self.day = day
                self.reward = reward
                self.done = done
                self.today = today
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                day = c.lenient(.day, 1)
                reward = c.lenient(.reward, 0)
                done = c.lenient(.done, false)
                today = c.lenient(.today, false)
            }
        }

        var claimed = false
        /// Today's claim counted once made; 0 once a day was missed.
        var streak = 0
        var day = 1
        /// Today's, paid or to be.
        var reward = 10
        /// If the streak goes on.
        var tomorrow = 10
        var best = 0
        var total = 0
        var week: [Day] = []
        var baseReward = 10
        var streakReward = 30
        var streakDays = 7
        /// Once today is claimed.
        var nextIn: Int?
        /// Claimed or not.
        var resetsIn: Int?

        enum CodingKeys: String, CodingKey {
            case claimed, streak, day, reward, tomorrow, best, total, week
            case baseReward = "base_reward"
            case streakReward = "streak_reward"
            case streakDays = "streak_days"
            case nextIn = "next_in"
            case resetsIn = "resets_in"
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            claimed = c.lenient(.claimed, false)
            streak = c.lenient(.streak, 0)
            day = c.lenient(.day, 1)
            reward = c.lenient(.reward, 10)
            tomorrow = c.lenient(.tomorrow, 10)
            best = c.lenient(.best, 0)
            total = c.lenient(.total, 0)
            week = c.lenient(.week, [])
            baseReward = c.lenient(.baseReward, 10)
            streakReward = c.lenient(.streakReward, 30)
            streakDays = c.lenient(.streakDays, 7)
            nextIn = try? c.decodeIfPresent(Int.self, forKey: .nextIn)
            resetsIn = try? c.decodeIfPresent(Int.self, forKey: .resetsIn)
        }

        /// Past the first week every day pays the bigger reward.
        var isOnFire: Bool { streak >= streakDays }

        /// The days the card has room for: today, at most one day before it until the window reaches the end of `week`, and the rest ahead.
        func shownDays(_ count: Int = 5) -> [Day] {
            guard week.count > count else { return week }
            let today = week.firstIndex(where: \.today) ?? week.count - 1
            let start = min(max(today - 1, 0), week.count - count)
            return Array(week[start..<start + count])
        }

        /// Claimed, but the site's day has turned over since `asOf`: today is claimable again. Home asks the site once a minute anyway; this keeps the card from saying "come back tomorrow" past midnight meanwhile.
        func isDueAgain(asOf: Date?, now: Date = Date()) -> Bool {
            guard claimed, let nextIn, let asOf else { return false }
            return now >= asOf.addingTimeInterval(TimeInterval(nextIn))
        }

        func nextRewardAt(asOf: Date?) -> Date? {
            guard claimed, let nextIn, let asOf else { return nil }
            return asOf.addingTimeInterval(TimeInterval(nextIn))
        }

        /// A whole day has gone by unclaimed since `asOf` (an answer kept on disk): the streak slipped back, and only the site knows what a claim pays.
        func isLapsed(asOf: Date?, now: Date = Date()) -> Bool {
            guard let asOf else { return false }
            if claimed {
                guard let nextIn else { return false }
                return now >= asOf.addingTimeInterval(TimeInterval(nextIn + 86400))
            }
            guard streak > 0, let resetsIn else { return false }
            return now >= asOf.addingTimeInterval(TimeInterval(resetsIn))
        }

        /// The day of the streak a claim now would be for, or was for.
        func currentDay(asOf: Date?, now: Date = Date()) -> Int {
            if isLapsed(asOf: asOf, now: now) { return 1 }
            return isDueAgain(asOf: asOf, now: now) ? day + 1 : day
        }

        /// In the player's own time; nil when that's midnight here too.
        func resetsAt(asOf: Date?) -> Date? {
            guard let resetsIn, let asOf else { return nil }
            let at = Date(timeIntervalSinceReferenceDate: (asOf.addingTimeInterval(TimeInterval(resetsIn)).timeIntervalSinceReferenceDate / 60).rounded() * 60)
            let parts = Calendar.current.dateComponents([.hour, .minute], from: at)
            return parts.hour == 0 && parts.minute == 0 ? nil : at
        }
    }

    var account: Account
    var peppers = 0
    var pumpkins = 0
    var spin = Spin()
    var flappy = Score()
    var tower = Score()
    var goop = Score()
    /// In early access: the site sends it only for players let in.
    var goopOpen = false
    var xp = Experience()
    var friends = Friends()
    var spinHistory: [SpinDay] = []
    /// Nil from a site without the daily reward or when it couldn't be read: Home leaves the card out.
    var daily: Daily?
    /// "messages": {"unread": n}; nil from a site without messages or when unreadable.
    var messagesUnread: Int?
    /// The admin's banners for this app, the most important first (AlertBanners). None from a site without them.
    var alerts: [AppAlert] = []
    /// Waiting to be claimed (JeffGifts).
    var gifts: [JeffGift] = []

    enum CodingKeys: String, CodingKey {
        case account, peppers, pumpkins, spin, flappy, tower, goop, xp, friends, daily, messages, alerts
        case gifts = "rewards"
        case spinHistory = "spin_history"
    }

    private struct Messages: Decodable {
        let unread: Int
    }

    init(account: Account) {
        self.account = account
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        account = try c.decode(Account.self, forKey: .account)
        peppers = c.lenient(.peppers, 0)
        pumpkins = c.lenient(.pumpkins, 0)
        spin = c.lenient(.spin, Spin())
        flappy = c.lenient(.flappy, Score())
        tower = c.lenient(.tower, Score())
        goop = c.lenient(.goop, Score())
        goopOpen = (try? c.decodeNil(forKey: .goop)) == false
        xp = c.lenient(.xp, Experience())
        friends = c.lenient(.friends, Friends())
        spinHistory = (c.lenient(.spinHistory, [LenientDay]())).compactMap(\.day)
        daily = try? c.decodeIfPresent(Daily.self, forKey: .daily)
        messagesUnread = (try? c.decodeIfPresent(Messages.self, forKey: .messages))?.unread
        alerts = c.lenient(.alerts, [LenientAlert]()).compactMap(\.alert)
        gifts = c.lenient(.gifts, [LenientGift]()).compactMap(\.gift)
    }

    var pictureURL: URL? { SiteURLs.resolve(account.pfp) }

    var games: [Game] { Game.open(goop: goopOpen) }

    func score(for game: Game) -> Score? {
        switch game {
        case .spin: nil
        case .flappy: flappy
        case .tower: tower
        case .goop: goop
        }
    }

    func quickStats(for game: Game) -> [GameStat] {
        switch game {
        case .spin:
            [GameStat(label: String(localized: "Spins"), value: spin.lifetime),
             GameStat(label: String(localized: "Prestige"), value: spin.prestige),
             GameStat(label: String(localized: "Ascensions"), value: spin.ascends)]
        case .flappy:
            [GameStat(label: String(localized: "Best"), value: flappy.high),
             GameStat(label: String(localized: "Last"), value: flappy.recent),
             GameStat(label: String(localized: "Rounds"), value: flappy.played)]
        case .tower:
            [GameStat(label: String(localized: "Tallest"), value: tower.high),
             GameStat(label: String(localized: "Last"), value: tower.recent),
             GameStat(label: String(localized: "Runs"), value: tower.played)]
        case .goop:
            [GameStat(label: String(localized: "Best"), value: goop.high),
             GameStat(label: String(localized: "Furthest"), value: goop.furthest),
             GameStat(label: String(localized: "Runs"), value: goop.played)]
        }
    }

    /// On any device.
    func hasPlayed(_ game: Game) -> Bool {
        switch game {
        case .spin: spin.lifetime > 0 || spin.ascends > 0
        case .flappy: flappy.played > 0 || flappy.high > 0
        case .tower: tower.played > 0 || tower.high > 0
        case .goop: goop.played > 0 || goop.high > 0
        }
    }
}

struct GameStat: Equatable {
    let label: String
    let value: Int

    var text: String { Self.format(value) }

    /// Whole up to 9,999, short past that ("280K"), so three fit side by side on a phone.
    static func format(_ value: Int, locale: Locale = .autoupdatingCurrent) -> String {
        if value.magnitude < 10_000 { return value.formatted(.number.locale(locale)) }
        return value.formatted(.number.notation(.compactName).locale(locale))
    }
}

/// A malformed one is dropped alone, as a day is.
private struct LenientAlert: Decodable {
    let alert: AppAlert?

    init(from decoder: Decoder) throws {
        alert = try? AppAlert(from: decoder)
    }
}

/// A malformed one is dropped alone.
private struct LenientGift: Decodable {
    let gift: JeffGift?

    init(from decoder: Decoder) throws {
        gift = try? JeffGift(from: decoder)
    }
}

/// A malformed one is dropped alone.
private struct LenientDay: Decodable {
    let day: Dashboard.SpinDay?

    init(from decoder: Decoder) throws {
        day = try? Dashboard.SpinDay(from: decoder)
    }
}

// MARK: - Spin Progress chart

struct SpinPoint: Identifiable, Equatable {
    /// Noon, clear of any daylight saving edge.
    let date: Date
    let total: Int
    /// Spins since the point before (0 for the first).
    let gained: Int

    var id: Date { date }
}

enum SpinHistory {
    /// The site's dates are Gregorian whatever calendar the device is set to.
    static var gregorian: Calendar { Calendar(identifier: .gregorian) }

    enum Range: String, CaseIterable, Identifiable {
        case week = "1W"
        case month = "1M"
        case quarter = "3M"
        case year = "1Y"
        case all = "All"

        var id: Self { self }

        var days: Int? {
            switch self {
            case .week: 7
            case .month: 30
            case .quarter: 91
            case .year: 365
            case .all: nil
            }
        }

        var title: String {
            switch self {
            case .week: String(localized: "1W")
            case .month: String(localized: "1M")
            case .quarter: String(localized: "3M")
            case .year: String(localized: "1Y")
            case .all: String(localized: "All")
            }
        }

        var label: String {
            switch self {
            case .week: String(localized: "this week")
            case .month: String(localized: "this month")
            case .quarter: String(localized: "in 3 months")
            case .year: String(localized: "this year")
            case .all: String(localized: "all time")
            }
        }

        var heading: String {
            switch self {
            case .week: String(localized: "This Week")
            case .month: String(localized: "This Month")
            case .quarter: String(localized: "In 3 Months")
            case .year: String(localized: "This Year")
            case .all: String(localized: "All Time (spins)", defaultValue: "All Time")
            }
        }
    }

    static func points(_ days: [Dashboard.SpinDay], calendar: Calendar = gregorian) -> [SpinPoint] {
        var dated: [(Date, Int)] = []
        for day in days {
            let parts = day.date.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                  let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
            else { continue }
            dated.append((date, max(0, day.spins)))
        }
        dated.sort { $0.0 < $1.0 }

        var out: [SpinPoint] = []
        var previous: Int?
        for (date, total) in dated {
            out.append(SpinPoint(date: date, total: total, gained: previous.map { max(0, total - $0) } ?? 0))
            previous = total
        }
        return out
    }

    /// Nil for all of it. Today counts as one of its days: 1W is today and the six before it.
    static func firstDay(of range: Range, now: Date, calendar: Calendar = gregorian) -> Date? {
        guard let days = range.days else { return nil }
        return calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now))
    }

    static func points(_ points: [SpinPoint], in range: Range, now: Date, calendar: Calendar = gregorian) -> [SpinPoint] {
        guard let start = firstDay(of: range, now: now, calendar: calendar) else { return points }
        return points.filter { $0.date >= start }
    }

    /// The last total less the one standing when the range began (the last day before it, else its own first day).
    static func gained(_ points: [SpinPoint], in range: Range, now: Date, calendar: Calendar = gregorian) -> Int {
        guard let last = points.last else { return 0 }
        guard let start = firstDay(of: range, now: now, calendar: calendar) else {
            return max(0, last.total - (points.first?.total ?? last.total))
        }
        let base = points.last(where: { $0.date < start }) ?? points.first(where: { $0.date >= start }) ?? last
        return max(0, last.total - base.total)
    }
}

// MARK: - Leaderboard

struct Leaderboard: Decodable, Equatable {
    /// One board per game, and today's Daily Tower under Tower: the site's tower_daily, each player's best run today (the day turns at 3 AM Eastern).
    enum Board: String, CaseIterable, Identifiable {
        case spin, flappy, tower, goop
        case towerDaily = "tower_daily"

        var id: String { rawValue }

        init(_ game: Game) {
            switch game {
            case .spin: self = .spin
            case .flappy: self = .flappy
            case .tower: self = .tower
            case .goop: self = .goop
            }
        }

        /// Whose colours it takes, and whose Game Center board.
        var game: Game {
            switch self {
            case .spin: .spin
            case .flappy: .flappy
            case .tower, .towerDaily: .tower
            case .goop: .goop
            }
        }
    }

    struct Row: Decodable, Equatable, Identifiable {
        var rank = 0
        var uuid = ""
        var username = ""
        var pfp: String?
        var defaultPfp = false
        /// A private profile keeps its place and name, but not its numbers.
        var isPrivate = false
        var score: Int?
        var ascends: Int?
        var prestige: Int?
        var recent: Int?
        /// Goop's Galaxy's furthest level.
        var level: Int?

        var id: String { "\(rank)-\(uuid)" }

        enum CodingKeys: String, CodingKey {
            case rank, username, pfp, score, ascends, prestige, recent, level
            case uuid = "id"
            case defaultPfp = "default_pfp"
            case isPrivate = "private"
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            rank = c.lenient(.rank, 0)
            uuid = c.lenient(.uuid, "")
            username = c.lenient(.username, "")
            pfp = try? c.decodeIfPresent(String.self, forKey: .pfp)
            defaultPfp = c.lenient(.defaultPfp, false)
            isPrivate = c.lenient(.isPrivate, false)
            score = try? c.decodeIfPresent(Int.self, forKey: .score)
            ascends = try? c.decodeIfPresent(Int.self, forKey: .ascends)
            prestige = try? c.decodeIfPresent(Int.self, forKey: .prestige)
            recent = try? c.decodeIfPresent(Int.self, forKey: .recent)
            level = try? c.decodeIfPresent(Int.self, forKey: .level)
        }

        var pictureURL: URL? { SiteURLs.resolve(pfp) }

        /// As the site's leaderboard.js writes it.
        func details(for board: Board) -> [String] {
            if isPrivate { return [String(localized: "Private Profile")] }
            switch board {
            case .spin:
                var bits: [String] = []
                if let ascends, ascends > 0 {
                    bits.append(String(localized: "\(ascends) ascensions"))
                }
                if let prestige, prestige > 0 { bits.append(String(localized: "Prestige \(prestige.formatted())")) }
                return bits
            case .flappy:
                guard let recent, recent > 0 else { return [] }
                return [String(localized: "Last run: \(recent.formatted())")]
            case .tower:
                guard let recent, recent > 0 else { return [] }
                return [String(localized: "Last run: \(recent) floors")]
            case .towerDaily:
                return []
            case .goop:
                guard let level, level > 0 else { return [] }
                return [String(localized: "Reached level \(level.formatted())")]
            }
        }
    }

    var spin: [Row] = []
    var flappy: [Row] = []
    var tower: [Row] = []
    var towerDaily: [Row] = []
    var goop: [Row] = []
    /// The day towerDaily is for (20261216), and the player's best on it: nil when they haven't played it today.
    var dailyDay = 0
    var dailyBest: Int?
    /// To mark their row.
    var you = ""
    /// Where the player stands on each board ("spin", "flappy", "tower", "tower_daily", "goop"), however far down: the boards themselves stop at ten. Missing for a board they're not on, and from a site that doesn't send it yet.
    var places: [String: Int] = [:]
    /// "friends" when it ranks only the player and their friends (?friends=1).
    var scope = ""
    var isFriends: Bool { scope == "friends" }
    /// Unix time.
    var generated = 0
    /// How old the build was when sent, and how long builds last.
    var age = 0
    var ttl = 45

    enum CodingKeys: String, CodingKey {
        case spin, flappy, tower, goop, you, places, scope, generated, age, ttl
        case towerDaily = "tower_daily"
        case dailyDay = "daily_day"
        case dailyBest = "daily_best"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        spin = c.lenient(.spin, [])
        flappy = c.lenient(.flappy, [])
        tower = c.lenient(.tower, [])
        towerDaily = c.lenient(.towerDaily, [])
        goop = c.lenient(.goop, [])
        dailyDay = c.lenient(.dailyDay, 0)
        dailyBest = try? c.decodeIfPresent(Int.self, forKey: .dailyBest)
        you = c.lenient(.you, "")
        // Nulls (not on that board) are left out rather than failing the lot, and a place sent as "142" or {"rank":142} still counts.
        places = c.lenient(.places, [String: Place]()).compactMapValues(\.value)
        scope = c.lenient(.scope, "")
        generated = c.lenient(.generated, 0)
        age = c.lenient(.age, 0)
        ttl = c.lenient(.ttl, 45)
    }

    private struct Place: Decodable {
        var value: Int?

        enum Keys: String, CodingKey { case rank, place }

        init(from decoder: Decoder) throws {
            if let c = try? decoder.singleValueContainer() {
                if let n = try? c.decode(Int.self) { value = n; return }
                if let d = try? c.decode(Double.self) { value = Int(exactly: d.rounded(.down)); return }
                if let s = try? c.decode(String.self) { value = Int(s.trimmingCharacters(in: .whitespaces)); return }
            }
            if let c = try? decoder.container(keyedBy: Keys.self) {
                value = (try? c.decode(Place.self, forKey: .rank))?.value
                    ?? (try? c.decode(Place.self, forKey: .place))?.value
            }
        }
    }

    func rows(for board: Board) -> [Row] {
        switch board {
        case .spin: spin
        case .flappy: flappy
        case .tower: tower
        case .towerDaily: towerDaily
        case .goop: goop
        }
    }

    func isYou(_ row: Row) -> Bool {
        !you.isEmpty && row.uuid.lowercased() == you.lowercased()
    }

    /// Their row's when the board lists them, else the site's count; nil when they aren't on it.
    func place(on board: Board) -> Int? {
        if let row = rows(for: board).first(where: isYou) { return row.rank }
        return places[board.rawValue].flatMap { $0 > 0 ? $0 : nil }
    }

    /// For a board that doesn't list them: their place from the site and numbers from the dashboard. Nil when listed, or the site has no place for them (exempt, or never played).
    func ownRow(for board: Board, dashboard: Dashboard?) -> Row? {
        guard let dashboard, !rows(for: board).contains(where: isYou),
              let rank = places[board.rawValue], rank > 0 else { return nil }
        // The dashboard has no Daily Tower best: it comes with the boards.
        if board == .towerDaily && dailyBest == nil { return nil }
        var row = Row()
        row.rank = rank
        row.uuid = you.isEmpty ? dashboard.account.uuid : you
        row.username = dashboard.account.username
        row.pfp = dashboard.account.pfp
        switch board {
        case .spin:
            row.score = dashboard.leaderboardScore(for: .spin)
            row.ascends = dashboard.spin.ascends
            row.prestige = dashboard.spin.prestige
        case .flappy, .tower:
            row.score = dashboard.leaderboardScore(for: board.game)
            row.recent = dashboard.score(for: board.game)?.recent
        case .towerDaily:
            row.score = dailyBest
        case .goop:
            row.score = dashboard.leaderboardScore(for: .goop)
            row.level = dashboard.goop.furthest
        }
        return row
    }

    var generatedAt: Date? {
        generated > 0 ? Date(timeIntervalSince1970: TimeInterval(generated)) : nil
    }

    /// Kept between 15 seconds and 2 minutes, as leaderboard.js paces itself.
    var pollInterval: TimeInterval {
        min(120, max(15, TimeInterval(ttl) - TimeInterval(age) + 2))
    }

    static func unit(for board: Board, count: Int = 0) -> String {
        // Shown apart from its number, so the catalog can't pick the plural.
        let one = count == 1
        return switch board {
        // "Spin" is also the game's name, which stays as it is.
        case .spin: one ? String(localized: "Spin (count)", defaultValue: "Spin") : String(localized: "Spins")
        case .flappy, .goop: one ? String(localized: "Point") : String(localized: "Points")
        case .tower, .towerDaily: one ? String(localized: "Floor") : String(localized: "Floors")
        }
    }
}

enum PumpkinSeason {
    static func contains(_ date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let month = calendar.component(.month, from: date)
        return month == 9 || month == 10
    }

    static var isNow: Bool { contains(.now) }
}

/// What /v2/app/daily.php answers a claim with: peppers paid (0 when already claimed, perhaps on another device), the balance after, and the reward as it stands.
struct DailyClaim: Decodable, Equatable {
    var granted = 0
    var peppers: Int?
    var daily: Dashboard.Daily

    /// For VoiceOver and Siri.
    var spoken: String {
        guard granted > 0 else { return String(localized: "Today's reward is already yours. Come back tomorrow!") }
        let streak = daily.streak > 1 ? " " + String(localized: "That's a \(daily.streak)-day streak.") : ""
        return String(localized: "Claimed \(granted) peppers.") + streak
    }

    enum CodingKeys: String, CodingKey { case granted, peppers, daily }

    init(granted: Int, peppers: Int?, daily: Dashboard.Daily) {
        self.granted = granted
        self.peppers = peppers
        self.daily = daily
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        granted = c.lenient(.granted, 0)
        peppers = try? c.decodeIfPresent(Int.self, forKey: .peppers)
        daily = try c.decode(Dashboard.Daily.self, forKey: .daily)
    }
}
