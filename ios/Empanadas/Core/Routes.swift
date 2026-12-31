import Foundation

enum Game: String, CaseIterable, Identifiable {
    case spin
    case flappy
    case tower
    case goop

    var id: String { rawValue }

    static func open(goop: Bool) -> [Game] {
        allCases.filter { $0 != .goop || goop }
    }

    var title: String {
        switch self {
        case .spin: String(localized: "Spin")
        case .flappy: String(localized: "Flappy")
        case .tower: String(localized: "Tower")
        case .goop: String(localized: "Goop's Galaxy")
        }
    }

    var subtitle: String {
        switch self {
        case .spin: String(localized: "Spin the empanada")
        case .flappy: String(localized: "Fly between the pipes")
        case .tower: String(localized: "Stack it as high as you can")
        case .goop: String(localized: "Blast the rat fleet")
        }
    }

    var systemImage: String {
        switch self {
        case .spin: "arrow.triangle.2.circlepath"
        case .flappy: "bird.fill"
        case .tower: "square.stack.3d.up.fill"
        case .goop: "cat.fill"
        }
    }

    var url: URL { SiteURLs.page("/" + rawValue) }

    func url(_ query: GameQuery?) -> URL {
        guard let query else { return url }
        return url.appending(queryItems: [query.item])
    }

    /// Flappy, Tower and Goop's Galaxy draw their own close button, which closes the player instead of loading the homepage (WebPage's game exit rule). Spin draws one only in the app and says so through the bridge (WebPage.drawsOwnCloseButton).
    var hasOwnCloseButton: Bool {
        switch self {
        case .spin: false
        case .flappy, .tower, .goop: true
        }
    }

    /// /spin, /spin.html and /spin?au=1 are all Spin.
    static func of(_ url: URL) -> Game? {
        guard SiteURLs.isAppURL(url) else { return nil }
        var path = SiteURLs.normalizedPath(url)
        if path.hasSuffix(".html") { path.removeLast(".html".count) }
        return allCases.first { "/" + $0.rawValue == path }
    }
}

/// What Tower is opened to, for Tower Versus: a match, a challenge to a friend, or its friends sheet. As gameQuery() in the desktop app's lib/routes.js.
enum GameQuery: Hashable {
    case match(String)
    case challenge(String)
    case friends

    var item: URLQueryItem {
        switch self {
        case .match(let id): URLQueryItem(name: "vs", value: id)
        case .challenge(let id): URLQueryItem(name: "challenge", value: id)
        case .friends: URLQueryItem(name: "versus", value: "1")
        }
    }

    static func isMatchID(_ id: String) -> Bool {
        id.count == 16 && id.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
    }

    static func of(_ url: URL, for game: Game) -> GameQuery? {
        guard game == .tower else { return nil }
        if let id = SiteURLs.queryValue("vs", in: url), isMatchID(id) { return .match(id) }
        if let id = SiteURLs.queryValue("challenge", in: url).flatMap(PlayerID.raw) { return .challenge(id) }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.contains { $0.name == "versus" } ? .friends : nil
    }

    /// From a query string as a page passes it: "vs=<match>".
    static func of(query: String, for game: Game) -> GameQuery? {
        var components = URLComponents(url: game.url, resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = query.hasPrefix("?") ? String(query.dropFirst()) : query
        return components?.url.flatMap { of($0, for: game) }
    }
}

struct GameRequest: Equatable {
    let game: Game
    let query: GameQuery
    let id = UUID()
}

/// Site pages the app shows natively instead of following the link in place.
enum NativeRoute: Equatable {
    case home
    /// A deep link only; the site has no page of the games.
    case games
    case leaderboard
    /// The Leaderboard widget's.
    case board(Leaderboard.Board, friends: Bool)
    case settings
    case game(Game, GameQuery? = nil)
    /// Nil for the player's own.
    case profile(String?)
    case findFriends
    /// The subject the link asked for (?reason=), if any.
    case feedback(Int?)
    case updates(String?)
    case messages(String?)
    /// The code in another device's QR code, read by the Camera app.
    case pairing(String)
    /// A friend's, read the same way: only compared from their conversation.
    case verifying

    /// A link from outside the app. A code only counts from there, never from a link in a message.
    static func of(universalLink url: URL) -> NativeRoute? {
        if SiteURLs.isPath(url, in: SiteURLs.messagesPaths), let fragment = url.fragment {
            if fragment.hasPrefix("pair="), let code = MessageCrypto.pairCode(scanned: url.absoluteString) { return .pairing(code) }
            if fragment.hasPrefix("verify=") { return .verifying }
        }
        return of(url)
    }

