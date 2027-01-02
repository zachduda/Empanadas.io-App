import CryptoKit
import SwiftUI

/// `-demoScreen <name>` opens a Debug build on that screen with the made-up account, for the UI tests.
enum DemoLaunch {
#if DEBUG
    static let screen = UserDefaults.standard.string(forKey: "demoScreen")
#else
    static let screen: String? = nil
#endif
    static var isActive: Bool { screen != nil }

    @MainActor
    static func model() -> AppModel {
#if DEBUG
        if let screen {
            DemoData.seed()
            UserDefaults.standard.set(screen != "welcome", forKey: Preferences.signedInKey)
            AboutMessages.seen = true
            LaunchAnimation.hasPlayed = true
            let model = AppModel(account: AccountAPI(protocolClasses: [DemoSite.self]))
            switch screen {
            case "games": model.selectedTab = .games
            case "messages": model.selectedTab = .messages
            case "leaderboard": model.selectedTab = .leaderboard
            case "settings": model.homePath.append(SettingsRoute.main)
            case "profile": model.homePath.append(ProfileRoute.player(id: nil, name: nil))
            case "updates": model.homePath.append(UpdatesRoute.all)
            case "save-points": model.homePath.append(GameDataRoute.savePoints)
            case "find-friends": model.homePath.append(ProfileRoute.findFriends)
            case "player": model.homePath.append(ProfileRoute.player(id: DemoData.palID, name: "pal"))
            case "feedback":
                model.selectedTab = .games
                model.gamesPath.append(GamesRoute.feedback(reason: nil))
            case "conversation":
                model.selectedTab = .messages
                model.messagesPath.append(MessagesRoute.conversation(id: DemoData.palID, name: "pal"))
            case "group":
                model.selectedTab = .messages
                model.messagesPath.append(MessagesRoute.conversation(id: DemoData.groupID, name: nil))
            default: break
            }
            return model
        }
#endif
        return AppModel()
    }
}

#if DEBUG
// MARK: - The made-up account

