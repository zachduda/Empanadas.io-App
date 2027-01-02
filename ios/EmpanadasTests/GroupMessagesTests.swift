import CryptoKit
import XCTest
@testable import Empanadas

private let gid = "0123abcd456789abcdef0123456789ab"
private let me = "0123456789abcdef0123456789abcdef"
private let ana = "aaaaaaaa000011112222333344445555"
private let ben = "bbbbbbbb000011112222333344445555"
private let cleo = "cccccccc000011112222333344445555"

@MainActor
final class GroupMessagesTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ string: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(string.utf8))
    }

    private static let member = #""relation":"friends","owner":false,"blocked":false,"has_keys":true"#

    private func thread(_ group: String, _ more: String = "") throws -> MessageThread {
        try decode(MessageThread.self, #"""
        {"ok":true,"with":{"id":"\#(gid)","username":"Lunch","relation":"group"},"can_message":true,"e2ee":{"on":true,"by":null},"group":{\#(group)}\#(more)}
        """#)
    }

    private func whole() throws -> MessageGroup {
        try XCTUnwrap(thread(#"""
        "id":"\#(gid)","name":"Lunch","state":"member","owner":"\#(ana)","count":3,"max":20,"tag":"t1",
        "members":[{"id":"\#(me)","username":"me","me":true,\#(Self.member)},{"id":"\#(ben)","username":"Ben","relation":"none","blocked":true,"has_keys":false},
                   {"id":"\#(ana)","username":"Ana","relation":"friends","owner":true,"has_keys":true}],
        "keys":{"\#(me)":[{"device":"d1","key":"k1"}],"\#(ana)":[{"device":"d2","key":"k2"},{"device":"d3","key":"k3","recovery":true}]},
        "people":[{"id":"\#(cleo)","username":"Cleo","devices":["d9"]}]
        """#).group)
    }

    func testAGroupsContextMatchesTheWebsites() {
        XCTAssertEqual(MessageCrypto.groupContext("0123ABCD-4567-89ab-cdef-0123456789ab"), "119b1643f59c476b944efbd473bf331d")
    }

    func testReadsWhoIsInAGroup() throws {
        let group = try whole()
        XCTAssertTrue(group.isWhole)
        XCTAssertTrue(group.isMember)
        XCTAssertEqual(group.listed.map(\.person.username), ["me", "Ana", "Ben"])
        XCTAssertEqual(group.others.map(\.id), [ben, ana])
        XCTAssertEqual(group.withoutKeys, ["Ben"])
        XCTAssertTrue(group.runs(ana))
        XCTAssertFalse(group.runs(me))
        XCTAssertEqual(group.name(of: cleo), "Cleo", "someone who left is still named")
        XCTAssertEqual(group.devices[cleo], ["d9"])
        let keys = group.sealedFor(me: me)
        XCTAssertEqual(keys.mine.map(\.device), ["d1"])
        XCTAssertEqual(Set(keys.theirs.map(\.device)), ["d2", "d3"])
        XCTAssertEqual(GroupInfoView.about(group.listed[1]), "Owner \u{00B7} Friend")
        XCTAssertEqual(GroupInfoView.about(group.listed[2]), "Blocked \u{00B7} Can't read messages here yet")
    }

    func testAnAnswerWithoutMembersKeepsTheKnownOnes() throws {
        let before = try whole()
        let same = try XCTUnwrap(thread(#""id":"\#(gid)","name":"Lunch","state":"member","count":3,"tag":"t1""#).group)
        XCTAssertFalse(same.isWhole)
        XCTAssertEqual(same.following(before).members, before.members)
        XCTAssertEqual(same.following(before).keys, before.keys)
        let removed = try XCTUnwrap(thread(#""id":"\#(gid)","name":"Lunch","state":"removed","count":0,"tag":"t2","members":[],"keys":{}"#).group)
        XCTAssertFalse(removed.following(before).isMember)
        XCTAssertEqual(removed.following(before).name(of: ana), "Ana")
    }

    func testReadsAGroupsMessages() throws {
        let thread = try self.thread(#""id":"\#(gid)","state":"member","count":3,"tag":"t1""#, #"""
        ,"typing":true,"typing_who":["\#(ana)"],"seen":[{"id":"\#(ana)","up_to":7,"at":1764147600}],
        "messages":[{"id":5,"from_me":false,"kind":"group_added","sender":"\#(ana)","who":["\#(me)","\#(ben)"],"text":"Ana added you and Ben."},
                    {"id":7,"from_me":false,"sender":"\#(ben)","blocked":true,"text":"hey",
                     "reactions":{"mine":"🔥","theirs":null,"all":[{"emoji":"🔥","who":["\#(me)","\#(ana)"]},{"emoji":"👍","who":[]}]}}]
        """#)
        XCTAssertEqual(thread.typingWho, [ana])
        XCTAssertEqual(thread.seen.map(\.who), [ana])
        XCTAssertEqual(thread.seen.map(\.upTo), [7])
        let note = thread.messages[0], message = thread.messages[1]
        XCTAssertEqual(note.who, [me, ben])
        XCTAssertEqual(try whole().note(note, me: me), "Ana added you and Ben.")
        XCTAssertTrue(message.blocked)
        XCTAssertEqual(message.sender, ben)
        XCTAssertEqual(message.reactions.everyone, [.init(emoji: "🔥", who: [me, ana])])

        let off = message.reactions.reacting(nil, me: me)
        XCTAssertEqual(off, MessageReactions(everyone: [.init(emoji: "🔥", who: [ana])]))
        XCTAssertEqual(off.reacting("👍", me: me).everyone, [.init(emoji: "🔥", who: [ana]), .init(emoji: "👍", who: [me])])
        XCTAssertTrue(MessageReactions(everyone: []).isEmpty)
    }

    func testAKeptGroupReadsBack() throws {
        let group = try whole()
        var message = DirectMessage(id: 7, fromMe: false, text: "hey", sent: Date(timeIntervalSince1970: 1_764_147_600))
        message.sender = ben
        message.blocked = true
        message.reactions = MessageReactions(mine: "🔥", everyone: [.init(emoji: "🔥", who: [me])])
        var note = DirectMessage(id: 8, fromMe: false, text: "", sent: nil)
        note.kind = "group_renamed"
        note.sender = ana
        note.name = "Lunch"
        let person = MessagePerson(playerID: gid, username: "Lunch")
        let copy = MessageCache.ThreadCopy(with: person, messages: [message, note], hasMore: false, canMessage: true, reason: nil, e2ee: nil, group: group)
        let back = try JSONDecoder().decode(MessageCache.ThreadCopy.self, from: JSONEncoder().encode(copy))
        XCTAssertEqual(back.restored(), [message, note])
        XCTAssertEqual(back.group?.members.map(\.id), group.members.map(\.id))
        XCTAssertEqual(back.group?.name(of: cleo), "Cleo")
        XCTAssertTrue(back.group?.keys.isEmpty ?? false, "asked for again before anything is sealed")
        XCTAssertNil(back.group?.tag)
    }

    func testReadsGroupsInTheInbox() throws {
        func inbox(_ last: String) throws -> Inbox {
            try decode(Inbox.self, #"""
            {"groups":{"max":20,"name_length":40},"conversations":[{"with":{"id":"\#(gid)","username":"Ana and Ben","relation":"group"},
             "group":{"id":"\#(gid)","name":"","state":"member","count":3,"members":[{"id":"\#(ana)","username":"Ana"},{"id":"\#(ben)","username":"Ben"}]},
             "last":{"id":9,"sent":1764147600,"sender":"\#(ana)","sender_name":"Ana",\#(last)},"unread":1,"can_message":true}]}
            """#)
        }
        MessageStore.noteOwner(me)
        defer { MessageStore.forget() }
        let said = try inbox(#""from_me":false,"preview":"lunch?""#)
        XCTAssertEqual(said.groups, .init(max: 20, nameLength: 40))
        XCTAssertEqual(said.conversations[0].group?.others.count, 2)
        XCTAssertEqual(said.conversations[0].shownLast, "Ana: lunch?")
        XCTAssertEqual(try inbox(#""from_me":true,"preview":"ok""#).conversations[0].shownLast, "You: ok")
        XCTAssertEqual(try inbox(#""from_me":false,"preview":"x","blocked":true"#).conversations[0].shownLast, "Message from someone you blocked")
        XCTAssertEqual(try inbox(#""from_me":false,"preview":"Ana added you.","kind":"group_added","who":["\#(me)","\#(cleo)"],"who_names":["me","Cleo"]"#)
            .conversations[0].shownLast, "Ana added you and Cleo.")
        XCTAssertEqual(try inbox(#""from_me":false,"preview":"Ana did something.","kind":"group_added","who":["\#(me)"]"#)
            .conversations[0].shownLast, "Ana did something.", "the site's words, when it doesn't name them")
        let copy = MessageCache.InboxCopy(conversations: said.conversations, hasMore: false, next: nil)
        XCTAssertEqual(try JSONDecoder().decode(MessageCache.InboxCopy.self, from: JSONEncoder().encode(copy)).conversations.map(\.shownLast), ["Ana: lunch?"])
    }

    func testWhatAGroupsNotesSay() {
        func note(_ kind: String, mine: Bool = false, _ who: [String?] = [], _ name: String? = nil) -> String? {
            MessageGroup.note(kind, fromMe: mine, actor: "Ana", who: who, name: name)
        }
        XCTAssertEqual(note("group_created", mine: true), "You made this group.")
        XCTAssertEqual(note("group_added", ["Ben", "Cleo"]), "Ana added Ben and Cleo.")
        XCTAssertEqual(note("group_removed", [nil]), "Ana removed you.")
        XCTAssertEqual(note("group_left"), "Ana left.")
        XCTAssertEqual(note("group_renamed", [], "Lunch"), "Ana named the group \u{201C}Lunch\u{201D}.")
        XCTAssertEqual(note("group_renamed", mine: true, [], ""), "You took off the group's name.")
        XCTAssertEqual(note("group_owner", mine: true), "You run this group now.")
        XCTAssertNil(note("group_painted"), "newer than this app")
        XCTAssertEqual(MessageGroup.list(["A", "B", "C", "D", "E"]), "A, B, and 3 others")
        XCTAssertEqual(MessageGroup.cleaned("  Lunch \n crew "), "Lunch crew")
    }

    func testARefusalIsSaidAboutTheGroup() throws {
        let names = [ben: "Ben"]
        let friends = MessageRefusal(reason: "not_friends", who: [ben])
        XCTAssertEqual(MessageRefusal.groupChangeText(friends) { names[$0] }, "You can only add friends. Not a friend now: Ben.")
        XCTAssertEqual(MessageRefusal(reason: "no_keys", inGroup: true).errorDescription, MessageRefusal.groupText("no_keys"))
        XCTAssertNotEqual(MessageRefusal(reason: "no_keys", name: "Ben").errorDescription, MessageRefusal.groupText("no_keys"))
        for reason in ["left", "removed", "alone"] {
            XCTAssertTrue(MessageRefusal(reason: reason, status: 403).closesConversation)
            XCTAssertTrue(MessageRefusal.reasons.contains(reason))
        }
    }

    func testANewDeviceInAGroupIsSaidByWhose() {
        UserDefaults.standard.removeObject(forKey: MessageDeviceBook.key)
        defer { UserDefaults.standard.removeObject(forKey: MessageDeviceBook.key) }
        func device(_ id: String) -> MessageKeys.Device { MessageKeys.Device(device: id, key: id) }
        func book(_ keys: [String: [MessageKeys.Device]]) -> NewDevices? {
            MessageDeviceBook.newDevices(account: 7, group: gid, keys: keys, me: me, own: "own")
        }
        XCTAssertNil(book([me: [device("own")], ana: [device("a1")]]), "nothing the first time")
        XCTAssertNil(book([me: [device("own")], ana: [device("a1")], ben: [device("b1")]]), "someone just added")
        let fresh = book([me: [device("own"), device("m2")], ana: [device("a1"), device("a2")], ben: [device("b1")]])
        XCTAssertEqual(fresh?.who, [ana])
        XCTAssertEqual(fresh?.mine, 1)
        XCTAssertEqual(MessageDeviceBook.theirs(account: 7)[MessagePreviewStore.slot(group: gid, member: ana)], ["a1", "a2"])
    }

    // MARK: - Notifications

    func testAGroupsNotificationOpensTheGroup() {
        let info: [AnyHashable: Any] = ["dm": ["from": ana, "name": "Ana", "message": 7, "group": gid, "group_name": "Lunch"] as [String: Any]]
        let message = MessageNotification(userInfo: info)
        XCTAssertEqual(message, MessageNotification(from: ana, messageID: 7, name: "Ana", group: gid, groupName: "Lunch"))
        XCTAssertEqual(message?.conversation, gid)
        XCTAssertEqual(message?.conversationName, "Lunch")
        XCTAssertEqual(message.map { PushNotice.message($0).route }, .messages(gid))
        XCTAssertEqual(message.flatMap { MessageNotification(userInfo: $0.userInfo) }, message)
        XCTAssertEqual(MessageRetraction(userInfo: ["dm": ["retract": 7, "from": ana, "group": gid] as [String: Any]])?.from, gid)
    }

    func testAGroupsMessageIsReadOnTheDevice() throws {
        let mine = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let theirs = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        func push(for recipient: String) throws -> [AnyHashable: Any] {
            let cipher = try MessageCrypto.seal("lunch?", for: [MessageKeys.Device(device: mine.device, key: mine.publicKey)], from: theirs,
                                                context: MessageCrypto.Context(sender: ana, recipient: recipient, nonce: "nonce-1"))
            return ["dm": ["from": ana, "name": "Ana", "message": 7, "group": gid, "group_name": "Lunch", "cipher": cipher, "nonce": "nonce-1"] as [String: Any]]
        }
        let key = mine.privateKey.rawRepresentation
        let store = MessagePreviewStore(me: me, known: [MessagePreviewStore.slot(group: gid, member: ana): [theirs.device]])
        let group = try push(for: MessageCrypto.groupContext(gid))
        XCTAssertEqual(MessagePreview.body(group, store: store, key: key), "lunch?")
        XCTAssertEqual(MessagePreview.group(group)?.name, "Lunch")
        XCTAssertNil(MessagePreview.body(try push(for: me), store: store, key: key), "one sent to the player alone doesn't pass for the group's")
        let other = MessagePreviewStore(me: me, known: [MessagePreviewStore.slot(group: gid, member: ana): ["another"]])
        XCTAssertNil(MessagePreview.body(group, store: other, key: key))
        let plain: [AnyHashable: Any] = ["dm": ["from": ana, "message": 7, "group": gid] as [String: Any]]
        XCTAssertEqual(MessagePreview.body(plain, said: "hey", store: store, key: key), "Not encrypted: hey")
        XCTAssertNil(MessagePreview.body(plain, said: "Added you to this group.", store: store, key: key))
    }

    func testTheSiteIsToldTheAppShowsGroups() {
        for url in [SiteURLs.appDashboard, SiteURLs.appMessages(device: nil), SiteURLs.appMessages(with: gid), SiteURLs.appMessages(photoIn: 4), SiteURLs.appMessages(search: "hey")] {
            XCTAssertEqual(SiteURLs.queryValue("groups", in: url), "1", url.absoluteString)
        }
        XCTAssertEqual(SiteURLs.queryValue("tag", in: SiteURLs.appMessages(with: gid, tag: "t1")), "t1")
    }
}

// MARK: - Against a site

@MainActor
final class GroupConversationTests: XCTestCase {
    private func start() async -> (AppModel, ConversationModel) {
        MessageKeychain.inMemory = [4444: GroupSite.own.privateKey.rawRepresentation]
        OfflineStore.clear()
        MessageStore.forget()
        GroupSite.reset()
        UserDefaults.standard.set(true, forKey: Preferences.signedInKey)
        let app = AppModel(account: AccountAPI(protocolClasses: [GroupSite.self]))
        let conversation = ConversationModel(playerID: gid, name: "Lunch")
        await conversation.load(app: app)
        return (app, conversation)
    }

    override func tearDown() async throws {
        MessageKeychain.inMemory = nil
        UserDefaults.standard.removeObject(forKey: Preferences.signedInKey)
        UserDefaults.standard.removeObject(forKey: MessageDeviceBook.key)
        OfflineStore.clear()
        MessageStore.forget()
    }

    func testAMessageIsSealedForEveryoneInIt() async throws {
        let (app, conversation) = await start()
        XCTAssertEqual(conversation.messages.map(\.text), ["from ana", "from ben"], "opened with the group's own context")
        XCTAssertEqual(conversation.messages.map { conversation.writer(of: $0) }, ["Ana", "Ben"])
        XCTAssertEqual(conversation.messages.map { conversation.isBlocked($0) }, [false, true])
        XCTAssertFalse(conversation.messages.contains(where: \.untraced))
        XCTAssertEqual(conversation.unreadFrom, 1)
        XCTAssertEqual(conversation.plainLeft, 0, "there was never anything to encrypt later")

        conversation.draft = "to all"
        conversation.send(app: app)
        for _ in 0..<100 where !conversation.pending.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(conversation.pending.isEmpty)
        let sends = GroupSite.posted.filter { $0["action"] == "send" }
        XCTAssertEqual(sends.count, 2, "asked again with Cleo's key, once the site said someone was missing")
        let form = try XCTUnwrap(sends.last)
        XCTAssertEqual(form["groups"], "1")
        XCTAssertNil(form["text"])
        let context = MessageCrypto.Context(sender: me, recipient: MessageCrypto.groupContext(gid), nonce: form["nonce"])
        for who in [ana, ben, cleo] {
            XCTAssertEqual(try MessageCrypto.open(XCTUnwrap(form["cipher"]), with: XCTUnwrap(GroupSite.keys[who]), context: context), "to all")
        }
        let newest = try XCTUnwrap(conversation.messages.last)
        XCTAssertEqual(newest.text, "to all")
        XCTAssertNil(conversation.seenMessageID)
        await conversation.poll(app: app)
        XCTAssertEqual(conversation.group?.members.count, 4, "left out of the answer, as nothing changed since the send")
        XCTAssertEqual(conversation.seenMessageID, newest.id)
        XCTAssertEqual(conversation.readers(of: newest.id).map(\.who), [ana])
    }

    func testAChangeToTheGroupAndLeavingIt() async throws {
        let (app, conversation) = await start()
        let refused = await conversation.change(app: app) { try await $0.removeFromGroup($1, ben) }
        XCTAssertEqual(refused, MessageRefusal.groupText("not_owner"))
        let renamed = await conversation.change(app: app) { try await $0.renameGroup($1, "Dinner") }
        XCTAssertNil(renamed)
        XCTAssertEqual(conversation.title, "Dinner")
        XCTAssertEqual(conversation.group?.name, "Dinner")
        conversation.draft = "half written"
        let left = await conversation.leave(app: app)
        XCTAssertNil(left)
        XCTAssertTrue(conversation.removed)
        XCTAssertEqual(app.removedConversation, gid)
        XCTAssertEqual(MessageDrafts.load(gid), "")
    }
}

/// A group of the viewer, Ana and Ben (blocked), where Cleo is added just before the viewer's first message.
private final class GroupSite: URLProtocol {
    nonisolated(unsafe) static var posted: [[String: String]] = []
    nonisolated(unsafe) static var name = "Lunch"
    nonisolated(unsafe) static var sent: [[String: Any]] = []
    nonisolated(unsafe) static var joined = false
    static let keys = [ana: key(), ben: key(), cleo: key()]
    static let own = key()

    private static func key() -> MessageCrypto.DeviceKey { MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey()) }

    static func reset() {
        posted = []
        name = "Lunch"
        sent = []
        joined = false
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private static var group: [String: Any] {
        func member(_ id: String, _ name: String, blocked: Bool = false) -> [String: Any] {
            ["id": id, "username": name, "relation": "friends", "me": id == me, "owner": id == ana, "blocked": blocked, "has_keys": true]
        }
        let members = [member(me, "me"), member(ana, "Ana"), member(ben, "Ben", blocked: true)] + (joined ? [member(cleo, "Cleo")] : [])
        var listed: [String: Any] = [:]
        for (id, key) in keys where joined || id != cleo { listed[id] = [["device": key.device, "key": key.publicKey]] }
        listed[me] = [["device": own.device, "key": own.publicKey]]
        return ["id": gid, "name": name, "state": "member", "owner": ana, "count": members.count, "max": 20, "tag": "\(name)\(joined)",
                "members": members, "keys": listed]
    }

    private static var change: [String: Any] {
        ["ok": true, "api": 1, "with": ["id": gid, "username": name, "relation": "group"] as [String: Any], "group": group, "can_message": true, "reason": NSNull()]
    }

    private static func message(_ id: Int, _ text: String, from sender: String) -> [String: Any] {
        let context = MessageCrypto.Context(sender: sender, recipient: MessageCrypto.groupContext(gid), nonce: "nonce-site-\(id)")
        let cipher = (try? MessageCrypto.seal(text, for: [MessageKeys.Device(device: own.device, key: own.publicKey)], from: keys[sender], context: context)) ?? "{}"
        return ["id": id, "from_me": false, "sender": sender, "cipher": cipher, "nonce": "nonce-site-\(id)", "sent": 1_764_147_600, "read": false, "blocked": sender == ben]
    }

    private static func answer(_ url: URL, _ form: [String: String]) -> (Int, [String: Any]) {
        switch form["action"] {
        case "register_key": return (200, ["ok": true, "api": 1, "device": own.device])
        case "send":
            if !joined {
                joined = true
                return (409, change.merging(["ok": false, "reason": "keys_changed"] as [String: Any]) { $1 })
            }
            let message: [String: Any] = ["id": 3, "from_me": true, "sender": me, "cipher": form["cipher"] ?? "{}", "nonce": form["nonce"] ?? "", "sent": 1_764_147_600]
            sent = [message]
            return (200, ["ok": true, "api": 1, "message": message])
        case "group_remove": return (403, ["ok": false, "api": 1, "reason": "not_owner"])
        case "group_rename":
            name = form["name"] ?? ""
            return (200, change)
        case "group_leave": return (200, ["ok": true, "api": 1, "unread": 0])
        case .some: return (200, ["ok": true, "api": 1])
        case nil: break
        }
        guard url.path().hasSuffix("/messages.php") else {
            let settings = ["publicaccount": 1, "starsign": 1, "allownf": 1, "analytics": 1, "theme": 0, "promoemails": 0, "otheremails": 0, "recapemails": 0, "newsignins": 1]
            return (200, ["ok": true, "api": 1, "account": ["id": 4444, "username": "me"] as [String: Any], "settings": settings, "csrf": "t"])
        }
        guard SiteURLs.queryValue("with", in: url) != nil else {
            return (200, ["ok": true, "api": 1, "conversations": [] as [Any], "unread": 0, "me": me, "csrf": "t"])
        }
        let after = Int(SiteURLs.queryValue("after", in: url) ?? "") ?? 0
        var reply = change
        if SiteURLs.queryValue("tag", in: url) == group["tag"] as? String {
            reply["group"] = group.filter { $0.key != "members" && $0.key != "keys" }
        }
        reply["messages"] = ([message(1, "from ana", from: ana), message(2, "from ben", from: ben)] + sent).filter { ($0["id"] as? Int ?? 0) > after }
        reply["seen"] = sent.isEmpty ? [] as [Any] : [["id": ana, "up_to": 3, "at": 1_764_147_700] as [String: Any]]
        reply["e2ee"] = ["on": true, "by": NSNull()] as [String: Any]
        reply["now"] = 1_764_147_600
        reply["me"] = me
        reply["csrf"] = "t"
        return (200, reply)
    }

    override func startLoading() {
        guard let url = request.url else { return }
        let form = request.httpMethod == "POST" ? Self.form(request) : [:]
        if request.httpMethod == "POST" { Self.posted.append(form) }
        let (status, body) = Self.answer(url, form)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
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