    static func of(_ url: URL) -> NativeRoute? {
        if let game = Game.of(url) { return .game(game, GameQuery.of(url, for: game)) }
        if SiteURLs.isPath(url, in: SiteURLs.dashboardPaths) { return .home }
        if SiteURLs.isPath(url, in: SiteURLs.leaderboardPaths) { return .leaderboard }
        if SiteURLs.isPath(url, in: SiteURLs.accountPaths) { return .settings }
        if SiteURLs.isPath(url, in: SiteURLs.searchPaths) { return .findFriends }
        if let route = profileRoute(url) { return route }
        if let route = feedbackRoute(url) { return route }
        if SiteURLs.isPath(url, in: SiteURLs.updatesPaths) {
            return .updates(SiteURLs.queryValue("post", in: url).flatMap { Announcement.isID($0) ? $0 : nil })
        }
        if SiteURLs.isPath(url, in: SiteURLs.messagesPaths) {
            return .messages(SiteURLs.queryValue("with", in: url).flatMap { PlayerID.isValid($0) ? $0.lowercased() : nil })
        }
        return nil
    }

    /// With ?reason= when a link picks the subject. Not with ?sso=: that is zachduda.com's form, which keeps its own subjects on the web.
    private static func feedbackRoute(_ url: URL) -> NativeRoute? {
        guard SiteURLs.isPath(url, in: SiteURLs.feedbackPaths) else { return nil }
        if let sso = SiteURLs.queryValue("sso", in: url), !sso.isEmpty, sso != "0" { return nil }
        return .feedback(reason(in: url))
    }

    private static func reason(in url: URL) -> Int? {
        SiteURLs.queryValue("reason", in: url).flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
    }

    /// /v2/profile, /v2/profile/<id> and /v2/profile.php?id=<id>, and any of them with ?search=1, which is Find Friends. An id that is not one stays on the web, which says the player does not exist.
    private static func profileRoute(_ url: URL) -> NativeRoute? {
        guard SiteURLs.isAppURL(url) else { return nil }
        let path = SiteURLs.normalizedPath(url)
        let id: String?
        if SiteURLs.profilePaths.contains(path) {
            id = SiteURLs.queryValue("id", in: url).flatMap { $0.isEmpty ? nil : $0 }
        } else if path.hasPrefix("/v2/profile/") {
            let rest = String(path.dropFirst("/v2/profile/".count))
            guard !rest.contains("/") else { return nil }
            id = rest
        } else {
            return nil
        }
        if let id, !PlayerID.isValid(id) { return nil }
        if SiteURLs.queryValue("search", in: url) == "1" { return .findFriends }
        return .profile(id)
    }

    /// empanadas-io://home, games, leaderboard[/<board>] (?friends=1), settings, play/<game> (Tower with ?vs=, ?challenge= or ?versus), profile[/<id>], friends, feedback (?reason=<subject>), updates[/<id>] and messages[/<id>]. Anything else is ignored.
    static func of(deepLink url: URL) -> NativeRoute? {
        guard url.scheme?.lowercased() == AppConfig.urlScheme else { return nil }
        let path = url.path(percentEncoded: false).split(separator: "/").map(String.init)
        switch url.host(percentEncoded: false)?.lowercased() {
        case "home"? where path.isEmpty: return .home
        case "games"? where path.isEmpty: return .games
        case "leaderboard"? where path.isEmpty: return .leaderboard
        case "leaderboard"? where path.count == 1:
            return Leaderboard.Board(rawValue: path[0]).map { .board($0, friends: SiteURLs.queryValue("friends", in: url) == "1") }
        case "settings"? where path.isEmpty: return .settings
        case "play"? where path.count == 1: return Game(rawValue: path[0]).map { .game($0, GameQuery.of(url, for: $0)) }
        case "profile"? where path.isEmpty: return .profile(nil)
        case "profile"? where path.count == 1 && PlayerID.isValid(path[0]): return .profile(path[0])
        case "friends"? where path.isEmpty: return .findFriends
        case "feedback"? where path.isEmpty: return .feedback(reason(in: url))
        case "updates"? where path.isEmpty: return .updates(nil)
        case "updates"? where path.count == 1 && Announcement.isID(path[0]): return .updates(path[0])
        case "messages"? where path.isEmpty: return .messages(nil)
        case "messages"? where path.count == 1 && PlayerID.isValid(path[0]): return .messages(path[0].lowercased())
        default: return nil
        }
    }
}

/// Port of signInSignal() in the desktop app's lib/offline.js.
enum SignInSignal: Equatable {
    case signedIn
    case signedOut
    case unsure

    static func of(responseURL url: URL, statusCode: Int, isMainFrame: Bool) -> SignInSignal? {
        guard SiteURLs.isAppURL(url) else { return nil }
        if SiteURLs.isPath(url, in: SiteURLs.logoutPaths) { return .signedOut }
        guard isMainFrame, statusCode == 200 else { return nil }
        if SiteURLs.isPath(url, in: SiteURLs.dashboardPaths) { return .signedIn }
        if SiteURLs.isPath(url, in: SiteURLs.loginPaths) { return .unsure }
        return nil
    }
}
