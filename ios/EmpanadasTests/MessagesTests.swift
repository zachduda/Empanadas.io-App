import CryptoKit
import SwiftUI
import XCTest
@testable import Empanadas

@MainActor
final class MessagesTests: XCTestCase {
    private let player = "ab12cd34-0000-1111-2222-333344445555"

    func testAQuietConversationAsksLessOften() {
        XCTAssertEqual(ConversationModel.pollInterval(quietFor: 0), .seconds(4))
        XCTAssertEqual(ConversationModel.pollInterval(quietFor: 29), .seconds(4))
        XCTAssertEqual(ConversationModel.pollInterval(quietFor: 30), .seconds(8))
        XCTAssertEqual(ConversationModel.pollInterval(quietFor: 600), .seconds(15))
    }

    func testLowDataModeAsksAtTheQuietPace() {
        let conversation = ConversationModel(playerID: player, name: "pal")
        conversation.noteActivity()
        XCTAssertEqual(conversation.nextPoll(lowData: false), .seconds(4))
        XCTAssertEqual(conversation.nextPoll(lowData: true), .seconds(15))
    }

    private func json(_ string: String) -> Data { Data(string.utf8) }

    func testReadsTheInbox() throws {
        let inbox = try JSONDecoder().decode(Inbox.self, from: json(#"""
        {"ok":true,"api":1,"conversations":[
          {"with":{"id":"ab12cd34-0000-1111-2222-333344445555","username":"SpinQueen","pfp":"/pfp/sm/a.png","default_pfp":false,
                   "relation":"friends","state":"online","label":"Online"},
           "last":{"id":42,"from_me":false,"preview":"race you to 25?","sent":1764147600,"read":false},
           "unread":2,"can_message":true,"reason":null},
          {"with":{"username":"OldFriend","relation":"none","state":null,"label":null},
           "last":{"id":7,"from_me":true,"preview":"gg","sent":1700000000,"read":true},
           "unread":0,"can_message":false,"reason":"not_friends"},
          {"last":{"id":1}}
        ],"unread":2,"blocked":[{"id":"cd34","username":"Meanie"}],"max_length":1000,"csrf":"tok"}
        """#))
        XCTAssertEqual(inbox.conversations.count, 2, "the row without a player is dropped, alone")
        let first = inbox.conversations[0]
        XCTAssertEqual(first.with.username, "SpinQueen")
        XCTAssertEqual(first.with.relation, .friends)
        XCTAssertTrue(first.with.isOnline)
        XCTAssertEqual(first.last.preview, "race you to 25?")
        XCTAssertEqual(first.last.sent, Date(timeIntervalSince1970: 1764147600))
        XCTAssertEqual(first.unread, 2)
        XCTAssertTrue(first.canMessage)
        XCTAssertNil(first.reason)
        XCTAssertEqual(inbox.conversations[1].reason, "not_friends")
        XCTAssertNil(inbox.conversations[1].with.state, "no presence for someone who isn't a friend")
        XCTAssertEqual(inbox.unread, 2)
        XCTAssertEqual(inbox.blocked.map(\.username), ["Meanie"])
        XCTAssertEqual(inbox.csrf, "tok")
    }

    func testAConversationListedTwiceShowsOnce() throws {
        let inbox = try JSONDecoder().decode(Inbox.self, from: json(#"""
        {"conversations":[
          {"with":{"id":"ab12cd34-0000-1111-2222-333344445555","username":"SpinQueen"},"last":{"id":42},"unread":0},
          {"with":{"id":"AB12CD34000011112222333344445555","username":"SpinQueen"},"last":{"id":42},"unread":1},
          {"with":{"id":"ef56","username":"Other"},"last":{"id":9}}
        ]}
        """#))
        XCTAssertEqual(inbox.conversations.map(\.with.username), ["SpinQueen", "Other"])
        XCTAssertEqual(inbox.conversations[0].unread, 1)
    }

    func testAConversationMarkedAsUnread() throws {
        let inbox = try JSONDecoder().decode(Inbox.self, from: json(#"""
        {"conversations":[
          {"with":{"id":"ab12cd34-0000-1111-2222-333344445555","username":"Marked"},"last":{"id":42},"unread":1,"marked_unread":true},
          {"with":{"id":"cd34","username":"Both"},"last":{"id":9},"unread":2},
          {"with":{"id":"cd34","username":"Both"},"last":{"id":9},"unread":1,"marked_unread":true},
          {"with":{"id":"ef56","username":"Read"},"last":{"id":8},"unread":0,"marked_unread":true}
        ],"unread":3}
        """#))
        XCTAssertEqual(inbox.conversations.map(\.markedUnread), [true, false, false], "real unread messages are counted, not a dot")
        XCTAssertEqual(inbox.conversations.map(\.unread), [1, 2, 0])
        let copy = MessageCache.InboxCopy(conversations: inbox.conversations, hasMore: false, next: nil)
        let back = try JSONDecoder().decode(MessageCache.InboxCopy.self, from: JSONEncoder().encode(copy))
        XCTAssertEqual(back.conversations, inbox.conversations)
        XCTAssertEqual(try JSONDecoder().decode(MessageThread.self, from: json(#"{"with":{"username":"x"},"unread":4}"#)).unread, 4)
        XCTAssertNil(try JSONDecoder().decode(MessageThread.self, from: json(#"{"with":{"username":"x"}}"#)).unread)
    }

    func testAKeptConversationReadsBackAsItWasShown() throws {
        var message = DirectMessage(id: 7, fromMe: true, text: "opened words", sent: Date(timeIntervalSince1970: 1_764_147_600), read: true)
        message.cipher = "env"
        message.edited = Date(timeIntervalSince1970: 1_764_147_630)
        message.replyTo = 3
        message.reactions = MessageReactions(mine: "\u{1F525}")
        message.untraced = true
        message.auto = true
        message.stamp = MessageCrypto.Stamp(time: 1_764_147_601, own: 5)
        var sealed = DirectMessage(id: 8, fromMe: false, text: "", sent: nil)
        sealed.sealed = true
        var person = MessagePerson(playerID: player, username: "SpinQueen", pfp: "/pfp/sm/a.png")
        person.relation = .friends
        let copy = MessageCache.ThreadCopy(with: person, messages: [message, sealed], hasMore: true, canMessage: true,
                                           reason: nil, e2ee: ConversationEncryption(on: true, by: "me"),
                                           sealed: [8], untraced: [7], since: Date(timeIntervalSince1970: 1_764_147_700),
                                           stamps: [7: MessageCrypto.Stamp(time: 1_764_147_601, own: 5)])
        let back = try JSONDecoder().decode(MessageCache.ThreadCopy.self, from: JSONEncoder().encode(copy))
        XCTAssertEqual(back.restored(), [message, sealed])
        XCTAssertEqual(back.with, person)
        XCTAssertEqual(back.e2ee, ConversationEncryption(on: true, by: "me"))
        XCTAssertTrue(back.hasMore)
    }

    func testAKeptInboxReadsBack() throws {
        let inbox = try JSONDecoder().decode(Inbox.self, from: json(#"""
        {"conversations":[{"with":{"id":"ab12cd34-0000-1111-2222-333344445555","username":"SpinQueen","relation":"friends"},
          "last":{"id":42,"from_me":false,"preview":"race you","sent":1764147600,"read":false},"unread":2,"can_message":true}]}
        """#))
        let copy = MessageCache.InboxCopy(conversations: inbox.conversations, hasMore: false, next: nil)
        let back = try JSONDecoder().decode(MessageCache.InboxCopy.self, from: JSONEncoder().encode(copy))
        XCTAssertEqual(back.conversations, inbox.conversations)
    }

    func testReadsWhatIsLeftToSealOnceEncrypted() throws {
        let batch = try JSONDecoder().decode(PlainBatch.self, from: json("""
        {"ok":true,"plain":[{"id":5,"from_me":false,"text":"old words","nonce":"n5","sent":1764147600}],"plain_left":12,
         "e2ee":{"on":true,"by":"me"},"keys":{"mine":[],"theirs":[]},"csrf":"t","me":"ab12cd34000011112222333344445555"}
        """))
        XCTAssertEqual(batch.plain.map(\.text), ["old words"])
        XCTAssertEqual(batch.plainLeft, 12)
        XCTAssertTrue(batch.e2ee.on)
        let reply = try JSONDecoder().decode(SealedHistory.self, from: json(#"{"ok":true,"sealed":[5],"refused":{"6":"mismatch"},"plain_left":1}"#))
        XCTAssertEqual(reply.sealed, [5])
        XCTAssertEqual(reply.refused, ["6": "mismatch"])
        XCTAssertEqual(reply.plainLeft, 1)
        let sealed = try JSONDecoder().decode(DirectMessage.self, from: json(#"{"id":5,"from_me":false,"cipher":"{}","resealed":true}"#))
        XCTAssertTrue(sealed.resealed)
        let thread = try JSONDecoder().decode(MessageThread.self, from: json(#"{"with":{"id":"ab12cd34000011112222333344445555","username":"jeff"},"plain_left":3}"#))
        XCTAssertEqual(thread.plainLeft, 3)
    }

    func testInboxTimesAsTheOtherAppsWriteThem() {
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 15))!
        XCTAssertEqual(MessageTime.short(now.addingTimeInterval(-20), now: now), "Now")
        XCTAssertEqual(MessageTime.short(now.addingTimeInterval(-86400), now: now), "Yesterday")
        let lastYear = calendar.date(from: DateComponents(year: 2025, month: 3, day: 4, hour: 12))!
        XCTAssertTrue(MessageTime.short(lastYear, now: now).contains("2025"))
        let thisYear = calendar.date(from: DateComponents(year: 2026, month: 3, day: 4, hour: 12))!
        XCTAssertFalse(MessageTime.short(thisYear, now: now).contains("2026"))
        XCTAssertEqual(MessageTime.seen(now.addingTimeInterval(-86400), now: now), "Seen yesterday")
        XCTAssertTrue(MessageTime.seen(lastYear, now: now).contains("2025"))
        XCTAssertFalse(MessageTime.seen(thisYear, now: now).contains("2026"))
    }

    func testReadsAMute() throws {
        let row = try JSONDecoder().decode(Conversation.self, from: json(#"{"with":{"id":"ab12cd34000011112222333344445555","username":"jeff"},"muted":{"until":null}}"#))
        XCTAssertEqual(row.muted, ConversationMute(until: nil))
        XCTAssertTrue(row.isMuted)
        XCTAssertEqual(row.muted?.text, "Muted")
        let plain = try JSONDecoder().decode(Conversation.self, from: json(#"{"with":{"id":"ab12cd34000011112222333344445555","username":"jeff"},"muted":null}"#))
        XCTAssertNil(plain.muted)
        XCTAssertFalse(plain.isMuted)
        let ranOut = ConversationMute(until: Date().addingTimeInterval(-60))
        XCTAssertFalse(ranOut.holds())
        XCTAssertTrue(ConversationMute(until: Date().addingTimeInterval(3600)).holds())
        let thread = try JSONDecoder().decode(MessageThread.self, from: json(#"{"with":{"id":"ab12cd34000011112222333344445555","username":"jeff"},"muted":{"until":2000000000}}"#))
        XCTAssertEqual(thread.muted?.until, Date(timeIntervalSince1970: 2_000_000_000))
        XCTAssertEqual(MuteLength.allCases.map(\.field), ["3600", "28800", "604800", "forever"])
        var copy = row
        copy.muted = thread.muted
        let kept = try JSONDecoder().decode(Conversation.self, from: JSONEncoder().encode(copy))
        XCTAssertEqual(kept.muted?.until, Date(timeIntervalSince1970: 2_000_000_000))
    }

    func testDaysBetweenMessages() {
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 15))!
        XCTAssertEqual(MessageTime.day(now.addingTimeInterval(-3600), now: now), "Today")
        XCTAssertEqual(MessageTime.day(now.addingTimeInterval(-86400), now: now), "Yesterday")
        let lastYear = calendar.date(from: DateComponents(year: 2025, month: 3, day: 4, hour: 12))!
        XCTAssertTrue(MessageTime.day(lastYear, now: now).contains("2025"))
    }

    func testWebAddressesBecomeLinks() {
        let text = "look at https://example.com/a?b=1. and www.example.org, not ftp://x.y"
        let urls = MessageLinks.urls(in: text)
        XCTAssertEqual(urls.first?.absoluteString, "https://example.com/a?b=1")
        XCTAssertEqual(urls.count, 2)
        let linked = MessageLinks.attributed(text)
        XCTAssertEqual(String(linked.characters), text)
        XCTAssertEqual(linked.runs.compactMap(\.link).count, 2)
        XCTAssertTrue(MessageLinks.urls(in: "no links here").isEmpty)
    }

    func testLinksAreWrittenOnesAndNeverHideTheirSite() {
        XCTAssertTrue(MessageLinks.urls(in: "see example.com today").isEmpty, "a bare name stays text, as on the website and the desktop")
        XCTAssertEqual(MessageLinks.urls(in: "http://example.com").count, 1)
        XCTAssertTrue(MessageLinks.urls(in: "https://good.com@evil.com/login").isEmpty, "a name before an @ reads as another site")
    }

    func testNothingToSeeIsNothingToSend() {
        for blank in ["\u{200B}", "\u{3164}", "\u{2800} \u{2800}", "\u{200E}\u{200F}", "\u{FE0F}", "\u{115F}\u{1160}"] {
            XCTAssertFalse(MessageText.canSend(blank), blank.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " "))
        }
        for shown in ["\u{2764}\u{FE0F}", "\u{D55C}", "a", "\u{1F468}\u{200D}\u{1F469}"] {
            XCTAssertTrue(MessageText.canSend(shown), shown)
        }
        XCTAssertEqual(MessageText.cleaned("a\u{200B}b\u{2060}c\u{180E}d"), "abcd", "invisible breaks inside words go, as the site takes them out")
    }

    func testOnlyAFewEmojiByThemselvesAreShownLarge() {
        for text in ["\u{1F525}", "\u{1F602}\u{1F602}", " \u{1F44D}\u{1F3FD} \u{2764}\u{FE0F} ", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}",
                     "\u{1F1FA}\u{1F1F8}", "1\u{FE0F}\u{20E3}"] {
            XCTAssertTrue(MessageText.isEmojiOnly(text), text)
        }
        for text in ["", "hi \u{1F525}", "\u{1F525}\u{1F525}\u{1F525}\u{1F525}", "1", "#", "\u{00A9}", "ok"] {
            XCTAssertFalse(MessageText.isEmojiOnly(text), text)
        }
    }

    func testReadsAConversation() throws {
        let thread = try JSONDecoder().decode(MessageThread.self, from: json(#"""
        {"ok":true,"api":1,"with":{"id":"x","username":"SpinQueen","relation":"friends"},"can_message":true,"reason":null,
         "blocked":false,"messages":[
           {"id":1,"from_me":true,"text":"hi <b>there</b>\nfriend","sent":1764147600,"read":true},
           {"id":"bad"},
           {"id":2,"from_me":false,"text":"🌮","sent":1764147660,"read":false}
         ],"has_more":true,"seen_up_to":1,"max_length":800,"csrf":"tok"}
        """#))
        XCTAssertEqual(thread.messages.map(\.id), [1, 2], "a malformed message is dropped, alone")
        XCTAssertEqual(thread.messages[0].text, "hi <b>there</b>\nfriend", "kept as typed: drawn as text")
        XCTAssertTrue(thread.messages[0].fromMe)
        XCTAssertTrue(thread.messages[0].read)
        XCTAssertTrue(thread.hasMore)
        XCTAssertEqual(thread.seenUpTo, 1)
        XCTAssertEqual(thread.maxLength, 800)
    }

    func testAConversationFromASiteThatSaysLessStillReads() throws {
        let thread = try JSONDecoder().decode(MessageThread.self, from: json(#"{"with":{"username":"x"}}"#))
        XCTAssertEqual(thread.messages, [])
        XCTAssertFalse(thread.canMessage)
        XCTAssertEqual(thread.maxLength, MessageText.maxLength)
    }

    func testReadsRepliesReactionsTypingAndWhenItWasSeen() throws {
        let thread = try JSONDecoder().decode(MessageThread.self, from: json(#"""
        {"ok":true,"with":{"username":"SpinQueen"},"can_message":true,"messages":[
           {"id":1,"from_me":false,"text":"8pm?","sent":1764147600,"reactions":{"mine":"🔥","theirs":null}},
           {"id":2,"from_me":true,"text":"yes","sent":1764147660,"reply_to":1,"reactions":{"mine":null,"theirs":"❤️"}},
           {"id":3,"from_me":true,"text":"old site","sent":1764147700}
         ],"seen_up_to":2,"seen_at":1764147720,"typing":true,"reactions":["👍","🔥"]}
        """#))
        XCTAssertEqual(thread.messages.map(\.replyTo), [nil, 1, nil])
        XCTAssertEqual(thread.messages[0].reactions, MessageReactions(mine: "🔥"))
        XCTAssertEqual(thread.messages[1].reactions, MessageReactions(theirs: "❤️"))
        XCTAssertTrue(thread.messages[2].reactions.isEmpty, "a message from a site before reactions has none")
        XCTAssertEqual(thread.seenAt, Date(timeIntervalSince1970: 1764147720))
        XCTAssertTrue(thread.typing)
        XCTAssertEqual(thread.reactions, ["👍", "🔥"])
        let bare = try JSONDecoder().decode(MessageThread.self, from: json(#"{"with":{"username":"x"}}"#))
        XCTAssertNil(bare.seenAt)
        XCTAssertFalse(bare.typing)
        XCTAssertEqual(bare.reactions, MessageReactions.all, "the usual reactions until the site says")
    }

    func testDraftsAreKeptByConversationUntilCleared() {
        MessageDrafts.clear()
        defer { MessageDrafts.clear() }
        MessageStore.noteOwner(MessagesSite.me)
        MessageDrafts.save("half a thought", for: player)
        XCTAssertEqual(MessageDrafts.load(player.uppercased()), "half a thought", "one conversation however its id is written")
        XCTAssertEqual(MessageDrafts.load("cd34cd34000011112222333344445555"), "")
        MessageDrafts.save("  \n ", for: player)
        XCTAssertEqual(MessageDrafts.load(player), "", "an empty box keeps no draft")
        MessageDrafts.save("again", for: player)
        MessageDrafts.clear()
        XCTAssertEqual(MessageDrafts.all(), [:])
    }

    func testUnsentMessagesAndDraftsAreEachAccountsOwn() {
        MessageStore.forget()
        defer { MessageStore.forget() }
        MessageStore.noteOwner("AAAAAAAA-0000-1111-2222-333344445555")
        MessageDrafts.save("from the first", for: player)
        UnsentMessages.keep(PendingMessage(nonce: "nonce-owner1", text: "first's", at: Date()), for: player)
        MessageStore.noteOwner("bbbbbbbb000011112222333344445555")
        XCTAssertEqual(MessageDrafts.load(player), "", "another account doesn't see it")
        XCTAssertEqual(UnsentMessages.load(player), [], "nor send it")
        MessageStore.noteOwner("aaaaaaaa000011112222333344445555")
        XCTAssertEqual(MessageDrafts.load(player), "from the first", "the first account's again")
        XCTAssertEqual(UnsentMessages.load(player).map(\.text), ["first's"])
        MessageStore.noteOwner("not a uuid")
        XCTAssertEqual(MessageStore.owner, "aaaaaaaa000011112222333344445555")

        MessageStore.forget()
        UserDefaults.standard.set([MessageDrafts.conversation(player): "old draft"], forKey: MessageDrafts.key)
        MessageStore.noteOwner("cccccccc000011112222333344445555")
        XCTAssertEqual(MessageDrafts.load(player), "old draft")
        XCTAssertNil(UserDefaults.standard.object(forKey: MessageDrafts.key))
        MessageStore.forget()
        XCTAssertNil(MessageStore.owner)
        XCTAssertNil(UserDefaults.standard.object(forKey: MessageDrafts.key + ".cccccccc000011112222333344445555"), "sign-out forgets every account's")
    }

    func testTheDashboardCarriesTheUnreadCount() throws {
        let with = try JSONDecoder().decode(Dashboard.self, from: json(#"{"account":{"username":"me"},"messages":{"unread":3}}"#))
        XCTAssertEqual(with.messagesUnread, 3)
        let without = try JSONDecoder().decode(Dashboard.self, from: json(#"{"account":{"username":"me"},"messages":null}"#))
        XCTAssertNil(without.messagesUnread)
        let older = try JSONDecoder().decode(Dashboard.self, from: json(#"{"account":{"username":"me"}}"#))
        XCTAssertNil(older.messagesUnread, "a site from before messages")
    }

    // MARK: - The site's reasons

    private func refusal(_ body: String, status: Int = 403) -> Error? {
        do {
            _ = try AccountAPI.messagesBody(json(body), status: status)
            return nil
        } catch {
            return error
        }
    }

    func testTheSitesReasonsBecomeRefusalsTheScreensExplain() {
        XCTAssertEqual(refusal(#"{"ok":false,"api":1,"reason":"not_friends"}"#) as? MessageRefusal, MessageRefusal(reason: "not_friends"))
        XCTAssertEqual((refusal(#"{"ok":false,"api":1,"reason":"blocked"}"#) as? MessageRefusal)?.reason, "blocked")
        XCTAssertEqual((refusal(#"{"ok":false,"api":1,"reason":"rate_limited"}"#, status: 429) as? MessageRefusal)?.reason, "rate_limited")
        XCTAssertEqual((refusal(#"{"ok":false,"api":1,"reason":"too_long","max_length":1000}"#, status: 400) as? MessageRefusal)?.maxLength, 1000)
        XCTAssertEqual(refusal(#"{"ok":false,"api":1,"reason":"csrf"}"#) as? AccountError, .staleToken)
        XCTAssertEqual(refusal(#"{"ok":false,"api":1,"reason":"no_session"}"#, status: 401) as? AccountError, .signedOut)
        XCTAssertEqual(refusal("<html>Too Many Requests</html>", status: 429) as? AccountError, .rateLimited)
        XCTAssertEqual(refusal("<html>bad gateway</html>", status: 502) as? AccountError,
                       .server(AccountAPI.serverErrorMessage(502)))
        XCTAssertEqual(refusal(#"{"ok":false,"api":1,"reason":"server_error"}"#, status: 500) as? AccountError,
                       .server(AccountAPI.serverErrorMessage(500)))
        XCTAssertNil(refusal(#"{"ok":true,"api":1}"#, status: 200))
    }

    func testASiteFromBeforeAChangeSaysItIsNotReady() {
        let reply = Data(#"{"ok":false,"api":1,"reason":"unknown_action"}"#.utf8)
        XCTAssertThrowsError(try AccountAPI.messagesBody(reply, status: 400)) { error in
            XCTAssertTrue(MessageRefusal.isUnknownAction(error))
            XCTAssertEqual(MessageRefusal.changeText(error), String(localized: "Messages need a moment to update. Try again later."))
        }
    }

    func testWhichRefusalsCloseTheConversation() {
        for reason in ["not_friends", "blocked", "unavailable", "unverified"] {
            XCTAssertTrue(MessageRefusal(reason: reason).closesConversation, reason)
        }
        for reason in ["rate_limited", "too_long", "empty", "keys_changed", "too_late", "no_keys", "encryption_off"] {
            XCTAssertFalse(MessageRefusal(reason: reason).closesConversation, reason)
        }
        // A site from before server_error says unavailable for its own trouble too.
        XCTAssertFalse(MessageRefusal(reason: "unavailable", status: 503).closesConversation)
        XCTAssertTrue(MessageRefusal(reason: "unavailable", status: 403).closesConversation)
        do {
            _ = try AccountAPI.messagesBody(Data(#"{"ok":false,"api":1,"reason":"unavailable"}"#.utf8), status: 503)
            XCTFail("not refused")
        } catch let refusal as MessageRefusal {
            XCTAssertEqual(refusal.status, 503)
            XCTAssertFalse(refusal.closesConversation)
        } catch {
            XCTFail("not a refusal: \(error)")
        }
    }

    func testTheWordsForEachReason() {
        XCTAssertEqual(MessageRefusal.text("not_friends", name: "Jeff"), "You can only message friends. Add Jeff as a friend to message them.")
        XCTAssertEqual(MessageRefusal.text("blocked", name: "Jeff"), "You blocked Jeff. Unblock them to send a message.")
        XCTAssertEqual(MessageRefusal.text("unavailable", name: "Jeff"), "You can't message Jeff right now.")
        XCTAssertTrue(MessageRefusal.text("too_long", maxLength: 1000).contains("1,000") || MessageRefusal.text("too_long", maxLength: 1000).contains("1000"))
        XCTAssertEqual(MessageRefusal.text(nil), "You can't message them.")
    }

    // MARK: - End-to-end encryption

    /// From before the site stopped taking v1 and v2.
    private let before = MessageCrypto.Context(sender: "ab12cd34000011112222333344445555", recipient: "0123456789abcdef0123456789abcdef", nonce: nil,
                                               sent: Date(timeIntervalSince1970: 1_764_147_600))

    /// Sealed by the site's dm_e2ee.js (WebCrypto): the same envelope opens here with CryptoKit.
    func testOpensWhatTheWebsiteSealed() throws {
        let raw = try XCTUnwrap(Data(base64Encoded: "0dC3WSEjltHRQ0zk/6oLtmGk+WftUG0CDLAEY2of6jw="))
        let key = MessageCrypto.DeviceKey(privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: raw))
        XCTAssertEqual(key.publicKey, "BJySk2mUFBTAxTG7T3VGkLKLrkMH-O2QMt3InX4vRKwtds6X8VuMXy9hcn8TUN-hvckLnnSr17kdpDvPqI6NNWE")
        XCTAssertEqual(key.device, "5da9260c6a62f8190d3450017166de11")
        let sealed = #"{"v":1,"epk":"BMiicLDXtPKmXckn7VOks_2NxkCfomN42KwCvhb0hboel0MOdcP4t_7Bj5JpkfQaDWdh39r_3DvuXpu_nmGXINo","c":"6MuaFPkJ4HedzgZgArUt30XbFS-EoG_HOTqqFeh338e1cv4v7IM","k":{"5da9260c6a62f8190d3450017166de11":"JOQg8DeSu4KcNsh_cZXSjilz521DQLcqgw7YVe0XHR4ejVkJpyp5--lbieslnqV2pWacymdv1v0MpVZJ"}}"#
        XCTAssertEqual(try MessageCrypto.open(sealed, with: key, context: before), "vector ✓")
        XCTAssertThrowsError(try MessageCrypto.open(sealed, with: key), "not without knowing when it was sent")
    }

    func testOldEnvelopesOpenOnlyFromBeforeTheSiteStoppedTakingThem() throws {
        let key = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let old = try MessageCrypto.seal("x", for: [MessageKeys.Device(device: key.device, key: key.publicKey)])
        func opens(_ sent: Date?) -> Bool {
            (try? MessageCrypto.open(old, with: key, context: .init(sender: before.sender, recipient: before.recipient, nonce: nil, sent: sent))) == "x"
        }
        XCTAssertTrue(opens(MessageCrypto.oldUntil.addingTimeInterval(-1)))
        for never in [MessageCrypto.oldUntil, Date(timeIntervalSince1970: 0), nil] { XCTAssertFalse(opens(never), String(describing: never)) }
    }

    /// Sealed by dm_e2ee.js as v2, bound to who sent it to whom under which nonce.
    func testOpensAV2EnvelopeTheWebsiteSealed() throws {
        let raw = try XCTUnwrap(Data(base64Encoded: "xbIhL8CDVyBKnqPJQSQ3olt5uxLFezRoNqGa/6JSECA="))
        let key = MessageCrypto.DeviceKey(privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: raw))
        XCTAssertEqual(key.device, "c08f623b8645a994283c89ca3e418eb0")
        let sealed = #"{"v":2,"epk":"BOizHQ_GQpmCVSOCAl8JxylsAFBDS5IGMaYbeN8zFJPbfzooq3WRbeEhWvhZkEwqE5tq_oFfcRf8uozJu38flUs","spk":"BAYLP98bebwkt_shBu89px_r85JNClaqTR17sb0vMZT1I5WOmd2WZa16KzOD-YVxXfAxr5Jvhvpd1M1wavl2RRs","c":"GIBKsYPJMttPhcWAMIvLcKYVJ3BJdLuWmDh8ZvQ-yhNEEer50isegBk","k":{"c08f623b8645a994283c89ca3e418eb0":"_PCHVTIqU2V4Kk51RcKK9RfXbuapMcTuCigavlYcMtC02fpjF4N8cyfWZMcCbTEueW2_eo1MBfYY1_Lr"}}"#
        let context = MessageCrypto.Context(sender: "AB12CD34-0000-1111-2222-333344445555", recipient: "0123456789abcdef0123456789abcdef", nonce: "nonce-vector1",
                                            sent: Date(timeIntervalSince1970: 1_764_147_600))
        XCTAssertEqual(try MessageCrypto.open(sealed, with: key, context: context), "vector v2 ✓")
        let then = Date(timeIntervalSince1970: 1_764_147_600)
        for wrong in [
            MessageCrypto.Context(sender: "0123456789abcdef0123456789abcdef", recipient: "ab12cd34000011112222333344445555", nonce: "nonce-vector1", sent: then),
            MessageCrypto.Context(sender: "ab12cd34000011112222333344445555", recipient: "0123456789abcdef0123456789abcdef", nonce: "another-one", sent: then),
        ] {
            XCTAssertThrowsError(try MessageCrypto.open(sealed, with: key, context: wrong)) {
                XCTAssertEqual($0 as? MessageCrypto.Failure, .badPayload, "not as another direction or message")
            }
        }
        XCTAssertThrowsError(try MessageCrypto.open(sealed, with: key)) {
            XCTAssertEqual($0 as? MessageCrypto.Failure, .badPayload, "not without saying what it is")
        }
    }

    /// v3: padded, with a commitment it opens only if the words match, and the franking key a report hands on.
    func testOpensAV3EnvelopeTheWebsiteSealed() throws {
        let raw = try XCTUnwrap(Data(base64Encoded: "xbIhL8CDVyBKnqPJQSQ3olt5uxLFezRoNqGa/6JSECA="))
        let key = MessageCrypto.DeviceKey(privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: raw))
        let sealed = #"{"v":3,"epk":"BEAEpm75Dqll4_W7Tjjr4BPkXKjHQhxJOLOMjRKtyfqtqh-wO_ZROjzfalaMT9YeAGxMDCrXHtLrlRiMfj5-nvg","spk":"BLvqbQ2kmcUpW8pXPbIZli_dOP3VEaE05b61Kg5Mmna_eG4gmjvLJYTO8wWeJYiAwoV9fJuR7ASi4gDH1qmYQAg","c":"ruydn_wzYxVEqXUmbhGijjdevjk2bFvLdTw8tPVLSTd39wEnMfBrhh4lMKlfS0jW1hPmcvEuRmOrVmys8wv-kpjt5841b7PueT6Sb-VIDHLsxcTg5Ces8ce2gH4twrGvNpU3Li15Wx0AkVBFHFUv4k0WZmvxjiVRtCw3trgGFi3XzrPqZinEVWpbehdfaU0t-RN5P-JHeQ9Xn0RMyzFd9mEceD_LaMj6Q24gjE532GcYhT-mFVws3T229MjRVrkApM4J9_TnsWOri8y-rU376HTiJbyv0Ws68Ne_zqDgdcoNpkUrzTfl0B66El9PTb5jwcnqvbBmiHPLRga94ZpItiimHq-_BDjMT2fc7rt7rb3LBbTijclfl_5bKxg","k":{"c08f623b8645a994283c89ca3e418eb0":"_gutwwer92wzR_UbNIbHR6d-bBbxqOrPzgZBT37qhIuCC4VWY5oEsbZdLuewGmHiQwi3h7KHRr0cB4v-"},"m":"aThpi23R-wn4HbUNTaP0Ys8NeKMeJXs9G34aPHbzr0w"}"#
        let context = MessageCrypto.Context(sender: "ab12cd34000011112222333344445555", recipient: "0123456789abcdef0123456789abcdef", nonce: "nonce-vector3")
        let opened = try MessageCrypto.opening(sealed, with: key, context: context)
        XCTAssertEqual(opened, MessageCrypto.Opened(text: "vector v3 ✓", words: "vector v3 ✓", franking: "ySxVBsBvHAGUhgseNDxHVw_L0Ulmx1YALdKf7X_xCsI", version: 3))
        XCTAssertThrowsError(try MessageCrypto.open(sealed, with: key, context: MessageCrypto.Context(sender: context.sender, recipient: context.recipient, nonce: "another-one")))
    }

    /// Sealed by dm_e2ee.js with its time and what it follows.
    func testReadsTheTimeTheWebsiteSealed() throws {
        let key = MessageCrypto.DeviceKey(privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: try XCTUnwrap(Data(base64Encoded: "xbIhL8CDVyBKnqPJQSQ3olt5uxLFezRoNqGa/6JSECA="))))
        let sealed = #"{"v":3,"epk":"BDcNR-kTDbWfcATuLg_ddylESGd8-CnJ1NSO7hI8gTRH5VVaisESqj_4n7w0_njAg40UnXxBZ5jmEP3xE1pAkuM","spk":"BO8U8t2PysWUmns1mjuBxC3jAXyI71yUWA1kveNi1x019MHExsJEs3rUsthCsDtaCxEbwB7JfB7D24-W7dMe97g","c":"sWtNHiSLv6bsTpUOnpslE5SP3GKUcUXLiqAHuNCGjw-1R0T06keUtJoI9N5SI1MPGWklTGHatiJKxFNxzi3xNqvTn2bl0jgidLVjy8088JpgbOY_sDg_z8K_g2SZ_Hocpo2cjD-b_UPtEirZUY0VDKe3o1QHnnc5IpTtUA8gz-3mmYdY9NshiJQ17d7tiz5JHpxHeL_RLlN1LqQGFwmmD198CGW9WCQj4wgnEUls3QT_9qqVmD2jTzu_vpI0TnZjWawLoeXdTXmuscSTubSz_5xonB4-ynxkYA9TxuuVEgyQSAMXXQ9HgjAm8tCAZH4uwEaIiXjha6oLmv0nI8Dt4HfIW-6iINnbo3NsJoKlWAnHCrn_Vzqsf4O2mqQ","k":{"c08f623b8645a994283c89ca3e418eb0":"6rD178fjsYWZcywkQo1f4sLTEPIAxYmiFZlv638mIFa5Y-YrsMpD3zMIbbhxamvJZk6m2Y6ao1IjlJTX"},"m":"aPqTjRrqgKAeSU94dO7EUG883vUgzi36W5i-es2tEQY"}"#
        let (one, other) = ("ab12cd34000011112222333344445555", "0123456789abcdef0123456789abcdef")
        let opened = try MessageCrypto.opening(sealed, with: key, context: MessageCrypto.Context(sender: one, recipient: other, nonce: "nonce-stamp1"))
        XCTAssertEqual(opened.text, "vector time ✓")
        XCTAssertEqual(opened.stamp, MessageCrypto.Stamp(time: 1_798_761_600, own: 227955652, other: 3601095986))
        XCTAssertEqual(MessageCrypto.reference(MessageCrypto.Context(sender: one, recipient: other, nonce: "nonce-before")), 227955652)
        XCTAssertEqual(MessageCrypto.reference(MessageCrypto.Context(sender: other, recipient: one, nonce: "nonce-theirs")), 3601095986)
    }

    func testATimeIsSealedInWithTheWords() throws {
        let key = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let devices = [MessageKeys.Device(device: key.device, key: key.publicKey)]
        let context = MessageCrypto.Context(sender: before.sender, recipient: before.recipient, nonce: "nonce-1")
        let stamp = MessageCrypto.Stamp(time: 1_798_761_600, own: 7, other: .max)
        func seen(_ cipher: String) throws -> MessageCrypto.Stamp? { try MessageCrypto.opening(cipher, with: key, context: context).stamp }
        XCTAssertEqual(try seen(try MessageCrypto.seal("x", for: devices, from: key, context: context, stamp: stamp)), stamp)
        XCTAssertNil(try seen(try MessageCrypto.seal("x", for: devices, from: key, context: context)), "from a client that says none")
        XCTAssertNil(try seen(try MessageCrypto.reseal("x", for: devices, from: key, context: context).cipher))
        let photo = MessageCrypto.Photo(key: MessageCrypto.base64URL(Data(count: 32)), sha256: MessageCrypto.base64URL(Data(count: 32)), bytes: 41, width: 3, height: 2)
        let withPhoto = try MessageCrypto.seal(MessageText.photoWords(""), for: devices, from: key, context: context, photo: photo, stamp: stamp)
        XCTAssertEqual(try MessageCrypto.opening(withPhoto, with: key, context: context).photo?.width, 3)
        XCTAssertEqual(try seen(withPhoto), stamp)
    }

    /// Made by dm_e2ee.js's verifyCode().
    func testAFriendCodeMatchesTheWebsites() throws {
        let one = (player: "ab12cd34000011112222333344445555", devices: [String(repeating: "a", count: 32), "5da9260c6a62f8190d3450017166de11"])
        let other = (player: "01234567-89ab-cdef-0123-456789abcdef", devices: ["c08f623b8645a994283c89ca3e418eb0"])
        let code = MessageCrypto.verifyCode(one, other)
        XCTAssertEqual(code, "JPRHZ6Y57XH7EE48AJC5VRBJ0D9PPJTH")
        XCTAssertEqual(MessageCrypto.verifyCode(other, (one.player, one.devices.reversed())), code, "the same from the other side")
        XCTAssertNotEqual(MessageCrypto.verifyCode(one, (other.player, other.devices + [String(repeating: "b", count: 32)])), code)
        XCTAssertEqual(MessageCrypto.verifyCode(one, (other.player, [])), "", "no device, no code")
        XCTAssertEqual(MessageCrypto.verifyLink(code), "https://empanadas.io/v2/messages#verify=JPRHZ6Y57XH7EE48AJC5VRBJ0D9PPJTH")
        XCTAssertEqual(MessageCrypto.verifyCode(scanned: MessageCrypto.verifyLink(code)), code)
        XCTAssertNil(MessageCrypto.verifyCode(scanned: "https://empanadas.io/v2/messages#pair=0123456789"))
        XCTAssertNil(MessageCrypto.pairCode(scanned: MessageCrypto.verifyLink(code)))
    }

    /// A reseal (r: 1) the website made: its own labels, so it opens as resealed and never as a message sealed when sent.
    func testOpensAResealTheWebsiteMadeAsResealed() throws {
        let raw = try XCTUnwrap(Data(base64Encoded: "xbIhL8CDVyBKnqPJQSQ3olt5uxLFezRoNqGa/6JSECA="))
        let key = MessageCrypto.DeviceKey(privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: raw))
        let sealed = #"{"v":3,"epk":"BOoDZKAIDQQINd1AbWNunzm2xZnGjPAAuk9sGBHTy1k3L8udUhV9rKNSXmkF9rABnMKFKoi3_OkSmbPHoDJ5gsg","spk":"BD6WQsg1zdOlnOKCCdjo1U8jaBzIUJ1hXgMU4_3NtzXDBE2c83nPszP3rMtpscONv_aVQ1QAEe2FLXc3BxfH6uw","c":"KjzLx0xuOwOBp48XRwMzyq89Xg4pTm3NPqQeoG0rWUoSvQnncwyYJjjgT_fdkF250-CLUWHaFo4qi27SMpS66PFr-5GXcaZo66zm0pAE9rUjgdAs2q7wMQaY-ISErTVUMesD-0m7bLfxCbrxsp2tecG8bflB_86QpMG43BYMP9iHXDLqdKIjxCtsojYqaw4Y4KWYTBnhxs6bVHPnkOG_E14tk1Xm4tAQlo46vXAos77K5xPiu2qTiTiWoglnQZHyMh-khA2Nyvim9JmsMCy-vs0uuTNV-3UU4t3ufL3DZSuxKct-huiiLPvvacVkcdFhaZdWCkjDEVJUDNnp9jTvzX2LK4yWxC434PNHYaRWG5hsfu3F-MqSeIoQTiY","k":{"c08f623b8645a994283c89ca3e418eb0":"hxCs316cCzTE19ZMON2O1Wpe3y4Xz8SldMDEVJl1WQQ4SHhDtqh_NN7uqBA1OPeHg6Zb3Mp5GmTTe6di"},"m":"aEt-PAz2JyU2_QW4G7iD8qo23I6KyeszQ5Gs8t0hLgg","r":1}"#
        let context = MessageCrypto.Context(sender: "ab12cd34000011112222333344445555", recipient: "0123456789abcdef0123456789abcdef", nonce: "nonce-reseal1")
        let opened = try MessageCrypto.opening(sealed, with: key, context: context)
        XCTAssertEqual(opened, MessageCrypto.Opened(text: "vector reseal ✓", words: "vector reseal ✓",
                                                    franking: "fw4iZejCEW98VWNkglKMMFrAMgOpky2QeeQPzbdc_sY", version: 3, resealed: true))
        XCTAssertThrowsError(try MessageCrypto.open(sealed.replacingOccurrences(of: #","r":1"#, with: ""), with: key, context: context),
                             "without r it is not a message sealed when sent")
        for r in [#""r":2"#, #""r":true"#, #""r":"1""#] {
            XCTAssertThrowsError(try MessageCrypto.open(sealed.replacingOccurrences(of: #""r":1"#, with: r), with: key, context: context), r)
        }
    }

    func testAResealHasItsOwnLabelsAndItsKey() throws {
        let mine = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let theirs = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let devices = [MessageKeys.Device(device: mine.device, key: mine.publicKey), MessageKeys.Device(device: theirs.device, key: theirs.publicKey)]
        let context = MessageCrypto.Context(sender: "ab12cd34000011112222333344445555", recipient: "0123456789abcdef0123456789abcdef", nonce: "n-r")
        let made = try MessageCrypto.reseal("earlier", for: devices, from: mine, context: context)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(made.cipher.utf8)) as? [String: Any])
        XCTAssertEqual(object["r"] as? Int, 1)
        let opened = try MessageCrypto.opening(made.cipher, with: theirs, context: context)
        XCTAssertTrue(opened.resealed)
        XCTAssertEqual(opened.words, "earlier")
        let c = try XCTUnwrap(MessageCrypto.data(base64URL: object["c"] as? String))
        let m = try XCTUnwrap(MessageCrypto.data(base64URL: object["m"] as? String))
        let key = try XCTUnwrap(MessageCrypto.data(base64URL: made.key))
        XCTAssertNoThrow(try AES.GCM.open(AES.GCM.SealedBox(combined: c), using: SymmetricKey(data: key),
                                          authenticating: context.dataV3(m, reseal: true)), "the key the site checks c with")
        let franking = try XCTUnwrap(MessageCrypto.data(base64URL: opened.franking))
        XCTAssertTrue(HMAC<SHA256>.isValidAuthenticationCode(m, authenticating: context.committed(Data("earlier".utf8), reseal: true),
                                                              using: SymmetricKey(data: franking)))
        XCTAssertFalse(try MessageCrypto.opening(try MessageCrypto.seal("now", for: devices, from: mine, context: context),
                                                 with: theirs, context: context).resealed)
    }

    // MARK: - History on a new device

    func testOpensAGrantTheWebsiteMade() throws {
        let raw = try XCTUnwrap(Data(base64Encoded: "y3JWD4s7wVqy8q1QF0ZINA6DTMp4O8fYC6RzQ754pyY="))
        let key = MessageCrypto.DeviceKey(privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: raw))
        XCTAssertEqual(key.device, "40af3336d8bcbedff74727cdc356a2c0")
        let granted = #"{"v":3,"epk":"BFsskjYgNlhlDBx5iqdLliYGyX3bNMrZfsVCC9DmC97YwoFsu51dEW_uQMOxzoSWcmTdrsZcUSE4btsKXc3v5fw","spk":"BLtpB907CqiincGiyxvy4T1nszxWzedgSWy2_aZEUveXVhSW_93GPdmvVs9XVKnRZdgr2Q687fJbyCEeK7ASh2M","c":"WfQcTl8N6KVXOgkAh3IgLpBkAYKdcVyAbJWIuQ0rttdHWv7MUmQxdbnHQCvD3yqgf08ukIhbUtvSVugzHIW2AulC-hRRQBreTAZ0uS4XHAQvNPrq_gTWRy6z5Cnmvh9Sb8uXfGIrWZpp-ulQsBWjQdHW8ANujWcukdT0AnYPtvG_iTnlj67iSYHdZJlqPpb_KL8fD5kX6DxryQzFxRv3zpoM8D7GbY5m75VoH8WGDSMKVQNnuYVetriRrd_Ih8dhXhC1OIKOEMJA0HDxPJQz0VxQCTlbDOJxWaQKVP47EqaMHpjtD97uUhR_iA6npRqS6u0t5cDvAlcHIdToOZutXi5zbwJHQ-3pj6iHGOWA6nBpKdVcV_CjlcExtcM","k":{"4c99760dc7df6106d5b10563e72f429e":"-XBvLS6TbZIj3pZCzSzEoj3IC05_duJ8qxEI1GIoVYVV0ru5Rr520yx6MqGyVQqfqawg4oBuhV4nFqwy","4fc2b2a343a91cebd683c607bcd1fc8a":"WT6GBzWomnyK0W1m0eLHvfFiFhxjDAjChaELM0dO5TnJOfm08XZOAxc7-m4l_hDyT-PYccrUiqeehQvP"},"m":"XR2DwaDqPsrQP3eOjwdeNGmoZ-pfYB-ZGsXYb5q6dkE","g":{"40af3336d8bcbedff74727cdc356a2c0":{"e":"BPDkxzDBZUD6WI-NrOUAUeeo2SWxcCOEjNuYwLeQSHcylx0l5L2OztJJK54pYTiP_X4KS6ELMmrsDRKDPqd3OWo","s":"BHnj9UbqOCk4OpDOaiFiYpyZbvCozjXxzb2o0zSiO_IYP1Q4SyNyMuhrqMjAMQYDazoAqs6mPCM7Ph-dGodQPtI","k":"syTxQVDFb3M8IYbocV3mM2JDZSxSSXMXPaRt8U4TpTV9xmoO9PYXda3Rcd53Y6KTN-QN1-hK676_K9T5"}}}"#
        let context = MessageCrypto.Context(sender: "ab12cd34000011112222333344445555", recipient: "0123456789abcdef0123456789abcdef", nonce: "nonce-grant1")
        XCTAssertTrue(MessageCrypto.reaches(granted, device: key.device))
        XCTAssertEqual(try MessageCrypto.open(granted, with: key, context: context), "granted ✓")
        XCTAssertThrowsError(try MessageCrypto.open(granted, with: key, context: MessageCrypto.Context(sender: context.sender, recipient: context.recipient, nonce: "another")))
        let stranger = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        XCTAssertThrowsError(try MessageCrypto.open(granted, with: stranger, context: context)) {
            XCTAssertEqual($0 as? MessageCrypto.Failure, .notForDevice)
        }
    }

    /// The second had its sealing key changed to that of the first's sender after it was granted.
    func testAGrantTheWebsiteMadeNamesTheSealer() throws {
        let raw = try XCTUnwrap(Data(base64Encoded: "y3JWD4s7wVqy8q1QF0ZINA6DTMp4O8fYC6RzQ754pyY="))
        let key = MessageCrypto.DeviceKey(privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: raw))
        let real = #"{"v":3,"epk":"BEjv4lD5XeHdOT5IyEuoGvQLCGxSQgWn01PxR2wReIl1Q7cNFC3YyxxWbuqlvibwWyl1cNnIw2_yuvMVUmOS-as","spk":"BHslJrbod8tt8YQMIMRt5cVpdi7H_oqpYLfw4ns8axOzvNZuxaLXVV0jDxh33EKlBd7RXCcjJU-MVp-ZAiGRJmc","c":"8-YsACrDbmwtkePT0W3GthEaMOctqBCcrYcvRIaTtL0IUXNOT0xDyfrkejfGD04hV44zrppzQaJmCMT7T1jclzywVTy-w9IGJZxPU_8oPDa8F7cjtiwXPKnG3TQNXV4RItQozBQXKUIRmmlAJiNTCWQS0S4rissxaeFmdiFU4etO603SK6Zcs720jOPfGmQ_rGut0rJWUsIJ2aHrCa_B4Bp6BZ4V4woEUd3dccx4yGA-aU-NCCXC1IEt5Bya6HPls4Nd7EJ09rW64JaD2GpvT-7ZggCoTiHYdYw4Vdc-J3c3J0hRITS-_pmkfpSiIXtD5V0hS90-igw-O8e777qlMCORi_LT0robz_xmhUl-uWFewMAYvHVEunammpU","k":{"6c0c9d18abd2199193f5d533104f71f0":"tByqwPZZH7DBx0U-u27Jjh8oFjNNHhtCiNBKW8bxHVM-E-Dtxct2N9djM945qxc-3o894SuIspKowpaR","420bd8887d922a4270db0184d300bf4f":"oacryBTTM__4_QnLOdga78lF506P2NPc4nob79pup2loyBDAyzpsRvJLNMAqcQdUTeTz3BZVCPGa1_yw"},"m":"KnsFkaNwp1UX8rnbp6knDCfbE-wTG7iLXrZtjoPESOo","g":{"40af3336d8bcbedff74727cdc356a2c0":{"e":"BOWjIbq6QnI9gi5kvri4MVwLSAci5b3t3FVpkunIypyXsNOvAqEQ3-VC_6ReShCYpKv7GbHxno15waaTLFPj8yI","s":"BBbkFGS3zqO_tdipOWlCw9IopVOjxmmM4ISFHqpPYzhIxy3IeZ-6One5sAuCMmrxN-LWTq9XOFbWk9v2ME01ZMQ","k":"rJy1jhAijRefVMzEOVpt7bpEljZgxEs6xB4pzDO6XyKy0nLrtUQTc0s4qkcqvsE6rfmYnAP9nJdvRTL7"}}}"#
        let forged = #"{"v":3,"epk":"BCULL5Ym6H_9NCw5foEa_vyhda8qaKUs_9EtefRr8OcoSn_iZww5ieGAGHM8VNcjFI8Oj5Z0rub-7vLDvMtXzN4","spk":"BHslJrbod8tt8YQMIMRt5cVpdi7H_oqpYLfw4ns8axOzvNZuxaLXVV0jDxh33EKlBd7RXCcjJU-MVp-ZAiGRJmc","c":"-c3V-sgAY03hZkgINfionO8P-zb7QufkSwTgivRUQFfL-hXutXb_rzJ0dbXUwx04UwpTB0j27wuxouPFFJRGDRFW7UoirLfybBkOkbahrXQkjMc9EWBXAvy1Z_EilCqM_6VCXJkXC28VN9WBjDOscEEcLM5MIZuzEMN6XhX8UwQjlWrJgWfKcUxT3Ur9sWRFZ_4pwaBBjc0uNFSh5pHbHw2hZ1WRpCo_SfiU-5LClwMANq4QOXn-N4NiLJLV3EpqT8biJlvwghKIY4x5HNJgEPO4p3GX1P0m-EDjkzM5IognCyKDaqb_gAI1E0Qt3xTiIeF2mQSCceQmT1lDOOxvmw_J5awRB15kyk-RnP7NkDbruXlM2HqyKxuveNo","k":{"420bd8887d922a4270db0184d300bf4f":"AdOV4nL0QrXeo0Y6nFRGA1vDCciJbiGLirMO1zlXe_IVhSFwvTBBe1dJeXIvyCKQhwvqHz9NcCN4f6E3"},"m":"SB4CS7uA8aFg2OuApU3y1zUegISFoIVcBnUArdUo_Lg","g":{"40af3336d8bcbedff74727cdc356a2c0":{"e":"BJRurplzXhN_eU3UCydHH6GdICx5ly38YGOYtRG8_skyuTymKOKigQ9UrmTkqYgvYXnXpB57CFbVjVzTd7T3d1M","s":"BBbkFGS3zqO_tdipOWlCw9IopVOjxmmM4ISFHqpPYzhIxy3IeZ-6One5sAuCMmrxN-LWTq9XOFbWk9v2ME01ZMQ","k":"ye8-fvDjUD_jsPiEWPcmG3uhtTaxtmpCYFSEx4X2QVdmM1JpWXR9GV085Y17IPbpJvUo4RjMldd6r2IH"}}}"#
        let context = MessageCrypto.Context(sender: "ab12cd34000011112222333344445555", recipient: "0123456789abcdef0123456789abcdef", nonce: "nonce-grant2")
        XCTAssertEqual(try MessageCrypto.open(real, with: key, context: context), "bound ✓")
        XCTAssertEqual(MessageCrypto.sealedBy(forged), MessageCrypto.sealedBy(real))
        XCTAssertThrowsError(try MessageCrypto.open(forged, with: key, context: context)) {
            XCTAssertEqual($0 as? MessageCrypto.Failure, .badPayload)
        }

        let next = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(real.utf8)) as? [String: Any])
        object["g"] = [next.device: try MessageCrypto.grant(real, from: key, to: MessageKeys.Device(device: next.device, key: next.publicKey))]
        XCTAssertEqual(try MessageCrypto.open(String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self), with: next, context: context), "bound ✓")
        object["spk"] = key.publicKey
        XCTAssertThrowsError(try MessageCrypto.open(String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self), with: next, context: context))
    }

    func testAnUnfinishedBackupIsKeptPerAccount() {
        let target = MessageKeys.Device(device: String(repeating: "a", count: 32), key: "BOEY")
        defer { UnfinishedBackup.set(nil, account: -1) }
        UnfinishedBackup.set(target, account: -1)
        XCTAssertEqual(UnfinishedBackup.target(account: -1)?.device, target.device)
        XCTAssertEqual(UnfinishedBackup.target(account: -1)?.key, "BOEY")
        XCTAssertNil(UnfinishedBackup.target(account: -2))
        UnfinishedBackup.set(nil, account: -1)
        XCTAssertNil(UnfinishedBackup.target(account: -1))
    }

    func testAGrantMadeHereOpensOnlyForItsDevice() throws {
        let old = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let theirs = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let fresh = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let context = MessageCrypto.Context(sender: "ab12cd34000011112222333344445555", recipient: "0123456789abcdef0123456789abcdef", nonce: "n1")
        let devices = [old, theirs].map { MessageKeys.Device(device: $0.device, key: $0.publicKey) }
        let cipher = try MessageCrypto.seal("from before", for: devices, from: old, context: context)
        XCTAssertFalse(MessageCrypto.reaches(cipher, device: fresh.device))
        let target = MessageKeys.Device(device: fresh.device, key: fresh.publicKey)
        let grant = try MessageCrypto.grant(cipher, from: old, to: target)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(cipher.utf8)) as? [String: Any])
        object["g"] = [fresh.device: grant]
        let granted = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        XCTAssertEqual(try MessageCrypto.open(granted, with: fresh, context: context), "from before")
        XCTAssertEqual(try MessageCrypto.open(granted, with: old, context: context), "from before")
        XCTAssertEqual(MessageCrypto.sealedBy(granted), old.device)
        XCTAssertEqual(MessageCrypto.granter(granted, device: fresh.device), old.device, "traced to the device that granted it")
        XCTAssertNil(MessageCrypto.granter(granted, device: old.device), "sealed for it, not granted")
        // Anything but a key where its own would be: a grant still opens it, so it is still traced to who made that.
        for odd in [0, NSNull(), ["key": "x"]] as [Any] {
            var changed = object, keys = try XCTUnwrap(object["k"] as? [String: Any])
            keys[fresh.device] = odd
            changed["k"] = keys
            let text = String(decoding: try JSONSerialization.data(withJSONObject: changed), as: UTF8.self)
            XCTAssertEqual(try MessageCrypto.open(text, with: fresh, context: context), "from before")
            XCTAssertEqual(MessageCrypto.granter(text, device: fresh.device), old.device)
            XCTAssertEqual(MessageCrypto.signers(text, device: fresh.device), MessageCrypto.Signers(sealer: old.device, granter: old.device))
        }
        XCTAssertThrowsError(try MessageCrypto.grant(cipher, from: fresh, to: target)) { XCTAssertEqual($0 as? MessageCrypto.Failure, .notForDevice) }
        XCTAssertThrowsError(try MessageCrypto.grant(cipher, from: old, to: MessageKeys.Device(device: fresh.device, key: theirs.publicKey))) {
            XCTAssertEqual($0 as? MessageCrypto.Failure, .badKey)
        }
        XCTAssertNoThrow(try MessageCrypto.grant(cipher, from: old, to: target, context: context))
        let v1 = try MessageCrypto.seal("old style", for: devices)
        let before = MessageCrypto.Context(sender: context.sender, recipient: context.recipient, nonce: "n1", sent: Date(timeIntervalSince1970: 1_797_000_000))
        for (sealed, said) in [(cipher, MessageCrypto.Context(sender: context.recipient, recipient: context.sender, nonce: "n1")),
                               (cipher, MessageCrypto.Context(sender: context.sender, recipient: context.recipient, nonce: "n2")), (v1, before)] {
            XCTAssertThrowsError(try MessageCrypto.grant(sealed, from: old, to: target, context: said)) {
                XCTAssertEqual($0 as? MessageCrypto.Failure, .badPayload, "a friend gets only what was sealed as their conversation's")
            }
        }
        object["g"] = [theirs.device: grant]
        let moved = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        let elsewhere = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        object["g"] = [elsewhere.device: grant]
        let stolen = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        XCTAssertThrowsError(try MessageCrypto.open(stolen, with: elsewhere, context: context))
        XCTAssertEqual(try MessageCrypto.open(moved, with: theirs, context: context), "from before", "its own k still opens it")
    }

    /// Made with PIN 482913.
    func testOpensARecoveryKeyTheWebsiteMade() throws {
        let salt = try XCTUnwrap(MessageCrypto.data(base64URL: "DWJTutDtxGLgm4f0lsmVKw"))
        let keys = try MessageCrypto.pinKeys("482 913", salt: salt, iterations: 100_000)
        XCTAssertEqual(MessageCrypto.base64URL(keys.auth), "egxt2fi5SnNjlyQaURIrsFE3Y2R6CESLto--v9eRfME")
        let key = try MessageCrypto.openRecovery(device: "3af8b9933db5e94d1647d01c7444be5a", key: "BDEZbkdfsXx1WNZ4mhdEhguAyHsY3f7-OhUNyIsDZ9A38IFlN_XBpB6LbKfzc1mSzyXfz_VdEWC7VvmCDqqN8Yo",
                                                 sealed: "GENbIwodkY2QXRq_xIT0AmQQZJ9buk9k22v9GTdSKVUTMHPyCjuw_6TKkObRWna1wL5BBLeFjgOBaAgo", wrap: keys.wrap)
        XCTAssertEqual(key.device, "3af8b9933db5e94d1647d01c7444be5a")
        let wrong = try MessageCrypto.pinKeys("482914", salt: salt, iterations: 100_000)
        XCTAssertNotEqual(wrong.auth, keys.auth)
        XCTAssertThrowsError(try MessageCrypto.openRecovery(device: "3af8b9933db5e94d1647d01c7444be5a", key: "BDEZbkdfsXx1WNZ4mhdEhguAyHsY3f7-OhUNyIsDZ9A38IFlN_XBpB6LbKfzc1mSzyXfz_VdEWC7VvmCDqqN8Yo",
                                                            sealed: "GENbIwodkY2QXRq_xIT0AmQQZJ9buk9k22v9GTdSKVUTMHPyCjuw_6TKkObRWna1wL5BBLeFjgOBaAgo", wrap: wrong.wrap))
        XCTAssertThrowsError(try MessageCrypto.openRecovery(device: "40af3336d8bcbedff74727cdc356a2c0", key: "BOEYuW5HUmxO7di4xqzWDxYGzG1wagTskHizoyu3BChVgzkXoSNK0QNsiRPTLwQVEz616K8j9vFVhByxvO5beXE",
                                                            sealed: "GENbIwodkY2QXRq_xIT0AmQQZJ9buk9k22v9GTdSKVUTMHPyCjuw_6TKkObRWna1wL5BBLeFjgOBaAgo", wrap: keys.wrap), "a key the site swapped")
    }

    func testARecoveryKeyMadeHereComesBackWithItsPIN() throws {
        let made = try MessageCrypto.newRecovery("4829", iterations: 100_000)
        let fields = Dictionary(uniqueKeysWithValues: made.request)
        XCTAssertEqual(fields["iterations"], "100000")
        XCTAssertEqual(MessageCrypto.data(base64URL: fields["salt"])?.count, 16)
        let keys = try MessageCrypto.pinKeys("4829", salt: try XCTUnwrap(MessageCrypto.data(base64URL: fields["salt"])), iterations: 100_000)
        XCTAssertEqual(MessageCrypto.base64URL(keys.auth), fields["auth"])
        let back = try MessageCrypto.openRecovery(device: made.key.device, key: try XCTUnwrap(fields["public_key"]), sealed: try XCTUnwrap(fields["sealed"]), wrap: keys.wrap)
        XCTAssertEqual(back.privateKey.rawRepresentation, made.key.privateKey.rawRepresentation)
        XCTAssertThrowsError(try MessageCrypto.newRecovery("12", iterations: 100_000))
        XCTAssertThrowsError(try MessageCrypto.pinKeys("4829", salt: Data(count: 16), iterations: 1), "too few iterations from the site")
    }

    func testARecoveryKeyComesBackWithItsICloudSecret() throws {
        let made = try MessageCrypto.newRecovery("482913", iterations: 100_000)
        let secret = MessageCrypto.newCloudSecret()
        XCTAssertEqual(secret.count, 32)
        let fields = Dictionary(uniqueKeysWithValues: try MessageCrypto.cloudFields(made.key, secret: secret))
        let keys = try MessageCrypto.cloudKeys(secret, device: made.key.device)
        XCTAssertEqual(fields["cloud_auth"], MessageCrypto.base64URL(keys.auth))
        XCTAssertEqual(MessageCrypto.data(base64URL: fields["cloud_sealed"])?.count, 60, "the size the site takes")
        let back = try MessageCrypto.openRecovery(device: made.key.device, key: made.key.publicKey, sealed: try XCTUnwrap(fields["cloud_sealed"]), wrap: keys.wrap)
        XCTAssertEqual(back.privateKey.rawRepresentation, made.key.privateKey.rawRepresentation)
        let other = try MessageCrypto.cloudKeys(MessageCrypto.newCloudSecret(), device: made.key.device)
        XCTAssertThrowsError(try MessageCrypto.openRecovery(device: made.key.device, key: made.key.publicKey, sealed: try XCTUnwrap(fields["cloud_sealed"]), wrap: other.wrap))
        let elsewhere = try MessageCrypto.cloudKeys(secret, device: String(repeating: "0", count: 32))
        XCTAssertNotEqual(elsewhere.auth, keys.auth, "bound to the recovery key")
        let pinFields = Dictionary(uniqueKeysWithValues: made.request)
        XCTAssertNotEqual(pinFields["auth"], fields["cloud_auth"])
        XCTAssertThrowsError(try MessageCrypto.cloudKeys(Data(count: 16), device: made.key.device))
    }

    /// dm_e2ee.js passkeyRequest() on the website's recovery key (PIN 482913) with PRF output 01...20.
    func testOpensARecoveryKeyTheWebsiteSealedForAPasskey() throws {
        XCTAssertEqual(MessageCrypto.prfSalt.map { String(format: "%02x", $0) }.joined(), "867924498a8ca866f24e35def7401ec0e4969976f93dd5b3065abeff37cb2f89")
        let prf = Data(1...32)
        let device = "3af8b9933db5e94d1647d01c7444be5a"
        let keys = try MessageCrypto.passkeyKeys(prf, device: device)
        XCTAssertEqual(MessageCrypto.base64URL(keys.auth), "pTv2qfO6zxTTQmjs0-1op9SCqKaf4x5ZE0z5j92jC9U")
        let key = try MessageCrypto.openRecovery(device: device, key: "BDEZbkdfsXx1WNZ4mhdEhguAyHsY3f7-OhUNyIsDZ9A38IFlN_XBpB6LbKfzc1mSzyXfz_VdEWC7VvmCDqqN8Yo",
                                                 sealed: "b3Q7cN3HMUs-cyIaMk8j0AlJ16bY5hUvPSa0aY2-8P5La7gSVpZSLKeYZ32p1Gw0ILB-qMiPHSSxBMEj", wrap: keys.wrap)
        XCTAssertEqual(key.privateKey.rawRepresentation.map { String(format: "%02x", $0) }.joined(), "642b6eafc5ef4ebbcb10b934f344becc8e83d0103c13963f3a535da7ee35b585")
        XCTAssertNotEqual(try MessageCrypto.cloudKeys(prf, device: device).auth, keys.auth, "never the iCloud copy's")
        let fields = Dictionary(uniqueKeysWithValues: try MessageCrypto.passkeyFields(key, prf: prf))
        XCTAssertEqual(fields["device"], device)
        XCTAssertEqual(fields["auth"], MessageCrypto.base64URL(keys.auth))
        let back = try MessageCrypto.openRecovery(device: device, key: key.publicKey, sealed: try XCTUnwrap(fields["sealed"]), wrap: keys.wrap)
        XCTAssertEqual(back.privateKey.rawRepresentation, key.privateKey.rawRepresentation)
    }

    func testARecoveryStateListsItsPasskeys() {
        let state = AccountAPI.RecoveryState(["available": true, "set": true, "passkeys": [["credential": "abc", "name": "iPhone", "created": 1_700_000_000], ["name": "no id"]]])
        XCTAssertEqual(state.passkeys.map(\.credential), ["abc"])
        XCTAssertEqual(state.passkeys.first?.name, "iPhone")
        XCTAssertEqual(state.passkeys.first?.created, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertTrue(AccountAPI.RecoveryState(["available": true, "set": true]).passkeys.isEmpty, "a site from before")
    }

    func testTheICloudSecretIsKeptPerAccountAndMadeOnce() {
        MessageCloudKeychain.inMemory = [:]
        defer { MessageCloudKeychain.inMemory = nil }
        XCTAssertNil(MessageCloudKeychain.secret(for: 7))
        let made = MessageCloudKeychain.makeSecret(for: 7)
        XCTAssertNotNil(made)
        XCTAssertEqual(MessageCloudKeychain.makeSecret(for: 7), made, "the one there, never a new one")
        XCTAssertNil(MessageCloudKeychain.secret(for: 8))
        XCTAssertNil(MessageCloudKeychain.makeSecret(for: 0))
        MessageCloudKeychain.forget(7)
        XCTAssertNil(MessageCloudKeychain.secret(for: 7))
    }

    func testARecoveryStateSaysWhetherItIsInICloud() {
        let state = AccountAPI.RecoveryState(["available": true, "set": true, "device": "abc", "cloud": true, "attempts_left": 9])
        XCTAssertTrue(state.cloud)
        XCTAssertEqual(state.device, "abc")
        XCTAssertEqual(state.attemptsLeft, 9)
        XCTAssertFalse(AccountAPI.RecoveryState(["available": true, "set": true]).cloud, "a site from before")
    }

    func testARecoveryStateSaysWhetherThePINStillWorks() {
        let locked = AccountAPI.RecoveryState(["available": true, "set": true, "attempts_left": 0, "pin": false, "cloud": true, "account_passkeys": ["abc", 3] as [Any]])
        XCTAssertFalse(locked.pin)
        XCTAssertTrue(locked.otherCopies)
        XCTAssertEqual(locked.accountPasskeys, ["abc"])
        XCTAssertTrue(AccountAPI.RecoveryState(["available": true, "set": true, "attempts_left": 4]).pin, "a site from before")
        XCTAssertFalse(AccountAPI.RecoveryState(["available": true, "set": false]).pin)
    }

    func testARecoveryStateSaysWhenThePINIsOffAndWhatRestoresIt() {
        let off = AccountAPI.RecoveryState(["available": true, "set": true, "pin": false, "pin_off": true, "attempts_left": 0,
                                            "passkeys": [["credential": "abc", "name": "iPhone"]]])
        XCTAssertTrue(off.pinOff)
        XCTAssertFalse(off.pin)
        XCTAssertEqual(off.restoresText, "Your passkey restores your messages on a new device.")
        XCTAssertFalse(AccountAPI.RecoveryState(["available": true, "set": true, "attempts_left": 4]).pinOff, "a site from before")
        XCTAssertEqual(AccountAPI.RecoveryState(["available": true, "set": true, "attempts_left": 4]).restoresText, "Your Backup PIN restores your messages on a new device.")
        XCTAssertEqual(AccountAPI.RecoveryState(["available": true, "set": true, "pin": false, "pin_off": true]).restoresText, "", "its only passkey is gone")
    }

    func testAPasskeyThatSyncsSaysSo() throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Passkey PRF needs iOS 18") }
        var data = Data(repeating: 0, count: 37)
        XCTAssertFalse(PasskeyPRF.synced(data))
        data[32] = 0x01 | 0x04 | 0x08
        XCTAssertTrue(PasskeyPRF.synced(data))
        XCTAssertTrue(PasskeyPRF.synced((Data([0xff]) + data).dropFirst()), "a slice reads from its own start")
        XCTAssertFalse(PasskeyPRF.synced(Data(repeating: 0xff, count: 10)), "too short")
        XCTAssertFalse(PasskeyPRF.synced(nil))
    }

    func testNewDevicesAreSaid() {
        UserDefaults.standard.removeObject(forKey: MessageDeviceBook.key)
        defer { UserDefaults.standard.removeObject(forKey: MessageDeviceBook.key) }
        let theirs = MessageKeys.Device(device: String(repeating: "a", count: 32), key: "x")
        var keys = MessageKeys()
        keys.theirs = [theirs]
        XCTAssertNil(MessageDeviceBook.newDevices(account: 7, player: "p", keys: keys, own: nil), "nothing the first time")
        keys.mine = [MessageKeys.Device(device: String(repeating: "b", count: 32), key: "y")]
        XCTAssertEqual(MessageDeviceBook.newDevices(account: 7, player: "p", keys: keys, own: nil)?.mine, 1)
        keys.theirs.append(MessageKeys.Device(device: String(repeating: "c", count: 32), key: "z"))
        XCTAssertEqual(MessageDeviceBook.newDevices(account: 7, player: "p", keys: keys, own: nil)?.theirs, 1)
    }

    func testANewDeviceIsSaidUntilItIsTaken() {
        UserDefaults.standard.removeObject(forKey: MessageDeviceBook.key)
        defer { UserDefaults.standard.removeObject(forKey: MessageDeviceBook.key) }
        func device(_ letter: String) -> MessageKeys.Device { MessageKeys.Device(device: String(repeating: letter, count: 32), key: letter) }
        func said(_ player: String, _ keys: MessageKeys, account: Int = 7) -> NewDevices? {
            MessageDeviceBook.newDevices(account: account, player: player, keys: keys, own: device("0").device)
        }
        let old = MessageKeys(mine: [device("0")], theirs: [device("a")])
        for player in ["p", "q"] { XCTAssertNil(said(player, old)) }
        let now = MessageKeys(mine: [device("0"), device("1")], theirs: [device("a"), device("b")])
        for _ in 0..<2 { XCTAssertEqual(said("p", now), NewDevices(theirs: 1, mine: 1), "a search can ask first, and shows nothing") }
        XCTAssertEqual(said("q", now), NewDevices(theirs: 1, mine: 1))
        MessageDeviceBook.taken(account: 7, player: "p")
        XCTAssertNil(said("p", now))
        XCTAssertEqual(said("q", now), NewDevices(theirs: 1), "the viewer's own are taken everywhere, each friend's only there")
    }

    func testAVerifiedFriendsNewDeviceIsNotTheirsUntilVerified() {
        UserDefaults.standard.removeObject(forKey: MessageDeviceBook.verifiedKey)
        defer { UserDefaults.standard.removeObject(forKey: MessageDeviceBook.verifiedKey) }
        func device(_ letter: String) -> MessageKeys.Device { MessageKeys.Device(device: String(repeating: letter, count: 32), key: letter) }
        func check(_ mine: [String], _ theirs: [String], account: Int = 7) -> MessageDeviceBook.Check {
            MessageDeviceBook.check(account: account, player: "p", keys: MessageKeys(mine: mine.map(device), theirs: theirs.map(device)), own: device("0").device)
        }
        XCTAssertEqual(check(["0", "1"], ["a"]), .none)
        MessageDeviceBook.setVerified(.init(theirs: [device("a").device, device("b").device], mine: [device("1").device]), account: 7, player: "p")
        XCTAssertEqual(check(["0", "1"], ["a"]), .verified, "one of theirs left")
        XCTAssertEqual(check(["0", "1"], ["a", "c"]), .changed(theirs: true, mine: false))
        XCTAssertEqual(check(["0", "1", "2"], ["b"]), .changed(theirs: false, mine: true))
        XCTAssertEqual(check(["0", "1"], ["c"], account: 8), .none)
        MessageDeviceBook.trustOwn([device("2").device], account: 8)
        XCTAssertEqual(check(["0", "2"], ["a"]), .changed(theirs: false, mine: true))
        MessageDeviceBook.trustOwn([device("2").device], account: 7)
        XCTAssertEqual(check(["0", "2"], ["a"]), .verified)
        MessageDeviceBook.setVerified(nil, account: 7, player: "p")
        XCTAssertEqual(check(["0"], ["a"]), .none)
    }

    func testWhatTheSiteAndAMessageDisagreeOnIsSaid() {
        let (me, them) = ("0123456789abcdef0123456789abcdef", "ab12cd34000011112222333344445555")
        let noon = Date(timeIntervalSince1970: 1_798_800_000)
        func message(_ id: Int, _ fromMe: Bool, stamp: MessageCrypto.Stamp? = nil, plain: Bool = false) -> DirectMessage {
            var out = DirectMessage(id: id, fromMe: fromMe, text: "x", sent: noon, read: true)
            out.nonce = "nonce-\(id)"
            out.cipher = plain ? nil : "{}"
            out.stamp = stamp
            return out
        }
        func reference(_ id: Int, _ fromMe: Bool) -> UInt32 {
            MessageCrypto.reference(.init(sender: fromMe ? me : them, recipient: fromMe ? them : me, nonce: "nonce-\(id)"))
        }
        func stamp(_ late: TimeInterval = 0, own: UInt32 = 0, other: UInt32 = 0) -> MessageCrypto.Stamp {
            .init(time: UInt32(noon.timeIntervalSince1970 + late), own: own, other: other)
        }
        func notes(_ messages: [DirectMessage], encrypted: Bool = true) -> [Int: [MessageNote]] {
            MessageNote.all(in: messages, encrypted: encrypted, me: me, partner: them)
        }
        XCTAssertEqual(notes([message(1, false), message(2, true, stamp: stamp(own: 99, other: reference(1, false)))]), [:], "one that isn't here isn't known to be later")
        XCTAssertEqual(notes([message(1, false, plain: true)]), [1: [.plain]])
        XCTAssertEqual(notes([message(1, false, plain: true)], encrypted: false), [:])
        XCTAssertEqual(notes([message(1, false, stamp: stamp(-599)), message(2, false, stamp: stamp(600))]), [:])
        XCTAssertEqual(notes([message(1, false, stamp: stamp(-7200))]), [1: [.time(noon.addingTimeInterval(-7200))]])
        XCTAssertEqual(notes([message(1, false, stamp: stamp(own: reference(2, false))), message(2, false, stamp: stamp())]), [1: [.order]])
        XCTAssertEqual(notes([message(1, false, stamp: stamp(other: reference(3, true))), message(3, true)]), [1: [.order]])
        var gone = message(1, false, stamp: stamp(-7200))
        gone.deleted = true
        XCTAssertEqual(notes([gone]), [:])
        XCTAssertTrue(MessageNote.covers([.plain, .time(noon)], [.time(noon.addingTimeInterval(5))]))
        XCTAssertFalse(MessageNote.covers([.time(noon)], [.time(noon.addingTimeInterval(-3600))]), "another time is said too")
        XCTAssertFalse(MessageNote.covers([], [.plain]))
    }

    func testANewPINSealsTheSameRecoveryKey() throws {
        let made = try MessageCrypto.newRecovery("482913", iterations: 100_000)
        let again = Dictionary(uniqueKeysWithValues: try MessageCrypto.rewrapRecovery(made.key, code: "771204", iterations: 100_000))
        let first = Dictionary(uniqueKeysWithValues: made.request)
        XCTAssertEqual(again["public_key"], first["public_key"])
        XCTAssertNotEqual(again["salt"], first["salt"])
        let salt = try XCTUnwrap(MessageCrypto.data(base64URL: try XCTUnwrap(again["salt"])))
        let keys = try MessageCrypto.pinKeys("771204", salt: salt, iterations: 100_000)
        XCTAssertEqual(again["auth"], MessageCrypto.base64URL(keys.auth))
        let back = try MessageCrypto.openRecovery(device: made.key.device, key: made.key.publicKey, sealed: try XCTUnwrap(again["sealed"]), wrap: keys.wrap)
        XCTAssertEqual(back.privateKey.rawRepresentation, made.key.privateKey.rawRepresentation)
    }

    func testALockedRefusalThatKeptTheBackupSaysSo() {
        XCTAssertNotEqual(MessageRefusal(reason: "locked", kept: true).errorDescription, MessageRefusal(reason: "locked").errorDescription)
    }

    func testAPINIsFourOrMoreDigits() {
        XCTAssertEqual(MessageCrypto.pin("4829"), "4829")
        XCTAssertEqual(MessageCrypto.pin(" 482 913 "), "482913")
        XCTAssertNil(MessageCrypto.pin("123"))
        XCTAssertNil(MessageCrypto.pin("12a4"))
        XCTAssertNil(MessageCrypto.pin("１２３４"))
        XCTAssertNil(MessageCrypto.pin("1\u{FE0F}\u{20E3}23456"), "a keycap can be pasted, but no other device could type it")
        XCTAssertNil(MessageCrypto.pin(String(repeating: "1", count: 33)))
    }

    func testHistoryProgressIsAShareOfEveryMessageNewestFirst() {
        XCTAssertEqual(MessageHistoryModel.progress("Sent", walked: 50, total: 200), "Sent 25% of 200 messages, newest first…")
        XCTAssertEqual(MessageHistoryModel.progress("Sent", walked: 300, total: 200), "Sent 100% of 200 messages, newest first…")
        XCTAssertEqual(MessageHistoryModel.progress("Sent", walked: 1, total: 0), "Sent 1 message…", "a site from before says no total")
    }

    func testADeviceCodeMatchesTheWebsites() {
        XCTAssertEqual(MessageCrypto.deviceCode("0123456789abcdef0123456789abcdef"), "04HMASW9NF6YY093")
        XCTAssertEqual(MessageCrypto.deviceCode(String(repeating: "f", count: 32)), "ZZZZZZZZZZZZZZZZ")
        XCTAssertEqual(MessageCrypto.deviceCode(String(repeating: "0", count: 32)), "0000000000000000")
        XCTAssertEqual(MessageCrypto.deviceCode("nope"), "")
        XCTAssertEqual(MessageCrypto.deviceCode("0123456789ABCDEF0123456789ABCDEF"), "", "ids are lowercase")
        XCTAssertEqual(MessageCrypto.formatDeviceCode("04HMASW9NF6YY093"), "04HM-ASW9-NF6Y-Y093")
    }

    /// The code the other player read out, as typed, and nothing shorter or different.
    func testADeviceCodeIsTypedToSendACopy() {
        let device = "0123456789abcdef0123456789abcdef"
        XCTAssertTrue(MessageCrypto.deviceCodeMatches("04hm-asw9-nf6y-y093", device: device))
        XCTAssertTrue(MessageCrypto.deviceCodeMatches("O4HM ASW9 NF6Y YO93", device: device), "O reads as 0")
        XCTAssertFalse(MessageCrypto.deviceCodeMatches("04HMASW9NF", device: device), "all of it")
        XCTAssertFalse(MessageCrypto.deviceCodeMatches("04HMASW9NF6YY094", device: device))
        XCTAssertFalse(MessageCrypto.deviceCodeMatches("", device: "nope"))
        XCTAssertEqual(MessageRefusal.text("wrong_code"), "That isn't the code on the device that asked. Don't send your copy unless it matches.")
    }

    func testReadsAsksForACopyOfAConversation() throws {
        let thread = try JSONDecoder().decode(MessageThread.self, from: json(#"""
        {"with":{"id":"ab12cd34000011112222333344445555","username":"jeff"},
         "restore":{"mine":{"state":"sending","device":"0123456789abcdef0123456789abcdef","progress":{"done":40,"total":120}},
                    "theirs":{"device":"ffffffffffffffffffffffffffffffff","key":"BOEY","label":"iPhone","created":1700000000,"started":true}}}
        """#))
        XCTAssertEqual(thread.restore?.mine?.state, "sending")
        XCTAssertEqual(thread.restore?.mine?.done, 40)
        XCTAssertEqual(thread.restore?.mine?.total, 120)
        XCTAssertEqual(thread.restore?.mine?.code, "04HM-ASW9-NF6Y-Y093")
        XCTAssertEqual(thread.restore?.theirs?.label, "iPhone")
        XCTAssertEqual(thread.restore?.theirs?.created, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(thread.restore?.theirs?.started, true)
        let none = try JSONDecoder().decode(MessageThread.self, from: json(#"{"with":{"username":"x"},"restore":{"mine":null,"theirs":null}}"#))
        XCTAssertEqual(none.restore, MessageRestore())
        let before = try JSONDecoder().decode(MessageThread.self, from: json(#"{"with":{"username":"x"}}"#))
        XCTAssertNil(before.restore, "a site from before says nothing, which leaves what was known")
        let inbox = try JSONDecoder().decode(Inbox.self, from: json(#"{"conversations":[],"restore_asks":["AB12CD34000011112222333344445555","nope"]}"#))
        XCTAssertEqual(inbox.restoreAsks, ["ab12cd34000011112222333344445555"])
    }

    func testAPairingCodeAndItsTagMatchTheWebsites() {
        XCTAssertEqual(MessageCrypto.pairTag("abcde-12345", publicKey: "BOEYuW5HUmxO7di4xqzWDxYGzG1wagTskHizoyu3BChVgzkXoSNK0QNsiRPTLwQVEz616K8j9vFVhByxvO5beXE", slow: false), "_k92VrwT7Ygd7YTwAqQ3cO8BEZvcVfc3nUZXg_9rKvI")
        XCTAssertTrue(MessageCrypto.pairMatches("ABCDE 12345", device: "40af3336d8bcbedff74727cdc356a2c0", key: "BOEYuW5HUmxO7di4xqzWDxYGzG1wagTskHizoyu3BChVgzkXoSNK0QNsiRPTLwQVEz616K8j9vFVhByxvO5beXE", tag: "_k92VrwT7Ygd7YTwAqQ3cO8BEZvcVfc3nUZXg_9rKvI"))
        XCTAssertFalse(MessageCrypto.pairMatches("ABCDE12346", device: "40af3336d8bcbedff74727cdc356a2c0", key: "BOEYuW5HUmxO7di4xqzWDxYGzG1wagTskHizoyu3BChVgzkXoSNK0QNsiRPTLwQVEz616K8j9vFVhByxvO5beXE", tag: "_k92VrwT7Ygd7YTwAqQ3cO8BEZvcVfc3nUZXg_9rKvI"))
        XCTAssertFalse(MessageCrypto.pairMatches("ABCDE12345", device: "3af8b9933db5e94d1647d01c7444be5a", key: "BOEYuW5HUmxO7di4xqzWDxYGzG1wagTskHizoyu3BChVgzkXoSNK0QNsiRPTLwQVEz616K8j9vFVhByxvO5beXE", tag: "_k92VrwT7Ygd7YTwAqQ3cO8BEZvcVfc3nUZXg_9rKvI"))
        XCTAssertEqual(MessageCrypto.pairCode("oIl23 45678"), "0112345678")
        XCTAssertNil(MessageCrypto.pairCode("ABCDE1234U"))
        XCTAssertEqual(MessageCrypto.formatPairCode("ABCDE12345"), "ABCDE-12345")
        let code = MessageCrypto.newPairCode()
        XCTAssertEqual(MessageCrypto.pairCode(code), code)
    }

    func testTheSlowPairingTagMatchesTheWebsites() {
        let key = "BOEYuW5HUmxO7di4xqzWDxYGzG1wagTskHizoyu3BChVgzkXoSNK0QNsiRPTLwQVEz616K8j9vFVhByxvO5beXE", device = "40af3336d8bcbedff74727cdc356a2c0"
        XCTAssertEqual(MessageCrypto.pairTag("abcde-12345", publicKey: key, slow: true), "W8JAzPhFFjhp_XVXrEolQZ2ee1Nrpgw3YcQkO5Y6NGM")
        XCTAssertTrue(MessageCrypto.pairMatches("ABCDE12345", device: device, key: key, tag: "W8JAzPhFFjhp_XVXrEolQZ2ee1Nrpgw3YcQkO5Y6NGM"))
        XCTAssertFalse(MessageCrypto.pairMatches("ABCDE12346", device: device, key: key, tag: "W8JAzPhFFjhp_XVXrEolQZ2ee1Nrpgw3YcQkO5Y6NGM"))
        // PAIR_SLOW_FROM in dm_e2ee.js.
        XCTAssertFalse(MessageCrypto.pairAsksSlow(at: Date(timeIntervalSince1970: 1_803_859_199)))
        XCTAssertTrue(MessageCrypto.pairAsksSlow(at: Date(timeIntervalSince1970: 1_803_859_200)))
    }

    func testAPairingQRCodeHoldsTheCodeAfterTheHash() throws {
        let link = try XCTUnwrap(MessageCrypto.pairLink("abcde-12345"))
        XCTAssertEqual(link, "https://empanadas.io/v2/messages#pair=ABCDE12345")
        XCTAssertNil(URL(string: link)?.query)
        XCTAssertEqual(MessageCrypto.pairCode(scanned: link), "ABCDE12345")
        XCTAssertEqual(MessageCrypto.pairCode(scanned: "http://localhost:8080/v2/messages#pair=ABCDE12345"), "ABCDE12345")
        XCTAssertEqual(MessageCrypto.pairCode(scanned: "ABCDE-12345"), "ABCDE12345")
        XCTAssertNil(MessageCrypto.pairCode(scanned: "https://empanadas.io/v2/messages#pair=ABCDE1234"))
        XCTAssertNil(MessageCrypto.pairCode(scanned: "https://example.com/"))
        XCTAssertNil(MessageCrypto.pairLink("nope"))
    }

    func testARecoveryKeyIsSaidAsSuch() throws {
        let keys = try JSONDecoder().decode(MessageKeys.self, from: json(#"{"mine":[{"device":"a","key":"x"}],"theirs":[{"device":"b","key":"y","recovery":true}]}"#))
        XCTAssertEqual(keys.theirs.first?.recovery, true)
        XCTAssertNil(keys.mine.first?.recovery)
        XCTAssertEqual((refusal(#"{"ok":false,"api":1,"reason":"wrong_pin","attempts_left":3}"#, status: 403) as? MessageRefusal)?.attemptsLeft, 3)
        XCTAssertEqual((refusal(#"{"ok":false,"api":1,"reason":"locked","attempts_left":0}"#, status: 403) as? MessageRefusal)?.reason, "locked")
    }

    func testAV3EnvelopeIsPaddedAndCommittedTo() throws {
        let mine = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let theirs = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let devices = [MessageKeys.Device(device: mine.device, key: mine.publicKey), MessageKeys.Device(device: theirs.device, key: theirs.publicKey)]
        let context = MessageCrypto.Context(sender: "ab12cd34000011112222333344445555", recipient: "0123456789abcdef0123456789abcdef", nonce: "n-3")
        for text in ["hi", String(repeating: "\u{1F32E}", count: MessageText.maxLength)] {
            let sealed = try MessageCrypto.seal(text, for: devices, from: mine, context: context)
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(sealed.utf8)) as? [String: Any])
            let c = try XCTUnwrap(MessageCrypto.data(base64URL: object["c"] as? String))
            let m = try XCTUnwrap(MessageCrypto.data(base64URL: object["m"] as? String))
            XCTAssertEqual((c.count - 28) % MessageCrypto.pad, 0, "padded")
            XCTAssertEqual(m.count, 32)
            let opened = try MessageCrypto.opening(sealed, with: theirs, context: context)
            XCTAssertEqual(opened.words, text)
            let franking = try XCTUnwrap(MessageCrypto.data(base64URL: opened.franking))
            XCTAssertTrue(HMAC<SHA256>.isValidAuthenticationCode(m, authenticating: context.committed(Data(text.utf8)), using: SymmetricKey(data: franking)),
                          "the commitment the site checks a report against")
        }
        let short = try MessageCrypto.seal("a", for: devices, from: mine, context: context)
        let long = try MessageCrypto.seal(String(repeating: "a", count: 200), for: devices, from: mine, context: context)
        let size = { (s: String) in ((try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any])?["c"] as? String)?.count }
        XCTAssertEqual(size(short), size(long), "one size for anything short")
        var swapped = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(short.utf8)) as? [String: Any])
        swapped["m"] = MessageCrypto.base64URL(Data(count: 32))
        XCTAssertThrowsError(try MessageCrypto.open(String(decoding: try JSONSerialization.data(withJSONObject: swapped), as: UTF8.self), with: theirs, context: context)) {
            XCTAssertEqual($0 as? MessageCrypto.Failure, .badPayload, "another commitment doesn't open")
        }
    }

    func testAnEnvelopeIsFromItsDeviceAndBound() throws {
        let mine = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let theirs = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let impostor = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let devices = [MessageKeys.Device(device: mine.device, key: mine.publicKey), MessageKeys.Device(device: theirs.device, key: theirs.publicKey)]
        let context = MessageCrypto.Context(sender: "ab12cd34000011112222333344445555", recipient: "0123456789abcdef0123456789abcdef", nonce: "n-1")
        let sealed = try MessageCrypto.seal("  hi\u{202E}gnp.exe\r\n\r\n\r\nthere  ", for: devices, from: mine, context: context)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(sealed.utf8)) as? [String: Any])
        XCTAssertEqual(object["v"] as? Int, 3)
        XCTAssertEqual(object["spk"] as? String, mine.publicKey)
        XCTAssertEqual(try MessageCrypto.open(sealed, with: theirs, context: context), "hignp.exe\n\nthere", "tidied as the site tidies plain text")
        XCTAssertEqual(try MessageCrypto.open(sealed, with: mine, context: context), "hignp.exe\n\nthere")
        let other = try MessageCrypto.seal("x", for: devices, from: impostor, context: context)
        var forged = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(other.utf8)) as? [String: Any])
        forged["spk"] = mine.publicKey
        let forgedText = String(decoding: try JSONSerialization.data(withJSONObject: forged), as: UTF8.self)
        XCTAssertThrowsError(try MessageCrypto.open(forgedText, with: theirs, context: context))
        // An impostor's own envelope opens, but says it was sealed on the impostor.
        XCTAssertEqual(MessageCrypto.sealedBy(sealed), mine.device)
        XCTAssertEqual(MessageCrypto.sealedBy(other), impostor.device)
        XCTAssertNil(MessageCrypto.sealedBy(try MessageCrypto.seal("x", for: devices)), "v1 doesn't say")
        XCTAssertThrowsError(try MessageCrypto.seal("x", for: devices, from: mine, context: MessageCrypto.Context(sender: "me", recipient: "you", nonce: nil))) {
            XCTAssertEqual($0 as? MessageCrypto.Failure, .badPayload, "not without both players")
        }
    }

    func testWhatOpensIsTidiedAndCut() throws {
        let key = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let devices = [MessageKeys.Device(device: key.device, key: key.publicKey)]
        // v1, sealed as a client that tidies nothing might.
        XCTAssertEqual(try MessageCrypto.open(try MessageCrypto.seal("a\u{0007}b\n\n\n\n\nc", for: devices), with: key, context: before), "ab\n\nc")
        XCTAssertEqual(try MessageCrypto.open(try MessageCrypto.seal(" \n ", for: devices), with: key, context: before), "\u{2026}")
        let long = try MessageCrypto.open(try MessageCrypto.seal(String(repeating: "x", count: 3000), for: devices), with: key, context: before)
        XCTAssertEqual(long.unicodeScalars.count, MessageText.maxLength)
        XCTAssertEqual(MessageText.cleaned("a\u{202E}b\u{FEFF}\u{2066}c"), "abc")
    }

    func testAKeyIsNeverMadeOverOneTheKeychainWontOpen() {
        MessageKeychain.inMemory = [:]
        defer {
            MessageKeychain.inMemory = nil
            MessageKeychain.failReads = nil
        }
        MessageKeychain.failReads = errSecInteractionNotAllowed
        XCTAssertNil(MessageKeychain.key(for: 7), "locked: no key for now")
        XCTAssertNil(MessageKeychain.inMemory?[7], "and none made")
        MessageKeychain.failReads = nil
        let first = MessageKeychain.key(for: 7)
        XCTAssertNotNil(first)
        MessageKeychain.failReads = errSecInteractionNotAllowed
        XCTAssertNil(MessageKeychain.key(for: 7))
        MessageKeychain.failReads = nil
        XCTAssertEqual(MessageKeychain.key(for: 7)?.device, first?.device, "the same key once the Keychain answers")
    }

    func testASealedMessageOpensOnlyOnItsDevices() throws {
        let mine = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let theirs = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let stranger = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let swapped = MessageKeys.Device(device: theirs.device, key: stranger.publicKey)
        let sealed = try MessageCrypto.seal("hola 🌮\nthere", for: [
            MessageKeys.Device(device: mine.device, key: mine.publicKey),
            MessageKeys.Device(device: theirs.device, key: theirs.publicKey),
            swapped,
        ])
        XCTAssertEqual(try MessageCrypto.open(sealed, with: mine, context: before), "hola 🌮\nthere")
        XCTAssertEqual(try MessageCrypto.open(sealed, with: theirs, context: before), "hola 🌮\nthere")
        XCTAssertThrowsError(try MessageCrypto.open(sealed, with: stranger, context: before)) {
            XCTAssertEqual($0 as? MessageCrypto.Failure, .notForDevice, "a key under someone else's id is left out")
        }
        let tampered = sealed.replacingOccurrences(of: #""c":""#, with: #""c":"AAAA"#)
        XCTAssertThrowsError(try MessageCrypto.open(tampered, with: mine, context: before)) {
            XCTAssertEqual($0 as? MessageCrypto.Failure, .badPayload)
        }
        XCTAssertThrowsError(try MessageCrypto.seal("nobody", for: [swapped])) {
            XCTAssertEqual($0 as? MessageCrypto.Failure, .noKeys)
        }
    }

    func testReadsEditsDeletesAndKeys() throws {
        let thread = try JSONDecoder().decode(MessageThread.self, from: json(#"""
        {"ok":true,"api":1,"with":{"id":"ab12","username":"Jeff"},"can_message":true,
         "messages":[{"id":1,"from_me":true,"text":"locked","cipher":"{}","sent":100,"edited":130,"deleted":false,"editable_until":160},
                     {"id":2,"from_me":false,"text":"This message was deleted.","cipher":null,"deleted":true}],
         "changed":[{"id":1,"from_me":true,"text":"x","edited":140}],
         "keys":{"mine":[{"device":"aa","key":"bb"}],"theirs":[{"device":"cc","key":"dd"},{"nope":1}]},"e2ee":{"on":true,"by":"them"},"now":150}
        """#))
        XCTAssertEqual(thread.messages[0].edited, Date(timeIntervalSince1970: 130))
        XCTAssertTrue(thread.messages[0].encrypted)
        XCTAssertTrue(thread.messages[0].canEdit(serverNow: Date(timeIntervalSince1970: 159)))
        XCTAssertFalse(thread.messages[0].canEdit(serverNow: Date(timeIntervalSince1970: 160)), "a minute after it was sent")
        XCTAssertEqual(thread.messages[1].shownText, "Message deleted")
        XCTAssertFalse(thread.messages[1].canEdit(serverNow: .distantPast), "not someone else's")
        XCTAssertEqual(thread.changed.map(\.id), [1])
        XCTAssertEqual(thread.keys.all.map(\.device), ["aa", "cc"], "a bad device is dropped, alone")
        XCTAssertEqual(thread.now, Date(timeIntervalSince1970: 150))
        XCTAssertEqual(thread.e2ee, ConversationEncryption(on: true, by: "them"))
        XCTAssertFalse(try JSONDecoder().decode(MessageThread.self, from: json(#"{"with":{"username":"x"}}"#)).e2ee.on,
                       "off until someone turns it on")
        var sealed = thread.messages[0]
        sealed.sealed = true
        XCTAssertEqual(sealed.shownText, "🔒 Can't be read on this device")
        XCTAssertFalse(sealed.canEdit(serverNow: Date(timeIntervalSince1970: 101)), "not one this device can't read")
    }

    func testReadsANoteThatEncryptionWasTurnedOn() throws {
        let thread = try JSONDecoder().decode(MessageThread.self, from: json(#"""
        {"with":{"username":"Jeff"},"messages":[
          {"id":4,"from_me":true,"text":"hi","sent":100,"read":true},
          {"id":5,"from_me":false,"kind":"e2ee_on","text":"🔒 Turned on end-to-end encryption.","sent":110,"read":true},
          {"id":6,"from_me":true,"kind":"e2ee_on","auto":true,"text":"🔒 Messages here are end-to-end encrypted.","sent":120,"read":true}
        ]}
        """#))
        XCTAssertNil(thread.messages[0].kind)
        XCTAssertEqual(thread.messages[1].kind, "e2ee_on")
        XCTAssertFalse(thread.messages[1].auto, "turned on by one of them")
        XCTAssertTrue(thread.messages[2].auto, "on by default, by neither")
        var note = thread.messages[1]
        note.editableUntil = .distantFuture
        XCTAssertFalse(note.canEdit(serverNow: .distantPast), "a note isn't a message to edit")
    }

    func testADeletedMessagesSilentNotification() {
        let retraction = MessageRetraction(userInfo: ["aps": ["content-available": 1] as [String: Any],
                                                         "dm": ["retract": 42, "from": "ab12", "badge": 3, "unread": 1] as [String: Any]])
        XCTAssertEqual(retraction?.messageID, 42)
        XCTAssertEqual(retraction?.badge, 3)
        XCTAssertEqual(retraction?.unread, 1)
        XCTAssertNil(MessageRetraction(userInfo: ["dm": ["from": "ab12", "message": 42] as [String: Any]]), "a message's own notification isn't one")
        let from = "ab12cd34000011112222333344445555"
        let all = MessagesGone(userInfo: ["dm": ["gone": from, "up_to": 42] as [String: Any]])
        XCTAssertEqual(all, MessagesGone(from: from, upTo: 42))
        XCTAssertEqual([0, 42, 43].map { all?.covers($0) }, [false, true, false])
        XCTAssertEqual(MessagesGone(userInfo: ["dm": ["gone": from, "ids": [42, 40]] as [String: Any]])?.ids, [42, 40])
        XCTAssertNil(MessagesGone(userInfo: ["dm": ["gone": from] as [String: Any]]), "nothing named")
    }

    func testAConversationReadOnAnotherDevice() {
        let sync = MessageReadSync(userInfo: ["aps": ["content-available": 1] as [String: Any],
                                              "dm": ["read": "AB12CD34000011112222333344445555", "up_to": 42, "badge": 3, "unread": 1] as [String: Any]])
        XCTAssertEqual(sync?.from, "ab12cd34000011112222333344445555")
        XCTAssertEqual(sync?.upTo, 42)
        XCTAssertEqual(sync?.badge, 3)
        XCTAssertEqual(sync?.unread, 1)
        XCTAssertEqual(MessageReadSync(userInfo: ["dm": ["read": "ab12cd34000011112222333344445555"] as [String: Any]])?.upTo, 0, "all of it")
        XCTAssertNil(MessageReadSync(userInfo: ["dm": ["retract": 42, "from": "ab12cd34000011112222333344445555"] as [String: Any]]))
        XCTAssertNil(MessageNotification(userInfo: ["dm": ["read": "ab12cd34000011112222333344445555", "up_to": 1] as [String: Any]]),
                     "nothing to open")
    }

    func testReadsThePhotoStorage() throws {
        let kept = try JSONDecoder().decode(StorageChange.self, from: json(#"{"storage":{"used":250,"limit":1000,"photos":3,"clearing":50},"settings":{"photo_days":30},"unread":0}"#))
        XCTAssertEqual(kept.storage, MessageStorage(used: 250, limit: 1000, photos: 3, clearing: 50))
        XCTAssertEqual(kept.storage?.fraction, 0.25)
        XCTAssertEqual(kept.settings?.photoDays, 30)
        XCTAssertNil(try JSONDecoder().decode(StorageChange.self, from: json(#"{"conversations":[]}"#)).storage, "a site from before it")
        XCTAssertEqual(MessageStorage(used: 5, limit: 0, photos: 0, clearing: 0).fraction, 0)
        XCTAssertEqual(MessageStorage(used: 5, limit: 1, photos: 0, clearing: 0).fraction, 1)
    }

    func testReadsTheViewersMessageSettingsAndAPageAroundAMessage() throws {
        let inbox = try JSONDecoder().decode(Inbox.self, from: json(#"{"conversations":[],"settings":{"read_receipts":false,"typing":true}}"#))
        XCTAssertEqual(inbox.settings, MessageSettings(readReceipts: false, typing: true, encrypt: nil), "a site from before encrypt")
        let current = try JSONDecoder().decode(Inbox.self, from: json(#"{"conversations":[],"settings":{"read_receipts":true,"typing":true,"encrypt":false}}"#))
        XCTAssertEqual(current.settings?.encrypt, false)
        XCTAssertEqual(MessageSettings().encrypt, true, "on by default")
        XCTAssertEqual(try JSONDecoder().decode(Inbox.self, from: json(#"{"conversations":[],"pairing_waiting":2}"#)).pairingWaiting, 2)
        XCTAssertEqual(current.pairingWaiting, 0, "a site from before pairing_waiting")
        XCTAssertEqual(MessageCrypto.newPinMin, 6)
        XCTAssertNotNil(MessageCrypto.pin("1234"), "a PIN set before still unlocks")
        XCTAssertNil(try JSONDecoder().decode(Inbox.self, from: json(#"{"conversations":[]}"#)).settings, "a site from before says nothing")
        let around = try JSONDecoder().decode(MessageThread.self, from: json(#"{"with":{"username":"x"},"messages":[],"has_more":true,"has_newer":true}"#))
        XCTAssertTrue(around.hasNewer)
        XCTAssertFalse(try JSONDecoder().decode(MessageThread.self, from: json(#"{"with":{"username":"x"}}"#)).hasNewer)
    }

    // MARK: - Search

    func testReadsASearch() throws {
        let found = try JSONDecoder().decode(MessageSearch.self, from: json(#"""
        {"ok":true,"api":1,"terms":["cafe"],"results":[
          {"with":{"id":"ab12cd34-0000-1111-2222-333344445555","username":"SpinQueen"},
           "message":{"id":42,"from_me":false,"text":"the café on 5th","sent":1764147600}},
          {"with":{"username":"Nobody"}}
        ],"has_more":true,"next":42,"too_short":false,"encrypted":["AB12CD34-0000-1111-2222-333344445555","nope"],"csrf":"tok"}
        """#))
        XCTAssertEqual(found.results.map(\.message.id), [42], "a bad row is dropped, alone")
        XCTAssertEqual([found.hasMore, found.tooShort], [true, false])
        XCTAssertEqual(found.next, 42)
        XCTAssertEqual(found.encrypted, ["ab12cd34000011112222333344445555"])
        let url = SiteURLs.appMessages(search: "c++ & café", with: player, before: 42, device: "dd")
        let items = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: items), ["search": "c++ & café", "groups": "1", "with": "ab12cd34000011112222333344445555", "before": "42", "device": "dd"])
        XCTAssertTrue(url.absoluteString.contains("c%2B%2B"), "a plus isn't a space to PHP")
    }

    func testSearchesEncryptedMessagesOnThisDevice() throws {
        OfflineStore.clear()
        MessageStore.forget()
        defer {
            OfflineStore.clear()
            MessageStore.forget()
        }
        MessageStore.noteOwner(MessagesSite.me)
        let other = "ffffeeeeddddccccbbbbaaaa99998888"
        MessageSearchIndex.add(player: player, message: DirectMessage(id: 3, fromMe: true, text: "Meet at the Café tomorrow", sent: Date(timeIntervalSince1970: 30)))
        MessageSearchIndex.add(player: player, message: DirectMessage(id: 5, fromMe: false, text: "cafe is closed", sent: Date(timeIntervalSince1970: 50)))
        MessageSearchIndex.add(player: other, message: DirectMessage(id: 4, fromMe: false, text: "CAFÉ downtown", sent: nil))
        XCTAssertEqual(MessageSearchIndex.search("cafe").hits.map(\.id), [5, 4, 3], "any case or accent, newest first")
        XCTAssertEqual(MessageSearchIndex.search("café TOMORROW").hits.map(\.id), [3], "every word")
        XCTAssertEqual(MessageSearchIndex.search("cafe", player: player.uppercased()).hits.map(\.id), [5, 3])
        XCTAssertEqual(MessageSearchIndex.search("cafe", before: 5, after: 3).hits.map(\.id), [4])
        XCTAssertEqual(MessageSearchIndex.search("cafe").hits.first?.fromMe, false)
        MessageSearchIndex.add(player: player, message: DirectMessage(id: 5, fromMe: false, text: "now open", sent: nil))
        XCTAssertEqual(MessageSearchIndex.search("closed").hits, [], "an edit replaces the words")
        MessageSearchIndex.remove(id: 4)
        XCTAssertEqual(MessageSearchIndex.search("downtown").hits, [], "a delete takes them out")
        MessageSearchIndex.unreadable(player: player, id: 9)
        XCTAssertEqual(MessageSearchIndex.search("anything").unsearchable, 1)
        MessageSearchIndex.person(player: player, MessagePerson(playerID: player, username: "SpinQueen"))
        XCTAssertEqual(MessageSearchIndex.person(player: player)?.username, "SpinQueen")
        MessageSearchIndex.setProgress(player: player, before: 3, done: true)
        XCTAssertTrue(MessageSearchIndex.progress(player: player) == (3, true))
        MessageSearchIndex.setReached(player: player, 3)
        MessageSearchIndex.add(player: player, message: DirectMessage(id: 40, fromMe: false, text: "opened on its own", sent: nil))
        XCTAssertEqual(MessageSearchIndex.reached(player: player), 3, "one opened later leaves a gap below it")
        MessageSearchIndex.walkAgain(player: player)
        XCTAssertTrue(MessageSearchIndex.progress(player: player) == (nil, false))
        XCTAssertEqual(MessageSearchIndex.reached(player: player), 0)
        let file = MessageSearchIndex.file(for: MessagesSite.me)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        OfflineStore.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "gone at sign-out")
    }

    func testADamagedSearchFileIsStartedAgain() throws {
        OfflineStore.clear()
        MessageStore.forget()
        defer {
            OfflineStore.clear()
            MessageStore.forget()
        }
        MessageStore.noteOwner(MessagesSite.me)
        let file = MessageSearchIndex.file(for: MessagesSite.me)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x2A, count: 8192).write(to: file)
        MessageSearchIndex.add(player: player, message: DirectMessage(id: 3, fromMe: true, text: "still found", sent: nil))
        XCTAssertEqual(MessageSearchIndex.search("found").hits.map(\.id), [3])
    }

    func testAConversationWithNoCopyIsFoundOnceItIsKept() {
        OfflineStore.clear()
        MessageStore.forget()
        defer {
            OfflineStore.clear()
            MessageStore.forget()
        }
        MessageStore.noteOwner(MessagesSite.me)
        XCTAssertNil(MessageCache.thread(player))
        XCTAssertNil(MessageCache.thread(player), "a miss is remembered, not read from the disk again")

        let copy = MessageCache.ThreadCopy(with: MessagePerson(playerID: player, username: "SpinQueen"),
                                           messages: [DirectMessage(id: 1, fromMe: true, text: "hi", sent: nil)],
                                           hasMore: false, canMessage: true, reason: nil, e2ee: nil,
                                           sealed: [], untraced: [], since: nil)
        MessageCache.save(copy, for: player, generation: OfflineStore.generation)
        XCTAssertEqual(MessageCache.thread(player)?.messages.map(\.id), [1], "kept, so no longer a miss")

        MessageCache.forget(player)
        XCTAssertNil(MessageCache.thread(player), "forgotten")
    }

    func testAnOldCopyDoesNotSayWhoIsOnline() throws {
        OfflineStore.clear()
        MessageStore.forget()
        defer {
            OfflineStore.clear()
            MessageStore.forget()
        }
        MessageStore.noteOwner(MessagesSite.me)
        var pal = MessagePerson(playerID: player, username: "SpinQueen")
        pal.state = "online"
        pal.label = "Online"
        func title(since: Date) -> MessagePerson? {
            let copy = MessageCache.ThreadCopy(with: pal, messages: [], hasMore: false, canMessage: true, reason: nil, e2ee: nil,
                                               sealed: [], untraced: [], since: since)
            MessageCache.save(copy, for: player, generation: OfflineStore.generation)
            return ConversationModel(playerID: player, name: nil).with
        }
        XCTAssertEqual(title(since: Date()), pal, "left a moment ago")
        let old = title(since: Date(timeIntervalSinceNow: -3600))
        XCTAssertEqual(old?.username, "SpinQueen")
        XCTAssertNil(old?.state)
        XCTAssertNil(old?.label)

        let conversation = try JSONDecoder().decode(Conversation.self, from: json(#"""
        {"with":{"id":"ab12cd34-0000-1111-2222-333344445555","username":"SpinQueen","state":"online","label":"Online"},"last":{"id":42,"preview":"hi"}}
        """#))
        MessageCache.save(.init(conversations: [conversation], hasMore: false, next: nil), generation: OfflineStore.generation)
        let row = try XCTUnwrap(InboxModel().shown.first)
        XCTAssertEqual(row.with.username, "SpinQueen")
        XCTAssertNil(row.with.state)
    }

    func testACopyAskedForBeforeSignOutIsNotKeptForTheNextAccount() {
        OfflineStore.clear()
        MessageStore.forget()
        defer {
            OfflineStore.clear()
            MessageStore.forget()
        }
        MessageStore.noteOwner(MessagesSite.me)
        let before = OfflineStore.generation
        OfflineStore.clear()
        MessageStore.noteOwner(MessagesSite.me)
        let copy = MessageCache.ThreadCopy(with: MessagePerson(playerID: player, username: "SpinQueen"), messages: [],
                                           hasMore: false, canMessage: true, reason: nil, e2ee: nil,
                                           sealed: [], untraced: [], since: nil)
        MessageCache.save(copy, for: player, generation: before)
        XCTAssertNil(MessageCache.thread(player))
    }

    func testMarksEveryMatchInAResult() {
        let marked = MessageSearchModel.marked("Meet  at the Café,\ncafe!", terms: ["cafe"])
        XCTAssertEqual(String(marked.characters), "Meet at the Café, cafe!")
        let highlighted = marked.runs.filter { $0.backgroundColor != nil }.map { String(marked[$0.range].characters) }
        XCTAssertEqual(highlighted, ["Café", "cafe"])
        let long = MessageSearchModel.marked(String(repeating: "x ", count: 40) + "target", terms: ["target"])
        XCTAssertTrue(String(long.characters).hasPrefix("\u{2026}"), "around the first match")
    }

    func testUnsentMessagesAreKeptUntilSentOrDeleted() {
        UnsentMessages.clear()
        defer { UnsentMessages.clear() }
        MessageStore.noteOwner(MessagesSite.me)
        let first = PendingMessage(nonce: "nonce-unsent1", text: "one", at: Date(timeIntervalSince1970: 100), failed: "Not sent.")
        let second = PendingMessage(nonce: "nonce-unsent2", text: "two", at: Date(timeIntervalSince1970: 200), replyTo: 9)
        UnsentMessages.keep(first, for: player)
        UnsentMessages.keep(second, for: player.uppercased())
        XCTAssertEqual(UnsentMessages.load(player).map(\.text), ["one", "two"], "one conversation however its id is written")
        XCTAssertNil(UnsentMessages.load(player).first?.failed, "tried again, not shown as failed")
        XCTAssertEqual(UnsentMessages.load(player).map(\.replyTo), [nil, 9], "and still answers what it answered")
        XCTAssertEqual(UnsentMessages.load("cd34cd34000011112222333344445555"), [])
        UnsentMessages.drop(first, for: player)
        XCTAssertEqual(UnsentMessages.load(player).map(\.nonce), ["nonce-unsent2"])
        UnsentMessages.clear()
        XCTAssertEqual(UnsentMessages.load(player), [])
    }

    func testADamagedFileOfKeptMessagesStartsOver() throws {
        MessageStore.forget()
        defer { MessageStore.forget() }
        let file = OfflineStore.directory.appending(path: "messages-kept.json", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: OfflineStore.directory, withIntermediateDirectories: true)
        MessageKeptFile.reread()
        try Data("{not json".utf8).write(to: file)
        MessageDrafts.save("still here", for: player)
        MessageKeptFile.reread()
        XCTAssertEqual(MessageDrafts.load(player), "still here", "kept on disk, over the damaged one")
    }

    // MARK: - Writing

    func testAMessageIsTidiedAsTheSiteTidiesIt() {
        XCTAssertEqual(MessageText.cleaned("  a\r\nb\rc\t d  \n\n\n\ne  "), "a\nb\nc  d\n\ne")
        XCTAssertEqual(MessageText.cleaned("<b>x</b> & y"), "<b>x</b> & y", "markup is text, kept as typed")
        XCTAssertEqual(MessageText.cleaned(" \n\t "), "")
        XCTAssertEqual(MessageText.cleaned("a\u{2028}b\u{2029}\u{2029}c"), "a\nb\n\nc", "line and paragraph separators are line breaks")
        XCTAssertEqual(MessageText.cleaned("a\r\u{0301}b\t\u{0301}c\u{2028}\u{0301}d"), "a\n\u{0301}b \u{0301}c\n\u{0301}d", "before a mark too")
        XCTAssertEqual(MessageText.cleaned("e\u{0301}\u{0302}\u{0303}\u{0304}\u{0305}\u{0306}x").unicodeScalars.count, 6,
                       "a pile of combining marks is cut to four")
        XCTAssertEqual(MessageText.cleaned("1\u{FE0F}\u{20E3} \u{2764}\u{FE0F}"), "1\u{FE0F}\u{20E3} \u{2764}\u{FE0F}", "emoji keep theirs")
        // The site counts characters as Unicode scalars (mb_strlen).
        XCTAssertEqual(MessageText.length("👍🏽"), 2)
        XCTAssertEqual(MessageText.length("abc"), 3)
    }

    func testTheDevicesIdForAMessage() {
        let nonce = MessageText.nonce()
        XCTAssertEqual(nonce.count, 32)
        XCTAssertTrue(MessageText.isNonce(nonce))
        XCTAssertNotEqual(nonce, MessageText.nonce())
        XCTAssertTrue(MessageText.isNonce("Ab-_09xy"))
        XCTAssertFalse(MessageText.isNonce("short"))
        XCTAssertFalse(MessageText.isNonce(String(repeating: "a", count: 33)))
        XCTAssertFalse(MessageText.isNonce("has space"))
    }

    func testTheConversationsAddress() {
        let newest = SiteURLs.appMessages(with: player)
        XCTAssertEqual(newest.path(), "/v2/app/messages.php")
        XCTAssertEqual(SiteURLs.queryValue("with", in: newest), "ab12cd34000011112222333344445555")
        XCTAssertNil(SiteURLs.queryValue("before", in: newest))
        let older = SiteURLs.appMessages(with: player, before: 40)
        XCTAssertEqual(SiteURLs.queryValue("before", in: older), "40")
        let poll = SiteURLs.appMessages(with: player, after: 41)
        XCTAssertEqual(SiteURLs.queryValue("after", in: poll), "41")
        XCTAssertNil(SiteURLs.queryValue("since", in: poll))
        let changes = SiteURLs.appMessages(with: player, after: 41, since: Date(timeIntervalSince1970: 1764147600))
        XCTAssertEqual(SiteURLs.queryValue("since", in: changes), "1764147600")
        XCTAssertNil(SiteURLs.queryValue("after", in: SiteURLs.appMessages(with: player, after: 0)))
        let around = SiteURLs.appMessages(with: player, around: 77)
        XCTAssertEqual(SiteURLs.queryValue("around", in: around), "77")
        XCTAssertNil(SiteURLs.queryValue("peek", in: around), "a result is opened")
        let walked = SiteURLs.appMessages(with: player, before: 40, peek: true)
        XCTAssertEqual(SiteURLs.queryValue("peek", in: walked), "1", "a search walking it back doesn't open it")
    }

    // MARK: - Links

    func testLinksThatOpenMessages() {
        let url = { (s: String) in URL(string: s)! }
        XCTAssertEqual(NativeRoute.of(url("https://empanadas.io/v2/messages")), .messages(nil))
        XCTAssertEqual(NativeRoute.of(url("https://empanadas.io/v2/messages.php?with=" + player.uppercased())), .messages(player))
        XCTAssertEqual(NativeRoute.of(url("https://empanadas.io/v2/messages?with=nobody")), .messages(nil))
        XCTAssertNil(NativeRoute.of(url("https://example.com/v2/messages")))
        let pairing = url("https://empanadas.io/v2/messages#pair=ABCDE12345")
        XCTAssertEqual(NativeRoute.of(universalLink: pairing), .pairing("ABCDE12345"))
        XCTAssertEqual(NativeRoute.of(pairing), .messages(nil), "not from a link in a message")
        XCTAssertEqual(NativeRoute.of(universalLink: url("https://empanadas.io/v2/messages#pair=nope")), .messages(nil))
        XCTAssertNil(NativeRoute.of(universalLink: url("https://example.com/v2/messages#pair=ABCDE12345")))
        let friend = url(MessageCrypto.verifyLink("ABCDEFGH12345678ABCDEFGH12345678"))
        XCTAssertEqual(NativeRoute.of(universalLink: friend), .verifying)
        XCTAssertEqual(NativeRoute.of(friend), .messages(nil), "not from a link in a message")
        XCTAssertEqual(NativeRoute.of(deepLink: url("empanadas-io://messages")), .messages(nil))
        XCTAssertEqual(NativeRoute.of(deepLink: url("empanadas-io://messages/" + player.uppercased())), .messages(player))
        XCTAssertNil(NativeRoute.of(deepLink: url("empanadas-io://messages/nobody")))
        XCTAssertNil(NativeRoute.of(deepLink: url("empanadas-io://messages/" + player + "/more")))
    }

    // MARK: - Against a site

    func testASendIsSealedAndCarriesItsNonceAndTheToken() async throws {
        MessagesSite.posted = []
        MessageKeychain.inMemory = [:]
        defer { MessageKeychain.inMemory = nil }
        let api = AccountAPI(protocolClasses: [MessagesSite.self])
        let inbox = try await api.conversations()
        XCTAssertEqual(inbox.conversations.count, 0)
        let sent = try await api.sendMessage(to: player, text: "  hey\r\n\r\n\r\nthere  ", nonce: "nonce-abc123")
        XCTAssertEqual(sent.message.text, "hey\n\nthere")
        XCTAssertEqual(MessagesSite.posted.first?["action"], "register_key", "this device's key goes to the site first")
        let form = try XCTUnwrap(MessagesSite.posted.first { $0["action"] == "send" })
        XCTAssertEqual(form["to"], "ab12cd34000011112222333344445555")
        XCTAssertNil(form["text"], "the words never go to the site")
        XCTAssertEqual(form["nonce"], "nonce-abc123")
        XCTAssertEqual(form["csrf"], "inbox-token", "the token the inbox handed out")
        let context = MessageCrypto.Context(sender: MessagesSite.me, recipient: "ab12cd34000011112222333344445555", nonce: "nonce-abc123")
        XCTAssertEqual(try MessageCrypto.open(try XCTUnwrap(form["cipher"]), with: MessagesSite.theirs, context: context), "hey\n\nthere")
        let own = try await api.ownMessageKey()
        XCTAssertEqual(try MessageCrypto.open(try XCTUnwrap(form["cipher"]), with: own, context: context), "hey\n\nthere", "and for this device")
        _ = try await api.conversations()
        XCTAssertTrue(MessagesSite.gets.last?.contains("device=" + own.device) ?? false, "a GET names this device's key once the site has it")

        do {
            _ = try await api.sendMessage(to: player, text: " \n ", nonce: "nonce-abc124")
            XCTFail("an empty message was sent")
        } catch let refusal as MessageRefusal {
            XCTAssertEqual(refusal.reason, "empty")
        }
        XCTAssertEqual(MessagesSite.posted.filter { $0["action"] == "send" }.count, 1, "nothing was sent for it")

        do {
            _ = try await api.sendMessage(to: player, text: "refuse me", nonce: "nonce-abc125")
            XCTFail("a refused message was taken as sent")
        } catch let refusal as MessageRefusal {
            XCTAssertEqual(refusal.reason, "not_friends")
        }
    }
}

@MainActor
final class MessageCopyTests: XCTestCase {
    func testAFriendsCopyHoldsOnlyTheirConversation() async throws {
        let friend = "ab12cd34000011112222333344445555"
        let asking = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        MessagesSite.posted = []
        MessagesSite.asking = asking
        MessageKeychain.inMemory = [:]
        defer {
            MessageKeychain.inMemory = nil
            (MessagesSite.asking, MessagesSite.copies) = (nil, [])
        }
        let api = AccountAPI(protocolClasses: [MessagesSite.self])
        let own = try await api.ownMessageKey()
        _ = try await api.thread(with: friend)
        let devices = [own, MessagesSite.theirs].map { MessageKeys.Device(device: $0.device, key: $0.publicKey) }
        func copy(_ id: Int, from sender: String, to recipient: String) throws -> [String: Any] {
            let context = MessageCrypto.Context(sender: sender, recipient: recipient, nonce: "copy-\(id)")
            return ["id": id, "cipher": try MessageCrypto.seal("copy \(id)", for: devices, from: own, context: context),
                    "from_me": sender == MessagesSite.me, "nonce": context.nonce, "sent": 1_798_800_000]
        }
        MessagesSite.copies = [try copy(5, from: MessagesSite.me, to: friend), try copy(4, from: friend, to: MessagesSite.me),
                               try copy(3, from: "ffffffff000011112222333344445555", to: MessagesSite.me)]
        do {
            try await api.restoreStart(friend, device: asking.device, code: "0000-0000-0000-0000")
            XCTFail("sent without the code")
        } catch let refusal as MessageRefusal {
            XCTAssertEqual(refusal.reason, "wrong_code")
        }
        try await api.restoreStart(friend, device: asking.device, code: MessageCrypto.deviceCode(asking.device))
        let step = try await api.historyStep()
        XCTAssertTrue(step.done)
        XCTAssertEqual(step.unopenable, 1)
        let sent = try XCTUnwrap(MessagesSite.posted.first { $0["action"] == "restore_grant" })
        XCTAssertEqual(sent["for"], asking.device)
        let items = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(sent["items"]).utf8)) as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["id"] as? Int }, [5, 4], "not another conversation's, whatever the site lists")
        XCTAssertTrue(MessagesSite.posted.contains { $0["action"] == "restore_done" })
    }
}

@MainActor
final class MessageHistoryTests: XCTestCase {
    override func setUp() async throws {
        MessageKeychain.inMemory = [:]
        SilentSite.fails = false
        UserDefaults.standard.set(true, forKey: Preferences.signedInKey)
    }

    override func tearDown() async throws {
        MessageKeychain.inMemory = nil
        UserDefaults.standard.removeObject(forKey: Preferences.signedInKey)
    }

    func testCancelStopsARestoreWhileThePinIsChecked() async throws {
        let app = AppModel(account: AccountAPI(protocolClasses: [SilentSite.self]))
        let history = MessageHistoryModel()
        history.step = .enterPin
        history.pin = "123456"
        history.perform { await history.restore(app: app) }
        for _ in 0..<100 where history.step == .enterPin { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(history.step, .working("Checking your PIN…"))
        history.cancel(app: app)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(history.step, .menu)
        XCTAssertNil(history.error)
        XCTAssertFalse(app.account.historyBusy)
    }

    func testAFailedFirstLoadOffersTryAgainRatherThanAnotherDevice() async {
        SilentSite.fails = true
        let app = AppModel(account: AccountAPI(protocolClasses: [SilentSite.self]))
        let history = MessageHistoryModel()
        await history.open(.restore, app: app)
        XCTAssertTrue(history.loadFailed)
        XCTAssertEqual(history.step, .menu)
        XCTAssertNil(history.error)
    }

    func testTheBackupOfferIsForThatApprovalOnly() {
        let history = MessageHistoryModel()
        history.offerBackup = true
        history.reset()
        XCTAssertFalse(history.offerBackup)
    }
}

/// Never answers, or can't be reached.
private final class SilentSite: URLProtocol {
    nonisolated(unsafe) static var fails = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if Self.fails { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    }

    override func stopLoading() {}
}

@MainActor
final class ConversationTests: XCTestCase {
    private let player = "ab12cd34-0000-1111-2222-333344445555"

    private func start() async -> (AppModel, ConversationModel) {
        MessageKeychain.inMemory = [:]
        OfflineStore.clear()
        MessageStore.forget()
        CrossingSite.reset()
        UserDefaults.standard.set(true, forKey: Preferences.signedInKey)
        let app = AppModel(account: AccountAPI(protocolClasses: [CrossingSite.self]))
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        return (app, conversation)
    }

    override func tearDown() async throws {
        MessageKeychain.inMemory = nil
        UserDefaults.standard.removeObject(forKey: Preferences.signedInKey)
        OfflineStore.clear()
        MessageStore.forget()
    }

    private func sent(_ conversation: ConversationModel) async throws {
        for _ in 0..<100 where !conversation.pending.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(conversation.pending.isEmpty)
    }

    func testAMessageThatCrossedOneBeingSentStillShows() async throws {
        let (app, conversation) = await start()
        XCTAssertEqual(conversation.messages.map(\.id), [1])
        conversation.draft = "mine"
        conversation.send(app: app)
        try await sent(conversation)
        XCTAssertEqual(conversation.messages.map(\.id), [1, 3], "theirs, 2, reached the site just before it")
        await conversation.poll(app: app)
        XCTAssertEqual(conversation.messages.map(\.id), [1, 2, 3])
        await conversation.poll(app: app)
        XCTAssertEqual(CrossingSite.asked.suffix(2), ["1", "3"])
    }

    func testAFailedReplySentAgainUnchangedKeepsItsNonce() async throws {
        let (app, conversation) = await start()
        conversation.restoreDraft("on my way", nonce: "nonce-reply12")
        conversation.send(app: app)
        try await sent(conversation)
        XCTAssertEqual(CrossingSite.nonces, ["nonce-reply12"])
        conversation.restoreDraft("on my way", nonce: "nonce-reply34")
        conversation.draft = "on my way now"
        conversation.send(app: app)
        try await sent(conversation)
        XCTAssertEqual(CrossingSite.nonces.count, 2)
        XCTAssertNotEqual(CrossingSite.nonces.last, "nonce-reply34", "other words are another message")
    }
}

/// A conversation with one message, where another of theirs always lands just before the viewer's.
private final class CrossingSite: URLProtocol {
    nonisolated(unsafe) static var last = 1
    nonisolated(unsafe) static var mine: Set<Int> = []
    nonisolated(unsafe) static var asked: [String] = []
    nonisolated(unsafe) static var nonces: [String] = []

    static func reset() {
        last = 1
        mine = []
        asked = []
        nonces = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let form = request.httpMethod == "POST" ? MessagesSite.form(request) : [:]
        let body: String
        if url.path().hasSuffix("/account.php") {
            body = #"{"ok":true,"api":1,"account":{"id":4343,"username":"me"},"settings":{"publicaccount":1,"starsign":1,"allownf":1,"analytics":1,"theme":0,"promoemails":0,"otheremails":0,"recapemails":0,"newsignins":1},"csrf":"t"}"#
        } else if form["action"] == "send" {
            Self.last += 2
            Self.mine.insert(Self.last)
            Self.nonces.append(form["nonce"] ?? "")
            body = #"{"ok":true,"api":1,"message":{"id":\#(Self.last),"from_me":true,"text":"locked","cipher":"{}","sent":1764147600,"read":false},"duplicate":false}"#
        } else if request.httpMethod == "POST" {
            body = #"{"ok":true,"api":1}"#
        } else if SiteURLs.queryValue("with", in: url) != nil {
            let after = SiteURLs.queryValue("after", in: url)
            Self.asked.append(after ?? "")
            let from = Int(after ?? "") ?? 0
            let messages = (1...Self.last).filter { $0 > from }.map {
                #"{"id":\#($0),"from_me":\#(Self.mine.contains($0)),"text":"message \#($0)","sent":1764147600,"read":true}"#
            }
            body = #"{"ok":true,"api":1,"with":{"id":"ab12cd34000011112222333344445555","username":"Jeff","relation":"friends"},"can_message":true,"messages":[\#(messages.joined(separator: ","))],"keys":{"mine":[],"theirs":[{"device":"\#(MessagesSite.theirs.device)","key":"\#(MessagesSite.theirs.publicKey)"}]},"e2ee":{"on":true,"by":"them"},"plain_left":0,"now":1764147600,"me":"\#(MessagesSite.me)","csrf":"t"}"#
        } else {
            body = #"{"ok":true,"api":1,"conversations":[],"unread":0,"blocked":[],"max_length":1000,"me":"\#(MessagesSite.me)","csrf":"t"}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Takes a message unless it says "refuse me" (sealed for that device), and records what each POST carried.
private final class MessagesSite: URLProtocol {
    nonisolated(unsafe) static var posted: [[String: String]] = []
    nonisolated(unsafe) static var gets: [String] = []
    static let theirs = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
    static let me = "0123456789abcdef0123456789abcdef"
    /// The other player's new device, asking for this one's copy, and what the site lists for it.
    nonisolated(unsafe) static var asking: MessageCrypto.DeviceKey?
    nonisolated(unsafe) static var copies: [[String: Any]] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        var status = 200
        let body: String
        if url.path().hasSuffix("/account.php") {
            body = #"{"ok":true,"api":1,"account":{"id":4242,"username":"me"},"settings":{"publicaccount":1,"starsign":1,"allownf":1,"analytics":1,"theme":0,"promoemails":0,"otheremails":0,"recapemails":0,"newsignins":1},"csrf":"inbox-token"}"#
        } else if request.httpMethod == "POST" {
            let form = Self.form(request)
            Self.posted.append(form)
            let context = MessageCrypto.Context(sender: Self.me, recipient: form["to"] ?? "", nonce: form["nonce"])
            let opened = (form["cipher"]).flatMap { try? MessageCrypto.open($0, with: Self.theirs, context: context) }
            if form["action"] == "register_key" {
                body = #"{"ok":true,"api":1,"device":"x"}"#
            } else if opened == "refuse me" {
                status = 403
                body = #"{"ok":false,"api":1,"reason":"not_friends"}"#
            } else {
                let message: [String: Any] = ["id": 9, "from_me": true, "cipher": form["cipher"] ?? "{}", "nonce": form["nonce"] ?? "", "sent": 1_764_147_600]
                body = (try? JSONSerialization.data(withJSONObject: ["ok": true, "api": 1, "message": message])).map { String(decoding: $0, as: UTF8.self) } ?? ""
            }
        } else if SiteURLs.queryValue("restore_grants", in: url) != nil {
            let answer: [String: Any] = ["ok": true, "api": 1, "items": Self.copies, "next": 3, "done": true, "read": Self.copies.count, "unopenable": 0,
                                         "total": Self.copies.count, "me": Self.me, "csrf": "inbox-token"]
            body = (try? JSONSerialization.data(withJSONObject: answer)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        } else if SiteURLs.queryValue("with", in: url) != nil {
            Self.gets.append(url.absoluteString)
            let ask = Self.asking.map { #""restore":{"mine":null,"theirs":{"device":""# + $0.device + #"","key":""# + $0.publicKey + #"","label":"New phone"}},"# } ?? ""
            body = #"{"ok":true,"api":1,"with":{"id":"ab12","username":"Jeff"},"messages":[],"keys":{"mine":[],"theirs":[{"device":""# + Self.theirs.device + #"","key":""# + Self.theirs.publicKey + #""}]},"e2ee":{"on":true,"by":"them"},"now":1764147600,"# + ask + #""me":""# + Self.me + #"","csrf":"inbox-token"}"#
        } else {
            Self.gets.append(url.absoluteString)
            body = #"{"ok":true,"api":1,"conversations":[],"unread":0,"blocked":[],"max_length":1000,"me":""# + Self.me + #"","csrf":"inbox-token"}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// URLSession hands a protocol the body as a stream, not as httpBody.
    fileprivate static func form(_ request: URLRequest) -> [String: String] {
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
