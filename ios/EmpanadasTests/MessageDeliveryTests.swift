import CryptoKit
import XCTest
@testable import Empanadas

/// Jumping around a long conversation, messages that wait for a connection, and the inbox's pages.
@MainActor
final class MessageDeliveryTests: XCTestCase {
    private let player = "ab12cd34-0000-1111-2222-333344445555"

    override func setUp() async throws {
        MessageKeychain.inMemory = [:]
        OfflineStore.clear()
        MessageStore.forget()
        LongSite.reset()
        UserDefaults.standard.removeObject(forKey: MessageDeviceBook.encryptedKey)
        UserDefaults.standard.set(true, forKey: Preferences.signedInKey)
    }

    override func tearDown() async throws {
        UnsentMessages.pauses = [5, 15, 45]
        MessageKeychain.inMemory = nil
        UserDefaults.standard.removeObject(forKey: Preferences.signedInKey)
        OfflineStore.clear()
        MessageStore.forget()
    }

    private func makeApp() -> AppModel {
        AppModel(account: AccountAPI(protocolClasses: [LongSite.self]))
    }

    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<750 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done())
    }

    private func keptIDs() -> [Int] { MessageCache.thread(player)?.messages.map(\.id) ?? [] }

    // MARK: - Jumping back

    func testAnOldPageIsNotKeptAsTheNewest() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        try await wait { self.keptIDs() == Array(151...200) }
        let found = await conversation.reveal(20, app: app)
        XCTAssertEqual(found, .shown)
        XCTAssertTrue(conversation.hasNewer)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(keptIDs(), Array(151...200))
    }

    func testAJumpWhileTheNewestPageLoadsStays() async throws {
        let app = makeApp()
        let first = ConversationModel(playerID: player, name: "Jeff")
        await first.load(app: app)
        try await wait { self.keptIDs().last == 200 }

        let conversation = ConversationModel(playerID: player, name: "Jeff")
        LongSite.held = "newest"
        let loading = Task { await conversation.load(app: app) }
        try await wait { LongSite.isHolding }
        let found = await conversation.reveal(20, app: app)
        XCTAssertEqual(found, .shown)
        XCTAssertEqual(conversation.messages.map(\.id), Array(1...45))
        LongSite.release()
        await loading.value
        XCTAssertEqual(conversation.messages.map(\.id), Array(1...45), "the newest page would leave a gap")
        await conversation.poll(app: app)
        XCTAssertEqual(conversation.messages.map(\.id), Array(1...95))
        XCTAssertTrue(conversation.takeQuietAppend())
    }

    func testAKeptMessageIsShownWithoutAskingTheSite() async throws {
        let app = makeApp()
        let first = ConversationModel(playerID: player, name: "Jeff")
        await first.load(app: app)
        await first.loadOlder(app: app)
        try await wait { self.keptIDs() == Array(101...200) }

        LongSite.status = 500
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        XCTAssertEqual(conversation.messages.first?.id, 151)
        let kept = await conversation.reveal(130, app: app)
        XCTAssertEqual(kept, .shown)
        XCTAssertEqual(conversation.messages.map(\.id), Array(105...200))
        let missing = await conversation.reveal(20, app: app)
        XCTAssertEqual(missing, .unreachable)
        LongSite.status = 200
        let gone = await conversation.reveal(900, app: app)
        XCTAssertEqual(gone, .gone)
    }

    func testAKeptMessageFarBehindTheNewestStaysOnScreen() async throws {
        let app = makeApp()
        let first = ConversationModel(playerID: player, name: "Jeff")
        await first.load(app: app)
        try await wait { self.keptIDs().last == 200 }

        LongSite.count = 400
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        let found = await conversation.reveal(160, app: app)
        XCTAssertEqual(found, .shown)
        await conversation.load(app: app)
        XCTAssertEqual(conversation.messages.map(\.id), Array(151...200))
        XCTAssertTrue(conversation.hasNewer)
        await conversation.poll(app: app)
        XCTAssertEqual(conversation.messages.map(\.id), Array(151...249), "from the last of theirs, 199")
        await conversation.showLatest(app: app)
        XCTAssertEqual(conversation.messages.map(\.id), Array(351...400))
        XCTAssertFalse(conversation.hasNewer)
    }

    func testAJumpAndBackKeepsWhatWasKept() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        await conversation.loadOlder(app: app)
        try await wait { self.keptIDs() == Array(101...200) }
        _ = await conversation.reveal(20, app: app)
        LongSite.count = 210
        await conversation.showLatest(app: app)
        XCTAssertEqual(conversation.messages.map(\.id), Array(161...210))
        try await wait { self.keptIDs() == Array(101...210) }
        LongSite.status = 500
        await conversation.loadOlder(app: app)
        XCTAssertEqual(conversation.messages.map(\.id), Array(111...210), "from this device")
    }

    func testEarlierMessagesLoadThoughAnotherPageWasOnItsWay() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        LongSite.held = "before"
        let first = Task { await conversation.loadOlder(app: app) }
        try await wait { LongSite.isHolding }
        _ = await conversation.reveal(100, app: app)
        XCTAssertEqual(conversation.messages.first?.id, 76)
        let second = Task { await conversation.loadOlder(app: app) }
        try await Task.sleep(for: .milliseconds(100))
        LongSite.release()
        await first.value
        await second.value
        XCTAssertEqual(conversation.messages.first?.id, 26)
    }

    func testWhatCameJustBeforeLeavingIsKept() async throws {
        let app = makeApp()
        var conversation: ConversationModel? = ConversationModel(playerID: player, name: "Jeff")
        await conversation?.load(app: app)
        conversation = nil
        try await wait { self.keptIDs() == Array(151...200) }
    }

    func testAKeptConversationWithNoMessagesSaysItIsOffline() async throws {
        let app = makeApp()
        LongSite.count = 0
        let first = ConversationModel(playerID: player, name: "Jeff")
        await first.load(app: app)
        try await wait { MessageCache.thread(self.player) != nil }

        LongSite.isOffline = true
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        XCTAssertTrue(conversation.loaded)
        await conversation.load(app: app)
        XCTAssertTrue(conversation.offline)
        XCTAssertNil(conversation.error)
    }

    func testADraftJustTypedIsKeptWhenAnEditStarts() throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        conversation.draft = "half a thought"
        conversation.draftChanged(app: app)
        let mine = try JSONDecoder().decode(DirectMessage.self, from: Data(#"{"id":2,"from_me":true,"text":"old","sent":1764147600,"editable_until":4102444800}"#.utf8))
        conversation.startEditing(mine)
        XCTAssertNotNil(conversation.editing)
        XCTAssertEqual(MessageDrafts.load(player), "half a thought")
        conversation.stopEditing()
        XCTAssertEqual(conversation.draft, "half a thought")
    }

    // MARK: - Sending

    func testMessagesSentJustBeforeLeavingAllGo() async throws {
        let app = makeApp()
        var conversation: ConversationModel? = ConversationModel(playerID: player, name: "Jeff")
        await conversation?.load(app: app)
        LongSite.held = "send"
        for text in ["one", "two", "three"] {
            conversation?.draft = text
            conversation?.send(app: app)
        }
        conversation?.disappeared(app: app)
        conversation = nil
        try await wait { LongSite.isHolding }
        // Slower than the last save, which holds on to the conversation too.
        try await Task.sleep(for: .milliseconds(600))
        LongSite.release()
        try await wait { LongSite.sent.count == 3 }
        XCTAssertEqual(LongSite.sent.map(\.text), ["one", "two", "three"])
        try await wait { UnsentMessages.load(self.player).isEmpty }
    }

    func testNothingWaitingGoesAsTheNextAccount() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        LongSite.held = "send"
        for text in ["one", "two"] {
            conversation.draft = text
            conversation.send(app: app)
        }
        try await wait { LongSite.isHolding }
        OfflineStore.clear()
        MessageStore.forget()
        LongSite.release()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(LongSite.sent.map(\.text), ["one"])
        XCTAssertTrue(UnsentMessages.load(player).isEmpty)
    }

    func testAWaitingMessageGoesWithoutItsConversationOpen() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        LongSite.isOffline = true
        conversation.draft = "from the tunnel"
        conversation.send(app: app)
        try await wait { conversation.pending.first?.waiting != nil }
        let nonce = try XCTUnwrap(conversation.pending.first?.nonce)
        LongSite.isOffline = false

        app.openConversation = player
        await UnsentMessages.sendWaiting(app: app)
        XCTAssertTrue(LongSite.sent.isEmpty, "the open conversation sends its own")
        app.openConversation = nil
        await UnsentMessages.sendWaiting(app: app)
        XCTAssertEqual(LongSite.sent.map(\.nonce), [nonce])
        XCTAssertTrue(UnsentMessages.load(player).isEmpty)
    }

    func testAWaitingMessageGoesWhenTheAppIsOpenedAgain() async throws {
        let app = makeApp()
        UnsentMessages.keep(PendingMessage(nonce: "nonce-new1234", text: "still here", at: Date()), for: player)
        app.becameActive()
        try await wait { UnsentMessages.load(self.player).isEmpty }
        XCTAssertEqual(LongSite.sent.map(\.text), ["still here"])
    }

    func testAnOldOrRefusedMessageWaitsToBeSentByHand() async {
        let app = makeApp()
        UnsentMessages.keep(PendingMessage(nonce: "nonce-old1234", text: "old", at: Date().addingTimeInterval(-700)), for: player)
        UnsentMessages.keep(PendingMessage(nonce: "nonce-refused", text: "no", at: Date(), refused: "blocked"), for: player)
        XCTAssertEqual(UnsentMessages.notSent(), [MessageDrafts.conversation(player)])
        UnsentMessages.keep(PendingMessage(nonce: "nonce-new1234", text: "new", at: Date()), for: player)
        await UnsentMessages.sendWaiting(app: app)
        XCTAssertEqual(LongSite.sent.map(\.text), ["new"])
        XCTAssertEqual(UnsentMessages.load(player).map(\.text), ["old", "no"])
    }

    func testOneRefusedLongAgoGoesByItselfOnceTriedAgain() async throws {
        let app = makeApp()
        UnsentMessages.keep(PendingMessage(nonce: "nonce-refused", text: "please", at: Date().addingTimeInterval(-700), refused: "blocked"), for: player)
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        XCTAssertNotNil(conversation.pending.first?.failed)
        LongSite.isOffline = true
        conversation.retry(try XCTUnwrap(conversation.pending.first), app: app)
        try await wait { conversation.pending.first?.waiting != nil }
        LongSite.isOffline = false
        await UnsentMessages.sendWaiting(app: app)
        XCTAssertEqual(LongSite.sent.map(\.text), ["please"])
        XCTAssertTrue(UnsentMessages.load(player).isEmpty)
    }

    func testAMessageTriedAgainKeepsItsPlace() async {
        let app = makeApp()
        let written = ["one", "two", "three"].map { PendingMessage(nonce: "nonce-again-" + $0, text: $0, at: Date()) }
        for message in written + [written[0]] { UnsentMessages.keep(message, for: player) }
        await UnsentMessages.sendWaiting(app: app)
        XCTAssertEqual(LongSite.sent.map(\.text), ["one", "two", "three"])
    }

    func testAWaitingMessageShowsWhenItsConversationIsOpenedOffline() async throws {
        let app = makeApp()
        let first = ConversationModel(playerID: player, name: "Jeff")
        await first.load(app: app)
        try await wait { self.keptIDs().last == 200 }
        LongSite.isOffline = true
        first.draft = "from the tunnel"
        first.send(app: app)
        try await wait { first.pending.first?.waiting != nil }

        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        try await wait { conversation.pending.first?.waiting != nil }
        await conversation.load(app: app)
        XCTAssertEqual(conversation.pending.map(\.text), ["from the tunnel"])
        LongSite.isOffline = false
        await conversation.load(app: app)
        try await wait { conversation.pending.isEmpty }
        XCTAssertEqual(LongSite.sent.map(\.text), ["from the tunnel"])
        XCTAssertEqual(conversation.messages.last?.text, "from the tunnel")
    }

    private func send(_ texts: [String], in conversation: ConversationModel, _ app: AppModel) {
        for text in texts {
            conversation.draft = text
            conversation.send(app: app)
        }
    }

    func testLaterMessagesWaitForTheFirst() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        LongSite.drops = 1
        send(["one", "two", "three"], in: conversation, app)
        try await wait { conversation.pending.filter { $0.waiting != nil }.count == 3 }
        XCTAssertTrue(LongSite.sent.isEmpty, "the others weren't tried without it")
        await conversation.poll(app: app)
        try await wait { conversation.pending.isEmpty }
        XCTAssertEqual(LongSite.sent.map(\.text), ["one", "two", "three"])
        XCTAssertEqual(conversation.messages.suffix(3).map(\.text), ["one", "two", "three"])
    }

    func testTooManyAtOnceGoByThemselvesInOrder() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        conversation.appeared(app: app)
        LongSite.refusals = [(429, #"{"ok":false,"api":1,"reason":"rate_limited","retry_after":1}"#)]
        send(["one", "two"], in: conversation, app)
        try await wait { conversation.pending.first?.waiting != nil }
        XCTAssertNil(conversation.pending.first?.failed)
        await conversation.poll(app: app)
        XCTAssertTrue(LongSite.sent.isEmpty, "not before the site said")
        try await wait { conversation.pending.isEmpty }
        XCTAssertEqual(LongSite.sent.map(\.text), ["one", "two"])
    }

    func testTooManyForTheHourWaitsForThePlayer() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        LongSite.refusals = [(429, #"{"ok":false,"api":1,"reason":"rate_limited","retry_after":2400}"#)]
        send(["one", "two"], in: conversation, app)
        try await wait { conversation.pending.map(\.text) == ["one"] && conversation.pending.first?.failed != nil }
        XCTAssertEqual(LongSite.sent.map(\.text), ["two"])
        conversation.retry(try XCTUnwrap(conversation.pending.first), app: app)
        try await wait { conversation.pending.isEmpty }
    }

    func testTheSitesTroubleIsWaitedOutThenLeftToThePlayer() async throws {
        UnsentMessages.pauses = [0.05, 0.05]
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        conversation.appeared(app: app)
        let trouble = (status: 500, body: "<html>Internal Server Error</html>")
        LongSite.refusals = [trouble, trouble]
        send(["one", "two"], in: conversation, app)
        try await wait { conversation.pending.isEmpty }
        XCTAssertEqual(LongSite.sent.map(\.text), ["one", "two"])

        LongSite.refusals = [trouble, trouble, trouble]
        send(["three", "four"], in: conversation, app)
        try await wait { conversation.pending.map(\.text) == ["three"] && conversation.pending.first?.failed != nil }
        XCTAssertEqual(LongSite.sent.map(\.text), ["one", "two", "four"])
    }

    func testOneRefusedForGoodHoldsNothing() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        LongSite.refusals = [(422, #"{"ok":false,"api":1,"reason":"too_long","max_length":3}"#)]
        send(["long", "ok"], in: conversation, app)
        try await wait { conversation.pending.count == 1 }
        XCTAssertEqual(conversation.pending.first?.refused, "too_long")
        XCTAssertEqual(LongSite.sent.map(\.text), ["ok"])
    }

    func testUnsentOnesGoAheadOfWhatIsWrittenMeanwhile() async throws {
        let app = makeApp()
        let first = ConversationModel(playerID: player, name: "Jeff")
        await first.load(app: app)
        try await wait { self.keptIDs().last == 200 }
        UnsentMessages.keep(PendingMessage(nonce: "nonce-before12", text: "before", at: Date()), for: player)

        let conversation = ConversationModel(playerID: player, name: "Jeff")
        LongSite.held = "newest"
        let loading = Task { await conversation.load(app: app) }
        try await wait { LongSite.isHolding }
        send(["after"], in: conversation, app)
        try await wait { LongSite.sent.count == 2 }
        LongSite.release()
        await loading.value
        try await wait { conversation.pending.isEmpty }
        XCTAssertEqual(LongSite.sent.map(\.text), ["before", "after"])
    }

    func testAClosedConversationWaitsOutTooManyAtOnce() async throws {
        let app = makeApp()
        for text in ["one", "two"] { UnsentMessages.keep(PendingMessage(nonce: "nonce-closed-" + text, text: text, at: Date()), for: player) }
        LongSite.refusals = [(429, #"{"ok":false,"api":1,"reason":"rate_limited","retry_after":1}"#)]
        await UnsentMessages.sendWaiting(app: app)
        XCTAssertEqual(LongSite.sent.map(\.text), ["one", "two"])
        XCTAssertTrue(UnsentMessages.load(player).isEmpty)
    }

    func testWhatWaitsForAFriendGoesAheadOfAReplyFromANotification() async throws {
        let app = makeApp()
        func keep(_ text: String) {
            UnsentMessages.keep(PendingMessage(nonce: "nonce-first-" + text, text: text, at: Date()), for: player)
        }
        for text in ["one", "two"] { keep(text) }
        LongSite.refusals = [(422, #"{"ok":false,"api":1,"reason":"too_long","max_length":3}"#)]
        try await UnsentMessages.sendFirst(to: player, app: app)
        XCTAssertEqual(LongSite.sent.map(\.text), ["two"], "one refused for good holds nothing")
        XCTAssertEqual(UnsentMessages.load(player).map(\.refused), ["too_long"])

        for text in ["three", "four"] { keep(text) }
        LongSite.drops = 1
        do {
            try await UnsentMessages.sendFirst(to: player, app: app)
            XCTFail("the reply waits too")
        } catch {
            XCTAssertEqual(error as? AccountError, .network)
        }
        XCTAssertEqual(UnsentMessages.load(player).map(\.text), ["one", "three", "four"])
        try await UnsentMessages.sendFirst(to: player, app: app)
        XCTAssertEqual(LongSite.sent.map(\.text), ["two", "three", "four"])
    }

    func testOneTheSiteHadAlreadyLeavesNoGap() async throws {
        let app = makeApp()
        LongSite.already = 20
        UnsentMessages.keep(PendingMessage(nonce: "nonce-lost1234", text: "message 20", at: Date()), for: player)
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        try await wait { UnsentMessages.load(self.player).isEmpty && conversation.pending.isEmpty }
        XCTAssertEqual(LongSite.sent.count, 1)
        XCTAssertEqual(conversation.messages.map(\.id), Array(151...200))
        await conversation.loadOlder(app: app)
        XCTAssertEqual(conversation.messages.map(\.id), Array(101...200))
    }

    func testAReplyThatDidNotSendKeepsWhatWasTyped() {
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        conversation.restoreReply("on my way", nonce: "nonce-reply12")
        XCTAssertEqual(conversation.draft, "on my way")
        conversation.restoreReply("on my way", nonce: "nonce-reply12")
        XCTAssertEqual(conversation.draft, "on my way", "the same one twice")
        conversation.draft = "wait for me"
        conversation.restoreReply("on my way", nonce: "nonce-reply12")
        XCTAssertEqual(conversation.draft, "wait for me\non my way")
    }

    // MARK: - Reactions

    func testOfTwoQuickReactionsTheLastShows() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        let newest = try XCTUnwrap(conversation.messages.last)
        let mine = { conversation.messages.last?.reactions.mine }
        LongSite.held = "react"
        let first = Task { await conversation.react(newest, emoji: "\u{1F44D}", app: app) }
        try await wait { LongSite.isHolding }
        LongSite.held = nil
        await conversation.react(newest, emoji: "\u{1F525}", app: app)
        XCTAssertEqual(mine(), "\u{1F525}")
        LongSite.release()
        await first.value
        XCTAssertEqual(mine(), "\u{1F525}", "the first one's late answer doesn't show")
        LongSite.status = 500
        await conversation.react(newest, emoji: "", app: app)
        XCTAssertEqual(mine(), "\u{1F525}", "put back when it couldn't be saved")
        XCTAssertNotNil(conversation.actionError)
    }

    // MARK: - Read, sealed and deleted

    func testWhatCouldNotBeMarkedReadIsMarkedByTheNextPoll() async throws {
        let app = makeApp()
        LongSite.unreadFrom = 199
        LongSite.dropsNextRead = true
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        conversation.appeared(app: app)
        await conversation.load(app: app)
        XCTAssertEqual(conversation.messages.first { $0.id == 199 }?.read, false)
        await conversation.poll(app: app)
        XCTAssertEqual(LongSite.readUpTo, [199])
        XCTAssertEqual(conversation.messages.first { $0.id == 199 }?.read, true)
        await conversation.poll(app: app)
        XCTAssertEqual(LongSite.readUpTo, [199], "nothing more to say")
    }

    func testOneSentWhileTheNewestPageLoadsStaysOnScreen() async throws {
        let app = makeApp()
        let first = ConversationModel(playerID: player, name: "Jeff")
        await first.load(app: app)
        try await wait { self.keptIDs().last == 200 }

        // Far enough on that the kept copy doesn't meet the page.
        LongSite.count = 400
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        LongSite.held = "newest"
        let loading = Task { await conversation.load(app: app) }
        try await wait { LongSite.isHolding }
        send(["quick"], in: conversation, app)
        try await wait { conversation.pending.isEmpty }
        LongSite.release()
        await loading.value
        XCTAssertEqual(conversation.messages.last?.text, "quick")
        XCTAssertEqual(conversation.messages.map(\.id), Array(351...401))
    }

    func testWhatThisDeviceCannotSealIsNotGoneThroughWithEachPoll() async throws {
        let app = makeApp()
        LongSite.plainLeft = 3
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        try await wait { LongSite.plainAsks > 0 }
        for _ in 0..<3 {
            await conversation.poll(app: app)
            try await Task.sleep(for: .milliseconds(60))
        }
        XCTAssertEqual(LongSite.plainAsks, 1)
    }

    func testAnEncryptedMessageOpensThoughTheKeyCouldNotBeHandedOver() async throws {
        let own = try XCTUnwrap(MessageKeychain.key(for: 4343))
        MessageKeychain.sessionAccount = 4343
        defer { MessageKeychain.sessionAccount = nil }
        let theirs = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let nonce = "nonce-sealed12"
        let context = MessageCrypto.Context(sender: player, recipient: "0123456789abcdef0123456789abcdef", nonce: nonce)
        let cipher = try MessageCrypto.seal("still readable", for: [.init(device: own.device, key: own.publicKey)], from: theirs, context: context)
        LongSite.sealed = [199: (cipher, nonce)]
        LongSite.refusesKeys = true
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: makeApp())
        let message = try XCTUnwrap(conversation.messages.first { $0.id == 199 })
        XCTAssertFalse(message.sealed)
        XCTAssertEqual(message.text, "still readable")
    }

    func testOneJustSentOpensThoughTheKeyCouldNotBeHandedOver() async throws {
        let own = try XCTUnwrap(MessageKeychain.key(for: 4343))
        MessageKeychain.sessionAccount = 4343
        defer { MessageKeychain.sessionAccount = nil }
        let nonce = "nonce-sealed34"
        let context = MessageCrypto.Context(sender: "0123456789abcdef0123456789abcdef", recipient: player, nonce: nonce)
        LongSite.sealed = [201: (try MessageCrypto.seal("just sent", for: [.init(device: own.device, key: own.publicKey)], from: own, context: context), nonce)]
        LongSite.refusesKeys = true
        let sent = try await makeApp().account.sendMessage(to: player, text: "just sent", nonce: nonce)
        XCTAssertFalse(sent.message.sealed)
        XCTAssertEqual(sent.message.text, "just sent")
    }

    func testAnAnswerToADeletedMessageIsCalledOff() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        let mine = try XCTUnwrap(conversation.messages.last)
        conversation.startReplying(mine)
        // startReplying needs a friend, which the site says he is.
        XCTAssertEqual(conversation.replying?.id, 200)
        await conversation.delete(mine, app: app)
        XCTAssertEqual(conversation.messages.last?.deleted, true)
        XCTAssertNil(conversation.replying)
    }

    func testAMessageDeletedElsewhereIsNotFoundHere() async throws {
        MessageStore.noteOwner("0123456789abcdef0123456789abcdef")
        MessageSearchIndex.add(player: player, message: DirectMessage(id: 77, fromMe: false, text: "regrettable", sent: Date()))
        XCTAssertEqual(MessageSearchIndex.search("regrettable").hits.map(\.id), [77])
        let retraction = try XCTUnwrap(MessageRetraction(userInfo: ["dm": ["retract": 77]]))
        await PushNotifications.shared.retract(retraction)
        XCTAssertTrue(MessageSearchIndex.search("regrettable").hits.isEmpty)
    }

    func testWhatWasDeletedWhileLockedGoesOnceUnlocked() async throws {
        defer { DeletedMessages.isUnlocked = { UIApplication.shared.isProtectedDataAvailable } }
        let app = makeApp()
        await ConversationModel(playerID: player, name: "Jeff").load(app: app)
        try await wait { self.keptIDs().last == 200 }
        for id in [197, 198, 199] {
            MessageSearchIndex.add(player: player, message: DirectMessage(id: id, fromMe: id % 2 == 0, text: "regrettable", sent: Date()))
        }
        func kept(_ id: Int) -> DirectMessage? { MessageCache.thread(player)?.messages.first { $0.id == id } }

        DeletedMessages.isUnlocked = { false }
        let from = player.replacingOccurrences(of: "-", with: "")
        await PushNotifications.shared.retract(try XCTUnwrap(MessageRetraction(userInfo: ["dm": ["retract": 199, "from": from] as [String: Any]])))
        XCTAssertEqual(kept(199)?.text, "message 199")
        DeletedMessages.isUnlocked = { true }
        await DeletedMessages.flush()
        XCTAssertEqual(MessageSearchIndex.search("regrettable").hits.map(\.id), [198, 197])
        XCTAssertEqual(kept(199)?.deleted, true)
        XCTAssertEqual(kept(199)?.text, "")

        await DeletedMessages.add(try XCTUnwrap(MessagesGone(userInfo: ["dm": ["gone": from, "up_to": 198] as [String: Any]])))
        XCTAssertEqual(MessageSearchIndex.search("regrettable").hits.map(\.id), [198], "the viewer's own stay")
        XCTAssertEqual(kept(197)?.deleted, true)
        XCTAssertEqual(kept(198)?.text, "message 198")
    }

    func testTwoDeletesAtOnceBothGo() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        let first = try XCTUnwrap(conversation.message(200)), second = try XCTUnwrap(conversation.message(198))
        LongSite.held = "delete"
        let deleting = Task { await conversation.delete(first, app: app) }
        try await wait { LongSite.isHolding }
        LongSite.held = nil
        await conversation.delete(second, app: app)
        XCTAssertEqual(conversation.message(198)?.deleted, true)
        LongSite.release()
        await deleting.value
        XCTAssertEqual(conversation.message(200)?.deleted, true)
    }

    func testAFailedEditKeepsItsWordsAndTheDraft() async throws {
        let app = makeApp()
        LongSite.editable = 200
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        conversation.draft = "half a thought"
        conversation.startEditing(try XCTUnwrap(conversation.message(200)))
        conversation.draft = "fixed words"
        LongSite.status = 500
        conversation.send(app: app)
        try await wait { conversation.actionError != nil }
        XCTAssertEqual(conversation.editing?.id, 200)
        XCTAssertEqual(conversation.draft, "fixed words")
        XCTAssertEqual(conversation.message(200)?.text, "message 200")
        conversation.stopEditing()
        XCTAssertEqual(conversation.draft, "half a thought")
    }

    func testAnOpenConversationSaysTheSiteIsInTrouble() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        LongSite.status = 500
        await conversation.poll(app: app)
        XCTAssertTrue(conversation.offline)
        LongSite.status = 200
        await conversation.poll(app: app)
        XCTAssertFalse(conversation.offline)
    }

    func testTheirTypingStopsShowingWithoutAnAnswer() async throws {
        let app = makeApp()
        LongSite.typing = true
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        XCTAssertTrue(conversation.theyAreTyping)
        LongSite.isOffline = true
        await conversation.poll(app: app)
        XCTAssertFalse(conversation.theyAreTyping)
    }

    func testMessagesUnlockWhereTheyAreAsTheHistoryArrives() async throws {
        let app = makeApp()
        LongSite.sealed = [195: ("unreadable", "n1"), 199: ("unreadable", "n2")]
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        XCTAssertEqual(conversation.messages.filter(\.sealed).map(\.id), [195, 199])
        LongSite.sealed[199] = nil
        await conversation.unlockArrived(app: app)
        XCTAssertEqual(conversation.messages.filter(\.sealed).map(\.id), [195])
        XCTAssertEqual(conversation.message(199)?.text, "message 199")
        XCTAssertEqual(conversation.messages.map(\.id), Array(151...200))
    }

    func testTheLatestAskedForIsNotCountedAsNew() async throws {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        _ = await conversation.reveal(20, app: app)
        await conversation.showLatest(app: app)
        XCTAssertEqual(conversation.messages.last?.id, 200)
        XCTAssertTrue(conversation.takeShownLatest())
        XCTAssertFalse(conversation.takeShownLatest())
    }

    func testATokenFromBeforeASignOutIsNotKept() async throws {
        let account = AccountAPI(protocolClasses: [LongSite.self])
        LongSite.held = "account"
        let asking = Task { try await account.snapshot() }
        try await wait { LongSite.isHolding }
        account.forgetToken()
        OfflineStore.clear()
        LongSite.release()
        _ = try await asking.value
        XCTAssertNil(account.token)
    }

    // MARK: - The inbox

    func testAConversationPushedOffTheFirstPageStaysListed() async {
        LongSite.inbox = [("d", 40), ("c", 30), ("b", 20), ("a", 10)]
        let app = makeApp()
        let inbox = InboxModel()
        await inbox.load(app: app)
        XCTAssertEqual(inbox.shown.map(\.with.username), ["d", "c"])
        await inbox.loadOlder(app: app)
        XCTAssertEqual(inbox.shown.map(\.with.username), ["d", "c", "b", "a"])
        LongSite.inbox.insert(("e", 50), at: 0)
        await inbox.load(app: app)
        XCTAssertEqual(inbox.shown.map(\.with.username), ["e", "d", "c", "b", "a"])
    }

    func testAnOlderPageOfOnesThatMovedUpIsNotTheLast() async throws {
        LongSite.inbox = [("f", 60), ("e", 50), ("d", 40), ("c", 30), ("b", 20), ("a", 10)]
        let app = makeApp()
        let inbox = InboxModel()
        await inbox.load(app: app)
        LongSite.held = "older"
        let loading = Task { await inbox.loadOlder(app: app) }
        try await wait { LongSite.isHolding }
        LongSite.inbox = [("d", 80), ("c", 70), ("f", 60), ("e", 50), ("b", 20), ("a", 10)]
        await inbox.load(app: app)
        LongSite.release()
        await loading.value
        XCTAssertEqual(inbox.shown.map(\.with.username), ["d", "c", "f", "e"])
        XCTAssertTrue(inbox.hasMore)
        await inbox.loadOlder(app: app)
        XCTAssertEqual(inbox.shown.map(\.with.username), ["d", "c", "f", "e", "b", "a"])
        XCTAssertFalse(inbox.hasMore)
    }

    func testAnAnswerFromBeforeADeleteDoesNotBringItBack() async throws {
        LongSite.inbox = [("b", 20), ("a", 10)]
        let app = makeApp()
        let inbox = InboxModel()
        await inbox.load(app: app)
        LongSite.held = "inbox"
        let loading = Task { await inbox.load(app: app) }
        try await wait { LongSite.isHolding }
        LongSite.held = nil
        await inbox.delete(try XCTUnwrap(inbox.shown.first), deleteMine: false, app: app)
        XCTAssertEqual(inbox.shown.map(\.with.username), ["a"])
        LongSite.release()
        await loading.value
        XCTAssertEqual(inbox.shown.map(\.with.username), ["a"])
    }

    func testMarkingAsUnreadStaysUntilItIsOpened() async throws {
        LongSite.inbox = [("d", 40), ("c", 30), ("b", 20), ("a", 10)]
        let app = makeApp()
        let inbox = InboxModel()
        await inbox.load(app: app)
        await inbox.loadOlder(app: app)
        for name in ["d", "a"] {
            await inbox.markUnread(try XCTUnwrap(inbox.shown.first { $0.with.username == name }), app: app)
        }
        XCTAssertNil(inbox.actionError)
        XCTAssertEqual(inbox.shown.filter(\.markedUnread).map(\.with.username), ["d", "a"], "on an older page too")
        XCTAssertEqual(app.unreadMessages, 2)
        await inbox.load(app: app)
        XCTAssertEqual(inbox.shown.first?.markedUnread, true)
        let conversation = ConversationModel(playerID: String(repeating: "d", count: 32), name: "d")
        await conversation.load(app: app)
        XCTAssertEqual(app.unreadMessages, 1, "opening it takes the mark off")
        await inbox.load(app: app)
        XCTAssertEqual(inbox.shown.first?.unread, 0)
        await inbox.markRead(try XCTUnwrap(inbox.shown.last), app: app)
        XCTAssertFalse(inbox.shown.contains { $0.markedUnread || $0.unread > 0 })
        XCTAssertEqual(app.unreadMessages, 0)
    }

    func testAConversationDeletedFromInsideLeavesEveryPage() async {
        LongSite.inbox = [("d", 40), ("c", 30), ("b", 20), ("a", 10)]
        let app = makeApp()
        let inbox = InboxModel()
        await inbox.load(app: app)
        await inbox.loadOlder(app: app)
        inbox.removed(String(repeating: "d", count: 32))
        inbox.removed(String(repeating: "a", count: 32))
        XCTAssertEqual(inbox.shown.map(\.with.username), ["c", "b"])
        XCTAssertEqual(InboxModel().shown.map(\.with.username), ["c"], "nor kept for the next launch")
    }

    func testDeletingFromInsideTellsTheInbox() async {
        let app = makeApp()
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        let deleted = await conversation.deleteConversation(deleteMine: false, app: app)
        XCTAssertTrue(deleted)
        XCTAssertEqual(app.removedConversation, player)
    }

    func testAReplyAfterASignOutBringsNothingBack() async throws {
        let account = AccountAPI(protocolClasses: [LongSite.self])
        LongSite.held = "newest"
        let asking = Task { try await account.thread(with: player) }
        try await wait { LongSite.isHolding }
        OfflineStore.clear()
        MessageStore.forget()
        LongSite.release()
        do {
            _ = try await asking.value
            XCTFail("kept a reply from before the sign-out")
        } catch is CancellationError {}
        XCTAssertNil(MessageStore.owner)
    }

    // MARK: - Approving a device

    func testADeviceFoundAfterCancelIsNotAskedAbout() async throws {
        let app = makeApp()
        let history = MessageHistoryModel()
        history.step = .enterCode
        history.code = LongSite.pairCode
        LongSite.held = "pairing"
        let finding = Task { await history.find(app: app) }
        try await wait { LongSite.isHolding }
        history.cancel(app: app)
        LongSite.release()
        await finding.value
        XCTAssertNil(history.found)
        XCTAssertFalse(app.account.historyBusy)
    }

    func testAnApprovalOutlastsADroppedConnectionAndNamesTheDevice() async throws {
        let app = makeApp()
        let history = MessageHistoryModel()
        history.step = .enterCode
        history.code = LongSite.pairCode
        await history.find(app: app)
        let ask = try XCTUnwrap(history.found)
        XCTAssertFalse(app.account.historyBusy, "not until it is approved")
        LongSite.dropsNextGrant = true
        history.found = nil
        await history.send(to: ask, app: app)
        XCTAssertNil(history.error)
        XCTAssertEqual(history.step, .finished("Jeff's iPad can already read everything this \(AccountAPI.deviceLabel) can."))
        XCTAssertFalse(app.account.historyBusy)
    }
}

/// A conversation of `count` messages (the odd ones theirs) served 50 at a time, an inbox served two at a time, and a device waiting to be approved.
final class LongSite: URLProtocol {
    nonisolated(unsafe) static var count = 200
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var isOffline = false
    nonisolated(unsafe) static var inbox: [(name: String, last: Int)] = []
    nonisolated(unsafe) static var marked: Set<String> = []
    nonisolated(unsafe) static var sent: [(text: String, nonce: String)] = []
    /// The message a send is told it had made already.
    nonisolated(unsafe) static var already: Int?
    /// What the next sends are answered, one each, and how many more never reach the site.
    nonisolated(unsafe) static var refusals: [(status: Int, body: String)] = []
    nonisolated(unsafe) static var drops = 0
    nonisolated(unsafe) static var dropsNextGrant = false
    /// Theirs from here on are unread, and how far each ask said they were read.
    nonisolated(unsafe) static var unreadFrom: Int?
    nonisolated(unsafe) static var dropsNextRead = false
    nonisolated(unsafe) static var readUpTo: [Int] = []
    /// Encryption is on, with this many plain messages that aren't this player's to seal.
    nonisolated(unsafe) static var plainLeft: Int?
    nonisolated(unsafe) static var plainAsks = 0
    /// Envelopes in place of words, by message.
    nonisolated(unsafe) static var sealed: [Int: (cipher: String, nonce: String)] = [:]
    nonisolated(unsafe) static var refusesKeys = false
    nonisolated(unsafe) static var typing = false
    /// Can still be edited.
    nonisolated(unsafe) static var editable: Int?
    nonisolated(unsafe) static var refusesNextOlder = false
    /// What claiming a gift is answered, one each; nil never answers.
    nonisolated(unsafe) static var claims: [(status: Int, body: String)?] = []
    /// The kind of request whose answer, made as it comes in, waits for release().
    nonisolated(unsafe) static var held: String?
    nonisolated(unsafe) private static var waiting: [() -> Void] = []

    static let pairCode = "ABCDE-FGHJK"
    private static let newDevice = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())

    static var isHolding: Bool { !waiting.isEmpty }

    static func reset() {
        count = 200
        status = 200
        isOffline = false
        inbox = []
        marked = []
        sent = []
        already = nil
        refusals = []
        drops = 0
        dropsNextGrant = false
        unreadFrom = nil
        dropsNextRead = false
        readUpTo = []
        plainLeft = nil
        plainAsks = 0
        sealed = [:]
        refusesKeys = false
        typing = false
        editable = nil
        refusesNextOlder = false
        claims = []
        held = nil
        waiting = []
    }

    static func release() {
        held = nil
        let answers = waiting
        waiting = []
        answers.forEach { $0() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        guard !Self.isOffline else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        func value(_ name: String) -> Int? { SiteURLs.queryValue(name, in: url).flatMap { Int($0) } }
        let kind: String
        var status = Self.status
        var body = #"{"ok":true,"api":1}"#
        if url.path().hasSuffix("/account.php") {
            kind = "account"
            body = #"{"ok":true,"api":1,"account":{"id":4343,"username":"me"},"settings":{"publicaccount":1,"starsign":1,"allownf":1,"analytics":1,"theme":0,"promoemails":0,"otheremails":0,"recapemails":0,"newsignins":1},"csrf":"t"}"#
        } else if url.path().hasSuffix("/rewards.php") {
            kind = "claim"
            guard let claim = Self.claims.removeFirst() else {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
            (status, body) = claim
        } else if request.httpMethod == "POST" {
            let form = request.form
            kind = form["action"] ?? ""
            if kind == "send", Self.drops > 0 {
                Self.drops -= 1
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            } else if kind == "send", !Self.refusals.isEmpty {
                (status, body) = Self.refusals.removeFirst()
            } else if kind == "send" {
                if Self.already == nil { Self.count += 1 }
                Self.sent.append((form["text"] ?? "", form["nonce"] ?? ""))
                body = #"{"ok":true,"api":1,"message":{"id":\#(Self.already ?? Self.count),"from_me":true,"text":"\#(form["text"] ?? "")","sent":1764147600}}"#
                if let made = Self.sealed[Self.count], let quoted = try? JSONEncoder().encode(made.cipher) {
                    body = #"{"ok":true,"api":1,"message":{"id":\#(Self.count),"from_me":true,"cipher":\#(String(decoding: quoted, as: UTF8.self)),"nonce":"\#(made.nonce)","sent":1764147600}}"#
                }
            } else if kind == "react" {
                let id = form["message"] ?? "0", emoji = form["emoji"] ?? ""
                let mine = emoji.isEmpty ? "null" : "\"" + emoji + "\""
                body = #"{"ok":true,"api":1,"message":{"id":\#(id),"from_me":true,"text":"message \#(id)","sent":1764147600,"reactions":{"mine":\#(mine)}}}"#
            } else if kind == "hide" {
                Self.inbox.removeAll { Self.id($0.name) == form["with"] }
            } else if kind == "register_key", Self.refusesKeys {
                (status, body) = (503, "<html>Service Unavailable</html>")
            } else if kind == "delete" {
                body = #"{"ok":true,"api":1,"message":{"id":\#(form["message"] ?? "0"),"from_me":true,"deleted":true,"sent":1764147600}}"#
            } else if kind == "read", Self.dropsNextRead {
                Self.dropsNextRead = false
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            } else if kind == "unread" || kind == "read" {
                if kind == "read", let upTo = form["up_to"].flatMap({ Int($0) }) { Self.readUpTo.append(upTo) }
                if kind == "unread" { Self.marked.insert(form["with"] ?? "") } else { Self.marked.remove(form["with"] ?? "") }
                body = #"{"ok":true,"api":1,"unread":\#(Self.marked.count)}"#
            } else if kind == "grant", Self.dropsNextGrant {
                Self.dropsNextGrant = false
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
        } else if SiteURLs.queryValue("pairing", in: url) != nil {
            kind = "pairing"
            let key = Self.newDevice
            let tag = MessageCrypto.pairTag(Self.pairCode, publicKey: key.publicKey, slow: false) ?? ""
            body = #"{"ok":true,"api":1,"pairing":[{"device":"\#(key.device)","key":"\#(key.publicKey)","tag":"\#(tag)","label":"Jeff's iPad"}]}"#
        } else if SiteURLs.queryValue("grants", in: url) != nil {
            kind = "grants"
            body = #"{"ok":true,"api":1,"total":3,"read":3,"items":[],"next":0,"done":true}"#
        } else if SiteURLs.queryValue("plain", in: url) != nil {
            kind = "plain"
            Self.plainAsks += 1
            body = #"{"ok":true,"api":1,"plain":[],"plain_left":\#(Self.plainLeft ?? 0),"e2ee":{"on":true},"me":"0123456789abcdef0123456789abcdef","csrf":"t"}"#
        } else if SiteURLs.queryValue("with", in: url) != nil {
            let all = Array(1..<(Self.count + 1))
            let page: [Int]
            if let around = value("around") {
                kind = "around"
                page = all.contains(around) ? all.filter { $0 >= around - 24 && $0 <= around + 25 } : []
            } else if let after = value("after") {
                kind = "after"
                page = Array(all.filter { $0 > after }.prefix(50))
            } else if let before = value("before") {
                kind = "before"
                page = all.filter { $0 < before }.suffix(50)
            } else {
                kind = "newest"
                page = all.suffix(50)
            }
            let cleared = kind == "newest" && Self.marked.remove(SiteURLs.queryValue("with", in: url) ?? "") != nil
            let messages = page.map(Self.message)
            body = #"{"ok":true,"api":1,\#(cleared ? "\"unread\":\(Self.marked.count)," : "")"with":{"id":"ab12cd34000011112222333344445555","username":"Jeff","relation":"friends"},"can_message":true,"typing":\#(Self.typing),"messages":[\#(messages.joined(separator: ","))],"has_more":\#((page.first ?? 1) > 1),"has_newer":\#(kind != "newest" && (page.last ?? Self.count) < Self.count),"e2ee":{"on":\#(Self.plainLeft != nil)},\#(Self.plainLeft.map { "\"plain_left\":\($0)," } ?? "")"now":1764147600,"me":"0123456789abcdef0123456789abcdef","csrf":"t"}"#
        } else {
            kind = value("before") == nil ? "inbox" : "older"
            let rest = Self.inbox.filter { $0.last < value("before") ?? .max }
            let rows = rest.prefix(2).map { #"{"with":{"id":"\#(Self.id($0.name))","username":"\#($0.name)"},"unread":\#(Self.marked.contains(Self.id($0.name)) ? 1 : 0),"marked_unread":\#(Self.marked.contains(Self.id($0.name))),"last":{"id":\#($0.last),"preview":"hi","sent":1764147600}}"# }
            body = #"{"ok":true,"api":1,"conversations":[\#(rows.joined(separator: ","))],"has_more":\#(rest.count > 2),"next":\#(rest.prefix(2).last?.last ?? 0),"unread":\#(Self.marked.count),"blocked":[],"me":"0123456789abcdef0123456789abcdef","csrf":"t"}"#
            if kind == "older", Self.refusesNextOlder {
                Self.refusesNextOlder = false
                (status, body) = (429, "<html>Too Many Requests</html>")
            }
        }
        if Self.status != 200 { body = "<html>Internal Server Error</html>" }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        nonisolated(unsafe) let me = self
        let answer = {
            me.client?.urlProtocol(me, didReceive: response, cacheStoragePolicy: .notAllowed)
            me.client?.urlProtocol(me, didLoad: Data(body.utf8))
            me.client?.urlProtocolDidFinishLoading(me)
        }
        if kind == Self.held { Self.waiting.append(answer) } else { answer() }
    }

    private static func id(_ name: String) -> String {
        String(repeating: name, count: 32)
    }

    /// Those sent here as they were, after what there was before.
    private static func message(_ id: Int) -> String {
        let index = id - 1 - (count - sent.count)
        guard already == nil, sent.indices.contains(index) else {
            if let (cipher, nonce) = sealed[id], let quoted = try? JSONEncoder().encode(cipher) {
                return #"{"id":\#(id),"from_me":false,"cipher":\#(String(decoding: quoted, as: UTF8.self)),"nonce":"\#(nonce)","sent":1764147600,"read":true}"#
            }
            return #"{"id":\#(id),"from_me":\#(id % 2 == 0),"text":"message \#(id)","sent":1764147600,"read":\#(id % 2 == 0 || id < unreadFrom ?? .max)\#(id == editable ? ",\"editable_until\":4102444800" : "")}"#
        }
        return #"{"id":\#(id),"from_me":true,"text":"\#(sent[index].text)","nonce":"\#(sent[index].nonce)","sent":1764147600}"#
    }
}

private extension URLRequest {
    /// URLSession hands a protocol the body as a stream, not as httpBody.
    var form: [String: String] {
        var data = httpBody ?? Data()
        if data.isEmpty, let stream = httpBodyStream {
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
        return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
    }
}
