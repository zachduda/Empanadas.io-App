import XCTest
@testable import Empanadas

/// What Settings, Find Friends and the tabs do between one answer of the site's and the next.
@MainActor
final class AccountScreensTests: XCTestCase {
    override func setUp() async throws {
        OfflineStore.clear()
        SearchSite.status = 200
        UserDefaults.standard.set(true, forKey: Preferences.signedInKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: Preferences.signedInKey)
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

/// Five players for any search, two a page, and an account.
private final class SearchSite: URLProtocol {
    nonisolated(unsafe) static var status = 200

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
