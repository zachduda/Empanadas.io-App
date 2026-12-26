import XCTest
@testable import Empanadas

final class FriendsAndStreakTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_760_000_000)

    private func dashboard() throws -> Dashboard {
        try JSONDecoder().decode(Dashboard.self, from: Data(#"""
            {"account":{"username":"me"},"peppers":50,"xp":{"total":900},"spin":{"lifetime":1200},"flappy":{"high":41},"tower":{"high":18}}
            """#.utf8))
    }

    private func friend(_ state: String = "friends", isPrivate: Bool = false) throws -> PlayerProfile {
        try JSONDecoder().decode(PlayerProfile.self, from: Data(#"""
            {"profile":{"username":"ana","private":\#(isPrivate)},"relationship":{"state":"\#(state)"},"xp":{"total":700},
             "stats":{"spin":{"lifetime":5000},"tower":{"high":25},"peppers":{"current":50}}}
            """#.utf8))
    }

    // MARK: Streak

    func testClaimedComesDueThenLapsesByItself() throws {
        var daily = Dashboard.Daily()
        daily.claimed = true
        daily.streak = 5
        daily.reward = 10
        daily.tomorrow = 30
        daily.nextIn = 3600
        let snapshot = try XCTUnwrap(HomeScreenWidget.streak(daily, asOf: now))
        XCTAssertEqual(snapshot.reward, 30, "what the next claim pays")
        XCTAssertEqual(snapshot.state(at: now), .claimed)
        XCTAssertEqual(snapshot.state(at: now.addingTimeInterval(3700)), .due)
        XCTAssertEqual(snapshot.streak(at: now.addingTimeInterval(3700)), 5)
        XCTAssertEqual(snapshot.state(at: now.addingTimeInterval(3700 + 86_400)), .lapsed)
        XCTAssertEqual(snapshot.streak(at: now.addingTimeInterval(3700 + 86_400)), 0)
        XCTAssertEqual(snapshot.changes(after: now).map { snapshot.state(at: $0) }, [.due, .lapsed], "an entry as each happens")
    }

    func testUnclaimedLapsesAtTheReset() throws {
        var daily = Dashboard.Daily()
        daily.streak = 3
        daily.resetsIn = 600
        let snapshot = try XCTUnwrap(HomeScreenWidget.streak(daily, asOf: now))
        XCTAssertEqual(snapshot.state(at: now), .due)
        XCTAssertEqual(snapshot.state(at: now.addingTimeInterval(700)), .lapsed)
        XCTAssertEqual(snapshot.changes(after: now).count, 1)
        XCTAssertNil(HomeScreenWidget.streak(nil, asOf: now), "a site without the reward")
        XCTAssertEqual(HomeScreenWidget.streak(daily, asOf: nil)?.state(at: now), .due)
    }

    func testARefreshASecondLaterIsTheSameSnapshot() {
        var first = Dashboard.Daily()
        first.claimed = true
        let reset = (now.timeIntervalSince1970 / 3600).rounded(.up) * 3600
        first.nextIn = Int(reset - now.timeIntervalSince1970)
        var second = first
        second.nextIn = first.nextIn! - 61
        XCTAssertEqual(HomeScreenWidget.streak(first, asOf: now)?.encoded(), HomeScreenWidget.streak(second, asOf: now.addingTimeInterval(60.4))?.encoded())
    }

    // MARK: Friends and boards on the Home Screen

    func testTheWidgetsAreLeftWhatTheAppSaw() throws {
        let board = try JSONDecoder().decode(Leaderboard.self, from: Data(#"""
            {"you":"cc12cd34000011112222333344445555","scope":"friends","places":{"tower":14,"spin":null},
             "tower":[{"rank":1,"id":"ab12cd34000011112222333344445555","username":"ana","pfp":"/a.png","score":25},
                      {"rank":2,"id":"bb12cd34000011112222333344445555","username":"leo","pfp":"/d.png","default_pfp":true,"private":true,"score":24}]}
            """#.utf8))
        let boards = HomeScreenWidget.boards(board, dashboard: try dashboard(), asOf: now).boards
        let tower = try XCTUnwrap(boards["tower"])
        XCTAssertEqual(tower.rows.map(\.rank), [1, 2, 14], "theirs too, below the list")
        XCTAssertEqual(tower.rows.map(\.score), [25, nil, 18], "none from a private profile")
        XCTAssertEqual(tower.rows.map(\.picture?.absoluteString), ["https://empanadas.io/a.png", nil, nil])
        XCTAssertEqual(tower.rows.last?.name, "me")
        XCTAssertNil(boards["spin"]?.place)

        let friends = try JSONDecoder().decode(Dashboard.Friends.self, from: Data(#"""
            {"total":12,"online":1,"list":[{"username":"ana","uuid":"a","pfp":"/a.png","state":"online","label":"Online"}]}
            """#.utf8))
        let snapshot = HomeScreenWidget.friends(friends, asOf: now)
        XCTAssertEqual(snapshot, FriendsSnapshot(total: 12, online: 1, friends: [.init(id: "a", name: "ana", picture: URL(string: "https://empanadas.io/a.png"),
                                                                                      state: "online", label: "Online")], asOf: now))
    }

    @MainActor
    func testTheWidgetsHaveAKeyWhileSignedIn() async {
        SharedSecret.inMemory = [:]
        KeySite.given = 0
        HomeScreenWidget.clear()
        defer {
            HomeScreenWidget.clear()
            SharedSecret.inMemory = nil
        }
        let api = AccountAPI(protocolClasses: [KeySite.self])
        await HomeScreenWidget.keepKey(for: "me", account: api)
        XCTAssertEqual(WidgetKey.load()?.key, "k-1")
        XCTAssertEqual(WidgetKey.load()?.player, "me")
        await HomeScreenWidget.keepKey(for: "me", account: api)
        XCTAssertEqual(KeySite.given, 1, "the dashboard refreshes every minute")
        HomeScreenWidget.clear()
        XCTAssertNil(WidgetKey.load(), "signed out")
        await HomeScreenWidget.keepKey(for: "you", account: api)
        XCTAssertEqual(WidgetKey.load()?.key, "k-2")
        XCTAssertEqual(WidgetKey.load()?.player, "you")
    }

    // MARK: Compare and share

    func testComparesWithAFriend() throws {
        let comparison = try XCTUnwrap(FriendComparison(try friend(), with: try dashboard()))
        XCTAssertEqual(comparison.rows.map(\.label), ["Experience", "Lifetime Spins", "Best Flappy", "Tallest Tower", "Peppers"])
        XCTAssertEqual(comparison.rows.map(\.theirs), [700, 5000, 0, 25, 50])
        XCTAssertEqual(comparison.summary, "All square", "two each, and level on peppers")
        XCTAssertFalse(comparison.rows.contains { $0.label.contains("Goop") }, "in early access")
        var open = try dashboard()
        open.goopOpen = true
        open.goop.high = 70
        XCTAssertEqual(FriendComparison(try friend(), with: open)?.rows.first { $0.label == "Goop's Galaxy Best" }?.yours, 70)
        XCTAssertNil(FriendComparison(try friend("none"), with: try dashboard()))
        XCTAssertNil(FriendComparison(try friend(isPrivate: true), with: try dashboard()))
        XCTAssertNil(FriendComparison(try friend(), with: nil))
    }

    func testSharesOnlyAScoreThereIs() throws {
        let card = try XCTUnwrap(ScoreCard(.tower, dashboard: try dashboard()))
        XCTAssertEqual(card.score, 18)
        XCTAssertTrue(card.message.contains("18 floors in Tower"))
        XCTAssertTrue(card.message.hasSuffix("https://empanadas.io/tower"))
        XCTAssertNil(ScoreCard(.tower, dashboard: Dashboard(account: Dashboard.Account())))
        XCTAssertNil(ScoreCard(.tower, dashboard: nil))
    }

    // MARK: Friends leaderboard

    @MainActor
    func testTheFriendsBoardIsAskedForAndKeptApart() async throws {
        BoardSite.friends = true
        BoardSite.asked = []
        let api = AccountAPI(protocolClasses: [BoardSite.self])
        let board = try await api.leaderboard(friends: true)
        XCTAssertTrue(board.isFriends)
        XCTAssertEqual(BoardSite.asked, ["friends=1"])
        XCTAssertEqual(LeaderboardModel(friends: true).board?.tower.first?.username, "ana", "kept for offline")
        XCTAssertNil(LeaderboardModel().board, "and not as everyone's")
        OfflineStore.clear()
    }

    @MainActor
    func testALoadAfterACancelledOneStillLoads() async {
        UserDefaults.standard.set(true, forKey: Preferences.signedInKey)
        defer {
            UserDefaults.standard.removeObject(forKey: Preferences.signedInKey)
            OfflineStore.clear()
        }
        OfflineStore.clear()
        BoardSite.friends = true
        let app = AppModel(account: AccountAPI(protocolClasses: [BoardSite.self]))
        let model = LeaderboardModel(friends: true)
        let first = Task { await model.load(app: app) }
        while !model.isLoading, model.board == nil { await Task.yield() }
        first.cancel()
        await model.load(app: app)
        XCTAssertEqual(model.board?.tower.first?.username, "ana")
        XCTAssertFalse(model.isLoading)
    }

    @MainActor
    func testAnOlderSitesEveryoneIsNotPassedOffAsFriends() async {
        BoardSite.friends = false
        let api = AccountAPI(protocolClasses: [BoardSite.self])
        do {
            _ = try await api.leaderboard(friends: true)
            XCTFail("everyone's board")
        } catch {
            XCTAssertTrue(error is AccountError)
        }
        XCTAssertNil(LeaderboardModel(friends: true).board)
        OfflineStore.clear()
    }

    // MARK: Shortcuts

    @MainActor
    func testAShortcutRunBeforeTheAppIsUpWaits() {
        let running = ShortcutRoutes.handler
        ShortcutRoutes.handler = nil
        defer { ShortcutRoutes.handler = running }
        ShortcutRoutes.open(.messages(nil))
        var opened: [NativeRoute] = []
        ShortcutRoutes.handler = { opened.append($0) }
        XCTAssertEqual(opened, [.messages(nil)])
        ShortcutRoutes.open(.game(.tower))
        XCTAssertEqual(opened, [.messages(nil), .game(.tower)])
    }

    func testEveryShortcutGameIsOneOfTheApps() {
        for choice in GameChoice.open(nil) { XCTAssertNotNil(Game(rawValue: choice.id)) }
    }
}

private final class BoardSite: URLProtocol {
    nonisolated(unsafe) static var friends = true
    nonisolated(unsafe) static var asked: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.asked.append(url.query ?? "")
        let scope = Self.friends ? #""scope":"friends","# : ""
        let body = #"{"ok":true,"api":1,\#(scope)"tower":[{"rank":1,"id":"ab12cd34000011112222333344445555","username":"ana","score":25}]}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class KeySite: URLProtocol {
    nonisolated(unsafe) static var given = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        if url == WidgetSite.page, request.httpMethod == "POST" {
            Self.given += 1
            body = #"{"ok":true,"api":1,"key":"k-\#(Self.given)"}"#
        } else {
            body = #"{"ok":true,"api":1,"account":{"id":7,"username":"me"},"settings":{"publicaccount":1,"starsign":1,"allownf":1,"analytics":1,"theme":0,"promoemails":0,"otheremails":0,"recapemails":0,"newsignins":1},"csrf":"t"}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
