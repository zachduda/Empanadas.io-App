import XCTest
@testable import Empanadas

/// What the Friends and Leaderboard widgets show, and how they ask the site for it.
final class SocialWidgetTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_760_000_000)
    private let english = Locale(identifier: "en_US")
    private let keys = [FriendsSnapshot.key, BoardsSnapshot.key(friends: false), BoardsSnapshot.key(friends: true), BoardsSnapshot.showsZachKey]

    override func setUp() {
        SharedSecret.inMemory = [:]
        WidgetStub.asked = []
        WidgetStub.answer = { (200, Self.friends) }
        keys.forEach { GamesSnapshot.defaults?.removeObject(forKey: $0) }
    }

    override func tearDown() {
        SharedSecret.inMemory = nil
        keys.forEach { GamesSnapshot.defaults?.removeObject(forKey: $0) }
    }

    private var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WidgetStub.self]
        return URLSession(configuration: configuration)
    }

    private func signIn(_ key: String = "k-1") {
        WidgetKey.save(WidgetKey(key: key, player: "me", agent: "EmpanadasApp/1.1", since: now))
    }

    // MARK: Which rows

    private func rows(_ ranks: ClosedRange<Int>, you: Int? = nil) -> [BoardsSnapshot.Row] {
        ranks.map { BoardsSnapshot.Row(rank: $0, id: "p\($0)", name: "p\($0)", score: 1000 - $0, isYou: $0 == you) }
    }

    func testKeepsTheBestTenAndWhoeverIsAroundThePlayer() {
        let board = BoardsSnapshot.Board(rows(1...30, you: 20))
        XCTAssertEqual(board.rows.map(\.rank), Array(1...10) + [19, 20, 21])
        XCTAssertEqual(board.place, 20)
        XCTAssertEqual(board.shown(3).map(\.rank), [1, 19, 20], "the leader, and who to beat")
        XCTAssertEqual(board.shown(8).map(\.rank), [1, 2, 3, 4, 5, 19, 20, 21])
        XCTAssertEqual(board.shown(2).map(\.rank), [19, 20])
        XCTAssertEqual(board.shown(1).map(\.rank), [20], "room for one")
    }

    func testAPlayerNearTheTopIsWhereTheyAre() {
        let board = BoardsSnapshot.Board(rows(1...12, you: 2))
        XCTAssertEqual(board.rows.map(\.rank), Array(1...10))
        XCTAssertEqual(board.shown(3).map(\.rank), [1, 2, 3])
        XCTAssertEqual(BoardsSnapshot.Board(rows(1...12, you: 10)).shown(8).map(\.rank), [1, 2, 3, 4, 5, 9, 10, 11])
        XCTAssertEqual(BoardsSnapshot.Board(rows(1...12, you: 8)).shown(8).map(\.rank), Array(1...8))
    }

    func testAPlayerBelowTheListGetsARowOfTheirOwn() {
        let far = BoardsSnapshot.Board(rows(1...10), own: rows(142...142, you: 142)[0])
        XCTAssertEqual(far.place, 142)
        XCTAssertEqual(far.shown(3).map(\.rank), [1, 2, 142], "number 10 isn't who's just ahead")
        let next = BoardsSnapshot.Board(rows(1...10), own: rows(11...11, you: 11)[0])
        XCTAssertEqual(next.shown(3).map(\.rank), [1, 10, 11])
        let none = BoardsSnapshot.Board(rows(1...10))
        XCTAssertNil(none.place)
        XCTAssertEqual(none.shown(3).map(\.rank), [1, 2, 3])
        XCTAssertEqual(BoardsSnapshot.Board(rows(-2...7), own: rows(.max ... .max, you: .max)[0]).shown(3).map(\.rank), [-2, -1, .max])
    }

    func testEveryGameHasABoardAndTowerHasTwo() {
        let games = ["spin", "tower"].map { GamesSnapshot.Entry(id: $0, title: $0, subtitle: "", systemImage: "star", tint: 1, stats: []) }
        XCTAssertEqual(WidgetBoard.all(games).map(\.id), ["spin", "tower", "tower_daily"])
        XCTAssertEqual(WidgetBoard.url("tower_daily", friends: true).absoluteString, "empanadas-io://leaderboard/tower_daily?friends=1")
        XCTAssertEqual(WidgetBoard.url("spin", friends: false).absoluteString, "empanadas-io://leaderboard/spin")
    }

    // MARK: When they were on

    func testOnlineIsNotClaimedForLong() {
        let friend = FriendsSnapshot.Friend(id: "a", name: "ana", state: "online", label: "Online")
        XCTAssertEqual(friend.seen(at: now.addingTimeInterval(600), asOf: now, locale: english), "Online")
        XCTAssertEqual(friend.seen(at: now.addingTimeInterval(45 * 60), asOf: now, locale: english), "45 minutes ago")
        let away = FriendsSnapshot.Friend(id: "b", name: "leo", state: "offline", label: "3 days ago")
        XCTAssertEqual(away.seen(at: now.addingTimeInterval(45 * 60), asOf: now, locale: english), "3 days ago")
    }

    func testTheSitesWordsForWhen() {
        for (label, words) in ["3 days ago": "3 days ago", "1 day ago": "1 day ago", "12 min ago": "12 minutes ago", "An hour ago": "1 hour ago", "2 mo ago": "2 months ago",
                               "5 hrs ago": "5 hours ago", "1 week ago": "1 week ago", "Just now": "Just now", "a while ago": "A while ago", "": "Offline", "Offline": "Offline"] {
            XCTAssertEqual(PresenceWords.of(label, state: "offline", locale: english), words)
        }
        XCTAssertEqual(PresenceWords.of("Idle", state: "idle"), "Idle")
        XCTAssertEqual(PresenceWords.of("3 days ago", state: nil), PresenceWords.ago("3 days ago"), "a state the site doesn't tell")
    }

    // MARK: What's kept

    func testOnlySomethingNewIsWorthDrawing() {
        var snapshot = FriendsSnapshot(total: 1, online: 1, friends: [.init(id: "a", name: "ana", state: "online", label: "Online")], asOf: now)
        XCTAssertTrue(snapshot.save(FriendsSnapshot.key))
        snapshot.asOf = now.addingTimeInterval(60)
        XCTAssertFalse(snapshot.save(FriendsSnapshot.key), "only read again")
        XCTAssertEqual(FriendsSnapshot.load(FriendsSnapshot.key)?.asOf, snapshot.asOf, "but it was, just now")
        snapshot.online = 0
        snapshot.asOf = now
        XCTAssertFalse(snapshot.save(FriendsSnapshot.key), "from before what's there")
        XCTAssertEqual(FriendsSnapshot.load(FriendsSnapshot.key)?.online, 1)
        snapshot.asOf = now.addingTimeInterval(120)
        XCTAssertTrue(snapshot.save(FriendsSnapshot.key))
    }

    // MARK: Asking the site

    private static let friends = #"""
        {"ok":true,"api":1,"generated":1760000000,"friends":{"total":2,"online":1,"pending":1,"list":[
         {"username":"ana","uuid":"AB12CD34000011112222333344445555","pfp":"/Content/Images/pfp/sm/ab.png","default_pfp":false,"state":"online","label":"Online"},
         {"username":"leo","uuid":"BB12CD34000011112222333344445555","pfp":"/Content/Images/defaultpfp.png","default_pfp":true,"state":"offline","label":"3 days ago"}]}}
        """#

    private static let boards = #"""
        {"ok":true,"api":1,"scope":"everyone","you":"CC12CD34000011112222333344445555","generated":1760000000,
         "tower":[{"rank":1,"id":"AB12CD34000011112222333344445555","username":"ana","pfp":"/Content/Images/pfp/sm/ab.png","default_pfp":false,"private":false,"score":25},
                  {"rank":2,"id":"BB12CD34000011112222333344445555","username":"leo","pfp":"/Content/Images/defaultpfp.png","default_pfp":true,"private":true,"score":null}],
         "tower_daily":[{"rank":1,"id":"CC12CD34000011112222333344445555","username":"me","pfp":"/x.png","default_pfp":false,"private":false,"score":9}],"spin":[],
         "places":{"spin":null,"tower":14,"tower_daily":1},"scores":{"spin":null,"tower":7,"tower_daily":9},
         "me":{"username":"me","pfp":"/Content/Images/pfp/sm/cc.png","default_pfp":false}}
        """#

    func testReadsWhoIsOnline() async throws {
        signIn()
        let snapshot = await WidgetSite.friends(now: now, over: session)
        let friends = try XCTUnwrap(snapshot)
        XCTAssertEqual([friends.total, friends.online], [2, 1])
        XCTAssertEqual(friends.friends.map(\.name), ["ana", "leo"])
        XCTAssertEqual(friends.friends.map(\.picture?.absoluteString), ["https://empanadas.io/Content/Images/pfp/sm/ab.png", nil], "the site's default isn't fetched")
        XCTAssertEqual(FriendsSnapshot.load(FriendsSnapshot.key), friends, "for when the site can't be asked")
        let request = try XCTUnwrap(WidgetStub.asked.first)
        XCTAssertEqual(request.url?.absoluteString, "https://empanadas.io/v2/app/widget.php?show=friends")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer k-1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "EmpanadasApp/1.1")
    }

    func testReadsTheBoards() async throws {
        signIn()
        WidgetStub.answer = { (200, Self.boards) }
        GamesSnapshot.defaults?.set(true, forKey: BoardsSnapshot.showsZachKey)
        let snapshot = await WidgetSite.boards(friends: true, now: now, over: session)
        let boards = try XCTUnwrap(snapshot).boards
        XCTAssertEqual(WidgetStub.asked.first?.url?.query, "show=leaderboard&friends=1&show_zach=1")
        XCTAssertEqual(Set(boards.keys), ["spin", "tower", "tower_daily"], "not one this player hasn't got")
        let tower = try XCTUnwrap(boards["tower"])
        XCTAssertEqual(tower.rows.map(\.rank), [1, 2, 14])
        XCTAssertEqual(tower.rows.map(\.score), [25, nil, 7], "a private profile's score isn't told")
        XCTAssertEqual(tower.rows.last?.name, "me")
        XCTAssertEqual(tower.rows.last?.picture?.absoluteString, "https://empanadas.io/Content/Images/pfp/sm/cc.png")
        XCTAssertEqual(boards["tower_daily"]?.rows.count, 1, "listed already")
        XCTAssertEqual(boards["tower_daily"]?.place, 1)
        XCTAssertNil(boards["spin"]?.place)
        XCTAssertNil(BoardsSnapshot.load(BoardsSnapshot.key(friends: false)), "kept apart from everyone's")
    }

    func testTwoWidgetsDrawnTogetherAskOnce() async {
        signIn()
        _ = await WidgetSite.friends(now: now, over: session)
        _ = await WidgetSite.friends(now: now.addingTimeInterval(20), over: session)
        XCTAssertEqual(WidgetStub.asked.count, 1)
        _ = await WidgetSite.friends(now: now.addingTimeInterval(90), over: session)
        XCTAssertEqual(WidgetStub.asked.count, 2)
    }

    func testShowsWhatItHadWhenTheSiteCantBeAsked() async {
        signIn()
        let before = await WidgetSite.friends(now: now, over: session)
        WidgetStub.answer = { (500, "") }
        let after = await WidgetSite.friends(now: now.addingTimeInterval(3600), over: session)
        XCTAssertNotNil(after)
        XCTAssertEqual(after, before)
        XCTAssertNotNil(WidgetKey.load(), "the site being down doesn't end a key")
    }

    func testAKeyThatHasEndedIsDropped() async {
        signIn()
        WidgetStub.answer = { (401, #"{"ok":false,"api":1,"reason":"no_key"}"#) }
        let snapshot = await WidgetSite.friends(now: now, over: session)
        XCTAssertNil(snapshot)
        XCTAssertNil(WidgetKey.load(), "so the app gets another")
        _ = await WidgetSite.friends(now: now, over: session)
        XCTAssertEqual(WidgetStub.asked.count, 1, "nothing to ask with")
    }

    func testSignedOutMeanwhileNothingIsKept() async {
        signIn()
        WidgetStub.answer = {
            WidgetKey.save(nil)
            return (200, Self.friends)
        }
        let snapshot = await WidgetSite.friends(now: now, over: session)
        XCTAssertNil(snapshot)
        XCTAssertNil(FriendsSnapshot.load(FriendsSnapshot.key), "the last account's friends")
    }
}

private final class WidgetStub: URLProtocol {
    nonisolated(unsafe) static var asked: [URLRequest] = []
    nonisolated(unsafe) static var answer: () -> (Int, String) = { (200, "") }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.asked.append(request)
        let (status, body) = Self.answer()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
