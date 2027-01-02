import Foundation

enum SiteURLs {
    static let appHost = "empanadas.io"
    static let site = URL(string: "https://empanadas.io")!

    // Exact hosts. Only the sign-in popup may load them, never a main page (where the bridge lives).
    static let authHosts: Set<String> = [
        "accounts.google.com",
        "github.com",
        "www.github.com",
        "discord.com",
        "canary.discord.com",
        "ptb.discord.com",
        "discordapp.com",
        "appleid.apple.com",
        "accounts.youtube.com",
    ]

    // The post-sign-in "roundabout". Only the popup may visit them.
    static let ssoHosts: Set<String> = [
        "zachduda.com",
        "www.zachduda.com",
        "he1ium.com",
        "www.he1ium.com",
        "mountaineermetrics.com",
        "www.mountaineermetrics.com",
    ]

    // When the popup reaches one, the page belongs in the app proper.
    private static let handoffPaths: Set<String> = [
        "/v2/dashboard", "/v2/dashboard.php",
        "/v2/account", "/v2/account/index.php",
        "/v2/login", "/v2/login.php",
        "/v2/profile", "/v2/profile.php",
    ]

    private static let browserSignInPaths: Set<String> = ["/v2/auth/browser", "/v2/auth/browser.php"]

    static let dashboardPaths: Set<String> = ["/v2/dashboard", "/v2/dashboard.php"]
    static let leaderboardPaths: Set<String> = ["/leaderboard", "/leaderboard.php"]
    /// The games' own close buttons go back to it.
    static let homePaths: Set<String> = ["/", "/index", "/index.html", "/index.php"]
    static let accountPaths: Set<String> = ["/v2/account", "/v2/account/index.php"]
    /// Without an id in its path: the player's own, or the one named by ?id=.
    static let profilePaths: Set<String> = ["/v2/profile", "/v2/profile.php"]
    /// The site sends both to its player search.
    static let searchPaths: Set<String> = ["/search", "/v2/search", "/v2/search.php"]
    static let loginPaths: Set<String> = ["/v2/login", "/v2/login.php"]
    static let logoutPaths: Set<String> = ["/v2/auth/logout", "/v2/auth/logout.php"]

    static let login = page("/v2/login")
    static let logout = page("/v2/auth/logout.php")
    static let account = page("/v2/account")
    static let profile = page("/v2/profile")
    static let twoFactor = page("/v2/account_2fa")
    static let profilePicture = page("/v2/update_pfp")
    static let verifyEmail = page("/v2/verify_email")
    static let confirmIdentity = page("/v2/auth/confirm").appending(queryItems: [URLQueryItem(name: "next", value: "/v2/account?confirmed=app")])
    static let feedback = page("/v2/feedback")
    static let privacy = page("/privacy")
    static let terms = page("/terms")
    /// Opened in a sheet that never leaves them: any other link goes to the browser.
    static let legalPaths: Set<String> = ["/privacy", "/privacy.php", "/terms", "/terms.php"]

    static func isLegalURL(_ url: URL) -> Bool {
        isPath(url, in: legalPaths)
    }
    static let nativeAPIPath = "/v2/app/"
    /// The site still answers there; AccountAPI only asks it of a site from before the move (oldNativeAPI(_:)).
    static let oldNativeAPIPath = "/v2/ios/"
    static let appAccount = page(nativeAPIPath + "account.php")
    static let appDashboard = page(nativeAPIPath + "dashboard.php").appending(queryItems: [groups])
    static let appLeaderboard = page(nativeAPIPath + "leaderboard.php")
    static let appSearch = page(nativeAPIPath + "search.php")
    static let appFriends = page(nativeAPIPath + "friends.php")
    static let appFeedback = page(nativeAPIPath + "feedback.php")
    static let appDaily = page(nativeAPIPath + "daily.php")
    static let appRewards = page(nativeAPIPath + "rewards.php")
    static let appMessages = page(nativeAPIPath + "messages.php")
    /// Said with everything asked about messages, and by push.php's registration: this app shows groups. Without it the site leaves them (and their unread messages) out.
    static let groups = URLQueryItem(name: "groups", value: "1")
    static let appPush = page(nativeAPIPath + "push.php")
    static let appSessions = page(nativeAPIPath + "sessions.php")
    /// Tower Versus. Only ever here, never at the old address.
    static let appVersus = page(nativeAPIPath + "versus.php")
    /// ?with=<id> opens a conversation.
    static let messagesPaths: Set<String> = ["/v2/messages", "/v2/messages.php"]
    /// SignInRequest.
    static let appSignIn = page(nativeAPIPath + "signin.php")
    /// AppAttest key registration. Only ever here, never at the old address.
    static let appAttest = page(nativeAPIPath + "attest.php")
    /// Also used by the site's "Manage game data" dialog.
    static let gameHistory = page("/v2/gamehistory.php")
    /// v2/dashboard.php's footer links a bare "feedback". The app's Send Feedback screen stands in for it.
    static let feedbackPaths: Set<String> = ["/v2/feedback", "/v2/feedback.php"]
    /// The app's Updates screen stands in for it.
    static let updatesPaths: Set<String> = ["/updates", "/updates.php"]

