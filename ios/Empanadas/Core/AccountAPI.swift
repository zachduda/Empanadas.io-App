import CryptoKit
import Foundation
import UIKit
import WebKit

@MainActor
final class AccountAPI {
    let session: URLSession
    /// For a photo going up: its last bytes can take a while to leave the device, with nothing moving here.
    let patientSession: URLSession
    let cookieStore: WKHTTPCookieStore
    /// Not in tests: on a build machine WebKit may never answer, and every request would wait for it.
    let sendsCookies: Bool
    var messageKey: (account: Int, key: MessageCrypto.DeviceKey)?
    var keyTask: Task<MessageCrypto.DeviceKey, Error>?
    var keyEpoch = 0
    /// This device's message key, once loaded.
    var ownMessageDevice: String? { messageKey?.key.device }
    var lastUnlistedRegister = Date.distantPast
    var conversationKeys: [String: MessageKeys] = [:]
    var conversationE2ee: [String: Bool] = [:]
    /// The groups among them: who is in each, whose keys its messages are sealed for, and who was.
    var conversationGroups: [String: MessageGroup] = [:]
    /// The newest message this device has from each side of a conversation (theirs, or anyone else's in a group, under false): what the next one sealed here says it follows.
    var newest: [String: [Bool: (id: Int, reference: UInt32)]] = [:]

    /// By envelope and what it was opened as (openMessage).
    var opened: [String: MessageCrypto.Opened] = [:]

    var signers: [String: MessageCrypto.Signers] = [:]
    static let openedLimit = 3000
    private var memoryWatch: Task<Void, Never>?

    var cookieJar: (cookies: [HTTPCookie], at: Date)?

    var cookieEpoch = 0
    /// Counts sessions forgotten.
    var sessionEpoch = 0
    private let cookieWatch = CookieWatch()

    /// What a report hands the site, by message.
    var franked: [Int: MessageCrypto.Opened] = [:]

    var me: String?

    var ownRecovery = Set<String>()
    var cloudReadyCache: (account: Int, ready: Bool)?
    var historyJob: HistoryJob?
    /// Counts this device's asks, so a loop waiting on an earlier one leaves a newer one alone.
    var pairAsked = 0
    var pairCancelling: Task<Void, Never>?

    var conversationAsks: [String: MessageRestore.Theirs] = [:]

    /// The site answered a request, with anything at all (AppModel.siteAnswered).
    var reached: (() -> Void)?

