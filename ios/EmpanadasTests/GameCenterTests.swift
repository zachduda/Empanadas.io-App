import XCTest
@testable import Empanadas

final class GameCenterTests: XCTestCase {
    func testEachGameHasItsOwnLeaderboard() {
        XCTAssertEqual(Game.spin.gameCenterLeaderboardID, "io.empanadas.app.leaderboard.spin",
                       "the ID in App Store Connect: a change here needs a new leaderboard there")
        XCTAssertEqual(Game.flappy.gameCenterLeaderboardID, "io.empanadas.app.leaderboard.flappy")
        XCTAssertEqual(Game.tower.gameCenterLeaderboardID, "io.empanadas.app.leaderboard.tower")
        XCTAssertEqual(Game.meownaut.gameCenterLeaderboardID, "io.empanadas.app.leaderboard.meownaut")
        XCTAssertEqual(Set(Game.allCases.map(\.gameCenterLeaderboardID)).count, Game.allCases.count)
    }

    func testTheScoresAreTheOnesTheSiteRanksBy() throws {
        let dashboard = try JSONDecoder().decode(Dashboard.self, from: Data("""
            {"account":{"username":"tester"},
             "spin":{"lifetime":280000,"prestige":3,"ascends":1,"spins":50000},
             "flappy":{"high":40,"recent":10,"played":9},
             "tower":{"high":12,"recent":3,"played":4},"meownaut":{"high":4200,"recent":90}}
            """.utf8))
        XCTAssertEqual(dashboard.leaderboardScore(for: .spin), 280000, "lifetime spins, not this prestige's")
        XCTAssertEqual(dashboard.leaderboardScore(for: .flappy), 40, "the best round, not the last")
        XCTAssertEqual(dashboard.leaderboardScore(for: .tower), 12)
        XCTAssertEqual(dashboard.leaderboardScore(for: .meownaut), 4200)
    }

    func testOnlyWhatChangedIsReported() {
        let reported = ["spin": 1000, "flappy": 40]
        XCTAssertEqual(GameCenter.due(["spin": 1000, "flappy": 40, "tower": 12], reported: reported),
                       ["tower": 12], "a refresh with nothing new sends nothing")
        XCTAssertEqual(GameCenter.due(["spin": 1500, "flappy": 40], reported: reported), ["spin": 1500])
        XCTAssertEqual(GameCenter.due(["spin": 900], reported: reported), ["spin": 900],
                       "another account's lower score still goes; Game Center keeps the best")
    }

    func testAGameNotPlayedYetIsNotReported() {
        XCTAssertEqual(GameCenter.due(["spin": 0, "flappy": 0, "tower": 3], reported: [:]), ["tower": 3])
    }

    // MARK: - Achievements

    func testEverySpinAchievementHasItsOwnID() {
        XCTAssertEqual(SpinAchievement.allCases.count, 29, "givea() in the site's _spin.js has 29")
        XCTAssertEqual(SpinAchievement.firstSpin.gameCenterID, "io.empanadas.app.achievement.spin.first_spin",
                       "the ID in App Store Connect: a change here needs a new achievement there")
        XCTAssertEqual(SpinAchievement(rawValue: "twentyfive_burnt"), .twentyFiveBurnt)
        let ids = SpinAchievement.allCases.map(\.gameCenterID)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertTrue(ids.allSatisfy { $0.count <= 100 }, "Game Center's limit on an ID")
    }

    func testTheDashboardListsTheUnlockedAchievements() throws {
        let dashboard = try JSONDecoder().decode(Dashboard.self, from: Data("""
            {"account":{"username":"tester"},
             "spin":{"lifetime":1200,"achievements":["first_spin","one_thousand","a_new_one"]}}
            """.utf8))
        XCTAssertEqual(dashboard.spin.achievements, ["first_spin", "one_thousand", "a_new_one"])
        XCTAssertEqual(dashboard.spin.achievements.compactMap(SpinAchievement.init(rawValue:)),
                       [.firstSpin, .oneThousand], "one the app does not know yet is left out")

        let older = try JSONDecoder().decode(Dashboard.self, from: Data("""
            {"account":{"username":"tester"},"spin":{"lifetime":1200}}
            """.utf8))
        XCTAssertEqual(older.spin.achievements, [], "a site without the list costs nothing else")
    }

    func testEachAchievementIsUnlockedOnce() {
        let first = SpinAchievement.firstSpin.gameCenterID
        let medal = SpinAchievement.firstMedal.gameCenterID
        XCTAssertEqual(GameCenter.due([first: false, medal: true], achieved: [first]), [medal: true])
        XCTAssertEqual(GameCenter.due([first: true], achieved: [first]), [:])
    }
}