    static func update(_ id: String) -> URL {
        page("/updates").appending(queryItems: [URLQueryItem(name: "post", value: id)])
    }

    static let api = URL(string: "https://api.empanadas.io")!

    /// As the site's Updates page asks (updates.js): by `page`, 0 the newest, or by id `post`. `fresh` asks past the ten minutes the answer is cached for.
    static func updatesAPI(page number: Int = 0, post: String? = nil, fresh: Bool = false) -> URL {
        var components = URLComponents(url: api.appending(path: "/v1/updates.php"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "v", value: "1"), URLQueryItem(name: "page", value: String(max(0, number)))]
        if let post { items.append(URLQueryItem(name: "post", value: post)) }
        if fresh { items.append(URLQueryItem(name: "sc", value: String(Int(Date().timeIntervalSince1970 * 1000)))) }
        components.queryItems = items
        return components.url!
    }

    /// As Spin's Report a Problem links it (?reason=3); what NativeRoute reads back.
    static func feedback(reason: Int?) -> URL {
        guard let reason else { return feedback }
        var components = URLComponents(url: feedback, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "reason", value: String(reason))]
        return components.url!
    }

    static func appProfile(id: String? = nil) -> URL {
        guard let id, !id.isEmpty else { return page(nativeAPIPath + "profile.php") }
        var components = URLComponents(url: page(nativeAPIPath + "profile.php"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "id", value: id.lowercased())]
        return components.url!
    }

    /// Newest page, the page older than `before`, or only what is newer than `after`. `device`: this device's key id, which keeps it fresh on the site (answered with whether the site has it). `around`: the page with that message in the middle. `peek`: walked back to search, not opened, so a conversation taken out of the inbox stays out. `tag`: of the group's members and keys in hand (MessageGroup.tag).
    static func appMessages(with id: String, before: Int? = nil, after: Int? = nil, since: Date? = nil, around: Int? = nil,
                            peek: Bool = false, device: String? = nil, changedBefore: Int? = nil, tag: String? = nil) -> URL {
        var components = URLComponents(url: appMessages, resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "with", value: PlayerID.raw(id) ?? id.lowercased()), groups]
        if let tag { items.append(URLQueryItem(name: "tag", value: tag)) }
        if let before, before > 0 { items.append(URLQueryItem(name: "before", value: String(before))) }
        if let after, after > 0 { items.append(URLQueryItem(name: "after", value: String(after))) }
        if let after, after > 0, let since, since.timeIntervalSince1970 >= 1 {
            items.append(URLQueryItem(name: "since", value: String(Int(since.timeIntervalSince1970))))
        }
        if let around, around > 0 { items.append(URLQueryItem(name: "around", value: String(around))) }
        if let changedBefore, changedBefore > 0 { items.append(URLQueryItem(name: "changed_before", value: String(changedBefore))) }
        if peek { items.append(URLQueryItem(name: "peek", value: "1")) }
        if let device, !device.isEmpty { items.append(URLQueryItem(name: "device", value: device)) }
        components.queryItems = items
        return components.url!
    }

    /// Sealed, for either player.
    static func appMessages(photoIn messageID: Int) -> URL {
        appMessages.appending(queryItems: [URLQueryItem(name: "photo", value: String(messageID)), groups])
    }

    /// `before`: the page after the last one's `next`.
    static func appMessages(search: String, with id: String? = nil, before: Int? = nil, device: String? = nil) -> URL {
        var components = URLComponents(url: appMessages, resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "search", value: search), groups]
        if let id { items.append(URLQueryItem(name: "with", value: PlayerID.raw(id) ?? id.lowercased())) }
        if let before, before > 0 { items.append(URLQueryItem(name: "before", value: String(before))) }
        if let device, !device.isEmpty { items.append(URLQueryItem(name: "device", value: device)) }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// Names this device's key when there is one; `before` is the last page's `next`.
    static func appMessages(device: String?, before: Int? = nil) -> URL {
        var items = [groups]
        if let device, !device.isEmpty { items.append(URLQueryItem(name: "device", value: device)) }
        if let before, before > 0 { items.append(URLQueryItem(name: "before", value: String(before))) }
        var components = URLComponents(url: appMessages, resolvingAgainstBaseURL: false)!
        components.queryItems = items
        return components.url!
    }

    static func gameHistory(before id: Int?) -> URL {
        guard let id, id > 0 else { return gameHistory }
        var components = URLComponents(url: gameHistory, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "before", value: String(id))]
        return components.url!
    }

    static func appSearch(_ query: String, page number: Int = 0) -> URL {
        var components = URLComponents(url: appSearch, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        if number > 0 { components.queryItems?.append(URLQueryItem(name: "p", value: String(number))) }
        // As appMessages(search:): URLComponents leaves "+" alone, which PHP reads as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    static func appFriends(matching query: String = "", onlineFirst: Bool = true, page number: Int = 0, at: Int = 0) -> URL {
        var components = URLComponents(url: appFriends, resolvingAgainstBaseURL: false)!
        var items: [URLQueryItem] = []
        if !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
        if !onlineFirst { items.append(URLQueryItem(name: "sort", value: "name")) }
        if number > 0 { items.append(URLQueryItem(name: "p", value: String(number))) }
        if at > 0 { items.append(URLQueryItem(name: "at", value: String(at))) }
        components.queryItems = items.isEmpty ? nil : items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// "1" to a signed-in session, "no_session" otherwise (SessionCheck).
    static var sessionCheck: URL {
        var components = URLComponents(url: page("/v2/getdata.php"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "type", value: "session")]
        return components.url!
    }

    static func page(_ path: String) -> URL {
        site.appending(path: path)
    }

    /// Query and all, for a site from before the move; nil for an address that isn't the native API's.
    static func oldNativeAPI(_ url: URL) -> URL? {
        guard isAppURL(url), var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.path.hasPrefix(nativeAPIPath) else { return nil }
        components.path = oldNativeAPIPath + String(components.path.dropFirst(nativeAPIPath.count))
        return components.url
    }

    static func playerProfile(id: String) -> URL {
        page("/v2/profile/" + id.lowercased())
    }

    /// Straight to the player's own profile when their id is known: the site's /v2/profile redirect dropped ?search=1, so Find Friends opened a plain profile.
    static func findFriends(id: String? = nil) -> URL {
        let base = id.flatMap { $0.isEmpty ? nil : playerProfile(id: $0) } ?? profile
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "search", value: "1")]
        return components.url!
    }

    /// Made absolute. Only https: never a plain-http or file URL.
    static func resolve(_ path: String?) -> URL? {
        guard let path, !path.isEmpty, let url = URL(string: path, relativeTo: site)?.absoluteURL,
              url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    // MARK: - Classifying URLs

    /// An http hop is a downgrade, and in an auth flow a downgrade carrying a token.
    static func host(of url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", let host = url.host(percentEncoded: false) else {
            return nil
        }
        return host.lowercased()
    }

    static func isAppHost(_ host: String) -> Bool {
        let host = host.lowercased()
        return host == appHost || host.hasSuffix("." + appHost)
    }

    static func isAppURL(_ url: URL) -> Bool {
        guard let host = host(of: url) else { return false }
        return isAppHost(host)
    }

    static func isAuthURL(_ url: URL) -> Bool {
        guard let host = host(of: url) else { return false }
        return authHosts.contains(host)
    }

    static func isSSOURL(_ url: URL) -> Bool {
        guard let host = host(of: url) else { return false }
        return ssoHosts.contains(host)
    }

    static func isPopupURL(_ url: URL) -> Bool {
        isAppURL(url) || isAuthURL(url) || isSSOURL(url)
    }

    static func isHandoffURL(_ url: URL) -> Bool {
        isAppURL(url) && handoffPaths.contains(normalizedPath(url))
    }

    static func normalizedPath(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        while path.hasSuffix("/") { path.removeLast() }
        return path.isEmpty ? "/" : path
    }

    static func isPath(_ url: URL, in paths: Set<String>) -> Bool {
        isAppURL(url) && paths.contains(normalizedPath(url))
    }

    /// Where the confirm page sends the app's web view once the person has confirmed it's them.
    static func isConfirmedURL(_ url: URL) -> Bool {
        isPath(url, in: accountPaths)
            && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(URLQueryItem(name: "confirmed", value: "app")) == true
    }

    static func isGameExitURL(_ url: URL) -> Bool {
        isPath(url, in: homePaths) || isPath(url, in: dashboardPaths)
    }

    // MARK: - Browser sign-in

    static func isBrowserSignInURL(_ url: URL) -> Bool {
        guard isAppURL(url), browserSignInPaths.contains(url.path(percentEncoded: false)) else {
            return false
        }
        return isAuthToken(queryValue("t", in: url))
    }

    /// Those links are the app's to handle, never passed on to the page.
    static func isAuthDeepLink(_ url: URL) -> Bool {
        url.scheme?.lowercased() == AppConfig.urlScheme && url.host(percentEncoded: false)?.lowercased() == "auth"
    }

    /// Nil unless the link has the shape the site produces: anything on the device can open an empanadas-io:// link.
    static func authRedeemURL(_ link: URL) -> URL? {
        guard isAuthDeepLink(link) else { return nil }
        let path = link.path(percentEncoded: false)
        guard path.isEmpty || path == "/" else { return nil }

        let service = queryValue("service", in: link) ?? ""
        let ticket = queryValue("t", in: link)
        let code = queryValue("c", in: link)
        guard isAuthService(service), isAuthToken(ticket), isAuthToken(code) else { return nil }

        var components = URLComponents(url: page("/v2/auth/flow.php"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "service", value: service),
            URLQueryItem(name: "app_ticket", value: ticket),
            URLQueryItem(name: "app_code", value: code),
        ]
        return components.url
    }

    // MARK: - Signing in to the app

    static func appSignIn(challenge: String, mode: SignInMode) -> URL {
        var components = URLComponents(url: page("/v2/auth/app.php"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "challenge", value: challenge),
            URLQueryItem(name: "mode", value: mode.rawValue),
        ]
        return components.url!
    }

    /// Those links are the app's to handle, never passed on to a page.
    static func isSignInDeepLink(_ url: URL) -> Bool {
        url.scheme?.lowercased() == AppConfig.urlScheme && url.host(percentEncoded: false)?.lowercased() == "signin"
    }

    static func signInCode(_ link: URL) -> String? {
        guard isSignInDeepLink(link) else { return nil }
        let path = link.path(percentEncoded: false)
        guard path.isEmpty || path == "/" else { return nil }
        let code = queryValue("code", in: link)
        return isAuthToken(code) ? code : nil
    }

    /// /v2/auth/js.php, which every site sign-in passes through, fills in what the site's scripts keep in web view storage about the account (the cache core.js reads first). A browser sign-in left that in Safari's storage, not the app's.
    static let signedInHandoff: URL = {
        var components = URLComponents(url: page("/v2/auth/js.php"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "r", value: "/v2/dashboard")]
        return components.url!
    }()

    static func isAuthToken(_ value: String?) -> Bool {
        guard let value, (32...128).contains(value.count) else { return false }
        return value.unicodeScalars.allSatisfy { isASCIIAlphanumeric($0) }
    }

    private static func isAuthService(_ value: String) -> Bool {
        (2...16).contains(value.count) && value.unicodeScalars.allSatisfy { ("a"..."z").contains($0) }
    }

    private static func isASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
    }

    /// Like URLSearchParams.get().
    static func queryValue(_ name: String, in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == name })?
            .value
    }
}
