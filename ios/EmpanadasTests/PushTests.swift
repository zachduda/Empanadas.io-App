import UserNotifications
import XCTest
@testable import Empanadas

@MainActor
final class PushTests: XCTestCase {
    func testAReplyThatDidNotGoOutlastsItsMessageBeingRead() {
        let player = "ab12cd34000011112222333344445555"
        let message = MessageNotification(from: player, messageID: 12).userInfo
        let unsent = MessageNotification(from: player, messageID: 12, draft: "on my way", nonce: "nonce-reply12").userInfo
        XCTAssertTrue(PushNotifications.isRead(message, upTo: 12))
        XCTAssertTrue(PushNotifications.isRead(message, upTo: 0))
        XCTAssertFalse(PushNotifications.isRead(message, upTo: 11))
        XCTAssertFalse(PushNotifications.isRead(unsent, upTo: 12), "its words are nowhere else")
        XCTAssertFalse(PushNotifications.isRead(unsent, upTo: 0))
    }

    private let player = "ab12cd34-0000-1111-2222-333344445555"

    private func userInfo(_ json: String) -> [AnyHashable: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [AnyHashable: Any] ?? [:]
    }

    func testReadsAMessagesNotification() {
        let message = MessageNotification(userInfo: userInfo(#"""
        {"aps":{"alert":{"title":"SpinQueen","body":"race you"},"sound":"default","badge":3,"thread-id":"dm-ab12cd34000011112222333344445555","category":"message"},
         "dm":{"from":"AB12CD34-0000-1111-2222-333344445555","name":"SpinQueen","message":42,"unread":2}}
        """#))
        XCTAssertEqual(message, MessageNotification(from: player, messageID: 42, name: "SpinQueen", unread: 2))
    }

    func testReadsAFriendRequestsNotification() {
        let info = userInfo(#"""
        {"aps":{"alert":{"title":"Friend Request","body":"SpinQueen wants to be your friend."},"thread-id":"friends","category":"friend_request","badge":1},
         "friend":{"from":"AB12CD34000011112222333344445555","name":"SpinQueen","kind":"request"}}
        """#)
        XCTAssertEqual(PushNotice(userInfo: info), .friend(FriendNotification(from: "ab12cd34000011112222333344445555", name: "SpinQueen", kind: .request)))
        let accepted = userInfo(#"{"aps":{},"friend":{"from":"ab12cd34000011112222333344445555","name":"SpinQueen","kind":"accepted"}}"#)
        XCTAssertEqual(FriendNotification(userInfo: accepted)?.kind, .accepted)
        XCTAssertNil(FriendNotification(userInfo: userInfo(#"{"friend":{"from":"nobody"}}"#)))
    }

    func testATapOpensWhatItIsAbout() {
        XCTAssertEqual(PushNotice.message(MessageNotification(from: player, messageID: 1)).route, .messages(player))
        XCTAssertEqual(PushNotice.friend(FriendNotification(from: player, name: "x", kind: .request)).route, .profile(player))
        XCTAssertEqual(PushNotice.pair(PairNotification(device: String(repeating: "a", count: 32), label: "")).route, .messages(nil))
        XCTAssertEqual(PushNotice.daily(DailyNotification(day: "2026-12-07", streak: 3, reward: 10)).route, .home)
    }

    func testReadsADailyRemindersNotification() {
        let info = userInfo(#"""
        {"aps":{"alert":{"title":"Don't blow your 4-day streak now","body":"You've come this far for 10 peppers."},"sound":"default","thread-id":"daily"},
         "daily":{"on":"2026-12-07","streak":4,"reward":10}}
        """#)
        let daily = DailyNotification(day: "2026-12-07", streak: 4, reward: 10)
        XCTAssertEqual(PushNotice(userInfo: info), .daily(daily))
        XCTAssertEqual(DailyNotification(userInfo: daily.userInfo), daily)
        XCTAssertNil(DailyNotification(userInfo: userInfo(#"{"daily":{"streak":1}}"#)))
    }

    func testReadsABroadcastsNotification() {
        let info = userInfo(#"""
        {"aps":{"alert":{"title":"New game: Tower","body":"Stack it as high as you can."},"sound":"default","thread-id":"broadcast"},
         "broadcast":{"post":"tower-launch"}}
        """#)
        XCTAssertEqual(PushNotice(userInfo: info), .broadcast(BroadcastNotification(post: "tower-launch")))
        XCTAssertEqual(PushNotice.broadcast(BroadcastNotification(post: "tower-launch")).route, .updates("tower-launch"))
        XCTAssertEqual(BroadcastNotification(userInfo: userInfo(#"{"broadcast":{"post":12}}"#))?.post, "12")
        let bare = BroadcastNotification(userInfo: userInfo(#"{"aps":{},"broadcast":{}}"#))
        XCTAssertEqual(bare, BroadcastNotification())
        XCTAssertEqual(PushNotice.broadcast(BroadcastNotification()).route, .updates(nil))
        XCTAssertNil(BroadcastNotification(userInfo: userInfo(#"{"broadcast":{"post":"<script>"}}"#))?.post)
        XCTAssertEqual(BroadcastNotification(userInfo: BroadcastNotification(post: "a1").userInfo), BroadcastNotification(post: "a1"))
    }

    func testReadsAFriendsAskForACopyAndItBeingSent() {
        let ask = userInfo(#"""
        {"aps":{"alert":{"title":"SpinQueen Asked for Your Copy","body":"..."},"thread-id":"restore","category":"restore"},
         "restore":{"from":"AB12CD34000011112222333344445555","name":"SpinQueen"}}
        """#)
        let asked = RestoreNotification(from: "ab12cd34000011112222333344445555", name: "SpinQueen")
        XCTAssertEqual(PushNotice(userInfo: ask), .restore(asked))
        XCTAssertEqual(PushNotice.restore(asked).route, .messages("ab12cd34000011112222333344445555"))
        let sent = userInfo(#"""
        {"aps":{"alert":{"title":"Messages Restored From SpinQueen","body":"..."},"thread-id":"restore"},
         "restored":{"from":"ab12cd34000011112222333344445555","name":"SpinQueen","device":"0123456789abcdef0123456789abcdef","label":"iPhone"}}
        """#)
        let restored = RestoreNotification(from: "ab12cd34000011112222333344445555", name: "SpinQueen",
                                           device: "0123456789abcdef0123456789abcdef", label: "iPhone")
        XCTAssertEqual(PushNotice(userInfo: sent), .restore(restored))
        XCTAssertEqual(PushNotice.restore(restored).route, .messages(nil))
        XCTAssertEqual(RestoreNotification(userInfo: restored.userInfo), restored)
        XCTAssertEqual(RestoreNotification(userInfo: asked.userInfo), asked)
        XCTAssertNil(RestoreNotification(userInfo: userInfo(#"{"restored":{"from":"ab12cd34000011112222333344445555","device":"x"}}"#)))
        XCTAssertNil(RestoreNotification(userInfo: userInfo(#"{"restore":{"from":"nobody"}}"#)))
    }

    func testReadsAPairingAsksNotification() {
        let info = userInfo(#"""
        {"aps":{"alert":{"title":"New Device Wants Your Messages","body":"Chrome on Mac is asking to read your encrypted messages. Tap to approve it."},"thread-id":"pair","category":"pair"},
         "pair":{"device":"0123456789ABCDEF0123456789ABCDEF","label":"Chrome on Mac"}}
        """#)
        XCTAssertEqual(PushNotice(userInfo: info), .pair(PairNotification(device: "0123456789abcdef0123456789abcdef", label: "Chrome on Mac")))
        XCTAssertNil(PairNotification(userInfo: userInfo(#"{"pair":{"device":"not a device"}}"#)))
        let mine = PairNotification(device: String(repeating: "b", count: 32), label: "iPhone")
        XCTAssertEqual(PairNotification(userInfo: mine.userInfo), mine)
    }

    func testTheAppsOwnNotificationReadsBackAsTheSites() {
        // A reply that didn't go: its notification opens the conversation with the reply in the box.
        let unsent = MessageNotification(from: player, messageID: 7, name: "SpinQueen", draft: "on my way", nonce: "nonce-reply12")
        XCTAssertEqual(MessageNotification(userInfo: unsent.userInfo), unsent)
        XCTAssertEqual(MessageNotification(userInfo: unsent.userInfo)?.nonce, "nonce-reply12", "tried again under the same id")
        let friend = FriendNotification(from: player, name: "SpinQueen", kind: .request)
        XCTAssertEqual(FriendNotification(userInfo: friend.userInfo), friend)
    }

    func testTheButtonsOnTheSitesCategories() {
        let categories = Dictionary(uniqueKeysWithValues: NotificationActions.categories.map { ($0.identifier, $0) })
        XCTAssertEqual(Set(categories.keys), ["message", "friend_request", "tower_challenge"])
        let message = categories["message"]?.actions ?? []
        XCTAssertEqual(message.map(\.identifier), ["reply", "read"])
        XCTAssertTrue(message.first is UNTextInputNotificationAction, "Reply takes text")
        XCTAssertTrue(message.first?.options.contains(.authenticationRequired) ?? false, "replying needs the phone unlocked")
        let friend = categories["friend_request"]?.actions ?? []
        XCTAssertEqual(friend.map(\.identifier), ["accept", "decline"])
        XCTAssertTrue(friend.allSatisfy { $0.options.contains(.authenticationRequired) })
        let challenge = categories["tower_challenge"]?.actions ?? []
        XCTAssertEqual(challenge.map(\.identifier), ["accept", "decline"])
        XCTAssertTrue(challenge.first?.options.contains(.foreground) ?? false, "Accept opens the match")
        XCTAssertTrue(challenge.last?.options.contains(.authenticationRequired) ?? false)
    }

    func testReadsATowerChallengeAndItsRetraction() {
        let info = userInfo(#"""
        {"aps":{"alert":{"title":"Tower Challenge","body":"SpinQueen challenged you to Tower Versus."},"thread-id":"versus","category":"tower_challenge"},
         "versus":{"id":"AbCdEfGh12345678","from":"ab12cd34000011112222333344445555","name":"SpinQueen","expires":1797000000}}
        """#)
        let versus = VersusNotification(matchID: "AbCdEfGh12345678", from: "ab12cd34000011112222333344445555", name: "SpinQueen",
                                        expires: Date(timeIntervalSince1970: 1_797_000_000))
        XCTAssertEqual(PushNotice(userInfo: info), .versus(versus))
        XCTAssertEqual(PushNotice.versus(versus).route, .game(.tower, .match("AbCdEfGh12345678")))
        XCTAssertEqual(VersusNotification(userInfo: versus.userInfo), versus)
        XCTAssertNil(VersusNotification(userInfo: userInfo(#"{"versus":{"id":"../x"}}"#)))
        let retract = userInfo(#"{"aps":{"content-available":1},"versus":{"retract":"AbCdEfGh12345678"}}"#)
        XCTAssertEqual(VersusRetraction(userInfo: retract)?.matchID, "AbCdEfGh12345678")
        XCTAssertNil(PushNotice(userInfo: retract), "a retraction is not a challenge")
        XCTAssertNil(VersusRetraction(userInfo: info))
    }

    func testReadsAFriendBeatingABest() {
        let info = userInfo(#"""
        {"aps":{"alert":{"title":"SpinQueen beat your Flappy best","body":"25 to your 20. Time to take it back?"},"thread-id":"score"},
         "score":{"from":"AB12CD34000011112222333344445555","name":"SpinQueen","game":"flappy","score":25}}
        """#)
        let score = ScoreNotification(from: "ab12cd34000011112222333344445555", name: "SpinQueen", game: .flappy)
        XCTAssertEqual(PushNotice(userInfo: info), .score(score))
        XCTAssertEqual(PushNotice.score(score).route, .game(.flappy))
        XCTAssertEqual(ScoreNotification(userInfo: score.userInfo), score)
        XCTAssertNil(ScoreNotification(userInfo: userInfo(#"{"score":{"from":"ab12cd34000011112222333344445555","game":"chess"}}"#)))
        XCTAssertNil(ScoreNotification(userInfo: userInfo(#"{"score":{"from":"nobody","game":"flappy"}}"#)))
    }

    func testANotificationThatIsntAMessagesIsNone() {
        XCTAssertNil(MessageNotification(userInfo: userInfo(#"{"aps":{"alert":"hi"}}"#)))
        XCTAssertNil(MessageNotification(userInfo: userInfo(#"{"dm":{"from":"nobody","message":1}}"#)))
        XCTAssertNil(MessageNotification(userInfo: userInfo(#"{"dm":"x"}"#)))
        XCTAssertNil(MessageNotification(userInfo: [:]))
    }

    func testABadgeIsOptional() {
        let message = MessageNotification(userInfo: userInfo(#"{"aps":{"alert":"x"},"dm":{"from":"ab12cd34000011112222333344445555"}}"#))
        XCTAssertEqual(message?.unread, nil)
        XCTAssertEqual(message?.name, nil)
        XCTAssertEqual(message?.messageID, 0)
        XCTAssertEqual(message?.from, "ab12cd34000011112222333344445555")
    }

    func testOneConversationIsOneThreadAsTheSiteGroupsIt() {
        XCTAssertEqual(MessageNotification.threadID(for: player), "dm-ab12cd34000011112222333344445555")
        XCTAssertEqual(MessageNotification.threadID(for: player.uppercased()), MessageNotification.threadID(for: player))
    }

    func testTheDeviceTokenAsTheSiteTakesIt() {
        XCTAssertEqual(PushToken.hex(Data([0xAB, 0x01, 0x00, 0xFF])), "ab0100ff")
        XCTAssertEqual(PushToken.hex(Data(repeating: 0x12, count: 32)).count, 64)
        #if DEBUG
        XCTAssertEqual(PushToken.environment, "sandbox")
        #else
        XCTAssertEqual(PushToken.environment, "production")
        #endif
    }

    func testRegisteringAndHandingBackADevice() async throws {
        PushSite.posted = []
        let api = AccountAPI(protocolClasses: [PushSite.self])
        _ = try await api.conversations()
        let token = String(repeating: "a1", count: 32)
        try await api.registerPush(token: token, environment: "sandbox", timeZone: "America/Chicago", language: "es")
        try await api.unregisterPush(token: token)
        XCTAssertEqual(PushSite.posted.count, 2)
        XCTAssertEqual(PushSite.posted[0]["action"], "register")
        XCTAssertEqual(PushSite.posted[0]["token"], token)
        XCTAssertEqual(PushSite.posted[0]["environment"], "sandbox")
        XCTAssertEqual(PushSite.posted[0]["timezone"], "America/Chicago", "the zone the daily reminder is sent at 8PM in")
        XCTAssertEqual(PushSite.posted[0]["language"], "es", "what the notifications are worded in")
        for kind in ["messages", "friends", "challenges", "scores", "reminders", "broadcast"] {
            XCTAssertEqual(PushSite.posted[0][kind], "1", "\(kind) is on unless turned off")
        }
        XCTAssertEqual(PushSite.posted[0]["csrf"], "account-token", "registering carries the session's token")
        XCTAssertEqual(PushSite.posted[1]["action"], "unregister")
        XCTAssertEqual(PushSite.posted[1]["token"], token)
        XCTAssertNil(PushSite.posted[1]["csrf"], "handing back needs no session, so no token")
    }

    func testRegisteringWithAKindOff() async throws {
        PushSite.posted = []
        let api = AccountAPI(protocolClasses: [PushSite.self])
        _ = try await api.conversations()
        for kind in PushKind.allCases {
            try await api.registerPush(token: String(repeating: "b2", count: 32), environment: "sandbox", off: [kind])
            XCTAssertEqual(PushKind.allCases.filter { PushSite.posted.last?[$0.rawValue] == "0" }, [kind])
            XCTAssertEqual(PushKind.allCases.filter { PushSite.posted.last?[$0.rawValue] == "1" }.count, PushKind.allCases.count - 1)
        }
    }

    @MainActor
    func testASwitchIsKept() {
        let push = PushNotifications.shared
        for kind in PushKind.allCases {
            let key = "push.\(kind.rawValue)"
            let was = push.isOn(kind)
            push.set(kind, on: !was)
            XCTAssertEqual(push.isOn(kind), !was)
            XCTAssertEqual(UserDefaults.standard.object(forKey: key) as? Bool, !was)
            push.set(kind, on: was)
            XCTAssertEqual(push.isOn(kind), was)
        }
    }

    func testARefusedRegistrationIsAnError() async {
        PushSite.posted = []
        let api = AccountAPI(protocolClasses: [PushSite.self])
        do {
            _ = try await api.conversations()
            try await api.registerPush(token: "nope", environment: "production")
            XCTFail("a token the site refused was taken as registered")
        } catch let error as AccountError {
            XCTAssertEqual(error, .unavailable("invalid_token"))
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}

/// Refuses anything that isn't a token, and records what each POST carried.
private final class PushSite: URLProtocol {
    nonisolated(unsafe) static var posted: [[String: String]] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        var status = 200
        let body: String
        if url.path().hasSuffix("/messages.php") {
            body = #"{"ok":true,"api":1,"conversations":[],"unread":0,"blocked":[],"csrf":"account-token"}"#
        } else {
            let form = Self.form(request)
            Self.posted.append(form)
            if (form["token"] ?? "").count < 64 {
                status = 400
                body = #"{"ok":false,"api":1,"reason":"invalid_token"}"#
            } else {
                body = #"{"ok":true,"api":1,"registered":true,"sending":true}"#
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func form(_ request: URLRequest) -> [String: String] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
        }
        var components = URLComponents()
        components.percentEncodedQuery = String(decoding: data, as: UTF8.self)
        var out: [String: String] = [:]
        for item in components.queryItems ?? [] { out[item.name] = item.value ?? "" }
        return out
    }
}
