import XCTest
@testable import Empanadas

/// Pinned conversations, the friends list's search, any emoji as a reaction, Spotlight and Siri's list of the games.
@MainActor
final class FindingThingsTests: XCTestCase {
    private let player = "ab12cd34-0000-1111-2222-333344445555"

    override func setUp() async throws {
        OfflineStore.clear()
        MessageStore.forget()
        PinnedConversations.clear()
        LongSite.reset()
        UserDefaults.standard.removeObject(forKey: MessageDeviceBook.encryptedKey)
        UserDefaults.standard.set(true, forKey: Preferences.signedInKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: Preferences.signedInKey)
        PinnedConversations.clear()
        OfflineStore.clear()
        MessageStore.forget()
    }

    func testPinnedConversationsComeFirstEvenFromAnOlderPage() async throws {
        let app = AppModel(account: AccountAPI(protocolClasses: [LongSite.self]))
        LongSite.inbox = [("a", 40), ("b", 30), ("c", 20), ("d", 10)]
        let inbox = InboxModel()
        await inbox.load(app: app)
        XCTAssertEqual(inbox.shown.map(\.with.username), ["a", "b"])
        inbox.setPinned(inbox.shown[1], true)
        XCTAssertEqual(inbox.shown.map(\.with.username), ["b", "a"])

        PinnedConversations.save([String(repeating: "d", count: 32)])
        let later = InboxModel()
        await later.load(app: app)
        XCTAssertEqual(later.shown.map(\.with.username), ["d", "a", "b", "c"])
        later.removed(String(repeating: "d", count: 32))
        XCTAssertEqual(PinnedConversations.all(), [], "a deleted conversation comes back unpinned")
    }

    func testAPinnedConversationIsLookedForAgainAfterAFailure() async throws {
        let app = AppModel(account: AccountAPI(protocolClasses: [LongSite.self]))
        LongSite.inbox = [("a", 40), ("b", 30), ("c", 20), ("d", 10)]
        PinnedConversations.save([String(repeating: "d", count: 32)])
        LongSite.refusesNextOlder = true
        let inbox = InboxModel()
        await inbox.load(app: app)
        XCTAssertEqual(inbox.shown.map(\.with.username), ["a", "b"])
        await inbox.load(app: app)
        XCTAssertEqual(inbox.shown.map(\.with.username), ["d", "a", "b", "c"])
    }

    func testFriendsAreFoundAndSorted() throws {
        let profile = try JSONDecoder().decode(PlayerProfile.self, from: Data(#"""
            {"profile":{"username":"me","is_self":true},"friends":{"total":4,"list":[
             {"username":"zoe","id":"1","relation":"friends","state":"online"},
             {"username":"Bea","id":"2","relation":"friends","state":"offline"},
             {"username":"abe","id":"3","relation":"friends","state":"idle"},
             {"username":"amy","id":"4","relation":"incoming","state":"online"}]}}
            """#.utf8))
        let friends = try XCTUnwrap(profile.friends)
        XCTAssertEqual(friends.accepted(matching: "", onlineFirst: true).map(\.username), ["zoe", "abe", "Bea"])
        XCTAssertEqual(friends.accepted(matching: "", onlineFirst: false).map(\.username), ["abe", "Bea", "zoe"])
        XCTAssertEqual(friends.accepted(matching: " BE", onlineFirst: true).map(\.username), ["abe", "Bea"])
    }

    func testOneEmojiIsTakenFromWhatIsTyped() {
        for emoji in ["\u{1F44D}", "\u{2764}\u{FE0F}", "\u{1F44D}\u{1F3FD}", "\u{1F1FA}\u{1F1F8}", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", "1\u{FE0F}\u{20E3}"] {
            XCTAssertEqual(MessageReactions.emoji(in: emoji), emoji)
        }
        XCTAssertEqual(MessageReactions.emoji(in: "hi \u{1F525}"), "\u{1F525}")
        for text in ["", "a", "1", "#", "\u{1F1FA}"] {
            XCTAssertNil(MessageReactions.emoji(in: text), text)
        }
        for emoji in ReactionPicker.common {
            XCTAssertEqual(MessageReactions.emoji(in: emoji), emoji)
        }
        XCTAssertEqual(Set(ReactionPicker.common).count, ReactionPicker.common.count)
    }

    func testAnyEmojiOnlyWhereTheSiteTakesIt() throws {
        let old = try JSONDecoder().decode(MessageThread.self, from: Data(#"{"with":{"id":"ab12","username":"Jeff"},"messages":[]}"#.utf8))
        XCTAssertFalse(old.anyReaction)
        let new = try JSONDecoder().decode(MessageThread.self, from: Data(#"{"with":{"id":"ab12","username":"Jeff"},"messages":[],"any_reaction":true}"#.utf8))
        XCTAssertTrue(new.anyReaction)
    }

    func testSpotlightResultsOpenWhatTheyName() {
        let raw = "ab12cd34000011112222333344445555"
        XCTAssertEqual(Spotlight.identifier(.friend, player), "friend/" + raw)
        XCTAssertEqual(Spotlight.route("friend/" + raw), .profile(raw))
        XCTAssertEqual(Spotlight.route(Spotlight.identifier(.chat, player)), .messages(raw))
        XCTAssertNil(Spotlight.route("friend/nobody"))
        XCTAssertNil(Spotlight.route("other/" + raw))
    }

    func testSiriHasGoopOnlyForThoseLetIn() throws {
        XCTAssertEqual(GameChoice.open(nil).map(\.id), ["spin", "flappy", "tower"])
        var dashboard = try JSONDecoder().decode(Dashboard.self, from: Data(#"{"account":{"username":"me"}}"#.utf8))
        XCTAssertFalse(GameChoice.open(HomeScreenWidget.snapshot(dashboard: dashboard, lastPlayed: [:])).contains { $0.id == "goop" })
        dashboard.goopOpen = true
        XCTAssertTrue(GameChoice.open(HomeScreenWidget.snapshot(dashboard: dashboard, lastPlayed: [:])).contains { $0.id == "goop" })
    }

    func testAClaimIsSaid() {
        var daily = Dashboard.Daily()
        daily.streak = 3
        XCTAssertEqual(DailyClaim(granted: 20, peppers: nil, daily: daily).spoken, "Claimed 20 peppers. That's a 3-day streak.")
        daily.streak = 1
        XCTAssertEqual(DailyClaim(granted: 1, peppers: nil, daily: daily).spoken, "Claimed 1 pepper.")
        XCTAssertEqual(DailyClaim(granted: 0, peppers: nil, daily: daily).spoken, "Today's reward is already yours. Come back tomorrow!")
    }
}