final class DemoSite: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let body = DemoData.answer(for: url)
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data(#"{"ok":false,"api":1,"reason":"not_found"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// A player a few weeks in: friends, a request waiting, scores in all three games, some pumpkins (shown only in September and October, PumpkinSeason), and two announcements posted since the player last looked.
enum DemoData {
    static let picture = "/Content/Images/defaultpfp.png"
    static let palID = "22222222-2222-2222-2222-222222222222"
    /// Not a friend any more.
    static let strangerID = "88888888-8888-8888-8888-888888888888"
    private static let meID = "11111111111111111111111111111111"
    static let groupID = "99999999-9999-9999-9999-999999999999"

    /// One pal sent, sealed as theirs are.
    static let photoID = 497
    private static let photoNonce = "demo-photo-497"
    private static let myKey = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
    private static let palKey = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
    nonisolated(unsafe) private(set) static var photo: (sealed: Data, cipher: String, opens: MessageCrypto.Photo)?

    /// Three empanadas on a plate.
    @MainActor
    static let plate: Data = {
        let size = CGSize(width: 1200, height: 900)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor(red: 0.24, green: 0.42, blue: 0.44, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for (inset, shade) in [(60.0, 0.86), (72.0, 0.97), (150.0, 0.93)] {
                UIColor(white: shade, alpha: 1).setFill()
                context.cgContext.fillEllipse(in: CGRect(x: 150, y: 0, width: 900, height: 900).insetBy(dx: inset, dy: inset))
            }
            for at in [CGPoint(x: 300, y: 210), CGPoint(x: 600, y: 270), CGPoint(x: 400, y: 460)] {
                ("\u{1F95F}" as NSString).draw(at: at, withAttributes: [.font: UIFont.systemFont(ofSize: 250)])
            }
        }
    }()

    @MainActor
    private static func sealPhoto() -> (sealed: Data, cipher: String, opens: MessageCrypto.Photo)? {
        guard let made = try? MessagePhoto.seal(plate) else { return nil }
        let devices = [myKey, palKey].map { MessageKeys.Device(device: $0.device, key: $0.publicKey) }
        let context = MessageCrypto.Context(sender: palID, recipient: meID, nonce: photoNonce)
        guard let cipher = try? MessageCrypto.seal(MessageText.photoWords("lunch is served"), for: devices, from: palKey, context: context, photo: made.photo) else { return nil }
        return (made.sealed, cipher, made.photo)
    }

    @MainActor
    static func seed() {
        OfflineStore.clear()
        PhotoDraft.clear()
        MessageKeychain.inMemory = [42: myKey.privateKey.rawRepresentation]
        if photo == nil { photo = sealPhoto() }
        OfflineStore.save(json(dashboard), as: .dashboard)
        OfflineStore.save(json(leaderboard), as: .leaderboard)
        OfflineStore.save(json(account), as: .settings)
        OfflineStore.save(json(profile), as: .profile)
        // A model signed in would otherwise fetch every game from the live site while the screens are drawn.
        OfflineGamesRecord.saved()
        UserDefaults.standard.set(posts[2]["id"] as? String, forKey: Preferences.updatesSeenKey)
        // The Games tab's three cases.
        let now = Date()
        PlayHistory.save([.flappy: now.addingTimeInterval(-2 * 3600), .spin: now.addingTimeInterval(-26 * 3600)])
    }

    static func answer(for url: URL) -> Data? {
        switch url.path() {
        case "/v2/app/dashboard.php": json(dashboard)
        case "/v2/app/leaderboard.php": json(leaderboard)
        case "/v2/app/account.php": json(account)
        case "/v2/app/profile.php": json(SiteURLs.queryValue("id", in: url) == nil ? profile : palProfile)
        case "/v2/app/friends.php": json(friendsPage(matching: SiteURLs.queryValue("q", in: url)))
        case "/v2/app/search.php": json(search)
        case "/v1/updates.php": updates(url)
        case "/v2/gamehistory.php": json(savePoints)
        case "/v2/app/messages.php":
            if SiteURLs.queryValue("photo", in: url) == String(photoID) { photo?.sealed } else { json(messages(with: SiteURLs.queryValue("with", in: url))) }
        case "/v2/app/sessions.php": json(sessions)
        case "/v2/app/feedback.php": json(feedback)
        default: nil
        }
    }

    /// The account now, and its save points back over two months, the older ones from before Flappy, Tower and peppers were kept with them, and the oldest from before an anti-cheat reset.
    static var savePoints: [String: Any] {
        let current: [String: Any] = ["prestige": 37, "ascensions": 2, "manual_spins": 280_412, "peppers": 128,
                                      "flappy_best": 41, "tower_best": 18, "goop_best": 48_250]
        let site = DateFormatter()
        site.locale = Locale(identifier: "en_US_POSIX")
        site.timeZone = TimeZone(identifier: "America/New_York")
        site.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let label = DateFormatter()
        label.locale = Locale(identifier: "en_US_POSIX")
        label.timeZone = site.timeZone
        label.dateFormat = "MMM d, yyyy h:mm a"

        func point(_ id: Int, hoursAgo: Double, _ stats: [Any], full: Bool = true,
                   restorable: Bool = true) -> [String: Any] {
            let date = Date().addingTimeInterval(-hoursAgo * 3600)
            var point: [String: Any] = ["id": id, "date": site.string(from: date), "label": label.string(from: date),
                                        "ago": "", "full": full, "restorable": restorable]
            for (key, value) in zip(["prestige", "ascensions", "manual_spins", "peppers", "flappy_best", "tower_best",
                                     "goop_best"],
                                    stats) {
                point[key] = value
            }
            return point
        }
        let points: [[String: Any]] = [
            point(905, hoursAgo: 20, [36, 2, 276_300, 140, 41, 18, 48_250]),
            point(870, hoursAgo: 4 * 24 + 3, [31, 2, 262_950, 96, 38, 15, 31_900]),
            point(812, hoursAgo: 12 * 24 + 7, [18, 2, 241_000, 60, 30, NSNull()]),
            point(640, hoursAgo: 40 * 24, [72, 1, 190_000, 55, NSNull(), NSNull()], full: false),
            point(402, hoursAgo: 70 * 24, [90, 1, 160_000, NSNull(), NSNull(), NSNull()], full: false,
                  restorable: false),
        ]
        var reply: [String: Any] = ["result": true, "more": false, "before": NSNull()]
        reply["current"] = current
        reply["points"] = points
        return reply
    }

    static var inbox: [String: Any] {
        let now = Int(Date().timeIntervalSince1970)
        func row(_ friend: [String: Any], _ preview: String, minutesAgo: Int, fromMe: Bool, unread: Int) -> [String: Any] {
            ["with": friend, "unread": unread, "can_message": true, "reason": NSNull(),
             "last": ["id": 500 - minutesAgo, "from_me": fromMe, "preview": preview, "sent": now - minutesAgo * 60,
                      "read": fromMe || unread == 0] as [String: Any]]
        }
        return ["ok": true, "api": 1, "unread": 5, "blocked": [] as [Any], "max_length": 1000, "csrf": "fixture",
                "groups": ["max": 20, "name_length": 40],
                "conversations": [
                    row(friends[0], "race you to 25? loser buys empanadas", minutesAgo: 3, fromMe: false, unread: 2),
                    groupRow,
                    row(friends[1], "gg, that last ascension was wild", minutesAgo: 95, fromMe: true, unread: 0),
                    row(friends[2], "see you on the leaderboard 👀", minutesAgo: 60 * 30, fromMe: false, unread: 0),
                ]]
    }

    private static func messages(with playerID: String?) -> [String: Any] {
        guard let playerID else { return inbox }
        if PlayerID.same(playerID, groupID) { return group }
        guard PlayerID.same(playerID, strangerID) else { return conversation }
        var with = friend("jellybean", strangerID, state: nil, label: nil)
        with["relation"] = "none"
        return conversation.merging(["with": with, "can_message": false, "reason": "not_friends"] as [String: Any]) { $1 }
    }

    /// With pal, whoever was asked for.
    static var conversation: [String: Any] {
        let now = Int(Date().timeIntervalSince1970)
        func message(_ id: Int, _ text: String, minutesAgo: Int, fromMe: Bool, _ more: [String: Any] = [:]) -> [String: Any] {
            ["id": id, "from_me": fromMe, "text": text, "sent": now - minutesAgo * 60, "read": id < 498].merging(more) { $1 }
        }
        let messages: [[String: Any]?] = [
            message(490, "did you see the new spin game?", minutesAgo: 26 * 60, fromMe: false),
            message(491, "yeah!! the upgrades are so good", minutesAgo: 26 * 60 - 2, fromMe: true,
                    ["reactions": ["mine": NSNull(), "theirs": "🔥"] as [String: Any]]),
            message(492, "I'm at prestige 37 already, and I only started last week. Where did you get to?", minutesAgo: 26 * 60 - 3, fromMe: true),
            message(494, "not telling 🙈", minutesAgo: 25 * 60, fromMe: false, ["edited": now - 24 * 3600]),
            message(495, "I'll find out: https://empanadas.io/leaderboard", minutesAgo: 24, fromMe: true, ["reply_to": 494]),
            message(496, "wrong chat, sorry", minutesAgo: 20, fromMe: false, ["deleted": true]),
            photo.map { message(photoID, "", minutesAgo: 18, fromMe: false, ["cipher": $0.cipher, "nonce": photoNonce]) },
            message(498, "race you to 25?", minutesAgo: 4, fromMe: false, ["reactions": ["mine": "👍", "theirs": NSNull()] as [String: Any]]),
            message(499, "loser buys empanadas", minutesAgo: 3, fromMe: false),
        ]
        var reply: [String: Any] = ["ok": true, "api": 1, "can_message": true, "reason": NSNull(), "blocked": false,
                                    "has_more": false, "seen_up_to": 495, "max_length": 1000, "csrf": "screenshots"]
        reply["with"] = friends[0]
        reply["messages"] = messages.compactMap { $0 }
        reply["now"] = now
        reply["me"] = meID
        reply["photos"] = ["max_bytes": 1_884_188, "webp": true] as [String: Any]
        reply["keys"] = ["mine": [["device": myKey.device, "key": myKey.publicKey]], "theirs": [["device": palKey.device, "key": palKey.publicKey]]]
        return reply
    }

    // MARK: A group

    private static let crewKeys: [String: MessageCrypto.DeviceKey] = [
        meID: myKey, raw(0): palKey, raw(1): MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey()),
        raw(3): MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey()),
    ]

    private static func raw(_ friend: Int) -> String { PlayerID.raw(friends[friend]["id"] as? String ?? "") ?? "" }

    private static var groupWith: [String: Any] {
        ["id": groupID, "username": "Flappy Fridays", "relation": "group", "pfp": "", "default_pfp": true]
    }

    private static var groupRow: [String: Any] {
        let last: [String: Any] = ["id": 489, "from_me": false, "preview": "who's in for tonight?", "sent": Int(Date().timeIntervalSince1970) - 11 * 60,
                                   "read": false, "sender": raw(1), "sender_name": "spinmaster"]
        let shape: [String: Any] = ["id": groupID, "name": "Flappy Fridays", "state": "member", "count": 5, "members": Array(friends[0...2])]
        return ["with": groupWith, "group": shape, "last": last, "unread": 3, "can_message": true, "reason": NSNull()]
    }

    /// Pal runs it, flapjack has no device yet, and the player blocked towerqueen.
    private static var group: [String: Any] {
        let now = Int(Date().timeIntervalSince1970)
        func message(_ id: Int, _ text: String, minutesAgo: Int, from sender: String, _ more: [String: Any] = [:]) -> [String: Any] {
            let nonce = "demo-group-\(id)"
            let context = MessageCrypto.Context(sender: sender, recipient: MessageCrypto.groupContext(groupID), nonce: nonce)
            let devices = crewKeys.values.map { MessageKeys.Device(device: $0.device, key: $0.publicKey) }
            let cipher = crewKeys[sender].flatMap { try? MessageCrypto.seal(text, for: devices, from: $0, context: context) }
            let message: [String: Any] = ["id": id, "from_me": sender == meID, "sender": sender, "cipher": cipher ?? "{}", "nonce": nonce,
                                          "sent": now - minutesAgo * 60, "read": id < 487]
            return message.merging(more) { $1 }
        }
        func note(_ id: Int, _ kind: String, minutesAgo: Int, by sender: String, _ more: [String: Any]) -> [String: Any] {
            let note: [String: Any] = ["id": id, "from_me": sender == meID, "sender": sender, "kind": kind, "text": "", "sent": now - minutesAgo * 60, "read": true]
            return note.merging(more) { $1 }
        }
        func reactions(_ mine: String?, _ all: [(String, [String])]) -> [String: Any] {
            let everyone = all.map { ["emoji": $0.0, "who": $0.1] as [String: Any] }
            return ["reactions": ["mine": mine.map { $0 as Any } ?? NSNull(), "theirs": NSNull(), "all": everyone] as [String: Any]]
        }
        let messages: [[String: Any]] = [
            note(478, "group_created", minutesAgo: 27 * 60, by: raw(0), ["who": [meID, raw(1), raw(3)]]),
            note(479, "group_renamed", minutesAgo: 27 * 60 - 1, by: raw(0), ["name": "Flappy Fridays"]),
            message(480, "ok everyone, same time as last week?", minutesAgo: 26 * 60, from: raw(0)),
            message(481, "I'll bring the empanadas 🥟", minutesAgo: 26 * 60 - 4, from: meID, reactions(nil, [("❤️", [raw(0), raw(1)]), ("🔥", [raw(3)])])),
            note(482, "group_added", minutesAgo: 25 * 60, by: raw(1), ["who": [raw(2)]]),
            message(483, "I can't even get past 20", minutesAgo: 22, from: raw(3), ["blocked": true]),
            message(484, "this game is rigged", minutesAgo: 21, from: raw(3), ["blocked": true]),
            message(485, "my best is 41, good luck", minutesAgo: 18, from: meID, ["reply_to": 480]),
            message(487, "41?? how", minutesAgo: 14, from: raw(0), reactions("😂", [("😂", [meID, raw(1)])])),
            message(488, "practice", minutesAgo: 12, from: raw(1)),
            message(489, "who's in for tonight?", minutesAgo: 11, from: raw(1)),
        ]
        var everyone: [[String: Any]] = []
        var keys: [String: Any] = [:]
        let me = friend("tester", "11111111-1111-1111-1111-111111111111", state: nil, label: nil)
        for (index, person) in ([me] + friends).enumerated() {
            let id = PlayerID.raw(person["id"] as? String ?? "") ?? ""
            let blocked = index == 4
            let more: [String: Any] = ["relation": index == 0 ? "self" : blocked ? "none" : "friends", "me": index == 0, "owner": index == 1, "blocked": blocked,
                                       "has_keys": crewKeys[id] != nil, "joined": now - 27 * 3600]
            everyone.append(person.merging(more) { $1 })
            if let key = crewKeys[id] { keys[id] = [["device": key.device, "key": key.publicKey]] }
        }
        var shape: [String: Any] = ["id": groupID, "name": "Flappy Fridays", "state": "member", "owner": raw(0), "count": 5, "max": 20]
        shape["tag"] = "demo"
        shape["members"] = everyone
        shape["keys"] = keys
        var reply: [String: Any] = ["ok": true, "api": 1, "can_message": true, "reason": NSNull(), "blocked": false, "has_more": false,
                                    "seen_up_to": 0, "max_length": 1000, "csrf": "screenshots", "typing": true]
        reply["typing_who"] = [raw(0)]
        reply["with"] = groupWith
        reply["group"] = shape
        reply["messages"] = messages
        reply["now"] = now
        reply["me"] = meID
        reply["e2ee"] = ["on": true, "by": NSNull()] as [String: Any]
        reply["photos"] = ["max_bytes": 1_884_188, "webp": true] as [String: Any]
        return reply
    }

    static var sessions: [String: Any] {
        func session(_ id: Int, _ name: String, _ kind: String, app: Bool, secondsAgo: Int) -> [String: Any] {
            ["id": id, "name": name, "kind": kind, "app": app, "ip": "203.0.113.\(id)", "seconds_ago": secondsAgo, "current": id == 1]
        }
        return ["ok": true, "api": 1, "csrf": "screenshots", "trusted_browsers": 2,
                "sessions": [
                    session(1, "Empanadas.io on iPhone", "ios", app: true, secondsAgo: 0),
                    session(2, "Empanadas.io for Windows", "desktop", app: true, secondsAgo: 3 * 3600),
                    session(3, "Safari on Mac", "browser", app: false, secondsAgo: 9 * 86400),
                ],
                "activity": [
                    ["id": 9, "action": "Signed in on Safari on Mac", "seconds_ago": 9 * 86400] as [String: Any],
                    ["id": 8, "action": "Added a passkey", "seconds_ago": 30 * 86400] as [String: Any],
                ]]
    }

    static var feedback: [String: Any] {
        ["ok": true, "api": 1, "csrf": "screenshots", "email": "tester@example.com", "email_verified": true,
         "subjects": FeedbackForm.builtIn.subjects.map { ["id": $0.id, "key": $0.key, "label": $0.label] as [String: Any] }]
    }

    static var posts: [[String: Any]] { [
        post("k3n9q2", "Spin Got a Makeover", "2 hours ago", """
            <p>The <b>Spin</b> game has a fresh look, and it&#39;s <i>faster</i> on every device.</p>
            <ul><li>New upgrades in the shop</li><li>Smoother animations</li><li>Haptics on iPhone</li></ul>
            <p>Give it a <a href="/spin">spin</a> and tell us what you think!</p>
            """),
        post("f7h2m1", "Tower Leaderboards Are Live", "3 days ago", """
            <h3>Stack your way to the top</h3>
            Your tallest tower now counts on the leaderboard. See <a href="/leaderboard">where you rank</a>.
            """),
        post("a1b2c3", "Welcome to the App! &#x1F389;", "2 weeks ago", """
            <p>Empanadas.io is on iPhone and iPad now.</p>
            <blockquote>Play offline, and your saves sync when you&#39;re back.</blockquote>
            """, edited: "1 week ago"),
        post("z9y8x7", "Pumpkin Season", "1 month ago", "<p>&#x1F383; Pumpkins are back for October.</p>"),
    ] }

    private static func post(_ id: String, _ title: String, _ date: String, _ content: String,
                             edited: String? = nil) -> [String: Any] {
        var post: [String: Any] = ["id": id, "title": title, "content": content, "date": date]
        post["edited"] = edited.map { $0 as Any } ?? false
        post["author"] = ["username": "zach", "uuid": "55555555-5555-5555-5555-555555555555", "is_admin": true,
                          "pfp": picture, "default_pfp": true] as [String: Any]
        return post
    }

    private static func updates(_ url: URL) -> Data {
        var reply: [String: Any] = ["total": posts.count, "last_checked": Int(Date().timeIntervalSince1970)]
        let index: Int?
        if let id = SiteURLs.queryValue("post", in: url) {
            index = posts.firstIndex { $0["id"] as? String == id }
        } else {
            let page = Int(SiteURLs.queryValue("page", in: url) ?? "") ?? 0
            index = posts.indices.contains(page) ? page : nil
        }
        if let index {
            reply.merge(posts[index]) { _, post in post }
        }
        reply["found"] = index != nil
        reply["page"] = index ?? 0
        return json(reply)
    }

    private static func json(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private static func friend(_ name: String, _ id: String, state: String?, label: String?) -> [String: Any] {
        var friend: [String: Any] = ["username": name, "uuid": id, "id": id, "pfp": picture, "default_pfp": true,
                                     "relation": "friends", "is_you": false]
        friend["state"] = state.map { $0 as Any } ?? NSNull()
        friend["label"] = label.map { $0 as Any } ?? NSNull()
        return friend
    }

    private static var friends: [[String: Any]] { [
        friend("pal", palID, state: "online", label: "Online"),
        friend("spinmaster", "33333333-3333-3333-3333-333333333333", state: "idle", label: "Idle"),
        friend("flapjack", "66666666-6666-6666-6666-666666666666", state: "offline", label: "2 hours ago"),
        friend("towerqueen", "77777777-7777-7777-7777-777777777777", state: "offline", label: "1 day ago"),
    ] }

    private static func friendsPage(matching query: String?) -> [String: Any] {
        let found = friends.filter { friend in query.map { (friend["username"] as? String ?? "").contains($0) } ?? true }
        return ["ok": true, "api": 1, "total": 6, "online": 1, "has_more": false, "friends": found]
    }

    /// For "pal": a friend, someone who asked to be one, and two others.
    private static var search: [String: Any] {
        func player(_ name: String, _ digit: String, _ relation: String, isPrivate: Bool = false) -> [String: Any] {
            var player = friend(name, "\(digit)0000000-0000-4000-8000-000000000000", state: nil, label: nil)
            player["relation"] = relation
            player["private"] = isPrivate
            player["accepts_requests"] = true
            return player
        }
        var pal = friends[0]
        pal["accepts_requests"] = true
        return ["ok": true, "api": 1, "query": "pal", "page": 0, "has_more": false,
                "results": [pal, player("palomino", "a", "incoming"), player("palette", "b", "none"),
                            player("tropical_pal", "c", "none", isPrivate: true)]]
    }

    private static var spinHistory: [[String: Any]] {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: Date())
        var total = 200_000
        return (0..<60).reversed().map { back -> [String: Any] in
            let day = calendar.date(byAdding: .day, value: -back, to: today)!
            total += back % 7 == 0 ? 4_000 : 900 + (back * 37) % 700
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let date = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
            return ["date": date, "spins": total]
        }
    }

    /// In steps: as one expression the compiler gives up on its type.
    static var daily: [String: Any] {
        let rewards: [Int] = [10, 12, 15, 18, 22, 26, 30]
        var week: [[String: Any]] = []
        for (index, reward) in rewards.enumerated() {
            let day: Int = index + 1
            let tile: [String: Any] = ["day": day, "reward": reward, "done": day < 5, "today": day == 5]
            week.append(tile)
        }
        var daily: [String: Any] = ["claimed": false, "streak": 4, "day": 5, "reward": 22, "tomorrow": 26, "best": 9, "total": 23]
        daily["base_reward"] = 10
        daily["streak_reward"] = 30
        daily["streak_days"] = 7
        daily["next_in"] = NSNull()
        daily["week"] = week
        return daily
    }

    static var dashboard: [String: Any] {
        let account: [String: Any] = ["username": "tester", "uuid": "11111111-1111-1111-1111-111111111111",
                                      "pfp": picture, "has_custom_pfp": false, "email_verified": true, "days": 412]
        let spin: [String: Any] = ["lifetime": 280_412, "prestige": 37, "ascends": 2, "spins": 51_000, "progress": 37.0]
        let flappy: [String: Any] = ["high": 41, "recent": 23, "played": 96, "progress": 56.1]
        let tower: [String: Any] = ["high": 18, "recent": 12, "played": 40, "progress": 66.7]
        let xp: [String: Any] = ["total": 733, "rank": "Grand Empanada", "icon": "🔥", "next": 1000,
                                 "next_rank": "Eldest Empanada", "progress": 46.6]
        let friendsCard: [String: Any] = ["total": 6, "online": 1, "pending": 1, "list": friends]
        var dashboard: [String: Any] = ["ok": true, "api": 1, "peppers": 128, "pumpkins": 4, "pumpkin_season": true]
        dashboard["account"] = account
        dashboard["spin"] = spin
        dashboard["flappy"] = flappy
        dashboard["tower"] = tower
        dashboard["goop"] = ["high": 48_250, "recent": 31_900, "played": 37, "progress": 66.1,
                                 "furthest": 14, "rats": 2_140] as [String: Any]
        dashboard["xp"] = xp
        dashboard["friends"] = friendsCard
        dashboard["spin_history"] = spinHistory
        dashboard["daily"] = daily
        dashboard["generated"] = Int(Date().timeIntervalSince1970)
        return dashboard
    }

    static var leaderboard: [String: Any] {
        let names = ["empanada", "spinmaster", "tester", "pal", "flapjack", "towerqueen", "shy", "newbie",
                     "luckyloop", "crunchy"]
        func rows(_ best: Int, _ step: Int, _ extra: (Int) -> [String: Any]) -> [[String: Any]] {
            names.enumerated().map { index, name in
                var row: [String: Any] = ["rank": index + 1, "id": String(format: "%04X", index + 1),
                                          "username": name, "pfp": picture, "default_pfp": true]
                row["private"] = name == "shy"
                if name != "shy" { row["score"] = best - index * step }
                for (key, value) in extra(index) { row[key] = value }
                return row
            }
        }
        var board: [String: Any] = ["ok": true, "api": 1, "you": "0003", "age": 5, "ttl": 45,
                                    "places": ["spin": 3, "flappy": 3, "tower": 3, "tower_daily": 3],
                                    "daily_best": 38]
        board["spin"] = rows(900_000, 70_000) { index in
            let ascends = 5 - index / 2
            let prestige = 90 - index * 7
            return ["ascends": ascends, "prestige": prestige]
        }
        board["flappy"] = rows(120, 9) { index in ["recent": 30 - index] }
        board["tower"] = rows(60, 4) { index in ["recent": 20 - index] }
        board["goop"] = rows(96_400, 7_350) { index in ["level": 24 - index * 2] }
        board["tower_daily"] = rows(46, 4) { _ in [:] }
        board["generated"] = Int(Date().timeIntervalSince1970)
        return board
    }

    static var account: [String: Any] {
        var profile: [String: Any] = ["id": 42, "username": "tester", "email": "tester@example.com",
                                      "email_verified": true, "pfp": picture, "pfp_small": picture,
                                      "has_custom_pfp": false, "two_factor": true, "passkeys": 1]
        profile["created_at"] = "2025-09-06 00:07:58"
        profile["birthday"] = "2000-08-02"
        profile["star_sign"] = "Leo"
        profile["connections"] = ["google"]
        let settings: [String: Int] = ["publicaccount": 1, "starsign": 1, "allownf": 1, "analytics": 1, "theme": 0,
                                       "promoemails": 0, "otheremails": 1, "recapemails": 1, "newsignins": 1]
        var account: [String: Any] = ["ok": true, "api": 1, "has_birthday": true, "csrf": "screenshots"]
        account["account"] = profile
        account["settings"] = settings
        return account
    }

    static var profile: [String: Any] {
        var player: [String: Any] = ["id": "11111111-1111-1111-1111-111111111111", "username": "tester",
                                     "pfp": picture, "default_pfp": true, "is_self": true, "admin": false,
                                     "supporter": true, "private": false, "email_verified": true, "days": 412]
        player["member_since"] = "2025-09-06 00:07:58"
        player["presence"] = ["state": "online", "label": "Online"]
        player["bio"] = "Spinning since day one."
        player["star_sign"] = ["name": "Leo", "symbol": "♌", "blurb": "Fierce and ready to win. Leos are fun."]

        let breakdown: [[String: Any]] = [
            ["label": "Lifetime Spins", "xp": 429, "percent": 58],
            ["label": "Ascensions", "xp": 250, "percent": 34],
            ["label": "Flappy", "xp": 54, "percent": 8],
        ]
        var xp: [String: Any] = ["total": 733, "rank": "Grand Empanada", "icon": "🔥", "range": "500 - 1,000 XP",
                                 "next": 1000, "next_rank": "Eldest Empanada", "progress": 46.6]
        xp["breakdown"] = breakdown

        var stats: [String: Any] = ["pumpkins": 4, "pumpkin_season": true]
        stats["spin"] = ["lifetime": 280_412, "current": 51_000, "ascends": 2, "prestige": 37]
        stats["flappy"] = ["high": 41, "played": 96, "recent": 23]
        stats["tower"] = ["high": 18, "played": 40, "recent": 12, "best_streak": 6, "perfects": 31]
        stats["goop"] = ["high": 48_250, "played": 37, "recent": 31_900, "furthest": 14, "rats": 2_140]
        stats["peppers"] = ["current": 128, "lifetime": 410]

        var request = friend("empfan", "44444444-4444-4444-4444-444444444444", state: nil, label: nil)
        request["relation"] = "incoming"
        let friendsCard: [String: Any] = ["total": 6, "pending": 1, "list": [request] + friends]

        var profile: [String: Any] = ["ok": true, "api": 1, "csrf": "screenshots"]
        profile["profile"] = player
        profile["relationship"] = ["state": "self", "accepts_requests": true] as [String: Any]
        profile["xp"] = xp
        profile["stats"] = stats
        profile["friends"] = friendsCard
        return profile
    }

    /// Ahead of the player in some games, behind in others.
    static var palProfile: [String: Any] {
        var pal = profile
        var player = pal["profile"] as? [String: Any] ?? [:]
        player["id"] = palID
        player["username"] = "pal"
        player["is_self"] = false
        player["supporter"] = false
        player["bio"] = "Tower or bust."
        pal["profile"] = player
        pal["relationship"] = ["state": "friends", "accepts_requests": true] as [String: Any]

        var stats = pal["stats"] as? [String: Any] ?? [:]
        stats["spin"] = ["lifetime": 690_000, "current": 12_400, "ascends": 4, "prestige": 69]
        stats["flappy"] = ["high": 33, "played": 58, "recent": 9]
        stats["tower"] = ["high": 27, "played": 112, "recent": 21, "best_streak": 9, "perfects": 84]
        pal["stats"] = stats

        var you = friend("tester", "11111111-1111-1111-1111-111111111111", state: "online", label: "Online")
        you["relation"] = "self"
        you["is_you"] = true
        let list: [[String: Any]] = [you] + friends[1...2]
        pal["friends"] = ["total": 3, "pending": 0, "list": list] as [String: Any]
        return pal
    }
}
#endif
