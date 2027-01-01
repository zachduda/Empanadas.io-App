import XCTest
@testable import Empanadas

final class DashboardTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private var newYork: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func day(_ text: String) -> Date {
        let parts = text.split(separator: "-").map { Int($0)! }
        return newYork.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))!
    }

    // MARK: - Dashboard

    func testReadsTheDashboardAnswer() throws {
        let dashboard = try decode(Dashboard.self, """
            {"ok":true,"api":1,
             "account":{"username":"tester","uuid":"ab-12","pfp":"/Content/Images/ProfilePics/lg/me.jpeg",
                        "has_custom_pfp":true,"email_verified":false,"days":9},
             "peppers":12,"pumpkins":4,"pumpkin_season":true,
             "spin":{"lifetime":280000,"prestige":3,"ascends":1,"spins":50000,"progress":2.5},
             "flappy":{"high":40,"recent":10,"played":9,"progress":25.0},
             "tower":{"high":0,"recent":0,"played":0,"progress":0},
             "xp":{"total":10500,"rank":"Seasoned Empanada","icon":"💎","next":null,"next_rank":null,"progress":100.0},
             "friends":{"total":3,"online":1,"pending":2,"list":[
                {"username":"pal","uuid":"cd-34","pfp":"/x.png","default_pfp":false,"state":"online","label":"Online"}]},
             "spin_history":[{"date":"2026-10-09","spins":279000},{"date":"2026-10-10","spins":280000}],
             "generated":1760000000}
            """)
        XCTAssertEqual(dashboard.account.username, "tester")
        XCTAssertFalse(dashboard.account.emailVerified)
        XCTAssertEqual(dashboard.account.days, 9)
        XCTAssertEqual(dashboard.pictureURL?.absoluteString, "https://empanadas.io/Content/Images/ProfilePics/lg/me.jpeg")
        XCTAssertEqual(dashboard.peppers, 12)
        XCTAssertEqual(dashboard.pumpkins, 4)
        XCTAssertEqual(dashboard.spin.lifetime, 280000)
        XCTAssertEqual(dashboard.spin.progress, 2.5, accuracy: 0.001)
        XCTAssertEqual(dashboard.flappy.high, 40)
        XCTAssertEqual(dashboard.score(for: .flappy)?.progress ?? 0, 25, accuracy: 0.001)
        XCTAssertNil(dashboard.score(for: .spin), "spin has its own numbers")
        XCTAssertEqual(dashboard.tower.progress, 0, accuracy: 0.001, "a whole number decodes as a progress too")
        XCTAssertEqual(dashboard.xp.icon, "💎")
        XCTAssertNil(dashboard.xp.next, "the top rank has nowhere to go")
        XCTAssertEqual(dashboard.friends.pending, 2)
        XCTAssertEqual(dashboard.friends.list.first?.state, "online")
        XCTAssertEqual(dashboard.spinHistory.count, 2)
    }

    // MARK: - Daily reward

    func testReadsTheDailyReward() throws {
        let dashboard = try decode(Dashboard.self, """
            {"ok":true,"account":{"username":"tester"},
             "daily":{"claimed":true,"streak":8,"day":8,"reward":50,"tomorrow":50,"best":12,"total":30,
                      "week":[{"day":2,"reward":10,"done":true,"today":false},
                              {"day":8,"reward":50,"done":true,"today":true}],
                      "base_reward":10,"streak_reward":50,"streak_days":7,"next_in":3600}}
            """)
        let daily = try XCTUnwrap(dashboard.daily)
        XCTAssertTrue(daily.claimed)
        XCTAssertEqual(daily.streak, 8)
        XCTAssertEqual(daily.reward, 50)
        XCTAssertEqual(daily.best, 12)
        XCTAssertEqual(daily.week.count, 2)
        XCTAssertEqual(daily.week.last?.day, 8)
        XCTAssertTrue(daily.week.last?.today ?? false)
        XCTAssertEqual(daily.nextIn, 3600)
        XCTAssertTrue(daily.isOnFire, "a week in, every day pays the streak reward")
    }

    func testTheCardShowsFiveDaysAroundToday() {
        func shown(first: Int, today: Int) -> [Int] {
            var daily = Dashboard.Daily()
            daily.week = (first..<first + 7).map { .init(day: $0, reward: 10, done: $0 < today, today: $0 == today) }
            return daily.shownDays().map(\.day)
        }
        XCTAssertEqual(shown(first: 1, today: 1), [1, 2, 3, 4, 5])
        XCTAssertEqual(shown(first: 1, today: 3), [2, 3, 4, 5, 6])
        XCTAssertEqual(shown(first: 1, today: 4), [3, 4, 5, 6, 7])
        XCTAssertEqual(shown(first: 1, today: 7), [3, 4, 5, 6, 7])
        XCTAssertEqual(shown(first: 15, today: 21), [17, 18, 19, 20, 21])
    }

    func testADashboardWithoutTheDailyRewardHasNoCard() throws {
        let dashboard = try decode(Dashboard.self, #"{"ok":true,"account":{"username":"new"},"daily":null}"#)
        XCTAssertNil(dashboard.daily)
        let older = try decode(Dashboard.self, #"{"ok":true,"account":{"username":"new"}}"#)
        XCTAssertNil(older.daily, "a site from before the daily reward")
    }

    func testTheDailyRewardIsDueAgainOnceTheDayTurnsOver() throws {
        var daily = Dashboard.Daily()
        daily.claimed = true
        daily.nextIn = 600
        let asOf = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(daily.isDueAgain(asOf: asOf, now: asOf.addingTimeInterval(599)))
        XCTAssertTrue(daily.isDueAgain(asOf: asOf, now: asOf.addingTimeInterval(600)))
        XCTAssertEqual(daily.nextRewardAt(asOf: asOf), asOf.addingTimeInterval(600))
        XCTAssertFalse(daily.isDueAgain(asOf: nil), "no answer, no clock to go by")
        daily.claimed = false
        XCTAssertFalse(daily.isDueAgain(asOf: asOf, now: asOf.addingTimeInterval(9999)), "not claimed is just due")
    }

    func testTheStreaksDayMovesOnWithTheClock() {
        let asOf = Date(timeIntervalSince1970: 1_000_000)
        var daily = Dashboard.Daily()
        daily.claimed = true
        daily.streak = 5
        daily.day = 5
        daily.nextIn = 600
        XCTAssertEqual(daily.currentDay(asOf: asOf, now: asOf), 5)
        XCTAssertEqual(daily.currentDay(asOf: asOf, now: asOf.addingTimeInterval(600)), 6, "a new day, not claimed yet")
        XCTAssertEqual(daily.currentDay(asOf: asOf, now: asOf.addingTimeInterval(600 + 86400)), 1, "missed one: from the start")
    }

    func testAnOldCopyKnowsTheStreakWentOut() throws {
        let asOf = Date(timeIntervalSince1970: 1_000_000)
        var claimed = Dashboard.Daily()
        claimed.claimed = true
        claimed.streak = 8
        claimed.nextIn = 600
        XCTAssertFalse(claimed.isLapsed(asOf: asOf, now: asOf.addingTimeInterval(600)), "the next day: due, still on")
        XCTAssertTrue(claimed.isLapsed(asOf: asOf, now: asOf.addingTimeInterval(600 + 86400)), "a whole day unclaimed: out")
        var open = Dashboard.Daily()
        open.streak = 3
        open.resetsIn = 900
        XCTAssertFalse(open.isLapsed(asOf: asOf, now: asOf.addingTimeInterval(899)))
        XCTAssertTrue(open.isLapsed(asOf: asOf, now: asOf.addingTimeInterval(900)), "today went by unclaimed")
        open.streak = 0
        XCTAssertFalse(open.isLapsed(asOf: asOf, now: asOf.addingTimeInterval(9999)), "no streak to lose")
        let decoded = try decode(Dashboard.self, #"{"ok":true,"account":{"username":"t"},"daily":{"claimed":false,"week":[],"resets_in":42}}"#)
        XCTAssertEqual(decoded.daily?.resetsIn, 42)
    }

    func testAClaimPaysAndSaysWhatItPaid() throws {
        let claim = try AccountAPI.dailyClaimReply(Data("""
            {"ok":true,"api":1,"granted":10,"peppers":138,
             "daily":{"claimed":true,"streak":5,"day":5,"reward":10,"tomorrow":10,"week":[]}}
            """.utf8), status: 200)
        XCTAssertEqual(claim.granted, 10)
        XCTAssertEqual(claim.peppers, 138)
        XCTAssertTrue(claim.daily.claimed)
        XCTAssertEqual(claim.daily.streak, 5)
    }

    func testAClaimAlreadyMadeTodayPaysNothing() throws {
        let claim = try AccountAPI.dailyClaimReply(Data("""
            {"ok":false,"api":1,"reason":"claimed","daily":{"claimed":true,"streak":3,"day":3,"week":[]}}
            """.utf8), status: 409)
        XCTAssertEqual(claim.granted, 0)
        XCTAssertNil(claim.peppers)
        XCTAssertEqual(claim.daily.streak, 3)
    }

    func testAClaimRefusedSaysWhy() {
        XCTAssertThrowsError(try AccountAPI.dailyClaimReply(Data(#"{"ok":false,"api":1,"reason":"csrf"}"#.utf8), status: 403)) {
            XCTAssertEqual($0 as? AccountError, .staleToken, "asked again with a fresh token")
        }
        XCTAssertThrowsError(try AccountAPI.dailyClaimReply(Data(#"{"ok":false,"api":1,"reason":"no_session"}"#.utf8), status: 401)) {
            XCTAssertEqual($0 as? AccountError, .signedOut)
        }
        XCTAssertThrowsError(try AccountAPI.dailyClaimReply(Data("<html>".utf8), status: 404)) {
            XCTAssertEqual($0 as? AccountError, .unavailable("HTTP 404"), "a site without the endpoint")
        }
    }

    func testABareDashboardStillLoads() throws {
        let dashboard = try decode(Dashboard.self, #"{"ok":true,"account":{"username":"new"}}"#)
        XCTAssertEqual(dashboard.account.username, "new")
        XCTAssertTrue(dashboard.account.emailVerified, "no nudge on a guess")
        XCTAssertNil(dashboard.pictureURL)
        XCTAssertEqual(dashboard.spin.lifetime, 0)
        XCTAssertEqual(dashboard.friends.list, [])
        XCTAssertEqual(dashboard.spinHistory, [])
    }

    func testOneBadChartDayDoesNotTakeTheRest() throws {
        let dashboard = try decode(Dashboard.self, """
            {"account":{"username":"x"},"spin_history":[
              {"date":"2026-10-01","spins":5},{"date":3},{"spins":"lots"}]}
            """)
        XCTAssertEqual(dashboard.spinHistory, [Dashboard.SpinDay(date: "2026-10-01", spins: 5)])
    }

    func testADashboardWithoutAnAccountIsNotOne() {
        XCTAssertThrowsError(try decode(Dashboard.self, #"{"ok":true,"peppers":3}"#))
    }

    // MARK: - The Games tab

    // MARK: - Whose dashboard

    func testADashboardBelongsToTheAccountSignedInTo() throws {
        let dashboard = try decode(Dashboard.self, #"{"ok":true,"api":1,"account":{"username":"Tester"}}"#)
        XCTAssertTrue(DashboardModel.belongs(dashboard, to: "Tester"))
        XCTAssertTrue(DashboardModel.belongs(dashboard, to: "tester"))
        XCTAssertFalse(DashboardModel.belongs(dashboard, to: "someoneelse"))
    }

    func testTheSignInSaysWhichAccount() {
        let reply = Data(#"{"ok":true,"api":1,"account":{"username":"tester"}}"#.utf8)
        XCTAssertEqual(AccountAPI.signedInUsername(reply), "tester")
        XCTAssertNil(AccountAPI.signedInUsername(Data(#"{"ok":true,"api":1}"#.utf8)))
        XCTAssertNil(AccountAPI.signedInUsername(Data(#"{"ok":true,"api":1,"account":{"username":""}}"#.utf8)))
        XCTAssertNil(AccountAPI.signedInUsername(Data("not json".utf8)))
    }

    func testThreeNumbersUnderEachGame() throws {
        let dashboard = try decode(Dashboard.self, """
            {"account":{"username":"tester"},
             "spin":{"lifetime":280412,"prestige":37,"ascends":2,"spins":51000},
             "flappy":{"high":41,"recent":23,"played":96},
             "tower":{"high":18,"recent":12,"played":40},
             "goop":{"high":4200,"recent":900,"played":6,"furthest":9,"rats":310}}
            """)
        XCTAssertEqual(dashboard.quickStats(for: .spin), [
            GameStat(label: "Spins", value: 280412), GameStat(label: "Prestige", value: 37),
            GameStat(label: "Ascensions", value: 2),
        ], "lifetime spins, not this prestige's")
        XCTAssertEqual(dashboard.quickStats(for: .flappy), [
            GameStat(label: "Best", value: 41), GameStat(label: "Last", value: 23), GameStat(label: "Rounds", value: 96),
        ])
        XCTAssertEqual(dashboard.quickStats(for: .tower), [
            GameStat(label: "Tallest", value: 18), GameStat(label: "Last", value: 12), GameStat(label: "Runs", value: 40),
        ])
        XCTAssertEqual(dashboard.games, Game.allCases)
        XCTAssertEqual(dashboard.quickStats(for: .goop), [
            GameStat(label: "Best", value: 4200), GameStat(label: "Furthest", value: 9), GameStat(label: "Runs", value: 6),
        ])
    }

    func testAGameNeverPlayedAnywhere() throws {
        let new = try decode(Dashboard.self, #"{"account":{"username":"new"},"spin":{"prestige":1}}"#)
        XCTAssertFalse(new.hasPlayed(.spin), "every account starts at prestige 1")
        XCTAssertFalse(new.hasPlayed(.flappy))
        XCTAssertFalse(new.hasPlayed(.tower))
        XCTAssertFalse(new.hasPlayed(.goop), "nor on a site from before it")
        XCTAssertEqual(new.games, [.spin, .flappy, .tower], "early access: hidden unless the site sends it")

        let played = try decode(Dashboard.self, """
            {"account":{"username":"x"},"spin":{"lifetime":3},"flappy":{"played":1},"tower":{"high":2}}
            """)
        XCTAssertTrue(played.hasPlayed(.spin))
        XCTAssertTrue(played.hasPlayed(.flappy), "a round that scored nothing still counts")
        XCTAssertTrue(played.hasPlayed(.tower))
    }

    func testBigNumbersAreShortenedToFitThreeAcross() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(GameStat.format(41, locale: english), "41")
        XCTAssertEqual(GameStat.format(9_999, locale: english), "9,999", "whole while it fits")
        XCTAssertEqual(GameStat.format(280_412, locale: english), "280K")
        XCTAssertEqual(GameStat.format(1_234_567, locale: english), "1.2M")
        XCTAssertFalse(GameStat.format(.min, locale: english).isEmpty)
    }

    // MARK: - Spin Progress chart

    func testOnePointADayInDateOrderWithWhatEachEarned() {
        let points = SpinHistory.points([
            .init(date: "2026-10-01", spins: 100),
            .init(date: "2026-10-03", spins: 150),
            .init(date: "2026-10-02", spins: 120),
            .init(date: "yesterday", spins: 999),
        ], calendar: newYork)
        XCTAssertEqual(points.map(\.date), [day("2026-10-01"), day("2026-10-02"), day("2026-10-03")])
        XCTAssertEqual(points.map(\.total), [100, 120, 150])
        XCTAssertEqual(points.map(\.gained), [0, 20, 30])
    }

    func testDatesAreGregorianWhateverTheDevicesCalendar() throws {
        XCTAssertEqual(SpinHistory.gregorian.identifier, .gregorian)
        let point = try XCTUnwrap(SpinHistory.points([.init(date: "2026-10-01", spins: 100)]).first)
        XCTAssertEqual(point.date.timeIntervalSince(day("2026-10-01")), 0, accuracy: 86400)
    }

    func testANewTotalBelowTheLastEarnsNothingRatherThanLess() {
        let points = SpinHistory.points([.init(date: "2026-10-01", spins: 100), .init(date: "2026-10-02", spins: 90)],
                                        calendar: newYork)
        XCTAssertEqual(points.map(\.gained), [0, 0])
    }

    func testRangesAndWhatWasEarnedInThem() {
        let points = SpinHistory.points([
            .init(date: "2026-08-01", spins: 10),
            .init(date: "2026-10-01", spins: 100),
            .init(date: "2026-10-05", spins: 160),
            .init(date: "2026-10-10", spins: 200),
        ], calendar: newYork)
        let now = day("2026-10-10")

        let week = SpinHistory.points(points, in: .week, now: now, calendar: newYork)
        XCTAssertEqual(week.map(\.total), [160, 200])
        XCTAssertEqual(SpinHistory.gained(points, in: .week, now: now, calendar: newYork), 100)
        XCTAssertEqual(SpinHistory.points(points, in: .month, now: now, calendar: newYork).count, 3)
        XCTAssertEqual(SpinHistory.points(points, in: .all, now: now, calendar: newYork).count, 4)
        XCTAssertEqual(SpinHistory.gained(points, in: .all, now: now, calendar: newYork), 190)
        XCTAssertEqual(SpinHistory.gained([], in: .month, now: now, calendar: newYork), 0)
    }

    func testAWeekIsSevenDaysTodayIncluded() {
        let points = SpinHistory.points([
            .init(date: "2026-10-03", spins: 100),
            .init(date: "2026-10-04", spins: 110),
            .init(date: "2026-10-10", spins: 200),
        ], calendar: newYork)
        let now = day("2026-10-10")

        XCTAssertEqual(SpinHistory.points(points, in: .week, now: now, calendar: newYork).map(\.total), [110, 200])
        XCTAssertEqual(SpinHistory.gained(points, in: .week, now: now, calendar: newYork), 100)
    }

    // MARK: - Leaderboard

    private let boardJSON = """
        {"ok":true,"api":1,
         "spin":[
           {"rank":1,"id":"AB12","username":"top","pfp":"/Content/Images/ProfilePics/sm/a.jpeg",
            "default_pfp":false,"private":false,"score":5000,"ascends":2,"prestige":7},
           {"rank":2,"id":"cd34","username":"shy","pfp":"/Content/Images/defaultpfp.png",
            "default_pfp":true,"private":true}],
         "flappy":[{"rank":1,"id":"ef56","username":"bird","private":false,"score":80,"recent":12}],
         "tower":[{"rank":1,"id":"gh78","username":"stack","private":false,"score":30,"recent":1}],
         "you":"ab12","places":{"spin":3,"flappy":142,"tower":null},
         "generated":1760000000,"age":10,"ttl":45}
        """

    func testReadsTheLeaderboardAnswer() throws {
        let board = try decode(Leaderboard.self, boardJSON)
        let top = try XCTUnwrap(board.rows(for: .spin).first)
        XCTAssertEqual(top.uuid, "AB12")
        XCTAssertEqual(top.score, 5000)
        XCTAssertTrue(board.isYou(top), "matched without regard to case, as leaderboard.js does")
        XCTAssertEqual(top.details(for: .spin), ["2 ascensions", "Prestige 7"])
        XCTAssertEqual(top.pictureURL?.absoluteString, "https://empanadas.io/Content/Images/ProfilePics/sm/a.jpeg")

        let shy = board.rows(for: .spin)[1]
        XCTAssertTrue(shy.isPrivate)
        XCTAssertNil(shy.score, "a private profile has no score to show")
        XCTAssertEqual(shy.details(for: .spin), ["Private Profile"])
        XCTAssertFalse(board.isYou(shy))

        XCTAssertEqual(board.rows(for: .flappy).first?.details(for: .flappy), ["Last run: 12"])
        XCTAssertEqual(board.rows(for: .tower).first?.details(for: .tower), ["Last run: 1 floor"])
        XCTAssertEqual(board.generatedAt, Date(timeIntervalSince1970: 1_760_000_000))
    }

    func testTheBoardIsAskedForAgainWhenTheSiteHasANewOne() throws {
        XCTAssertEqual(try decode(Leaderboard.self, boardJSON).pollInterval, 37, "45 - 10, and a little")
        XCTAssertEqual(try decode(Leaderboard.self, #"{"ttl":45,"age":44}"#).pollInterval, 15, "never sooner")
        XCTAssertEqual(try decode(Leaderboard.self, #"{"ttl":600,"age":0}"#).pollInterval, 120, "never later")
        XCTAssertEqual(try decode(Leaderboard.self, #"{"ttl":9223372036854775807,"age":-1}"#).pollInterval, 120)
    }

    func testTheBannerHasThePlayersPlaceBelowTheTopTen() throws {
        let board = try decode(Leaderboard.self, boardJSON)
        XCTAssertEqual(board.place(on: .spin), 1, "their row's rank, when the board lists them")
        XCTAssertEqual(board.place(on: .flappy), 142, "the site's count, below the ten listed")
        XCTAssertNil(board.place(on: .tower), "not on the tower board")
        XCTAssertNil(try decode(Leaderboard.self, #"{"places":"nope"}"#).place(on: .spin),
                     "a site without places reads as not placed")
    }

    func testPlacesAreReadHoweverTheSiteWritesThem() throws {
        let board = try decode(Leaderboard.self,
                               #"{"places":{"spin":"142","flappy":{"rank":7},"tower":12.0}}"#)
        XCTAssertEqual(board.place(on: .spin), 142)
        XCTAssertEqual(board.place(on: .flappy), 7)
        XCTAssertEqual(board.place(on: .tower), 12)
    }

    func testThePlayerBelowTheTopTenGetsTheirOwnRow() throws {
        let board = try decode(Leaderboard.self, boardJSON)
        var dashboard = try decode(Dashboard.self, #"{"account":{"username":"me","uuid":"ab12"}}"#)
        dashboard.flappy.high = 40
        XCTAssertNil(board.ownRow(for: .spin, dashboard: dashboard), "already listed")
        let own = try XCTUnwrap(board.ownRow(for: .flappy, dashboard: dashboard))
        XCTAssertEqual(own.rank, 142)
        XCTAssertEqual(own.score, 40)
        XCTAssertTrue(board.isYou(own))
        XCTAssertNil(board.ownRow(for: .tower, dashboard: dashboard), "no place on Tower")
        let exempt = try decode(Leaderboard.self, #"{"you":"ab12","places":{"spin":null}}"#)
        XCTAssertNil(exempt.ownRow(for: .spin, dashboard: dashboard), "an exempt player gets no row")
    }

    func testReadsTodaysDailyTowerBoard() throws {
        let board = try decode(Leaderboard.self, #"""
            {"tower_daily":[{"rank":1,"id":"gh78","username":"stack","private":false,"score":64}],
             "daily_day":20261216,"daily_best":41,"you":"ab12","places":{"tower_daily":"9"}}
            """#)
        let top = try XCTUnwrap(board.rows(for: .towerDaily).first)
        XCTAssertEqual(top.score, 64)
        XCTAssertEqual(top.details(for: .towerDaily), [], "a day's best has no last run")
        XCTAssertEqual(board.dailyDay, 20_261_216)
        XCTAssertEqual(board.place(on: .towerDaily), 9)
        XCTAssertEqual(Leaderboard.unit(for: .towerDaily), "Floors")
        XCTAssertEqual(Leaderboard.unit(for: .tower, count: 1), "Floor")
        XCTAssertEqual(Leaderboard.Board.towerDaily.game, .tower, "in Tower's colours")
        XCTAssertEqual(Leaderboard.Board(.flappy), .flappy)

        let dashboard = try decode(Dashboard.self, #"{"account":{"username":"me","uuid":"ab12"}}"#)
        let own = try XCTUnwrap(board.ownRow(for: .towerDaily, dashboard: dashboard))
        XCTAssertEqual(own.rank, 9)
        XCTAssertEqual(own.score, 41, "today's best, from the boards: the dashboard has none")
        XCTAssertNil(own.recent)
        let noBest = try decode(Leaderboard.self, #"{"you":"ab12","places":{"tower_daily":9}}"#)
        XCTAssertNil(noBest.ownRow(for: .towerDaily, dashboard: dashboard), "no row without a score to show")
    }

    func testReadsGoopsBoard() throws {
        let board = try decode(Leaderboard.self, #"""
            {"goop":[{"rank":1,"id":"gh78","username":"cat","private":false,"score":98050,"level":18}],
             "you":"ab12","places":{"goop":12}}
            """#)
        XCTAssertEqual(board.rows(for: .goop).first?.details(for: .goop), ["Reached level 18"])
        XCTAssertEqual(Leaderboard.unit(for: .goop), "Points")
        let dashboard = try decode(Dashboard.self, #"{"account":{"username":"me"},"goop":{"high":4200,"furthest":9}}"#)
        let own = try XCTUnwrap(board.ownRow(for: .goop, dashboard: dashboard))
        XCTAssertEqual(own.rank, 12)
        XCTAssertEqual(own.score, 4200)
        XCTAssertEqual(own.details(for: .goop), ["Reached level 9"])
    }

    func testAnEmptyBoardIsNotAnError() throws {
        let board = try decode(Leaderboard.self, #"{"ok":true}"#)
        XCTAssertEqual(board.rows(for: .tower), [])
        XCTAssertEqual(board.rows(for: .towerDaily), [], "a site from before the Daily Tower's board")
        XCTAssertNil(board.dailyBest)
        XCTAssertNil(board.generatedAt)
        XCTAssertFalse(board.isYou(Leaderboard.Row()), "no player, no match")
    }

    // MARK: - Replies, URLs and offline copies

    func testIOSBodiesAndTheErrorsTheyStandFor() throws {
        let ok = Data(#"{"ok":true,"api":1}"#.utf8)
        XCTAssertEqual(try AccountAPI.nativeBody(ok, reply: AccountAPI.nativeReply(ok), status: 200), ok)

        let signedOut = Data(#"{"ok":false,"api":1,"reason":"no_session"}"#.utf8)
        XCTAssertThrowsError(try AccountAPI.nativeBody(signedOut, reply: AccountAPI.nativeReply(signedOut), status: 401)) {
            XCTAssertEqual($0 as? AccountError, .signedOut)
        }
        let busy = Data(#"{"ok":false,"api":1,"reason":"rate_limited"}"#.utf8)
        XCTAssertThrowsError(try AccountAPI.nativeBody(busy, reply: AccountAPI.nativeReply(busy), status: 429)) {
            XCTAssertEqual($0 as? AccountError, .rateLimited)
        }
        let broken = Data(#"{"ok":false,"api":1,"reason":"server_error"}"#.utf8)
        XCTAssertThrowsError(try AccountAPI.nativeBody(broken, reply: AccountAPI.nativeReply(broken), status: 500)) {
            XCTAssertEqual($0 as? AccountError, .unavailable("server_error"))
        }
        let nginx = Data("<html>404</html>".utf8)
        XCTAssertThrowsError(try AccountAPI.nativeBody(nginx, reply: AccountAPI.nativeReply(nginx), status: 404)) {
            XCTAssertEqual($0 as? AccountError, .unavailable("HTTP 404"), "an endpoint not deployed yet")
        }
        let limited = Data("<html>429 Too Many Requests</html>".utf8)
        XCTAssertThrowsError(try AccountAPI.nativeBody(limited, reply: AccountAPI.nativeReply(limited), status: 429)) {
            XCTAssertEqual($0 as? AccountError, .rateLimited)
        }
        let gateway = Data("<html>502 Bad Gateway</html>".utf8)
        XCTAssertThrowsError(try AccountAPI.nativeBody(gateway, reply: AccountAPI.nativeReply(gateway), status: 502)) {
            XCTAssertEqual($0 as? AccountError, .server(AccountAPI.serverErrorMessage(502)))
            XCTAssertTrue(($0 as? AccountError)?.localizedDescription.contains("502") == true,
                          "the status is shown, so a report says what went wrong")
        }
    }

    func testRetriesOnlyReadsThatFailedBeforeAnAnswer() {
        let read = URLRequest(url: SiteURLs.site)
        var change = read
        change.httpMethod = "POST"
        XCTAssertTrue(AccountAPI.isWorthRetrying(URLError(.notConnectedToInternet), read))
        XCTAssertTrue(AccountAPI.isWorthRetrying(URLError(.networkConnectionLost), read))
        XCTAssertFalse(AccountAPI.isWorthRetrying(URLError(.networkConnectionLost), change),
                       "a change may already have reached the site")
        XCTAssertTrue(AccountAPI.isWorthRetrying(URLError(.timedOut), read), "often a stale connection after a VPN reconnects")
        XCTAssertFalse(AccountAPI.isWorthRetrying(URLError(.cancelled), read))
        XCTAssertFalse(AccountAPI.isWorthRetrying(AccountError.signedOut, read))

        func reply(_ status: Int) -> HTTPURLResponse {
            HTTPURLResponse(url: SiteURLs.site, statusCode: status, httpVersion: nil, headerFields: nil)!
        }
        XCTAssertTrue(AccountAPI.isWorthRetrying(reply(502), read))
        XCTAssertTrue(AccountAPI.isWorthRetrying(reply(522), read))
        XCTAssertFalse(AccountAPI.isWorthRetrying(reply(502), change))
        XCTAssertFalse(AccountAPI.isWorthRetrying(reply(200), read))
        XCTAssertFalse(AccountAPI.isWorthRetrying(reply(404), read))
    }

    func testWebPagesTellServerErrorsFromChallenges() throws {
        func response(_ status: Int, _ url: String, headers: [String: String] = [:]) -> (HTTPURLResponse, URL) {
            let url = URL(string: url)!
            return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!, url)
        }
        let site = SiteURLs.terms.absoluteString
        var (r, u) = response(502, site)
        XCTAssertTrue(WebPage.isServerError(r, from: u))
        (r, u) = response(503, site, headers: ["cf-mitigated": "challenge"])
        XCTAssertFalse(WebPage.isServerError(r, from: u), "Cloudflare's check has to be drawn")
        (r, u) = response(404, site)
        XCTAssertFalse(WebPage.isServerError(r, from: u), "the site's own 404 page")
        (r, u) = response(500, "https://example.com/")
        XCTAssertFalse(WebPage.isServerError(r, from: u), "not the site")
    }

    func testTheSavedAccountHasNoToken() throws {
        let reply = Data("""
            {"ok":true,"account":{"username":"tester"},
             "settings":{"publicaccount":1,"starsign":1,"allownf":1,"analytics":1,"theme":0,
                         "promoemails":1,"otheremails":1,"recapemails":1,"newsignins":1},
             "csrf":"secret"}
            """.utf8)
        let saved = try JSONDecoder().decode(AccountSnapshot.self, from: AccountAPI.withoutToken(reply))
        XCTAssertEqual(saved.csrf, "", "still decodes, with nothing to send")
        XCTAssertEqual(saved.username, "tester")
        XCTAssertEqual(AccountAPI.withoutToken(Data("not json".utf8)), Data("not json".utf8))
    }

    func testPicturesAndProfileLinks() {
        XCTAssertEqual(SiteURLs.resolve("/Content/Images/a.png")?.absoluteString, "https://empanadas.io/Content/Images/a.png")
        XCTAssertEqual(SiteURLs.resolve("https://cdn.example/a.png")?.absoluteString, "https://cdn.example/a.png")
        XCTAssertNil(SiteURLs.resolve("http://example.com/a.png"), "never plain http")
        XCTAssertNil(SiteURLs.resolve(""))
        XCTAssertNil(SiteURLs.resolve(nil))
        XCTAssertEqual(SiteURLs.playerProfile(id: "AB-12").absoluteString, "https://empanadas.io/v2/profile/ab-12")
        XCTAssertEqual(SiteURLs.findFriends().absoluteString, "https://empanadas.io/v2/profile?search=1")
        XCTAssertEqual(SiteURLs.findFriends(id: "").absoluteString, "https://empanadas.io/v2/profile?search=1")
        XCTAssertEqual(SiteURLs.findFriends(id: "AB-12").absoluteString, "https://empanadas.io/v2/profile/ab-12?search=1",
                       "straight to the profile: the site's redirect from /v2/profile dropped ?search=1")
        XCTAssertEqual(SiteURLs.appDashboard.path(), "/v2/app/dashboard.php", "under /v2/, where the session cookie goes")
        XCTAssertEqual(SiteURLs.appLeaderboard.path(), "/v2/app/leaderboard.php")
    }

    @MainActor
    func testOfflineCopiesRoundTripAndGoAtSignOut() throws {
        OfflineStore.save(Data(boardJSON.utf8), as: .leaderboard)
        let saved = try XCTUnwrap(OfflineStore.load(Leaderboard.self, .leaderboard))
        XCTAssertEqual(saved.value.rows(for: .spin).count, 2)
        let savedAt = try XCTUnwrap(saved.savedAt)
        XCTAssertLessThan(Date().timeIntervalSince(savedAt), 60)

        OfflineStore.clear()
        XCTAssertNil(OfflineStore.load(.leaderboard))
    }

    @MainActor
    func testAnAnswerAskedForBeforeSignOutIsNotSaved() {
        let before = OfflineStore.generation
        OfflineStore.clear()
        OfflineStore.save(Data(boardJSON.utf8), as: .leaderboard, generation: before)
        XCTAssertNil(OfflineStore.load(.leaderboard), "the last account's, landing after the sign-out")

        OfflineStore.save(Data(boardJSON.utf8), as: .leaderboard, generation: OfflineStore.generation)
        XCTAssertNotNil(OfflineStore.load(.leaderboard))
        OfflineStore.clear()
    }

    func testPumpkinSeasonIsSeptemberAndOctoberInNewYork() throws {
        func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
            try XCTUnwrap(newYork.date(from: DateComponents(year: year, month: month, day: day,
                                                            hour: hour, minute: minute)))
        }
        XCTAssertFalse(PumpkinSeason.contains(try at(2026, 8, 31, 23, 59)))
        XCTAssertTrue(PumpkinSeason.contains(try at(2026, 9, 1, 0, 0)))
        XCTAssertTrue(PumpkinSeason.contains(try at(2026, 10, 15, 12)))
        // Already November in UTC, still October in New York.
        XCTAssertTrue(PumpkinSeason.contains(try at(2026, 10, 31, 23, 30)))
        XCTAssertFalse(PumpkinSeason.contains(try at(2026, 11, 1, 0, 0)))
        XCTAssertFalse(PumpkinSeason.contains(try at(2026, 11, 24, 12)))
        XCTAssertFalse(PumpkinSeason.contains(try at(2027, 2, 1, 12)))
    }

    func testWhichFailuresMeanNoConnection() {
        XCTAssertTrue(WebPage.isConnectionError(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)))
        XCTAssertTrue(WebPage.isConnectionError(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
        XCTAssertTrue(WebPage.isConnectionError(NSError(domain: NSURLErrorDomain, code: NSURLErrorSecureConnectionFailed)),
                      "a VPN or captive portal in the way")
        XCTAssertFalse(WebPage.isConnectionError(NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse)))
        XCTAssertFalse(WebPage.isConnectionError(NSError(domain: "WebKitErrorDomain", code: 102)))
    }

    // MARK: - Page colours

    func testPageColoursAsGetComputedStyleWritesThem() throws {
        let rgb = try XCTUnwrap(CSSColor("rgb(47, 49, 63)"))
        XCTAssertEqual(rgb.red, 47 / 255, accuracy: 0.0001)
        XCTAssertEqual(rgb.green, 49 / 255, accuracy: 0.0001)
        XCTAssertEqual(rgb.blue, 63 / 255, accuracy: 0.0001)
        XCTAssertEqual(rgb.alpha, 1)

        XCTAssertTrue(try XCTUnwrap(CSSColor("rgba(0, 0, 0, 0)")).isTransparent)
        XCTAssertEqual(try XCTUnwrap(CSSColor("rgb(47 49 63 / 50%)")).alpha, 0.5, accuracy: 0.0001)
        XCTAssertEqual(CSSColor("#2F313F"), CSSColor(red: 47 / 255, green: 49 / 255, blue: 63 / 255))
        XCTAssertEqual(CSSColor("#fff"), CSSColor(red: 1, green: 1, blue: 1))
        XCTAssertEqual(try XCTUnwrap(CSSColor("rgb(300, -4, 12)")).red, 1, "clamped")
    }

    /// Black text was unreadable on the first three in light mode.
    func testDarkPagesAndLightOnes() throws {
        XCTAssertTrue(try XCTUnwrap(CSSColor("rgb(41, 41, 42)")).isDark, "the site's dark theme")
        XCTAssertTrue(try XCTUnwrap(CSSColor("rgb(47, 49, 63)")).isDark, "Spin's dark theme")
        XCTAssertTrue(try XCTUnwrap(CSSColor("rgb(18, 37, 134)")).isDark, "the sign-in pages' navy, as bridge.js averages it")
        XCTAssertFalse(try XCTUnwrap(CSSColor("rgb(255, 255, 255)")).isDark, "the site's light theme")
        XCTAssertFalse(try XCTUnwrap(CSSColor("#f2f2f7")).isDark)
        XCTAssertEqual(CSSColor(red: 0, green: 0, blue: 0).luminance, 0, accuracy: 0.0001)
        XCTAssertEqual(CSSColor(red: 1, green: 1, blue: 1).luminance, 1, accuracy: 0.0001)
    }

    func testAnythingElseIsNotAColour() {
        XCTAssertNil(CSSColor("blue"))
        XCTAssertNil(CSSColor("rgb(1, 2)"))
        XCTAssertNil(CSSColor("rgb(a, b, c)"))
        XCTAssertNil(CSSColor("#12"))
        XCTAssertNil(CSSColor(""))
        XCTAssertNil(CSSColor("rgb(" + String(repeating: "1,", count: 50) + ")"))
    }
}
