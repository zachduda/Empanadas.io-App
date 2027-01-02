import CryptoKit
import Foundation
import UIKit
import WebKit

extension AccountAPI {
    func conversations(before: Int? = nil) async throws -> Inbox {
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appMessages(device: messageKey?.key.device, before: before)))
        var inbox = try await Self.decodeOffMain(Inbox.self, Self.messagesBody(data, status: response.statusCode))
        try noteMe(inbox.me, csrf: inbox.csrf, asked: generation)
        if inbox.deviceKnown == false { await registerAgain() }
        var key: MessageCrypto.DeviceKey?
        if inbox.conversations.contains(where: { $0.last.cipher != nil }) { key = await readingKey() }
        await preopen(inbox.conversations.compactMap { conversation in
            guard !conversation.last.deleted, !conversation.last.blocked, let cipher = conversation.last.cipher,
                  let ctx = context(of: conversation.last, partner: PlayerID.raw(conversation.with.playerID) ?? "") else { return nil }
            return (cipher, ctx)
        }, key: key)
        for index in inbox.conversations.indices {
            let last = inbox.conversations[index].last
            guard !last.deleted, !last.blocked, let cipher = last.cipher else { continue }
            let partner = PlayerID.raw(inbox.conversations[index].with.playerID) ?? ""
            let ctx = context(of: last, partner: partner)
            if let opened = openMessage(cipher, key: key, context: ctx),
               last.fromMe || !untracedPreview(cipher, slot: slot(cipher, ctx), late: opened.resealed, resealed: last.resealed, partner: partner,
                                               sender: last.sender, own: key?.device) {
                inbox.conversations[index].last.preview = MessageText.line(opened.text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            } else {
                inbox.conversations[index].last.preview = String(localized: "\u{1F512} Encrypted message")
            }
        }
        return inbox
    }

    func thread(with playerID: String, before: Int? = nil, after: Int? = nil, since: Date? = nil, around: Int? = nil,
                peek: Bool = false) async throws -> MessageThread {
        let raw = try Self.uuidField(playerID)
        let generation = OfflineStore.generation
        let tag = conversationGroups[raw].flatMap { $0.isWhole ? $0.tag : nil }
        let url = SiteURLs.appMessages(with: playerID, before: before, after: after, since: since, around: around, peek: peek,
                                       device: messageKey?.key.device, tag: tag)
        let (data, response) = try await sendNative(URLRequest(url: url))
        let body = try Self.messagesBody(data, status: response.statusCode)
        var thread = try await Self.decodeOffMain(MessageThread.self, body)
        var pages = 0
        while thread.changedMore, let lowest = thread.changed.map(\.id).filter({ $0 > 0 }).min(), pages < 20 {
            pages += 1
            let next = SiteURLs.appMessages(with: playerID, after: after, since: since, device: messageKey?.key.device, changedBefore: lowest, tag: tag)
            let (more, moreResponse) = try await sendNative(URLRequest(url: next))
            let page = try await Self.decodeOffMain(MessageThread.self, Self.messagesBody(more, status: moreResponse.statusCode))
            thread.changed += page.changed
            thread.changedMore = page.changedMore
            thread.group = page.group.map { $0.following(thread.group) }
        }
        try noteMe(thread.me, csrf: thread.csrf, asked: generation)
        if let group = thread.group {
            let known = note(group, raw)
            thread.group = known
            if known.isMember { thread.keys = known.sealedFor(me: me) }
        }
        conversationKeys[raw] = thread.keys
        conversationE2ee[raw] = thread.e2ee.on
        if thread.e2ee.on, let account = bookAccount { MessageDeviceBook.setEncrypted(true, account: account, player: raw) }
        if let restore = thread.restore { conversationAsks[raw] = restore.theirs }
        // The site didn't list this device (failed registration, or it forgot it): handed over again so messages are sealed for it.
        if let own = messageKey, thread.deviceKnown == false
            || (!thread.keys.mine.contains(where: { $0.device == own.key.device }) && !lastUnlistedRegister.isFresh(for: 600)) {
            if thread.deviceKnown != false { lastUnlistedRegister = Date() }
            await registerAgain()
        }
        // Only while encryption is on, so a device added while it was off is said once it is on again.
        if thread.e2ee.on, let account = messageKey?.account {
            thread.newDevices = thread.group.map {
                MessageDeviceBook.newDevices(account: account, group: raw, keys: $0.keys, me: me, own: messageKey?.key.device, ownRecovery: ownRecovery)
            } ?? MessageDeviceBook.newDevices(account: account, player: raw, keys: thread.keys, own: messageKey?.key.device, ownRecovery: ownRecovery)
        }
        if thread.e2ee.on { thread.check = check(of: raw) }
        var key: MessageCrypto.DeviceKey?
        if (thread.messages + thread.changed).contains(where: { $0.cipher != nil }) { key = await readingKey() }
        let known = knownDevices(player: raw, keys: thread.keys, own: key?.device)
        await preopen(thread.messages + thread.changed, key: key, partner: raw)
        thread.messages = thread.messages.map { traced(reveal($0, key: key, partner: raw), known: known, partner: raw, own: key?.device) }
        thread.changed = thread.changed.map { traced(reveal($0, key: key, partner: raw), known: known, partner: raw, own: key?.device) }
        if thread.e2ee.on || thread.messages.contains(where: \.encrypted) { MessageSearchIndex.person(player: raw, thread.with) }
        return thread
    }

    /// Newest first, in the conversation `with` or all of them. `before`: the last page's `next`. Its `encrypted` says which conversations to search on this device (MessageSearchIndex).
    func searchMessages(_ text: String, with playerID: String? = nil, before: Int? = nil) async throws -> MessageSearch {
        let q = MessageText.cleaned(text)
        guard !q.isEmpty else { throw MessageRefusal(reason: "invalid") }
        let generation = OfflineStore.generation
        let url = SiteURLs.appMessages(search: q, with: playerID.flatMap(PlayerID.raw), before: before, device: messageKey?.key.device)
        let (data, response) = try await sendNative(URLRequest(url: url))
        let answer = try Self.decode(MessageSearch.self, Self.messagesBody(data, status: response.statusCode))
        try noteMe(answer.me, csrf: answer.csrf, asked: generation)
        return answer
    }

    /// The devices seen so far on each side of a conversation.
    private struct KnownDevices {
        var mine: Set<String>
        /// Empty in a group, where each has their own in `members`.
        var theirs: Set<String> = []
        var members: [String: Set<String>]?

        func of(_ sender: String?) -> Set<String> { members.map { $0[sender ?? ""] ?? [] } ?? theirs }
    }

    /// `own`: this device's, which is one of the player's.
    private func knownDevices(player raw: String, keys: MessageKeys, own: String?) -> KnownDevices {
        if let group = conversationGroups[raw] { return knownDevices(group: raw, group.devices, own: own, listed: keys.mine) }
        let book = bookAccount.map { MessageDeviceBook.known(account: $0, player: raw) }
        var mine = Set(keys.mine.map(\.device) + (book?.mine ?? []))
        if let own { mine.insert(own) }
        return KnownDevices(mine: mine, theirs: Set(keys.theirs.map(\.device) + (book?.theirs ?? [])))
    }

    private func knownDevices(group raw: String, _ seen: [String: Set<String>], own: String?, listed: [MessageKeys.Device] = []) -> KnownDevices {
        let book = bookAccount.map { MessageDeviceBook.known(account: $0, group: raw) }
        let members = seen.merging((book?.who ?? [:]).mapValues(Set.init)) { $0.union($1) }
        var mine = (me.flatMap { members[$0] } ?? []).union((book?.mine ?? []) + listed.map(\.device))
        if let own { mine.insert(own) }
        return KnownDevices(mine: mine, members: members)
    }

    /// Words said to be theirs but sealed on a device this one hasn't seen aren't shown in the inbox; the conversation says why. `sender`: in a group, whose.
    private func untracedPreview(_ cipher: String, slot: String, late: Bool, resealed: Bool, partner: String, sender: String?, own: String?) -> Bool {
        let known = sender == nil ? knownDevices(player: partner, keys: MessageKeys(), own: own)
            : knownDevices(group: partner, conversationGroups[partner]?.devices ?? [:], own: own)
        let theirs = known.of(sender)
        guard !theirs.isEmpty else { return false }
        let who = signersOf(cipher, slot: slot, device: own)
        if let granter = who.granter, !known.mine.contains(granter), !known.theirs.contains(granter) { return true }
        guard let sealer = who.sealer else { return true }
        return !(theirs.contains(sealer) || (resealed && !late && known.mine.contains(sealer)))
    }

    /// Sealed on a device that isn't one of its sender's (or a v1 envelope, which doesn't say) is untraced.
    private func traced(_ message: DirectMessage, known: KnownDevices, partner: String, own: String?) -> DirectMessage {
        var out = message
        guard let cipher = out.cipher, !out.sealed, !out.deleted, out.kind == nil else { return out }
        let who = signersOf(cipher, slot: slot(cipher, context(of: out, partner: partner)), device: own)
        if let sealer = who.sealer {
            out.untraced = out.resealed && !out.late
                ? !(known.mine.contains(sealer) || known.theirs.contains(sealer))
                : !(out.fromMe ? known.mine : known.of(out.sender)).contains(sealer)
        } else {
            out.untraced = true
        }
        // A grant comes from one of this player's own devices (or recovery key), or one of the other player's sending their copy.
        if let granter = who.granter, !known.mine.contains(granter), !known.theirs.contains(granter) {
            out.untraced = true
        }
        return out
    }

    /// Remembers a group as the site just had it, and returns all that is known of it.
    @discardableResult
    private func note(_ group: MessageGroup, _ raw: String) -> MessageGroup {
        let known = group.following(conversationGroups[raw])
        conversationGroups[raw] = known
        if known.isMember { conversationKeys[raw] = known.sealedFor(me: me) }
        // For the names beside what a search finds.
        if group.isWhole { for person in known.people.values { MessageSearchIndex.person(player: person.raw, person) } }
        return known
    }

    /// `asked`: OfflineStore.generation when it was asked for. One that comes after a sign-out goes no further: it would bring the old account's token, files and message key back.
    private func noteMe(_ uuid: String?, csrf: String, asked generation: Int) throws {
        guard generation == OfflineStore.generation else { throw CancellationError() }
        remember(csrf, asked: generation)
        if let uuid, uuid.count == 32, uuid.allSatisfy(\.isHexDigit) {
            me = uuid.lowercased()
            MessageStore.noteOwner(uuid)
        }
    }

    private func registerAgain() async {
        guard keyTask == nil, !lastRegisterAgain.isFresh(for: Self.registerAgainEvery) else { return }
        lastRegisterAgain = Date()
        dropMessageKey()
        _ = try? await ownMessageKey()
    }

    /// The signed-in account's id: the message key's when it is loaded, rather than fetching the whole account for it.
    func accountID() async throws -> Int {
        if let account = messageKey?.account { return account }
        return try await snapshot().account.id
    }

    /// Whose device book to ask: known before the key is loaded (a reply from a notification).
    var bookAccount: Int? { messageKey?.account ?? MessageKeychain.sessionAccount }

    /// Which a v2 or v3 envelope must have been sealed as. `sender`: who wrote it, which only a group's message names; `partner` is then the group. Nothing from before v3 was in one.
    func context(fromMe: Bool, partner: String, nonce: String?, sent: Date?, sender: String? = nil) -> MessageCrypto.Context? {
        guard let me, !partner.isEmpty else { return nil }
        if let sender {
            return MessageCrypto.Context(sender: fromMe ? me : sender, recipient: MessageCrypto.groupContext(partner), nonce: nonce)
        }
        return MessageCrypto.Context(sender: fromMe ? me : partner, recipient: fromMe ? partner : me, nonce: nonce, sent: sent)
    }

    private func context(of message: DirectMessage, partner: String) -> MessageCrypto.Context? {
        context(fromMe: message.fromMe, partner: partner, nonce: message.nonce, sent: message.sent, sender: message.sender)
    }

    private func context(of last: Conversation.Last, partner: String) -> MessageCrypto.Context? {
        context(fromMe: last.fromMe, partner: partner, nonce: last.nonce, sent: last.sent, sender: last.sender)
    }

    private func follow(_ message: DirectMessage, partner: String) {
        guard message.kind == nil, message.nonce != nil, message.id > newest[partner]?[message.fromMe]?.id ?? 0,
              let ctx = context(of: message, partner: partner) else { return }
        newest[partner, default: [:]][message.fromMe] = (message.id, MessageCrypto.reference(ctx))
    }

    private func stamp(for playerID: String) -> MessageCrypto.Stamp {
        MessageCrypto.Stamp(time: UInt32(clamping: Int(Date().timeIntervalSince1970)),
                            own: newest[playerID]?[true]?.reference ?? 0, other: newest[playerID]?[false]?.reference ?? 0)
    }

    /// `plainOk`: sent as plain text even though this conversation was encrypted here before (refused "encryption_off" otherwise). `photo`: the site's id for it (uploadPhoto) and what opens it.
    func sendMessage(to playerID: String, text: String, nonce: String, replyTo: Int? = nil, plainOk: Bool = false,
                     photo: (id: String, opens: MessageCrypto.Photo)? = nil) async throws -> SentMessage {
        let to = try Self.uuidField(playerID)
        let body = MessageText.cleaned(text)
        guard MessageText.isVisible(body) else { throw MessageRefusal(reason: "empty") }
        let nonce = MessageText.isNonce(nonce) ? nonce : MessageText.nonce()
        guard MessageText.length(body) <= MessageText.maxLength else { throw MessageRefusal(reason: "too_long") }
        var fields = [("action", "send"), ("to", to), ("nonce", nonce)]
        if let replyTo, replyTo > 0 { fields.append(("reply_to", String(replyTo))) }
        if let photo { fields.append(("photo", photo.id)) }
        let reply = try await wordsPost(to, text: body, fields: fields, seal: photo != nil, nonce: nonce, plainOk: plainOk, photo: photo?.opens)
        var sent = try Self.decode(SentMessage.self, reply)
        let key = sent.message.cipher == nil ? nil : await readingKey()
        sent.message = reveal(sent.message, key: key, partner: to)
        return sent
    }

    /// Sealed already (MessagePhoto): the site can't read it. Returns the id its message names it by, good for a day.
    func uploadPhoto(_ sealed: Data, to playerID: String) async throws -> String {
        let to = try Self.uuidField(playerID)
        let boundary = "photo-" + MessageText.nonce()
        let reply = try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.appMessages)
            request.httpMethod = "POST"
            request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.multipartBody([("action", "photo"), ("to", to), ("groups", "1"), ("csrf", csrf)], file: "photo", sealed, boundary: boundary)
            let (data, response) = try await self.sendNative(request)
            return try Self.messagesBody(data, status: response.statusCode)
        }
        return try Self.decode(UploadedPhoto.self, reply).photo
    }

    nonisolated static func multipartBody(_ fields: [(String, String)], file name: String, _ file: Data, boundary: String) -> Data {
        var body = Data()
        for (name, value) in fields {
            body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(name)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        return body + file + Data("\r\n--\(boundary)--\r\n".utf8)
    }

    /// As the site keeps it, for MessagePhoto.open.
    func photo(in messageID: Int) async throws -> Data {
        guard messageID > 0 else { throw MessageRefusal(reason: "not_found") }
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appMessages(photoIn: messageID)))
        guard response.statusCode == 200, Self.nativeReply(data) == nil else {
            _ = try Self.messagesBody(data, status: response.statusCode)
            throw AccountError.unavailable("not a photo")
        }
        return data
    }

    /// POST action=edit, within a minute of sending. `encrypted`: the message was, so the edit is too. `nonce` and `stamp`: the message's own, which the edit keeps.
    func editMessage(_ messageID: Int, with playerID: String, text: String, encrypted: Bool = false,
                     nonce: String? = nil, stamp: MessageCrypto.Stamp? = nil, plainOk: Bool = false) async throws -> DirectMessage {
        let with = try Self.uuidField(playerID)
        guard messageID > 0 else { throw MessageRefusal(reason: "not_found") }
        let body = MessageText.cleaned(text)
        guard MessageText.isVisible(body) else { throw MessageRefusal(reason: "empty") }
        let reply = try await wordsPost(with, text: body, fields: [("action", "edit"), ("message", String(messageID))],
                                        seal: encrypted, nonce: nonce ?? "", plainOk: plainOk,
                                        stamp: stamp ?? MessageCrypto.Stamp(time: UInt32(clamping: Int(Date().timeIntervalSince1970))))
        let message = try Self.decode(ChangedMessage.self, reply).message
        let key = message.cipher == nil ? nil : await readingKey()
        return reveal(message, key: key, partner: with)
    }

    /// POST action=e2ee. This device's key goes first, so there is one to seal for.
    func setEncrypted(_ on: Bool, with playerID: String) async throws -> ConversationEncryption {
        let with = try Self.uuidField(playerID)
        try await ownMessageKey()
        let reply = try await messagesPost([("action", "e2ee"), ("with", with), ("on", on ? "1" : "0")])
        let e2ee = try Self.decode(EncryptionChange.self, reply).e2ee
        conversationE2ee[with] = e2ee.on
        conversationKeys[with] = nil
        if let account = messageKey?.account { MessageDeviceBook.setEncrypted(e2ee.on, account: account, player: with) }
        return e2ee
    }

    /// One batch of what this player sent as plain text before encryption, sealed here as a reseal (r: 1) for every device of both; the site takes each only if the message key it is sent with opens it to the words it has. `after`: past the ones it wouldn't take. The caller asks again until `done`.
    func sealHistory(with playerID: String, after: Int = 0) async throws -> HistorySealing {
        let raw = try Self.uuidField(playerID)
        let generation = OfflineStore.generation
        let key = try await ownMessageKey()
        var components = URLComponents(url: SiteURLs.appMessages(with: playerID, device: key.device), resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "plain", value: "1"), URLQueryItem(name: "after", value: String(max(0, after)))]
        let (data, response) = try await sendNative(URLRequest(url: components.url!))
        let batch = try Self.decode(PlainBatch.self, Self.messagesBody(data, status: response.statusCode))
        try noteMe(batch.me, csrf: batch.csrf, asked: generation)
        conversationKeys[raw] = batch.keys
        conversationE2ee[raw] = batch.e2ee.on
        guard batch.e2ee.on, let last = batch.plain.last?.id else {
            return HistorySealing(plainLeft: batch.plainLeft, after: after, done: true)
        }
        let recipients = batch.keys.all + [MessageKeys.Device(device: key.device, key: key.publicKey)]
        let work = batch.plain.compactMap { message -> (id: Int, text: String, context: MessageCrypto.Context)? in
            guard message.fromMe, let ctx = context(of: message, partner: raw) else { return nil }
            return (message.id, message.text, ctx)
        }
        let epoch = keyEpoch
        let resealed = await Task.detached(priority: .utility) {
            work.compactMap { item -> (id: Int, cipher: String, key: String, context: MessageCrypto.Context, got: MessageCrypto.Opened)? in
                guard let made = try? MessageCrypto.reseal(item.text, for: recipients, from: key, context: item.context),
                      let got = try? MessageCrypto.opening(made.cipher, with: key, context: item.context), got.franking != nil else { return nil }
                return (item.id, made.cipher, made.key, item.context, got)
            }
        }.value
        guard epoch == keyEpoch, !Task.isCancelled else { throw CancellationError() }
        var items: [[String: Any]] = []
        for made in resealed {
            keep(made.got, in: Self.openedKey(made.cipher, made.context))
            items.append(["id": made.id, "cipher": made.cipher, "key": made.key])
        }
        guard !items.isEmpty else { return HistorySealing(plainLeft: batch.plainLeft, after: last, done: false) }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: items), as: UTF8.self)
        let reply = try Self.decode(SealedHistory.self, try await messagesPost([("action", "seal_history"), ("with", raw), ("items", json)]))
        conversationKeys[raw] = reply.keys
        let again = reply.refused.values.contains("keys_changed")
        return HistorySealing(plainLeft: reply.plainLeft, after: again ? after : last, done: reply.plainLeft == 0)
    }

    func react(to messageID: Int, with playerID: String, emoji: String) async throws -> DirectMessage {
        let with = try Self.uuidField(playerID)
        guard messageID > 0 else { throw MessageRefusal(reason: "not_found") }
        let reply = try await messagesPost([("action", "react"), ("message", String(messageID)), ("emoji", emoji)])
        let message = try Self.decode(ChangedMessage.self, reply).message
        guard message.cipher != nil else { return message }
        return reveal(message, key: await readingKey(), partner: with)
    }

    func setTyping(_ on: Bool, to playerID: String) async throws {
        let with = try Self.uuidField(playerID)
        _ = try await messagesPost([("action", "typing"), ("with", with), ("on", on ? "1" : "0")])
    }

    func deleteMessage(_ messageID: Int) async throws -> DirectMessage {
        guard messageID > 0 else { throw MessageRefusal(reason: "not_found") }
        let reply = try await messagesPost([("action", "delete"), ("message", String(messageID))])
        let message = try Self.decode(ChangedMessage.self, reply).message
        MessageSearchIndex.remove(id: message.id)
        return message
    }

    /// nil leaves one as it is.
    func messageSettings(readReceipts: Bool? = nil, typing: Bool? = nil, encrypt: Bool? = nil) async throws -> MessageSettings {
        var fields = [("action", "settings")]
        if let readReceipts { fields.append(("read_receipts", readReceipts ? "1" : "0")) }
        if let typing { fields.append(("typing", typing ? "1" : "0")) }
        if let encrypt { fields.append(("encrypt", encrypt ? "1" : "0")) }
        return try Self.decode(SettingsChange.self, try await messagesPost(fields)).settings
    }

    /// Deletes those already older too. 0 keeps them.
    func setPhotoDays(_ days: Int) async throws -> StorageChange {
        try Self.decode(StorageChange.self, try await messagesPost([("action", "settings"), ("photo_days", String(days))]))
    }

    /// Every photo the viewer sent, for both players.
    func clearPhotos() async throws -> StorageChange {
        try Self.decode(StorageChange.self, try await messagesPost([("action", "clear_photos")]))
    }

    /// Everything the viewer sent, to anyone, for both players, and their inbox emptied.
    func eraseAllMessages() async throws -> StorageChange {
        try Self.decode(StorageChange.self, try await messagesPost([("action", "erase_all")]))
    }

    func forgetMessageKey() async throws {
        var account = messageKey?.account ?? MessageKeychain.sessionAccount
        if account == nil { account = try? await accountID() }
        guard let account else {
            throw HistoryFailure(String(localized: "This \(Self.deviceLabel)'s message key couldn't be found without a connection. Connect to the internet and try again, or choose Sign Out."))
        }
        if let device = messageKey?.key.device ?? MessageKeychain.existing(for: account)?.device {
            do {
                _ = try await messagesPost([("action", "forget_key"), ("device", device)])
            } catch AccountError.signedOut {
                // No session left to ask with, and this device's copy still goes.
            } catch {
                throw HistoryFailure(String(localized: "Empanadas.io couldn't be told to forget this \(Self.deviceLabel)'s message key. Try again, or choose Sign Out."))
            }
        }
        MessageKeychain.forget(account)
        MessagePreviews.forget()
        dropMessageKey()
    }

    /// Handed to the site once a launch so messages are sealed for it; called at sign-in and before anything is opened.
    @discardableResult
    func ownMessageKey() async throws -> MessageCrypto.DeviceKey {
        if let messageKey { return messageKey.key }
        // One registration at a time: launch, the inbox and each conversation all ask, and each would otherwise fetch the account and register again.
        if let keyTask { return try await keyTask.value }
        let epoch = keyEpoch
        let task = Task { () throws -> MessageCrypto.DeviceKey in
            let account = try await self.snapshot().account.id
            guard let key = MessageKeychain.key(for: account) else { throw AccountError.unavailable("no message key") }
            if epoch == self.keyEpoch { MessageKeychain.sessionAccount = account }
            _ = try await self.messagesPost([("action", "register_key"), ("public_key", key.publicKey), ("label", Self.deviceLabel)])
            guard epoch == self.keyEpoch else { throw CancellationError() }
            self.messageKey = (account, key)
            MessagePreviews.sync()
            return key
        }
        keyTask = task
        defer { if epoch == keyEpoch { keyTask = nil } }
        return try await task.value
    }

    /// What opens messages here. Handing the key to the site can fail (a dropped connection, a busy site) without making anything unreadable: the one this session already uses still opens them.
    private func readingKey() async -> MessageCrypto.DeviceKey? {
        if let key = try? await ownMessageKey() { return key }
        return bookAccount.flatMap { MessageKeychain.existing(for: $0) }
    }

    func dropMessageKey() {
        messageKey = nil
        signers = [:]
        keyEpoch += 1
        keyTask = nil
    }

    static var deviceLabel: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }

    /// In a question, as in "Remove This Device?".
    static var unnamedDevice: String { String(localized: "This Device (in a question)", defaultValue: "This Device") }

    /// The words opened so far (and what goes with them), at openedLimit or on a memory warning: opened again as they are needed. `franked`, what a report of a message on screen needs, keeps its newest.
    func letGoOfOpened() {
        opened = [:]
        signers = [:]
        if franked.count > Self.openedLimit / 2 {
            let keep = Set(franked.keys.sorted(by: >).prefix(Self.openedLimit / 2))
            franked = franked.filter { keep.contains($0.key) }
        }
    }

    func forgetMessages() {
        dropMessageKey()
        MessageKeychain.sessionAccount = nil
        MessagePreviews.forget()
        conversationKeys = [:]
        conversationE2ee = [:]
        conversationGroups = [:]
        newest = [:]
        conversationAsks = [:]
        historyJob = nil
        ownRecovery = []
        lastRegisterAgain = .distantPast
        lastUnlistedRegister = .distantPast
        opened = [:]
        franked = [:]
        signers = [:]
        me = nil
    }

    private static func openedKey(_ cipher: String, _ context: MessageCrypto.Context) -> String {
        cipher + "|" + context.sender + "|" + context.recipient + "|" + context.nonce + (context.takesOld ? "|old" : "")
    }

    /// openMessage's key for it: by context when there is one.
    func slot(_ cipher: String, _ context: MessageCrypto.Context?) -> String {
        context.map { Self.openedKey(cipher, $0) } ?? cipher + "|"
    }

    private func signersOf(_ cipher: String, slot: String, device: String?) -> MessageCrypto.Signers {
        if let known = signers[slot] { return known }
        let found = MessageCrypto.signers(cipher, device: device)
        signers[slot] = found
        return found
    }

    /// Keyed by envelope and what it was opened as: an edit is a new envelope, and the same envelope said to be something else is opened again.
    private func openMessage(_ cipher: String, key: MessageCrypto.DeviceKey?, context: MessageCrypto.Context?) -> MessageCrypto.Opened? {
        let slot = slot(cipher, context)
        if let known = opened[slot] { return known }
        guard let key, let got = try? MessageCrypto.opening(cipher, with: key, context: context) else { return nil }
        keep(got, in: slot)
        return got
    }

    func keep(_ got: MessageCrypto.Opened, in slot: String) {
        if opened.count >= Self.openedLimit { letGoOfOpened() }
        opened[slot] = got
    }

    /// A page of encrypted messages is opened off the main thread, so a first load doesn't hold up scrolling and taps; what `reveal` then asks for is already in `opened`. A few are not worth the hop.
    private func preopen(_ messages: [DirectMessage], key: MessageCrypto.DeviceKey?, partner: String) async {
        await preopen(messages.compactMap { message in
            guard !message.deleted, let cipher = message.cipher,
                  let ctx = context(of: message, partner: partner) else { return nil }
            return (cipher, ctx)
        }, key: key)
    }

    private func preopen(_ envelopes: [(cipher: String, context: MessageCrypto.Context)], key: MessageCrypto.DeviceKey?) async {
        guard let key else { return }
        let epoch = keyEpoch
        var seen = Set<String>()
        var work: [(slot: String, cipher: String, context: MessageCrypto.Context)] = []
        for (cipher, ctx) in envelopes {
            let slot = Self.openedKey(cipher, ctx)
            if opened[slot] == nil, seen.insert(slot).inserted { work.append((slot, cipher, ctx)) }
        }
        guard work.count > 3 else { return }
        let batch = work
        let device = key.device
        let results = await Task.detached(priority: .userInitiated) {
            batch.compactMap { item -> (String, MessageCrypto.Opened, MessageCrypto.Signers)? in
                guard let got = try? MessageCrypto.opening(item.cipher, with: key, context: item.context) else { return nil }
                return (item.slot, got, MessageCrypto.signers(item.cipher, device: device))
            }
        }.value
        // Signed out meanwhile: none of it is kept.
        guard epoch == keyEpoch else { return }
        // Made room for the whole page at once, so none of it is let go of before it is shown (and opened again on the main thread).
        if opened.count + results.count > Self.openedLimit { letGoOfOpened() }
        for (slot, got, who) in results {
            keep(got, in: slot)
            signers[slot] = who
        }
    }

    private func reveal(_ message: DirectMessage, key: MessageCrypto.DeviceKey?, partner: String) -> DirectMessage {
        var out = message
        follow(out, partner: partner)
        if out.deleted { MessageSearchIndex.remove(id: out.id) }
        guard !out.deleted, let cipher = out.cipher else { return out }
        let ctx = context(of: out, partner: partner)
        if let got = openMessage(cipher, key: key, context: ctx) {
            out.text = got.text
            out.late = got.resealed
            out.sealed = false
            out.photo = got.photo
            out.photoBroken = got.photoBroken
            out.stamp = got.stamp
            if ctx != nil, out.id > 0, got.franking != nil { franked[out.id] = got }
            if out.kind == nil, !out.blocked { MessageSearchIndex.add(player: partner, message: out) }
        } else {
            out.text = ""
            out.sealed = true
            if key != nil { MessageSearchIndex.unreadable(player: partner, id: out.id) }
        }
        return out
    }

    private func wordsPost(_ playerID: String, text: String, fields: [(String, String)], seal: Bool = false, nonce: String = "",
                           plainOk: Bool = false, photo: MessageCrypto.Photo? = nil, stamp: MessageCrypto.Stamp? = nil) async throws -> Data {
        var seal = seal
        if me == nil || conversationE2ee[playerID] == nil
            || ((seal || conversationE2ee[playerID] == true) && conversationKeys[playerID] == nil) {
            _ = try await thread(with: playerID, after: Int(Int32.max))
        }
        for _ in 0..<3 {
            var form = fields + [("text", text)]
            if seal || conversationE2ee[playerID] == true {
                let key = try await ownMessageKey()
                let own = MessageKeys.Device(device: key.device, key: key.publicKey)
                guard let me else { throw AccountError.unavailable("no account uuid") }
                if case .changed = check(of: playerID) { throw MessageRefusal(reason: "devices_changed") }
                let cipher: String
                do {
                    let recipient = conversationGroups[playerID] == nil ? playerID : MessageCrypto.groupContext(playerID)
                    cipher = try MessageCrypto.seal(text, for: (conversationKeys[playerID] ?? MessageKeys()).all + [own], from: key,
                                                    context: MessageCrypto.Context(sender: me, recipient: recipient, nonce: nonce), photo: photo,
                                                    stamp: stamp ?? self.stamp(for: playerID))
                } catch {
                    throw MessageRefusal(reason: "no_keys")
                }
                form = fields + [("cipher", cipher)]
            }
            let plain = !(seal || conversationE2ee[playerID] == true)
            let account = bookAccount
            if plain, !plainOk, let account, MessageDeviceBook.wasEncrypted(account: account, player: playerID) {
                throw MessageRefusal(reason: "encryption_off")
            }
            do {
                let reply = try await messagesPost(form)
                if plain, let account { MessageDeviceBook.setEncrypted(false, account: account, player: playerID) }
                return reply
            } catch let refusal as MessageRefusal where refusal.group != nil {
                // messagesPost took the group as it is now, its keys with it.
                guard refusal.reason == "keys_changed" else { throw refusal }
            } catch let refusal as MessageRefusal
                where (refusal.reason == "keys_changed" || refusal.reason == "encryption_required") && refusal.keys != nil {
                conversationKeys[playerID] = refusal.keys
                if let e2ee = refusal.e2ee { conversationE2ee[playerID] = e2ee.on }
                if refusal.sealed { seal = true }
            }
        }
        throw MessageRefusal(reason: "keys_changed", inGroup: conversationGroups[playerID] != nil)
    }

    /// Returns the unread count across every conversation, when the site says.
    @discardableResult
    func markMessagesRead(from playerID: String, upTo: Int? = nil) async throws -> Int? {
        let with = try Self.uuidField(playerID)
        var fields = [("action", "read"), ("with", with)]
        if let upTo, upTo > 0 { fields.append(("up_to", String(upTo))) }
        let reply = try await messagesPost(fields)
        return Self.unreadCount(reply)
    }

    /// Until it is opened, read or sent in. Theirs to see alone: no message in it becomes unread. Returns the unread count, when the site says.
    func markConversationUnread(_ playerID: String) async throws -> Int? {
        let with = try Self.uuidField(playerID)
        return Self.unreadCount(try await messagesPost([("action", "unread"), ("with", with)]))
    }

    /// Blocking also ends the friendship; neither can message the other or send a friend request, and they aren't told. Returns the unread count, when the site says.
    @discardableResult
    func setBlocked(_ playerID: String, _ blocked: Bool) async throws -> Int? {
        let with = try Self.uuidField(playerID)
        let reply = try await messagesPost([("action", blocked ? "block" : "unblock"), ("with", with)])
        return Self.unreadCount(reply)
    }

    /// Viewer only, for a while or until turned off (`nil` unmutes). Its messages still count as unread.
    func muteConversation(_ playerID: String, for length: MuteLength?) async throws -> ConversationMute? {
        let with = try Self.uuidField(playerID)
        let reply = try await messagesPost([("action", "mute"), ("with", with), ("for", length?.field ?? "0")])
        return try Self.decode(MuteChange.self, reply).muted
    }

    /// Marked read until a newer message or it is opened again. `deleteMine` also deletes everything they sent in it, for both.
    func hideConversation(_ playerID: String, deleteMine: Bool) async throws -> Int? {
        let with = try Self.uuidField(playerID)
        let reply = try await messagesPost([("action", "hide"), ("with", with), ("delete", deleteMine ? "1" : "0")])
        if deleteMine { MessageSearchIndex.removeMine(player: with) }
        return Self.unreadCount(reply)
    }

    /// The site can't read an encrypted one: the report carries it as this device opened it.
    func reportMessage(_ message: DirectMessage, from playerID: String, reason: ReportReason, note: String) async throws {
        guard message.id > 0 else { throw MessageRefusal(reason: "not_found") }
        let with = try Self.uuidField(playerID)
        let note = MessageText.prefix(MessageText.cleaned(note), scalars: 500)
        let isOpen = message.encrypted && !message.sealed && !message.deleted
        // One kept from before this launch is opened again, for what proves its words.
        if isOpen, franked[message.id] == nil, let key = await readingKey() { _ = reveal(message, key: key, partner: with) }
        let sealed = franked[message.id]
        var fields = [("action", "report"), ("message", String(message.id)), ("reason", reason.rawValue), ("note", note),
                      ("text", sealed?.words ?? (isOpen ? MessageText.prefix(MessageText.cleaned(message.text), scalars: MessageText.maxLength) : "")),
                      ("franking", sealed?.franking ?? "")]
        if let photo = sealed?.photo { fields += [("photo_seed", photo.seed), ("photo_info", photo.info)] }
        _ = try await messagesPost(fields)
    }

    func messagesPost(_ fields: [(String, String)]) async throws -> Data {
        do {
            return try await withToken { csrf in
                var request = URLRequest(url: SiteURLs.appMessages)
                request.httpMethod = "POST"
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                request.httpBody = Self.formBody(fields + [("groups", "1"), ("csrf", csrf)])
                let (data, response) = try await self.sendNative(request)
                return try Self.messagesBody(data, status: response.statusCode)
            }
        } catch let caught as MessageRefusal {
            var refusal = caught
            guard let with = fields.first(where: { $0.0 == "with" || $0.0 == "to" })?.1 ?? refusal.group.flatMap({ PlayerID.raw($0.id) }) else { throw refusal }
            if let group = refusal.group { refusal.group = note(group, with) }
            refusal.inGroup = conversationGroups[with] != nil
            throw refusal
        }
    }

    // MARK: - Groups

    /// `nonce`: one made although its answer was lost is found again by it.
    func createGroup(_ members: [String], name: String, nonce: String) async throws -> GroupChange {
        try await changeGroup(nil, [("action", "group_create"), ("members", members.joined(separator: ",")), ("name", name), ("nonce", nonce)])
    }

    /// Friends of the viewer's, in at once.
    func addToGroup(_ id: String, _ members: [String]) async throws -> GroupChange {
        try await changeGroup(id, [("action", "group_add"), ("members", members.joined(separator: ","))])
    }

    /// Its owner's alone to do.
    func removeFromGroup(_ id: String, _ member: String) async throws -> GroupChange {
        try await changeGroup(id, [("action", "group_remove"), ("member", member)])
    }

    /// Blank: called after who is in it.
    func renameGroup(_ id: String, _ name: String) async throws -> GroupChange {
        try await changeGroup(id, [("action", "group_rename"), ("name", name)])
    }

    /// Returns the unread count, when the site says.
    func leaveGroup(_ id: String) async throws -> Int? {
        let with = try Self.uuidField(id)
        let reply = try await messagesPost([("action", "group_leave"), ("with", with)])
        conversationGroups[with] = nil
        conversationKeys[with] = nil
        conversationE2ee[with] = nil
        return Self.unreadCount(reply)
    }

    private func changeGroup(_ id: String?, _ fields: [(String, String)]) async throws -> GroupChange {
        let with = try id.map { [("with", try Self.uuidField($0))] } ?? []
        var change = try Self.decode(GroupChange.self, try await messagesPost(fields + with))
        change.group = note(change.group, change.with.raw)
        conversationE2ee[change.with.raw] = true
        return change
    }
}
