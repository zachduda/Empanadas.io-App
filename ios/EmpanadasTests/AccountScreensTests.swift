import XCTest
@testable import Empanadas

/// What Settings, Find Friends and the tabs do between one answer of the site's and the next.
@MainActor
final class AccountScreensTests: XCTestCase {
    override func setUp() async throws {
        OfflineStore.clear()
        SearchSite.status = 200
        SearchSite.friendsAsked = []
        UserDefaults.standard.removeObject(forKey: FriendsListModel.onlineFirstKey)
        UserDefaults.standard.set(true, forKey: Preferences.signedInKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: Preferences.signedInKey)
        UserDefaults.standard.removeObject(forKey: FriendsListModel.onlineFirstKey)
        OfflineStore.clear()
    }

    private func makeApp() -> AppModel {
        AppModel(account: AccountAPI(protocolClasses: [SearchSite.self]))
    }

    // MARK: - Find Friends

    func testTheRestOfASearchCanBeAskedForAgain() async {
        let app = makeApp()
        let finder = FindFriendsModel()
        finder.query = "emp"
        await finder.search(app: app)
        XCTAssertEqual(finder.results.map(\.username), ["emp0", "emp1"])

        SearchSite.status = 403
        await finder.loadMore(app: app)
        XCTAssertNotNil(finder.moreError)
        XCTAssertNil(finder.error)
        XCTAssertEqual(finder.results.count, 2, "the players found stay")
        XCTAssertFalse(finder.isSearching)

        SearchSite.status = 200
        finder.retryMore()
        let loads = finder.loads
        await finder.loadMore(app: app)
        XCTAssertEqual(finder.results.map(\.username), ["emp0", "emp1", "emp2", "emp3"])
        XCTAssertGreaterThan(finder.loads, loads, "a short page leaves the end on screen, which asks again")
        await finder.loadMore(app: app)
        XCTAssertFalse(finder.hasMore)
    }

    func testAFailedSearchDoesNotShowTheLastOnesPlayers() async {
        let app = makeApp()
        let finder = FindFriendsModel()
        finder.query = "emp"
        await finder.search(app: app)
        SearchSite.status = 403
        finder.query = "empa"
        await finder.search(app: app)
        XCTAssertTrue(finder.results.isEmpty)
        XCTAssertNotNil(finder.error)

        SearchSite.status = 200
        await finder.search(app: app)
        XCTAssertNil(finder.error)
        XCTAssertEqual(finder.results.map(\.username), ["empa0", "empa1"])
    }

    // MARK: - Your Friends

    private func topFriends(_ listed: Int, of total: Int) -> Dashboard.Friends {
        var top = Dashboard.Friends()
        top.total = total
        top.list = (0..<listed).map {
            var friend = Dashboard.Friend()
            friend.username = String(format: "pal%02d", $0)
            return friend
        }
        return top
    }

    func testFriendsLoadAPageAheadOfTheScroll() async {
        let app = makeApp()
        let list = FriendsListModel()
        list.show(topFriends(5, of: 25))
        XCTAssertEqual(list.friends.count, 5, "the dashboard's, while the site is asked")
        await list.load(app: app)
        XCTAssertEqual(list.friends.count, 12)
        XCTAssertFalse(list.isNearEnd(list.friends[1]))
        XCTAssertTrue(list.isNearEnd(list.friends[2]))

        await list.loadMore(app: app)
        await list.load(app: app)
        XCTAssertEqual(list.friends.count, 24, "coming back to the screen keeps the pages")
        await list.loadMore(app: app)
        XCTAssertEqual(list.friends.map(\.username), (0..<25).map { String(format: "pal%02d", $0) })
        XCTAssertFalse(list.hasMore)
        XCTAssertEqual(SearchSite.friendsAsked, ["", "p=1&at=7", "p=2&at=7"])

        list.query = "PAL2"
        await list.load(app: app)
        XCTAssertEqual(list.friends.count, 5)
        XCTAssertEqual(SearchSite.friendsAsked.count, 3, "everyone is here: no need to ask")
    }

    func testAFriendNotYetLoadedIsFound() async {
        let app = makeApp()
        let list = FriendsListModel()
        list.show(topFriends(5, of: 25))
        list.onlineFirst = false
        list.query = " pal24 "
        await list.load(app: app)
        XCTAssertEqual(list.friends.map(\.username), ["pal24"])
        XCTAssertEqual(list.total, 25)
        XCTAssertEqual(SearchSite.friendsAsked, ["q=pal24&sort=name"])
    }

    func testAShortFriendsListNeedsNoAsking() async {
        let app = makeApp()
        let list = FriendsListModel()
        list.show(topFriends(3, of: 3))
        list.query = "02"
        await list.load(app: app)
        XCTAssertEqual(list.friends.map(\.username), ["pal02"])
        XCTAssertFalse(list.hasMore)
        XCTAssertEqual(SearchSite.friendsAsked, [])
    }

