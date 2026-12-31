import CryptoKit
import XCTest
@testable import Empanadas

final class MessagePreviewTests: XCTestCase {
    private let me = "ffffffff000011112222333344445555"
    private let friend = "ab12cd34000011112222333344445555"
    private let mine = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
    private let theirs = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())

    private func push(_ text: String, nonce: String = "nonce-1", from sender: MessageCrypto.DeviceKey? = nil) throws -> [AnyHashable: Any] {
        let cipher = try MessageCrypto.seal(text, for: [MessageKeys.Device(device: mine.device, key: mine.publicKey)], from: sender ?? theirs,
                                            context: MessageCrypto.Context(sender: friend, recipient: me, nonce: nonce))
        return ["dm": ["from": friend, "name": "ana", "message": 7, "cipher": cipher, "nonce": nonce, "pfp": "/pfp/sm/a.webp"] as [String: Any]]
    }

    private var key: Data { mine.privateKey.rawRepresentation }

    func testAnEncryptedMessageIsReadOnTheDevice() throws {
        let store = MessagePreviewStore(me: me, known: [friend: [theirs.device]])
        XCTAssertEqual(MessagePreview.body(try push("race you\nto 25?"), store: store, key: key), "race you to 25?")
        XCTAssertEqual(MessagePreview.body(try push("hey"), store: MessagePreviewStore(me: me), key: key), "hey", "no device of theirs seen yet: shown, as the inbox does")
    }

    func testWhatCantBeTrustedOrReadKeepsTheSitesWords() throws {
        let store = MessagePreviewStore(me: me, known: [friend: [theirs.device]])
        let stranger = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        XCTAssertNil(MessagePreview.body(try push("hey", from: stranger), store: store, key: key), "sealed on a device not seen before")
        XCTAssertNil(MessagePreview.body(try push("hey"), store: store, key: nil))
        XCTAssertNil(MessagePreview.body(try push("hey"), store: nil, key: key), "signed out")
        XCTAssertNil(MessagePreview.body(try push("hey"), store: store, key: stranger.privateKey.rawRepresentation))
        XCTAssertNil(MessagePreview.body(try push("hey"), store: MessagePreviewStore(me: friend, known: [:]), key: key), "sealed for someone else")
        var moved = try push("hey")
        var dm = try XCTUnwrap(moved["dm"] as? [String: Any])
        dm["nonce"] = "nonce-2"
        moved["dm"] = dm
        XCTAssertNil(MessagePreview.body(moved, store: store, key: key), "passed off as another message")
        XCTAssertNil(MessagePreview.body(["dm": ["from": friend, "message": 7] as [String: Any]], store: store, key: key), "not encrypted: the site wrote it")
    }

    func testPlainWordsInAnEncryptedConversationAreSaidToBe() throws {
        let store = MessagePreviewStore(me: me, known: [friend: [theirs.device]], encrypted: [friend])
        let plain: [AnyHashable: Any] = ["dm": ["from": friend, "message": 7] as [String: Any]]
        XCTAssertEqual(MessagePreview.body(plain, said: "hey", store: store, key: key), "Not encrypted: hey")
        XCTAssertNil(MessagePreview.body(plain, said: "Sent you a message.", store: store, key: key), "too long to come with it")
        XCTAssertNil(MessagePreview.body(plain, said: "Te envió una foto.", store: store, key: key))
        XCTAssertNil(MessagePreview.body(plain, said: "hey", store: MessagePreviewStore(me: me), key: key), "nor is the conversation")
        var broken = try push("hey")
        broken["dm"] = ["from": friend, "message": 7, "cipher": "{}", "nonce": "nonce-1"] as [String: Any]
        XCTAssertEqual(MessagePreview.body(broken, said: "not theirs", store: store, key: key), "Not encrypted: not theirs")
        XCTAssertEqual(MessagePreview.body(try push("hey"), said: "Sent you a message.", store: store, key: key), "hey")
    }

    func testWhatOnlyAGrantOpensKeepsTheSitesWords() throws {
        let other = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let context = MessageCrypto.Context(sender: friend, recipient: me, nonce: "nonce-1")
        let cipher = try MessageCrypto.seal("hey", for: [MessageKeys.Device(device: other.device, key: other.publicKey)], from: theirs, context: context)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(cipher.utf8)) as? [String: Any])
        object["g"] = [mine.device: try MessageCrypto.grant(cipher, from: other, to: MessageKeys.Device(device: mine.device, key: mine.publicKey))]
        let granted = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        XCTAssertEqual(try MessageCrypto.open(granted, with: mine, context: context), "hey")
        let store = MessagePreviewStore(me: me, known: [friend: [theirs.device]])
        XCTAssertNil(MessagePreview.body(["dm": ["from": friend, "message": 7, "cipher": granted, "nonce": "nonce-1"] as [String: Any]], store: store, key: key))
    }

    func testHiddenIsHiddenForEveryMessage() throws {
        let store = MessagePreviewStore(me: me, hidesText: true)
        XCTAssertEqual(MessagePreview.body(try push("hey"), store: store, key: key), MessagePreview.hidden)
        XCTAssertEqual(MessagePreview.body(["dm": ["from": friend] as [String: Any]], store: store, key: nil), MessagePreview.hidden)
        XCTAssertNil(MessagePreview.body(["dm": ["retract": 7, "from": friend] as [String: Any]], store: store, key: nil), "\"Message deleted.\" stays")
        XCTAssertNil(MessagePreview.body(["friend": ["from": friend]], store: store, key: nil))
    }

    func testThePictureIsTheSitesOwn() throws {
        func picture(_ path: String) -> URL? { MessagePreview.sender(["dm": ["from": friend, "pfp": path]])?.picture }
        XCTAssertEqual(picture("/pfp/sm/a.webp")?.absoluteString, "https://empanadas.io/pfp/sm/a.webp")
        XCTAssertNil(picture("https://example.com/a.png"))
        XCTAssertNil(picture("//example.com/a.png"))
        XCTAssertNil(picture("http://empanadas.io/a.png"))
        XCTAssertNil(MessagePreview.sender(["dm": ["from": "nope"]]))
    }

    func testALongMessageIsCut() {
        let line = MessagePreview.line(String(repeating: "a", count: 900))
        XCTAssertEqual(line.count, MessagePreview.maxLength)
        XCTAssertTrue(line.hasSuffix("\u{2026}"))
    }

    func testAPushsNonceIsNotADrafts() throws {
        XCTAssertNil(MessageNotification(userInfo: try push("hey"))?.nonce)
        let unsent = MessageNotification(from: friend, messageID: 7, draft: "hi", nonce: "n-1")
        XCTAssertEqual(MessageNotification(userInfo: unsent.userInfo)?.nonce, "n-1")
    }

    @MainActor
    func testTheExtensionIsGivenWhatItNeedsAndNothingOnceItShouldnt() throws {
        MessageKeychain.inMemory = [:]
        SharedSecret.inMemory = [:]
        let owner = UserDefaults.standard.string(forKey: MessageStore.ownerKey)
        defer {
            MessageKeychain.sessionAccount = nil
            MessagePreviews.forget()
            MessageKeychain.inMemory = nil
            SharedSecret.inMemory = nil
            UserDefaults.standard.set(owner, forKey: MessageStore.ownerKey)
            UserDefaults.standard.removeObject(forKey: MessagesLock.key)
        }
        let own = try XCTUnwrap(MessageKeychain.key(for: 7))
        MessageKeychain.sessionAccount = 7
        MessageStore.noteOwner(me)
        MessagePreviews.sync()
        XCTAssertEqual(MessagePreviewStore.load()?.me, me)
        XCTAssertEqual(MessagePreviewKeychain.key(), own.privateKey.rawRepresentation)

        MessagePreviews.isOn = false
        XCTAssertEqual(MessagePreviewStore.load()?.hidesText, true)
        XCTAssertNil(MessagePreviewKeychain.key(), "turned off: the copy goes")
        MessagePreviews.isOn = true
        XCTAssertNotNil(MessagePreviewKeychain.key())

        UserDefaults.standard.set(true, forKey: MessagesLock.key)
        MessagePreviews.sync()
        XCTAssertEqual(MessagePreviewStore.load()?.hidesText, true, "locked behind Face ID")
        XCTAssertNil(MessagePreviewKeychain.key())
        UserDefaults.standard.removeObject(forKey: MessagesLock.key)
        MessagePreviews.sync()

        MessagePreviews.forget()
        XCTAssertNil(MessagePreviewStore.load())
        XCTAssertNil(MessagePreviewKeychain.key())
    }
}

