import Foundation

/// What the widgets ask the site with. The site gives one to each signed-in device, and it only reads who's online and the boards; it ends with that sign-in.
struct WidgetKey: Codable, Equatable, Sendable {
    var key: String
    /// Whose.
    var player: String
    /// The app's user agent.
    var agent: String
    var since: Date

    static let renewsAfter: TimeInterval = 30 * 86_400
    private static let secret = SharedSecret(service: "io.empanadas.app.widget")

    static func load() -> WidgetKey? {
        secret.read().flatMap { try? JSONDecoder().decode(WidgetKey.self, from: $0) }
    }

    static func save(_ key: WidgetKey?) {
        guard key != load() else { return }
        secret.write(key.flatMap { try? JSONEncoder().encode($0) })
    }
}

/// Keeps the Friends and Leaderboard widgets current without the app (app/widget.php). What was kept last is shown when the site can't be asked.
enum WidgetSite {
    static let site = URL(string: "https://empanadas.io")!
    static let page = site.appending(path: "v2/app/widget.php")
    /// Asked again no sooner: two widgets drawn together ask once.
    static let fresh: TimeInterval = 60

    static func friends(now: Date = Date(), over session: URLSession? = nil) async -> FriendsSnapshot? {
        await current(FriendsSnapshot.key, asking: [URLQueryItem(name: "show", value: "friends")], now: now, over: session) {
            friends(from: $0, asOf: now)
        }
    }

    static func boards(friends: Bool, now: Date = Date(), over session: URLSession? = nil) async -> BoardsSnapshot? {
        var query = [URLQueryItem(name: "show", value: "leaderboard")]
        if friends { query.append(URLQueryItem(name: "friends", value: "1")) }
        if GamesSnapshot.defaults?.bool(forKey: BoardsSnapshot.showsZachKey) == true { query.append(URLQueryItem(name: "show_zach", value: "1")) }
        return await current(BoardsSnapshot.key(friends: friends), asking: query, now: now, over: session) {
            boards(from: $0, asOf: now)
        }
    }

    private static func current<T: SocialSnapshot>(_ key: String, asking query: [URLQueryItem], now: Date, over session: URLSession?,
                                                   read: (Data) -> T?) async -> T? {
        if let kept = T.load(key), abs(now.timeIntervalSince(kept.asOf)) < fresh { return kept }
        if let data = await ask(query, over: session ?? .widget), let new = read(data) {
            new.save(key)
            return new
        }
        // Read again: a sign-out meanwhile took it.
        return T.load(key)
    }

    private static func ask(_ query: [URLQueryItem], over session: URLSession) async -> Data? {
        guard let key = WidgetKey.load() else { return nil }
        var request = URLRequest(url: page.appending(queryItems: query))
        request.setValue("Bearer \(key.key)", forHTTPHeaderField: "Authorization")
        request.setValue(key.agent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              // Signed out meanwhile, or in as someone else.
              WidgetKey.load()?.key == key.key else { return nil }
        // Ended: the app gets another when it's next open.
        if object(data)?["reason"] as? String == "no_key" { WidgetKey.save(nil) }
        return (response as? HTTPURLResponse)?.statusCode == 200 ? data : nil
    }

    // MARK: - Its answers

    static func friends(from data: Data, asOf: Date) -> FriendsSnapshot? {
        guard let friends = object(data)?["friends"] as? [String: Any] else { return nil }
        let list = (friends["list"] as? [[String: Any]] ?? []).prefix(FriendsSnapshot.limit).map { friend in
            FriendsSnapshot.Friend(id: friend["uuid"] as? String ?? "", name: friend["username"] as? String ?? "", picture: picture(friend),
                                   state: friend["state"] as? String ?? "offline", label: friend["label"] as? String ?? "")
        }
        return FriendsSnapshot(total: int(friends["total"]) ?? list.count, online: int(friends["online"]) ?? 0, friends: list, asOf: asOf)
    }

    static func boards(from data: Data, asOf: Date) -> BoardsSnapshot? {
        guard let answer = object(data) else { return nil }
        let you = answer["you"] as? String ?? ""
        let (places, scores, me) = (answer["places"] as? [String: Any], answer["scores"] as? [String: Any], answer["me"] as? [String: Any])
        var boards: [String: BoardsSnapshot.Board] = [:]
        for name in ["spin", "flappy", "tower", WidgetBoard.daily, "goop"] {
            guard let rows = answer[name] as? [[String: Any]] else { continue }
            let all = rows.map { row in
                let id = row["id"] as? String ?? ""
                return BoardsSnapshot.Row(rank: int(row["rank"]) ?? 0, id: id, name: row["username"] as? String ?? "", picture: picture(row),
                                          score: int(row["score"]), isYou: !you.isEmpty && id.lowercased() == you.lowercased())
            }
            let own = int(places?[name]).flatMap { place in
                place < 1 ? nil : BoardsSnapshot.Row(rank: place, id: you, name: me?["username"] as? String ?? "", picture: me.flatMap(picture),
                                                     score: int(scores?[name]), isYou: true)
            }
            boards[name] = BoardsSnapshot.Board(all, own: own)
        }
        return boards.isEmpty ? nil : BoardsSnapshot(boards: boards, asOf: asOf)
    }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func int(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue ?? (value as? String).flatMap { Int($0) }
    }

    private static func picture(_ player: [String: Any]) -> URL? {
        guard player["default_pfp"] as? Bool != true, let path = player["pfp"] as? String, !path.isEmpty,
              let url = URL(string: path, relativeTo: site)?.absoluteURL, url.scheme == "https" else { return nil }
        return url
    }
}

extension URLSession {
    static let widget: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()
}

/// The key goes to that page and nowhere else.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