    init(protocolClasses: [AnyClass] = []) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Silence between bytes, not the whole request: with the two retries a dead connection says so in about half a minute rather than nearly a whole one.
        configuration.timeoutIntervalForRequest = 10
        configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])
        session = URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
        configuration.timeoutIntervalForRequest = 60
        patientSession = URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
        sendsCookies = protocolClasses.isEmpty
        cookieStore = WKWebsiteDataStore.default().httpCookieStore
        cookieWatch.changed = { [weak self] in
            self?.cookieJar = nil
            self?.cookieEpoch += 1
        }
        cookieStore.add(cookieWatch)
        memoryWatch = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didReceiveMemoryWarningNotification) {
                self?.letGoOfOpened()
            }
        }
    }

    var lastRegisterAgain = Date.distantPast
    static let registerAgainEvery: TimeInterval = 60
    var keptForm: (form: FeedbackForm, at: Date)?
    /// One per session: forgotten at sign-out.
    var token: String?
    /// Set once the site turned out to be from before the move.
    var oldAPIUntil: Date?
    static let oldAPIRecheck: TimeInterval = 60 * 60

    func snapshot() async throws -> AccountSnapshot {
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appAccount))
        let reply = Self.nativeReply(data)

        if response.statusCode == 404 && reply == nil {
            return try await legacySnapshot()
        }
        let body = try Self.nativeBody(data, reply: reply, status: response.statusCode)
        let snapshot = try Self.decode(AccountSnapshot.self, body)
        remember(snapshot.csrf, asked: generation)
        OfflineStore.save(body, as: .settings, generation: generation, strippingToken: true)
        return snapshot
    }

    func dashboard() async throws -> Dashboard {
        try await nativeGet(SiteURLs.appDashboard, as: Dashboard.self, keep: .dashboard)
    }

    func leaderboard(friends: Bool = false) async throws -> Leaderboard {
        var query: [URLQueryItem] = []
        if UserDefaults.standard.bool(forKey: Preferences.showZachKey) { query.append(URLQueryItem(name: "show_zach", value: "1")) }
        if friends { query.append(URLQueryItem(name: "friends", value: "1")) }
        let url = query.isEmpty ? SiteURLs.appLeaderboard : SiteURLs.appLeaderboard.appending(queryItems: query)
        let board = try await nativeGet(url, as: Leaderboard.self, keep: friends ? .friendsLeaderboard : .leaderboard)
        // A site from before friends=1 answers with everyone.
        guard !friends || board.isFriends else { throw AccountError.server(String(localized: "The friends board isn't available yet. Try again later.")) }
        return board
    }

    func profile(id: String? = nil) async throws -> PlayerProfile {
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appProfile(id: id)))
        let body = try Self.nativeBody(data, reply: Self.nativeReply(data), status: response.statusCode)
        let profile = try Self.decode(PlayerProfile.self, body)
        remember(profile.csrf, asked: generation)
        if id == nil {
            OfflineStore.save(body, as: .profile, generation: generation, strippingToken: true)
        }
        return profile
    }

    func searchPlayers(_ query: String, page: Int = 0) async throws -> PlayerSearch {
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appSearch(query, page: page)))
        let body = try Self.nativeBody(data, reply: Self.nativeReply(data), status: response.statusCode)
        return try Self.decode(PlayerSearch.self, body)
    }

    /// `at`: the first page's.
    func friends(matching query: String, onlineFirst: Bool, page: Int = 0, at: Int = 0) async throws -> FriendsPage {
        let url = SiteURLs.appFriends(matching: query, onlineFirst: onlineFirst, page: page, at: at)
        let (data, response) = try await sendNative(URLRequest(url: url))
        let body = try Self.nativeBody(data, reply: Self.nativeReply(data), status: response.statusCode)
        return try Self.decode(FriendsPage.self, body)
    }

    func addFriend(_ playerID: String) async throws {
        let uuid = try Self.uuidField(playerID)
        try await withToken { csrf in
            try await self.change("add_friend", [("uuid", uuid)], csrf: csrf)
        }
    }

    func answerFriendRequest(from playerID: String, accept: Bool) async throws {
        let uuid = try Self.uuidField(playerID)
        try await withToken { csrf in
            try await self.change("pending_friend", [("uuid", uuid), ("r", accept ? "1" : "0")], csrf: csrf)
        }
    }

    func removeFriend(_ playerID: String) async throws {
        let uuid = try Self.uuidField(playerID)
        try await withToken { csrf in
            try await self.change("delete_friend", [("uuid", uuid), ("r", "0")], csrf: csrf)
        }
    }

    func updateBio(_ text: String) async throws {
        let line = Self.bioLine(text)
        try await withToken { csrf in
            try await self.change("bio", [("m", line)], csrf: csrf)
        }
    }

    nonisolated static func bioLine(_ text: String) -> String {
        // By Character, since "\r\n" is one break; components(separatedBy: .newlines) splits it into two scalars and left a double space.
        text.split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// The cookies are set on each request by hand (AccountAPI.send), so URLSession would take them along to another host.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(AccountAPI.redirected(request))
    }
}

/// Tells AccountAPI its copy of the site's cookies is out of date. WebKit holds it weakly; AccountAPI keeps it.
@MainActor
private final class CookieWatch: NSObject, WKHTTPCookieStoreObserver {
    var changed: (() -> Void)?

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { changed?() }
        } else {
            Task { @MainActor in self.changed?() }
        }
    }
}