final class MessagesLockTests: XCTestCase {
    @MainActor
    private func lock(answers: Bool) -> MessagesLock {
        UserDefaults.standard.removeObject(forKey: MessagesLock.key)
        let lock = MessagesLock()
        lock.authenticate = { _ in answers }
        lock.isAvailable = { true }
        return lock
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: MessagesLock.key)
    }

    @MainActor
    func testTurnsOnOnlyForWhoCanOpenIt() async {
        let refused = lock(answers: false)
        await refused.setOn(true)
        XCTAssertFalse(refused.isOn)
        refused.lock()
        XCTAssertFalse(refused.isLocked, "off: nothing to lock")

        let lock = lock(answers: true)
        await lock.setOn(true)
        XCTAssertTrue(lock.isOn)
        XCTAssertFalse(lock.isLocked)
        XCTAssertTrue(MessagesLock().isLocked, "locked at the next launch")
    }

    @MainActor
    func testTurnsOffOnlyForWhoCanOpenIt() async {
        let lock = lock(answers: true)
        await lock.setOn(true)
        lock.authenticate = { _ in false }
        await lock.setOn(false)
        XCTAssertTrue(lock.isOn)
        XCTAssertTrue(MessagesLock.isChosen)
        lock.authenticate = { _ in true }
        await lock.setOn(false)
        XCTAssertFalse(lock.isOn)
        XCTAssertFalse(MessagesLock.isChosen)
        await lock.setOn(true)
        lock.isAvailable = { false }
        lock.authenticate = { _ in false }
        await lock.setOn(false)
        XCTAssertFalse(lock.isOn, "no passcode left: nothing to ask for")
    }

    @MainActor
    func testAsksByItselfOnceALock() async {
        let lock = lock(answers: true)
        await lock.setOn(true)
        var asks = 0
        lock.authenticate = { _ in
            asks += 1
            return asks > 1
        }
        lock.lock()
        await lock.unlock(byItself: true)
        await lock.unlock(byItself: true)
        XCTAssertEqual(asks, 1, "turned away: not asked again until a tap")
        XCTAssertTrue(lock.isLocked)
        await lock.unlock()
        XCTAssertFalse(lock.isLocked)
        lock.lock()
        await lock.unlock(byItself: true)
        XCTAssertEqual(asks, 3)
        XCTAssertFalse(lock.isLocked)
    }

    @MainActor
    func testALockPutOffByABusySheetComesOnceItIsDone() async {
        UserDefaults.standard.removeObject(forKey: MessagesLock.key)
        let app = AppModel(account: AccountAPI(protocolClasses: [LongSite.self]))
        let lock = app.messagesLock
        lock.authenticate = { _ in true }
        lock.isAvailable = { true }
        await lock.setOn(true)
        app.sheetIsBusy = true
        app.wentToBackground()
        XCTAssertFalse(lock.isLocked, "it would stop what the sheet is doing")
        app.sheetIsBusy = false
        XCTAssertTrue(lock.isLocked)
        await lock.unlock()
        app.sheetIsBusy = true
        app.sheetIsBusy = false
        XCTAssertFalse(lock.isLocked, "not left since")
        app.wentToBackground()
        XCTAssertTrue(lock.isLocked)
    }

    @MainActor
    func testNoPasscodeLeftLetsThePlayerIn() async {
        let lock = lock(answers: true)
        await lock.setOn(true)
        lock.lock()
        lock.isAvailable = { false }
        lock.authenticate = { _ in false }
        await lock.unlock()
        XCTAssertFalse(lock.isLocked)
        lock.reset()
        XCTAssertFalse(MessagesLock.isChosen)
    }
}
