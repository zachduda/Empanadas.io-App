import XCTest
@testable import Empanadas

/// What Settings, Find Friends and the tabs do between one answer of the site's and the next.
@MainActor
final class AccountScreensTests: XCTestCase {
    override func setUp() async throws {
        OfflineStore.clear()
        SearchSite.status = 200
        SearchSite.friendsAsked = []
        SearchSite.onlinePal = nil
        SearchSite.friendFound = nil
        SearchSite.asker = nil
        SearchSite.ping = #"{"result":1}"#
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

    func testFriendsAreListedAboveEveryoneElse() async {
        let app = makeApp()
        let finder = FindFriendsModel()
        let list = FriendsListModel()
        SearchSite.friendFound = "pal00"
        finder.query = "pal0"
        await finder.search(app: app)
        XCTAssertEqual(finder.results.map(\.username), ["pal00", "pal01"])
        XCTAssertEqual(finder.others(besides: list).map(\.username), ["pal00", "pal01"], "no friends list to have them")

        list.query = "pal0"
        list.show(topFriends(1, of: 1))
        XCTAssertEqual(finder.friends(in: list).map(\.username), ["pal00"])
        XCTAssertEqual(finder.others(besides: list).map(\.username), ["pal01"])
    }

    func testRequestsAreAnsweredWhereTheyAreTapped() async {
        let app = makeApp()
        let finder = FindFriendsModel()
        let asker = "ab12cd34-4444-4444-8444-444444444444"
        SearchSite.asker = asker
        await finder.loadRequests(app: app)
        XCTAssertEqual(finder.requests?.map(\.username), ["asker", "other"], "not the friend, nor a request sent")
        await finder.answer("ab12cd34-5555-4444-8444-444444444444", accept: false, app: app)
        XCTAssertEqual(finder.requests?.map(\.username), ["asker"])

        finder.query = "ask"
        await finder.search(app: app)
        XCTAssertEqual(finder.results.first?.relation, .incoming)
        await finder.answer(asker, accept: true, app: app)
        XCTAssertNil(finder.actionError)
        XCTAssertEqual(finder.requests, [])
        XCTAssertEqual(finder.results.first?.relation, .friends)

        var friend = Dashboard.Friend()
        (friend.username, friend.uuid) = ("ask0", asker)
        var top = Dashboard.Friends()
        (top.total, top.list) = (1, [friend])
        let list = FriendsListModel()
        list.show(top)
        XCTAssertEqual(finder.others(besides: list).first?.playerID, asker, "the row stays under the finger")
        XCTAssertEqual(finder.friends(in: list), [])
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

    func testTheFriendsListKeepsUpWithWhoIsOnline() async {
        let app = makeApp()
        let list = FriendsListModel()
        list.show(topFriends(5, of: 25))
        await list.load(app: app)
        await list.loadMore(app: app)
        SearchSite.friendsAsked = []
        SearchSite.onlinePal = "pal23"
        await list.refresh(app: app, maxAge: 60)
        XCTAssertEqual(SearchSite.friendsAsked, [], "just read")

        await list.refresh(app: app)
        XCTAssertEqual(SearchSite.friendsAsked, ["", "p=1&at=7"], "the pages listed")
        XCTAssertEqual(list.friends.first?.username, "pal23")
        XCTAssertEqual(list.friends.first?.state, "online")
        XCTAssertEqual(list.friends.count, 24)
        XCTAssertEqual(list.online, 1)
        XCTAssertTrue(list.hasMore)

        await list.loadMore(app: app)
        SearchSite.onlinePal = "pal24"
        await list.refresh(app: app)
        XCTAssertEqual(list.friends.first?.username, "pal24", "with everyone listed too")
        XCTAssertEqual(list.friends.filter { $0.state == "online" }.count, 1)
        XCTAssertEqual(Set(list.friends.map(\.username)).count, 25)
    }

    func testOnlyWhoIsOnline() async {
        let app = makeApp()
        let list = FriendsListModel()
        list.show(topFriends(5, of: 25))
        list.onlineFirst = false
        list.onlineOnly = true
        SearchSite.onlinePal = "pal23"
        await list.load(app: app)
        XCTAssertEqual(SearchSite.friendsAsked, [""], "online first, whatever the sort")
        XCTAssertEqual(list.shown.map(\.username), ["pal23"])
        XCTAssertTrue(list.hasMore)
        XCTAssertFalse(list.hasMoreToShow, "nobody after the first one offline is online")

        list.query = "pal2"
        XCTAssertEqual(list.shown, list.friends, "a search is of everyone")
        list.query = ""
        SearchSite.onlinePal = nil
        await list.refresh(app: app)
        XCTAssertEqual(list.shown, [])

        list.onlineOnly = false
        await list.load(app: app)
        XCTAssertEqual(list.shown.count, 12)
        XCTAssertTrue(list.hasMoreToShow)
    }

    func testAFailedRefreshKeepsTheFriendsListed() async {
        let app = makeApp()
        let list = FriendsListModel()
        list.show(topFriends(5, of: 25))
        await list.load(app: app)
        let listed = list.friends
        SearchSite.status = 403
        await list.refresh(app: app)
        XCTAssertEqual(list.friends, listed)
        XCTAssertFalse(list.failed)
        XCTAssertFalse(list.isLoading)
    }

    func testSavedFriendsAreNotSaidToBeOnline() async {
        OfflineStore.save(Data(#"{"profile":{"username":"me","self":true},"friends":{"total":25,"list":[{"id":"","username":"pal20","relation":"friends","state":"online","label":"Online"}]}}"#.utf8),
                          as: .profile, generation: OfflineStore.generation)
        let app = makeApp()
        let list = FriendsListModel()
        list.show(topFriends(5, of: 25))
        SearchSite.status = 403
        await list.load(app: app)
        XCTAssertEqual(list.friends.count, 6)
        XCTAssertEqual(list.friends.last?.username, "pal20")
        XCTAssertNil(list.friends.last?.state)
        XCTAssertNil(list.friends.last?.label)
    }

    func testThePlayerIsSeenWhileTheAppIsOpen() async throws {
        let account = makeApp().account
        let now = await account.markSeen()
        XCTAssertEqual(try XCTUnwrap(now).timeIntervalSinceNow, 0, accuracy: 5)

        SearchSite.ping = #"{"last":4}"#
        let earlier = await account.markSeen()
        XCTAssertEqual(try XCTUnwrap(earlier).timeIntervalSinceNow, -300, accuracy: 5, "the site kept the last one")

        SearchSite.status = 403
        let refused = await account.markSeen()
        XCTAssertNil(refused)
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

    func testAScreenPushedFromMessagesStaysOnIt() {
        let app = makeApp()
        app.selectedTab = .messages
        app.pushOnCurrentTab(ProfileRoute.findFriends)
        XCTAssertEqual(app.messagesPath.count, 1)
        XCTAssertTrue(app.homePath.isEmpty)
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
    /// First unless sorted by name.
    nonisolated(unsafe) static var onlinePal: String?
    /// Among the players found.
    nonisolated(unsafe) static var friendFound: String?
    /// The id of a player who asked to be friends, the first found.
    nonisolated(unsafe) static var asker: String?
    nonisolated(unsafe) static var ping = ""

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
            let players = Array(0..<5).dropFirst(page * 2).prefix(2).map { index -> String in
                let name = "\(query)\(index)"
                let asker = index == 0 ? Self.asker : nil
                let relation = asker != nil ? "incoming" : name == Self.friendFound ? "friends" : "none"
                return #"{"id":"\#(asker ?? "")","username":"\#(name)","relation":"\#(relation)"}"#
            }
            body = #"{"ok":true,"api":1,"query":"\#(query)","page":\#(page),"has_more":\#(page < 2),"results":[\#(players.joined(separator: ","))]}"#
        } else if url.path().hasSuffix("/friends.php") {
            Self.friendsAsked.append(url.query() ?? "")
            let query = SiteURLs.queryValue("q", in: url) ?? ""
            let page = SiteURLs.queryValue("p", in: url).flatMap { Int($0) } ?? 0
            var names = (0..<25).map { String(format: "pal%02d", $0) }.filter { query.isEmpty || $0.contains(query) }
            if SiteURLs.queryValue("sort", in: url) != "name", let pal = Self.onlinePal, let index = names.firstIndex(of: pal) {
                names.insert(names.remove(at: index), at: 0)
            }
            let rows = names.dropFirst(page * 12).prefix(12).map {
                #"{"id":"","username":"\#($0)","relation":"friends","state":"\#($0 == Self.onlinePal ? "online" : "offline")"}"#
            }
            body = #"{"ok":true,"api":1,"total":25,"online":\#(Self.onlinePal == nil ? 0 : 1),"page":\#(page),"at":7,"has_more":\#(names.count > page * 12 + 12),"friends":[\#(rows.joined(separator: ","))]}"#
        } else if url.path().hasSuffix("/profile.php"), let asker = Self.asker {
            body = #"""
                {"ok":true,"api":1,"profile":{"username":"me","is_self":true},"friends":{"total":1,"pending":2,"list":[
                {"id":"\#(asker)","username":"asker","relation":"incoming"},
                {"id":"ab12cd34-5555-4444-8444-444444444444","username":"other","relation":"incoming"},
                {"id":"ab12cd34-6666-4444-8444-444444444444","username":"sent","relation":"outgoing"},
                {"id":"ab12cd34-7777-4444-8444-444444444444","username":"pal","relation":"friends"}]}}
                """#
        } else if url.path().hasSuffix("/account_edit.php") {
            body = Self.ping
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