    func testFriendsThatFailToLoadCanBeAskedForAgain() async {
        let app = makeApp()
        let list = FriendsListModel()
        list.show(topFriends(5, of: 25))
        SearchSite.status = 403
        await list.load(app: app)
        XCTAssertTrue(list.failed)
        XCTAssertEqual(list.friends.count, 5)

        SearchSite.status = 200
        list.retryMore()
        await list.loadMore(app: app)
        XCTAssertFalse(list.failed)
        XCTAssertEqual(list.friends.count, 12)
    }

    // MARK: - Settings

    func testSettingsAreReadAgainAfterTheSitesOwnPages() async {
        let app = makeApp()
        await app.settings.load(app: app)
        XCTAssertTrue(app.settings.isFresh(CacheAge.account))
        app.settings.invalidate()
        XCTAssertFalse(app.settings.isFresh(CacheAge.account))
        await app.settings.load(app: app, maxAge: CacheAge.account)
        XCTAssertTrue(app.settings.isFresh(CacheAge.account))

        let loading = Task { await app.settings.load(app: app) }
        while !app.settings.isLoading { await Task.yield() }
        app.settings.invalidate()
        await loading.value
        XCTAssertFalse(app.settings.isFresh(CacheAge.account), "asked for before the page was opened")
    }

    func testTheNextAccountHasItsOwnMessageSettings() {
        let app = makeApp()
        MessageSettings.known = MessageSettings(readReceipts: false, typing: false, encrypt: false)
        app.accountDeleted()
        XCTAssertEqual(MessageSettings.known, MessageSettings())
    }

    // MARK: - Tabs

    func testALinkToATabStartsFromItsFirstScreen() {
        let app = makeApp()
        app.gamesPath.append(SettingsRoute.main)
        app.leaderboardPath.append(ProfileRoute.findFriends)
        app.navigateFromOutside(to: .games)
        XCTAssertEqual(app.selectedTab, .games)
        XCTAssertTrue(app.gamesPath.isEmpty)
        app.leaderboardDaily = true
        app.showLeaderboard(for: .tower)
        XCTAssertFalse(app.leaderboardDaily, "the all-time board, as the best score beside the button is")
        XCTAssertEqual(app.selectedTab, .leaderboard)
        XCTAssertEqual(app.leaderboardGame, .tower)
        XCTAssertTrue(app.leaderboardPath.isEmpty, "the board, not a profile left open over it")
    }

    // MARK: - Pages

    func testTryAgainLoadsThePageThatFailed() {
        XCTAssertTrue(WebPage.namesItsPage(URLError(.notConnectedToInternet)))
        XCTAssertTrue(WebPage.namesItsPage(WebPage.ServerError(status: 503)))
        XCTAssertFalse(WebPage.namesItsPage(WebPage.ProcessCrashed()), "the page showing is the one that stopped")
        XCTAssertFalse(WebPage.namesItsPage(NSError(domain: "WebKitErrorDomain", code: 101)))
        XCTAssertFalse(WebPage.namesItsPage(nil))
    }
}

/// Five players for any search, two a page, 25 friends, twelve a page, and an account.
private final class SearchSite: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var friendsAsked: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        if Self.status != 200 {
            body = "<html>Forbidden</html>"
        } else if url.path().hasSuffix("/search.php") {
            let query = SiteURLs.queryValue("q", in: url) ?? ""
            let page = SiteURLs.queryValue("p", in: url).flatMap { Int($0) } ?? 0
            let players = Array(0..<5).dropFirst(page * 2).prefix(2).map { #"{"id":"","username":"\#(query)\#($0)"}"# }
            body = #"{"ok":true,"api":1,"query":"\#(query)","page":\#(page),"has_more":\#(page < 2),"results":[\#(players.joined(separator: ","))]}"#
        } else if url.path().hasSuffix("/friends.php") {
            Self.friendsAsked.append(url.query() ?? "")
            let query = SiteURLs.queryValue("q", in: url) ?? ""
            let page = SiteURLs.queryValue("p", in: url).flatMap { Int($0) } ?? 0
            let names = (0..<25).map { String(format: "pal%02d", $0) }.filter { query.isEmpty || $0.contains(query) }
            let rows = names.dropFirst(page * 12).prefix(12).map { #"{"id":"","username":"\#($0)","relation":"friends"}"# }
            body = #"{"ok":true,"api":1,"total":25,"online":0,"page":\#(page),"at":7,"has_more":\#(names.count > page * 12 + 12),"friends":[\#(rows.joined(separator: ","))]}"#
        } else if url.path().hasSuffix("/account.php") {
            body = #"{"ok":true,"api":1,"account":{"id":7,"username":"me"},"settings":{"publicaccount":1,"starsign":1,"allownf":1,"analytics":1,"theme":0,"promoemails":0,"otheremails":0,"recapemails":0,"newsignins":1},"csrf":"t"}"#
        } else {
            body = #"{"ok":false,"api":1,"reason":"not_here"}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
