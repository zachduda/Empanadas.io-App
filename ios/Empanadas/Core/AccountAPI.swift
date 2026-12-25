import CryptoKit
import Foundation
import UIKit
import WebKit

struct AccountSettings: Decodable, Equatable {
    var publicaccount: Int
    var starsign: Int
    var allownf: Int
    var analytics: Int
    var theme: Int
    var promoemails: Int
    var otheremails: Int
    var recapemails: Int
    var newsignins: Int
}

struct AccountProfile: Decodable, Equatable {
    var id: Int
    var username: String
    var email: String
    var emailVerified: Bool
    var pendingEmail: String?
    /// Usually a path.
    var pfp: String?
    var pfpSmall: String?
    var hasCustomPfp: Bool
    var createdAt: String?
    var birthday: String?
    var starSign: String?
    /// Lowercased: "google", "github", "discord".
    var connections: [String]
    var twoFactor: Bool
    var passkeys: Int

    enum CodingKeys: String, CodingKey {
        case id, username, email, pfp, birthday, connections, passkeys
        case emailVerified = "email_verified"
        case pendingEmail = "pending_email"
        case pfpSmall = "pfp_small"
        case hasCustomPfp = "has_custom_pfp"
        case createdAt = "created_at"
        case starSign = "star_sign"
        case twoFactor = "two_factor"
    }

    // Lenient: a field the site adds or drops later must not cost the whole Settings screen; only the name is required.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        username = try c.decode(String.self, forKey: .username)
        id = (try? c.decodeIfPresent(Int.self, forKey: .id)) ?? 0
        email = (try? c.decodeIfPresent(String.self, forKey: .email)) ?? ""
        emailVerified = (try? c.decodeIfPresent(Bool.self, forKey: .emailVerified)) ?? false
        pendingEmail = try? c.decodeIfPresent(String.self, forKey: .pendingEmail)
        pfp = try? c.decodeIfPresent(String.self, forKey: .pfp)
        pfpSmall = try? c.decodeIfPresent(String.self, forKey: .pfpSmall)
        hasCustomPfp = (try? c.decodeIfPresent(Bool.self, forKey: .hasCustomPfp)) ?? (pfp != nil)
        createdAt = try? c.decodeIfPresent(String.self, forKey: .createdAt)
        birthday = try? c.decodeIfPresent(String.self, forKey: .birthday)
        starSign = try? c.decodeIfPresent(String.self, forKey: .starSign)
        connections = (try? c.decodeIfPresent([String].self, forKey: .connections)) ?? []
        twoFactor = (try? c.decodeIfPresent(Bool.self, forKey: .twoFactor)) ?? false
        passkeys = (try? c.decodeIfPresent(Int.self, forKey: .passkeys)) ?? 0
    }

    init(username: String, email: String, pfp: String?) {
        id = 0
        self.username = username
        self.email = email
        emailVerified = false
        pendingEmail = nil
        self.pfp = pfp
        pfpSmall = pfp
        hasCustomPfp = pfp != nil
        createdAt = nil
        birthday = nil
        starSign = nil
        connections = []
        twoFactor = false
        passkeys = 0
    }
}

/// GET /v2/app/account.php. Also reads the older /v2/getdata.php?type=app_settings answer (username, email and pfp at the top level) for a site with neither /v2/app/ nor /v2/ios/.
struct AccountSnapshot: Decodable {
    var account: AccountProfile
    let hasBirthday: Bool
    var settings: AccountSettings
    var csrf: String

    var username: String { account.username }
    var email: String { account.email }

    var pictureURL: URL? {
        account.pfp.flatMap { URL(string: $0, relativeTo: SiteURLs.site)?.absoluteURL }
    }

    enum CodingKeys: String, CodingKey {
        case account, settings, csrf
        case username, email, pfp
        case hasBirthday = "has_birthday"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.account) {
            account = try c.decode(AccountProfile.self, forKey: .account)
        } else {
            account = AccountProfile(
                username: try c.decode(String.self, forKey: .username),
                email: (try? c.decodeIfPresent(String.self, forKey: .email)) ?? "",
                pfp: try? c.decodeIfPresent(String.self, forKey: .pfp)
            )
        }
        hasBirthday = (try? c.decodeIfPresent(Bool.self, forKey: .hasBirthday)) ?? false
        settings = try c.decode(AccountSettings.self, forKey: .settings)
        csrf = try c.decode(String.self, forKey: .csrf)
    }
}

enum AccountError: LocalizedError, Equatable {
    case signedOut
    case needsCaptcha
    case rateLimited
    case staleToken
    /// The detail (site's reason or HTTP status) is shown so a report says what went wrong.
    case unavailable(String)
    case server(String)
    case network

    var errorDescription: String? {
        switch self {
        case .signedOut: String(localized: "You've been signed out.")
        case .needsCaptcha: String(localized: "Please complete a quick check first.")
        case .rateLimited: String(localized: "That's a lot at once. Try again in a minute.")
        case .staleToken: String(localized: "Your session needs refreshing. Try again.")
        case .unavailable(let detail): detail.isEmpty
            ? String(localized: "Your account couldn't be loaded.")
            : String(localized: "Your account couldn't be loaded (\(detail)).")
        case .server(let reason): reason.isEmpty ? String(localized: "Something went wrong on our end. Try again!") : reason
        case .network: String(localized: "Couldn't reach Empanadas.io. Check your connection.")
        }
    }
}

struct SignInError: LocalizedError, Equatable {
    /// "expired" (code used, too old or not for this request), "deactivated" (account deleted meanwhile), or the HTTP status of a non-JSON answer.
    let reason: String

    var errorDescription: String? {
        switch reason {
        case "expired": String(localized: "That sign-in took too long or was already used. Try again.")
        case "deactivated": String(localized: "That account was deleted. Contact us if you'd like it back.")
        case "unavailable": String(localized: "Accounts are switched off right now. Try again later.")
        case "rate_limited": String(localized: "That's a lot of tries. Wait a minute and try again.")
        case "attestation_required": String(localized: "We couldn't confirm this is the Empanadas app on a real device. Try again!")
        default: String(localized: "Something went wrong on our end (\(reason)). Try again!")
        }
    }
}

@MainActor
final class AccountAPI {
    private let session: URLSession
    private let cookieStore: WKHTTPCookieStore
    /// Not in tests: on a build machine WebKit may never answer, and every request would wait for it.
    private let sendsCookies: Bool
    private var messageKey: (account: Int, key: MessageCrypto.DeviceKey)?
    private var keyTask: Task<MessageCrypto.DeviceKey, Error>?
    private var keyEpoch = 0
    /// This device's message key, once loaded.
    var ownMessageDevice: String? { messageKey?.key.device }
    private var lastUnlistedRegister = Date.distantPast
    private var conversationKeys: [String: MessageKeys] = [:]
    private var conversationE2ee: [String: Bool] = [:]

    private var opened: [String: String] = [:]

    private var signers: [String: MessageCrypto.Signers] = [:]
    private static let openedLimit = 3000
    private var memoryWatch: Task<Void, Never>?

    private var cookieJar: (cookies: [HTTPCookie], at: Date)?

    private var cookieEpoch = 0
    /// Counts sessions forgotten.
    private var sessionEpoch = 0
    private let cookieWatch = CookieWatch()
    private var lateSlots = Set<String>()

    private var frankedBySlot: [String: (words: String, franking: String)] = [:]
    private var franked: [Int: (words: String, franking: String)] = [:]

    private var me: String?

    private var ownRecovery = Set<String>()
    private var cloudReadyCache: (account: Int, ready: Bool)?
    private var historyJob: HistoryJob?
    /// Counts this device's asks, so a loop waiting on an earlier one leaves a newer one alone.
    private(set) var pairAsked = 0
    private var pairCancelling: Task<Void, Never>?

    private var conversationAsks: [String: MessageRestore.Theirs] = [:]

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
        session = URLSession(configuration: configuration)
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

    func snapshot() async throws -> AccountSnapshot {
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appAccount))
        let reply = Self.nativeReply(data)

        if response.statusCode == 404 && reply == nil {
            return try await legacySnapshot()
        }
        let body = try Self.nativeBody(data, reply: reply, status: response.statusCode)
        let snapshot = try Self.decode(AccountSnapshot.self, body)
        remember(snapshot.csrf)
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
        remember(profile.csrf)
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

    func conversations(before: Int? = nil) async throws -> Inbox {
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appMessages(device: messageKey?.key.device, before: before)))
        var inbox = try await Self.decodeOffMain(Inbox.self, Self.messagesBody(data, status: response.statusCode))
        try noteMe(inbox.me, csrf: inbox.csrf, asked: generation)
        if inbox.deviceKnown == false { await registerAgain() }
        var key: MessageCrypto.DeviceKey?
        if inbox.conversations.contains(where: { $0.last.cipher != nil }) { key = try? await ownMessageKey() }
        await preopen(inbox.conversations.compactMap { conversation in
            guard !conversation.last.deleted, let cipher = conversation.last.cipher,
                  let ctx = context(fromMe: conversation.last.fromMe, partner: PlayerID.raw(conversation.with.playerID) ?? "",
                                    nonce: conversation.last.nonce) else { return nil }
            return (cipher, ctx)
        }, key: key)
        for index in inbox.conversations.indices {
            let last = inbox.conversations[index].last
            guard !last.deleted, let cipher = last.cipher else { continue }
            let partner = PlayerID.raw(inbox.conversations[index].with.playerID) ?? ""
            let ctx = context(fromMe: last.fromMe, partner: partner, nonce: last.nonce)
            if let opened = openMessage(cipher, key: key, context: ctx),
               last.fromMe || !untracedPreview(cipher, slot: slot(cipher, ctx), late: opened.late, resealed: last.resealed, partner: partner) {
                inbox.conversations[index].last.preview = opened.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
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
        let url = SiteURLs.appMessages(with: playerID, before: before, after: after, since: since, around: around, peek: peek,
                                       device: messageKey?.key.device)
        let (data, response) = try await sendNative(URLRequest(url: url))
        let body = try Self.messagesBody(data, status: response.statusCode)
        var thread = try await Self.decodeOffMain(MessageThread.self, body)
        var pages = 0
        while thread.changedMore, let lowest = thread.changed.map(\.id).filter({ $0 > 0 }).min(), pages < 20 {
            pages += 1
            let next = SiteURLs.appMessages(with: playerID, after: after, since: since, device: messageKey?.key.device, changedBefore: lowest)
            let (more, moreResponse) = try await sendNative(URLRequest(url: next))
            let page = try await Self.decodeOffMain(MessageThread.self, Self.messagesBody(more, status: moreResponse.statusCode))
            thread.changed += page.changed
            thread.changedMore = page.changedMore
        }
        try noteMe(thread.me, csrf: thread.csrf, asked: generation)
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
            thread.newDevices = MessageDeviceBook.newDevices(account: account, player: raw, keys: thread.keys, own: messageKey?.key.device,
                                                             ownRecovery: ownRecovery)
        }
        var key: MessageCrypto.DeviceKey?
        if (thread.messages + thread.changed).contains(where: { $0.cipher != nil }) { key = try? await ownMessageKey() }
        let known = knownDevices(player: raw, keys: thread.keys)
        await preopen(thread.messages + thread.changed, key: key, partner: raw)
        thread.messages = thread.messages.map { traced(reveal($0, key: key, partner: raw), known: known, partner: raw) }
        thread.changed = thread.changed.map { traced(reveal($0, key: key, partner: raw), known: known, partner: raw) }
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

    /// Includes this device's own.
    private func knownDevices(player raw: String, keys: MessageKeys) -> (mine: Set<String>, theirs: Set<String>) {
        let book = messageKey.map { MessageDeviceBook.known(account: $0.account, player: raw) }
        var mine = Set(keys.mine.map(\.device) + (book?.mine ?? []))
        if let own = messageKey?.key.device { mine.insert(own) }
        return (mine, Set(keys.theirs.map(\.device) + (book?.theirs ?? [])))
    }

    /// Words said to be theirs but sealed on a device this one hasn't seen aren't shown in the inbox; the conversation says why.
    private func untracedPreview(_ cipher: String, slot: String, late: Bool, resealed: Bool, partner: String) -> Bool {
        let known = knownDevices(player: partner, keys: MessageKeys())
        guard !known.theirs.isEmpty else { return false }
        let who = signersOf(cipher, slot: slot)
        if let granter = who.granter, !known.mine.contains(granter), !known.theirs.contains(granter) { return true }
        guard let sealer = who.sealer else { return true }
        return !(known.theirs.contains(sealer) || (resealed && !late && known.mine.contains(sealer)))
    }

    /// Sealed on a device that isn't one of its sender's (or a v1 envelope, which doesn't say) is untraced.
    private func traced(_ message: DirectMessage, known: (mine: Set<String>, theirs: Set<String>), partner: String) -> DirectMessage {
        var out = message
        guard let cipher = out.cipher, !out.sealed, !out.deleted, out.kind == nil else { return out }
        let who = signersOf(cipher, slot: slot(cipher, context(fromMe: out.fromMe, partner: partner, nonce: out.nonce)))
        if let sealer = who.sealer {
            out.untraced = out.resealed && !out.late
                ? !(known.mine.contains(sealer) || known.theirs.contains(sealer))
                : !(out.fromMe ? known.mine : known.theirs).contains(sealer)
        } else {
            out.untraced = true
        }
        // A grant comes from one of this player's own devices (or recovery key), or one of the other player's sending their copy.
        if let granter = who.granter, !known.mine.contains(granter), !known.theirs.contains(granter) {
            out.untraced = true
        }
        return out
    }

    /// `asked`: OfflineStore.generation when it was asked for. One that comes after a sign-out goes no further: it would bring the old account's token, files and message key back.
    private func noteMe(_ uuid: String?, csrf: String, asked generation: Int) throws {
        guard generation == OfflineStore.generation else { throw CancellationError() }
        remember(csrf)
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

    private var lastRegisterAgain = Date.distantPast
    private static let registerAgainEvery: TimeInterval = 60

    /// The signed-in account's id: the message key's when it is loaded, rather than fetching the whole account for it.
    private func accountID() async throws -> Int {
        if let account = messageKey?.account { return account }
        return try await snapshot().account.id
    }

    /// Whose device book to ask: known before the key is loaded (a reply from a notification).
    private var bookAccount: Int? { messageKey?.account ?? MessageKeychain.sessionAccount }

    /// Which a v2 envelope must have been sealed as.
    private func context(fromMe: Bool, partner: String, nonce: String?) -> MessageCrypto.Context? {
        guard let me, !partner.isEmpty else { return nil }
        return MessageCrypto.Context(sender: fromMe ? me : partner, recipient: fromMe ? partner : me, nonce: nonce)
    }

    /// `plainOk`: sent as plain text even though this conversation was encrypted here before (refused "encryption_off" otherwise).
    func sendMessage(to playerID: String, text: String, nonce: String, replyTo: Int? = nil, plainOk: Bool = false) async throws -> SentMessage {
        let to = try Self.uuidField(playerID)
        let body = MessageText.cleaned(text)
        guard MessageText.isVisible(body) else { throw MessageRefusal(reason: "empty") }
        let nonce = MessageText.isNonce(nonce) ? nonce : MessageText.nonce()
        guard MessageText.length(body) <= MessageText.maxLength else { throw MessageRefusal(reason: "too_long") }
        var fields = [("action", "send"), ("to", to), ("nonce", nonce)]
        if let replyTo, replyTo > 0 { fields.append(("reply_to", String(replyTo))) }
        let reply = try await wordsPost(to, text: body, fields: fields, nonce: nonce, plainOk: plainOk)
        var sent = try Self.decode(SentMessage.self, reply)
        if let cipher = sent.message.cipher {
            if let ctx = context(fromMe: sent.message.fromMe, partner: to, nonce: sent.message.nonce) { opened[Self.openedKey(cipher, ctx)] = body }
            sent.message = reveal(sent.message, key: nil, partner: to)
        }
        return sent
    }

    /// POST action=edit, within a minute of sending. `encrypted`: the message was, so the edit is too. `nonce`: the message's own, which the edit is bound to.
    func editMessage(_ messageID: Int, with playerID: String, text: String, encrypted: Bool = false,
                     nonce: String? = nil, plainOk: Bool = false) async throws -> DirectMessage {
        let with = try Self.uuidField(playerID)
        guard messageID > 0 else { throw MessageRefusal(reason: "not_found") }
        let body = MessageText.cleaned(text)
        guard MessageText.isVisible(body) else { throw MessageRefusal(reason: "empty") }
        let reply = try await wordsPost(with, text: body, fields: [("action", "edit"), ("message", String(messageID))],
                                        seal: encrypted, nonce: nonce ?? "", plainOk: plainOk)
        let message = try Self.decode(ChangedMessage.self, reply).message
        guard let cipher = message.cipher else { return message }
        if let ctx = context(fromMe: message.fromMe, partner: with, nonce: message.nonce) { opened[Self.openedKey(cipher, ctx)] = body }
        return reveal(message, key: nil, partner: with)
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
            guard message.fromMe, let ctx = context(fromMe: true, partner: raw, nonce: message.nonce) else { return nil }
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
        let key = try? await ownMessageKey()
        return reveal(message, key: key, partner: with)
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

    private func dropMessageKey() {
        messageKey = nil
        signers = [:]
        keyEpoch += 1
        keyTask = nil
    }

    static var deviceLabel: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }

    struct HistoryJob {
        let id = UUID()
        var granter: MessageCrypto.DeviceKey
        var target: MessageKeys.Device
        var pair: String?
        /// The other player whose device asked for this player's copy of their conversation (restore_grants).
        var restore: String?
        /// Fills a backup this device made.
        var backup = false
        var before = 0
        var walked = 0
        var total = 0
        var granted = 0
        var unopenable = 0
    }

    struct HistoryProgress: Equatable {
        var granted = 0
        var unopenable = 0
        var walked = 0
        var total = 0
        var done = false
        var received = false
    }

    /// A new device's ask for its history: waiting, sending (another device is sealing it, newest first, done of total so far), done, expired or none.
    struct PairProgress: Equatable {
        var state = "none"
        var done = 0
        var total = 0
        /// Once done: what the approving device sent, and how many it couldn't open itself (nil from one that doesn't say).
        var sent: Int?
        var unopenable: Int?
    }

    struct RecoveryState: Equatable {
        var available = false
        var set = false
        var attemptsLeft: Int?
        var salt: String?
        var iterations: Int?
        /// Also sealed under this account's iCloud Keychain secret.
        var cloud = false
        var device: String?
        /// Passkeys it's also sealed for.
        var passkeys: [BackupPasskey] = []
        /// False once too many wrong PINs locked the PIN out, while a passkey or iCloud Keychain still opens it.
        var pin = false
        /// The player turned the PIN off: a synced passkey restores it instead.
        var pinOff = false
        /// The account's passkeys (credential ids) that can be added.
        var accountPasskeys: [String] = []
        /// This device made it and stopped before all its messages were in it.
        var unfinished = false

        init(available: Bool = false, set: Bool = false, attemptsLeft: Int? = nil, salt: String? = nil, iterations: Int? = nil,
             cloud: Bool = false, device: String? = nil, passkeys: [BackupPasskey] = [], pin: Bool? = nil, pinOff: Bool = false, accountPasskeys: [String] = []) {
            self.available = available
            self.set = set
            self.attemptsLeft = attemptsLeft
            self.salt = salt
            self.iterations = iterations
            self.cloud = cloud
            self.device = device
            self.passkeys = passkeys
            self.pin = pin ?? (set && (attemptsLeft ?? 1) > 0)
            self.pinOff = set && pinOff
            self.accountPasskeys = accountPasskeys
        }

        /// Also sealed under a passkey or iCloud Keychain: too many wrong PINs then only lock the PIN out.
        var otherCopies: Bool { cloud || !passkeys.isEmpty }

        /// What restores it now, in a sentence. Empty: nothing does (its only passkey was taken off the account).
        var restoresText: String {
            let hasPasskeys = !passkeys.isEmpty
            if hasPasskeys && pin { return String(localized: "Your passkey or Backup PIN restores your messages on a new device.") }
            if hasPasskeys { return String(localized: "Your passkey restores your messages on a new device.") }
            if pin { return String(localized: "Your Backup PIN restores your messages on a new device.") }
            if cloud { return String(localized: "iCloud Keychain restores your messages on your Apple devices.") }
            return ""
        }

        init(_ r: [String: Any]) {
            let passkeys = (r["passkeys"] as? [[String: Any]] ?? []).compactMap { p -> BackupPasskey? in
                guard let credential = p["credential"] as? String else { return nil }
                return BackupPasskey(credential: credential, name: p["name"] as? String ?? "",
                                     created: AccountAPI.intValue(p["created"]).map { Date(timeIntervalSince1970: TimeInterval($0)) })
            }
            self.init(available: r["available"] as? Bool ?? false, set: r["set"] as? Bool ?? false,
                      attemptsLeft: AccountAPI.intValue(r["attempts_left"]), salt: r["salt"] as? String,
                      iterations: AccountAPI.intValue(r["iterations"]), cloud: r["cloud"] as? Bool ?? false, device: r["device"] as? String,
                      passkeys: passkeys, pin: r["pin"] as? Bool, pinOff: r["pin_off"] as? Bool ?? false,
                      accountPasskeys: (r["account_passkeys"] as? [Any] ?? []).compactMap { $0 as? String })
        }
    }

    struct BackupPasskey: Equatable, Identifiable {
        var credential: String
        var name: String
        var created: Date?
        var id: String { credential }
    }

    struct HistoryFailure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    struct MessageDevice: Equatable, Identifiable {
        var device: String
        var label: String
        var seen: Date?
        var current: Bool
        var id: String { device }
    }

    struct PairAsk: Equatable {
        var device: String
        var key: String
        var label: String
    }

    private func messagesGet(_ query: [(String, String)]) async throws -> [String: Any] {
        var components = URLComponents(url: SiteURLs.appMessages, resolvingAgainstBaseURL: false)!
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        let (data, response) = try await sendNative(URLRequest(url: components.url!))
        let body = try Self.messagesBody(data, status: response.statusCode)
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }

    private static func object(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    func recoveryState() async throws -> RecoveryState {
        try await ownMessageKey()
        let r = try await messagesGet([("recovery", "1")])["recovery"] as? [String: Any] ?? [:]
        var state = RecoveryState(r)
        if state.set, let account = messageKey?.account, let left = UnfinishedBackup.target(account: account) { state.unfinished = left.device == state.device }
        return state
    }

    private func startBackup(_ granter: MessageCrypto.DeviceKey, _ target: MessageKeys.Device) {
        if let account = messageKey?.account { UnfinishedBackup.set(target, account: account) }
        historyJob = HistoryJob(granter: granter, target: target, backup: true)
    }

    /// Carries on with a backup that stopped part way: historyStep() seals what it doesn't have yet.
    func finishBackup() async throws {
        let key = try await ownMessageKey()
        guard try await recoveryState().unfinished, let account = messageKey?.account, let target = UnfinishedBackup.target(account: account)
        else { throw HistoryFailure(String(localized: "Your backup changed on another device.")) }
        startBackup(key, target)
    }

    /// The player's devices that get encrypted messages, this one first.
    func messageDevices() async throws -> (devices: [MessageDevice], recovery: RecoveryState) {
        let own = try await ownMessageKey().device
        let reply = try await messagesGet([("devices", "1")])
        let r = reply["recovery"] as? [String: Any] ?? [:]
        let recovery = RecoveryState(r)
        let devices = (reply["devices"] as? [[String: Any]] ?? []).compactMap { d -> MessageDevice? in
            guard let device = d["device"] as? String else { return nil }
            return MessageDevice(device: device, label: d["label"] as? String ?? "", seen: Self.intValue(d["seen"]).map { Date(timeIntervalSince1970: TimeInterval($0)) },
                                 current: device == own)
        }
        return (devices.filter(\.current) + devices.filter { !$0.current }, recovery)
    }

    /// Another of the player's devices stops getting encrypted messages. Signing out forgets this one.
    func forgetDevice(_ device: String) async throws {
        let own = try await ownMessageKey().device
        guard device != own else { throw MessageRefusal(reason: "invalid") }
        _ = try await messagesPost([("action", "forget_key"), ("device", device)])
    }

    /// A new recovery key whose private half is sealed under the PIN on this device, and with `iCloud` under this account's iCloud Keychain secret too. Then historyStep() backs up what this device can read.
    /// False when iCloud Keychain was asked for but couldn't be written, so only the PIN locks it.
    @discardableResult
    func setUpRecovery(pin: String, iCloud: Bool = false) async throws -> Bool {
        guard let typed = MessageCrypto.pin(pin) else { throw MessageRefusal(reason: "invalid") }
        let key = try await ownMessageKey()
        let account = try await accountID()
        let secret = iCloud ? MessageCloudKeychain.makeSecret(for: account) : nil
        cloudReadyCache = nil
        let made = try await Task.detached(priority: .userInitiated) { [secret] in
            let made = try MessageCrypto.newRecovery(typed)
            let cloud = try secret.map { try MessageCrypto.cloudFields(made.key, secret: $0) } ?? []
            return (made.key.device, made.key.publicKey, made.request + cloud)
        }.value
        _ = try await messagesPost([("action", "recovery_set")] + made.2)
        if secret == nil { MessageCloudKeychain.forget(account) }
        ownRecovery.insert(made.0)
        startBackup(key, MessageKeys.Device(device: made.0, key: made.1))
        return secret != nil || !iCloud
    }

    @discardableResult
    func changeRecoveryPin(old: String, new: String, iCloud: Bool) async throws -> Bool {
        let state = try await recoveryState()
        guard state.pin else { throw MessageRefusal(reason: "locked", kept: true) }
        return try await rewrapRecovery(try await unlockRecovery(pin: old, state: state), new: new, iCloud: iCloud, state: state)
    }

    /// As changeRecoveryPin(), opened with one of its passkeys instead: no PIN try, so it works once the PIN is locked or forgotten.
    @available(iOS 18.0, *)
    @discardableResult
    func changeRecoveryPinWithPasskey(new: String, iCloud: Bool) async throws -> Bool {
        let state = try await recoveryState()
        return try await rewrapRecovery(try await passkeyRecovery(state), new: new, iCloud: iCloud, state: state)
    }

    private func rewrapRecovery(_ recovery: MessageCrypto.DeviceKey, new: String, iCloud: Bool, state: RecoveryState) async throws -> Bool {
        guard let typed = MessageCrypto.pin(new), typed.count >= MessageCrypto.newPinMin else { throw MessageRefusal(reason: "invalid") }
        let account = try await accountID()
        let secret = iCloud && !state.cloud ? MessageCloudKeychain.makeSecret(for: account) : nil
        let fields = try await Task.detached(priority: .userInitiated) { [secret] in
            try MessageCrypto.rewrapRecovery(recovery, code: typed) + (try secret.map { try MessageCrypto.cloudFields(recovery, secret: $0) } ?? [])
        }.value
        cloudReadyCache = nil
        _ = try await messagesPost([("action", "recovery_set")] + fields + (iCloud ? [] : [("cloud_off", "1")]))
        if !iCloud { MessageCloudKeychain.forget(account) }
        return !iCloud || state.cloud || secret != nil
    }

    func recoveryOff() async throws {
        cloudReadyCache = nil
        _ = try await messagesPost([("action", "recovery_off")])
        if let account = try? await accountID() { MessageCloudKeychain.forget(account) }
    }

    /// pin nil: opened with one of the backup's passkeys instead.
    func cloudBackupOn(pin: String?) async throws {
        let recovery: MessageCrypto.DeviceKey
        if let pin {
            recovery = try await unlockRecovery(pin: pin)
        } else if #available(iOS 18.0, *) {
            recovery = try await passkeyRecovery(try await recoveryState())
        } else {
            throw MessageRefusal(reason: "locked", kept: true)
        }
        let account = try await accountID()
        guard let secret = MessageCloudKeychain.makeSecret(for: account) else { throw HistoryFailure(String(localized: "iCloud Keychain isn't available right now.")) }
        let fields = try MessageCrypto.cloudFields(recovery, secret: secret)
        cloudReadyCache = nil
        _ = try await messagesPost([("action", "recovery_cloud_set"), ("device", recovery.device)] + fields)
    }

    func cloudBackupOff() async throws {
        cloudReadyCache = nil
        _ = try await messagesPost([("action", "recovery_cloud_off")])
        if let account = try? await accountID() { MessageCloudKeychain.forget(account) }
    }

    /// The backup is saved to iCloud Keychain and this device has the secret: restoring needs no PIN. Asked of the site once a launch, until the backup changes here.
    func cloudRestoreReady() async -> Bool {
        guard let account = try? await accountID(), MessageCloudKeychain.secret(for: account) != nil else { return false }
        if let cached = cloudReadyCache, cached.account == account { return cached.ready }
        guard let state = try? await recoveryState() else { return false }
        cloudReadyCache = (account, state.set && state.cloud)
        return state.set && state.cloud
    }

    /// The backup opened with the iCloud Keychain secret, no PIN try; then historyStep() unlocks this device's history with it.
    func openCloudRecovery() async throws {
        let key = try await ownMessageKey()
        let account = try await accountID()
        guard let secret = MessageCloudKeychain.secret(for: account) else { throw MessageRefusal(reason: "not_found") }
        let state = try await recoveryState()
        guard state.set, state.cloud, let device = state.device else { throw MessageRefusal(reason: "not_found") }
        let keys = try MessageCrypto.cloudKeys(secret, device: device)
        let answer: [String: Any]
        do {
            answer = Self.object(try await messagesPost([("action", "recovery_cloud_open"), ("auth", MessageCrypto.base64URL(keys.auth))]))
        } catch let refusal as MessageRefusal where refusal.reason == "wrong_key" || refusal.reason == "not_found" {
            cloudReadyCache = (account, false)
            throw refusal
        }
        guard let opened = answer["device"] as? String, let publicKey = answer["key"] as? String, let sealed = answer["sealed"] as? String,
              let recovery = try? MessageCrypto.openRecovery(device: opened, key: publicKey, sealed: sealed, wrap: keys.wrap)
        else { throw HistoryFailure(String(localized: "Your message backup couldn't be opened.")) }
        try Task.checkCancellation()
        historyJob = HistoryJob(granter: recovery, target: MessageKeys.Device(device: key.device, key: key.publicKey))
    }

    /// Message Backup on with only a synced passkey: no PIN. Then historyStep() backs up what this device can read.
    @available(iOS 18.0, *)
    func setUpPasskeyRecovery() async throws {
        let own = try await ownMessageKey()
        let state = try await recoveryState()
        guard !state.accountPasskeys.isEmpty else { throw HistoryFailure(String(localized: "Your account has no passkeys yet. Add one in Settings under Passkeys first.")) }
        let answer = try await PasskeyPRF.evaluate(allowing: state.accountPasskeys)
        guard answer.synced else { throw MessageRefusal(reason: "not_synced") }
        let key = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let sealed = Dictionary(uniqueKeysWithValues: try MessageCrypto.passkeyFields(key, prf: answer.prf))
        cloudReadyCache = nil
        _ = try await messagesPost([("action", "recovery_set"), ("public_key", key.publicKey), ("credential", answer.credential),
                                    ("passkey_auth", sealed["auth"] ?? ""), ("passkey_sealed", sealed["sealed"] ?? "")])
        if let account = try? await accountID() { MessageCloudKeychain.forget(account) }
        ownRecovery.insert(key.device)
        startBackup(own, MessageKeys.Device(device: key.device, key: key.publicKey))
    }

    func recoveryPinOff() async throws {
        _ = try await messagesPost([("action", "recovery_pin_off")])
    }

    /// Opened with the PIN, or with nil one of the backup's passkeys. A synced passkey turns the PIN off: pinOff.
    @available(iOS 18.0, *)
    @discardableResult
    func addBackupPasskey(pin: String?) async throws -> (synced: Bool, pinOff: Bool) {
        let state = try await recoveryState()
        guard !state.accountPasskeys.isEmpty else { throw HistoryFailure(String(localized: "Your account has no passkeys yet. Add one in Settings under Passkeys first.")) }
        let recovery: MessageCrypto.DeviceKey
        if let pin {
            guard state.pin else { throw MessageRefusal(reason: "locked", kept: true) }
            recovery = try await unlockRecovery(pin: pin, state: state)
        } else {
            recovery = try await passkeyRecovery(state)
        }
        let answer = try await PasskeyPRF.evaluate(allowing: state.accountPasskeys)
        let fields = try MessageCrypto.passkeyFields(recovery, prf: answer.prf)
        do {
            _ = try await messagesPost([("action", "recovery_passkey_set"), ("credential", answer.credential)] + fields)
        } catch let refusal as MessageRefusal where refusal.reason == "not_found" {
            throw HistoryFailure(String(localized: "Your backup changed on another device. Open Encrypted Messages again and try again."))
        }
        guard answer.synced, state.pin else { return (answer.synced, false) }
        do {
            try await recoveryPinOff()
            return (true, true)
        } catch {
            return (true, false)
        }
    }

    func removeBackupPasskey(_ credential: String) async throws {
        _ = try await messagesPost([("action", "recovery_passkey_off"), ("credential", credential)])
    }

    /// The backup opened with one of its passkeys, no PIN try; then historyStep() unlocks this device's history with it.
    @available(iOS 18.0, *)
    func openPasskeyRecovery() async throws {
        let key = try await ownMessageKey()
        let recovery = try await passkeyRecovery(try await recoveryState())
        try Task.checkCancellation()
        historyJob = HistoryJob(granter: recovery, target: MessageKeys.Device(device: key.device, key: key.publicKey))
    }

    /// The recovery key, opened with one of its passkeys.
    @available(iOS 18.0, *)
    private func passkeyRecovery(_ state: RecoveryState) async throws -> MessageCrypto.DeviceKey {
        guard state.set, !state.passkeys.isEmpty, let device = state.device else { throw MessageRefusal(reason: "not_found") }
        let answer = try await PasskeyPRF.evaluate(allowing: state.passkeys.map(\.credential))
        let keys = try MessageCrypto.passkeyKeys(answer.prf, device: device)
        let reply: [String: Any]
        do {
            reply = Self.object(try await messagesPost([("action", "recovery_passkey_open"), ("credential", answer.credential),
                                                        ("auth", MessageCrypto.base64URL(keys.auth))]))
        } catch let refusal as MessageRefusal where refusal.reason == "not_found" {
            throw MessageRefusal(reason: "wrong_key")
        }
        guard let opened = reply["device"] as? String, let publicKey = reply["key"] as? String, let sealed = reply["sealed"] as? String,
              let recovery = try? MessageCrypto.openRecovery(device: opened, key: publicKey, sealed: sealed, wrap: keys.wrap)
        else { throw HistoryFailure(String(localized: "Your message backup couldn't be opened.")) }
        return recovery
    }

    func openRecovery(pin: String) async throws {
        let key = try await ownMessageKey()
        let recovery = try await unlockRecovery(pin: pin)
        try Task.checkCancellation()
        historyJob = HistoryJob(granter: recovery, target: MessageKeys.Device(device: key.device, key: key.publicKey))
    }

    private func unlockRecovery(pin: String, state known: RecoveryState? = nil) async throws -> MessageCrypto.DeviceKey {
        guard let typed = MessageCrypto.pin(pin) else { throw MessageRefusal(reason: "invalid") }
        let state: RecoveryState
        if let known { state = known } else { state = try await recoveryState() }
        guard state.set, let saltText = state.salt, let salt = MessageCrypto.data(base64URL: saltText),
              let iterations = state.iterations else { throw MessageRefusal(reason: "not_found") }
        let keys = try await Task.detached(priority: .userInitiated) {
            let keys = try MessageCrypto.pinKeys(typed, salt: salt, iterations: iterations)
            return (keys.auth, keys.wrap.withUnsafeBytes { Data($0) })
        }.value
        let answer = Self.object(try await messagesPost([("action", "recovery_open"), ("auth", MessageCrypto.base64URL(keys.0))]))
        guard let device = answer["device"] as? String, let publicKey = answer["key"] as? String, let sealed = answer["sealed"] as? String,
              let recovery = try? MessageCrypto.openRecovery(device: device, key: publicKey, sealed: sealed, wrap: SymmetricKey(data: keys.1))
        else { throw HistoryFailure(String(localized: "Your message backup couldn't be opened.")) }
        return recovery
    }

    /// A code to type on another device of the player's.
    func pairRequest() async throws -> (code: String, seconds: Int) {
        let key = try await ownMessageKey()
        let code = MessageCrypto.newPairCode()
        guard let tag = MessageCrypto.pairTag(code, publicKey: key.publicKey) else { throw MessageRefusal(reason: "invalid") }
        // An earlier ask's cancel arriving after this would take this one back.
        await pairCancelling?.value
        pairAsked += 1
        _ = try await messagesPost([("action", "register_key"), ("public_key", key.publicKey), ("label", Self.deviceLabel)])
        let reply = Self.object(try await messagesPost([("action", "pair_request"), ("device", key.device), ("tag", tag)]))
        return (MessageCrypto.formatPairCode(code), Self.intValue(reply["pair_seconds"]) ?? 900)
    }

    func pairState() async throws -> PairProgress {
        let key = try await ownMessageKey()
        let reply = try await messagesGet([("pairing", "1"), ("device", key.device), ("progress", "1")])
        let p = reply["progress"] as? [String: Any] ?? [:]
        let result = reply["result"] as? [String: Any]
        return PairProgress(state: reply["state"] as? String ?? "none", done: Self.intValue(p["done"]) ?? 0, total: Self.intValue(p["total"]) ?? 0,
                            sent: result.flatMap { Self.intValue($0["sent"]) }, unopenable: result.flatMap { Self.intValue($0["unopenable"]) })
    }

    func pairCancel() async {
        let task = Task {
            guard let key = try? await ownMessageKey() else { return }
            _ = try? await messagesPost([("action", "pair_cancel"), ("device", key.device)])
        }
        pairCancelling = task
        await task.value
    }

    /// Other devices of the player's waiting for one to approve them, newest first.
    func pairAsks() async throws -> [PairAsk] {
        let own = try await ownMessageKey().device
        let asks = try await messagesGet([("pairing", "1")])["pairing"] as? [[String: Any]] ?? []
        return asks.compactMap { ask in
            guard let device = ask["device"] as? String, device != own, let publicKey = ask["key"] as? String,
                  (Self.intValue(ask["granted"]) ?? 0) == 0 else { return nil }
            return PairAsk(device: device, key: publicKey, label: ask["label"] as? String ?? "")
        }
    }

    /// Finds the device showing the typed code. The code proves the key is that device's, not one the site made.
    func pairFind(code: String) async throws -> PairAsk {
        guard MessageCrypto.pairCode(code) != nil else { throw MessageRefusal(reason: "invalid") }
        let key = try await ownMessageKey()
        let asks = try await messagesGet([("pairing", "1")])["pairing"] as? [[String: Any]] ?? []
        let waiting = asks.compactMap { ask -> (ask: PairAsk, tag: String)? in
            guard let device = ask["device"] as? String, device != key.device, let publicKey = ask["key"] as? String,
                  let tag = ask["tag"] as? String else { return nil }
            return (PairAsk(device: device, key: publicKey, label: ask["label"] as? String ?? ""), tag)
        }
        // Slow by design for each one the code isn't for.
        let epoch = keyEpoch
        let found = await Task.detached(priority: .userInitiated) {
            waiting.first { MessageCrypto.pairMatches(code, device: $0.ask.device, key: $0.ask.key, tag: $0.tag) }?.ask
        }.value
        guard epoch == keyEpoch, !Task.isCancelled else { throw CancellationError() }
        if let found { return found }
        throw HistoryFailure(String(localized: "No device is waiting with that code. Check it, or start again on the new device."))
    }

    /// Approved: historyStep() then sends it this device's history. `ask`: from pairFind, which proved its key.
    func pairStart(_ ask: PairAsk) async throws {
        let key = try await ownMessageKey()
        try Task.checkCancellation()
        guard historyRestoring == nil else { throw HistoryFailure(Self.historyBusyText) }
        historyJob = HistoryJob(granter: key, target: MessageKeys.Device(device: ask.device, key: ask.key), pair: ask.device)
    }

    static var historyBusyText: String { String(localized: "This \(deviceLabel) is already sending messages to a device. Try again once it's done.") }

    /// Asks the player for their copy of the conversation: a device of theirs grants this one what it opens.
    func restoreAsk(_ playerID: String) async throws -> MessageRestore.Mine? {
        let raw = try Self.uuidField(playerID)
        let key = try await ownMessageKey()
        let reply = Self.object(try await messagesPost([("action", "restore_request"), ("with", raw), ("device", key.device)]))
        guard let mine = reply["restore"] as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: mine) else { return nil }
        return try? JSONDecoder().decode(MessageRestore.Mine.self, from: data)
    }

    func restoreCancel(_ playerID: String) async throws {
        _ = try await messagesPost([("action", "restore_cancel"), ("with", try Self.uuidField(playerID))])
    }

    func restoreDecline(_ playerID: String, device: String) async throws {
        let raw = try Self.uuidField(playerID)
        _ = try await messagesPost([("action", "restore_decline"), ("with", raw), ("device", device)])
        conversationAsks[raw] = nil
    }

    /// Sends this device's copy to the device of the player's that asked, as the site last listed it: historyStep() then walks it.
    /// `code`: what the other player read out from the asking device, so the key is that device's, not one the site made.
    func restoreStart(_ playerID: String, device: String, code: String) async throws {
        let raw = try Self.uuidField(playerID)
        guard let ask = conversationAsks[raw], ask.device == device else { throw MessageRefusal(reason: "not_found") }
        guard MessageCrypto.deviceCodeMatches(code, device: ask.device) else { throw MessageRefusal(reason: "wrong_code") }
        let key = try await ownMessageKey()
        _ = try await messagesPost([("action", "restore_approve"), ("with", raw), ("device", device)])
        historyJob = HistoryJob(granter: key, target: MessageKeys.Device(device: ask.device, key: ask.key), restore: raw)
    }

    /// Asked again until done; CancellationError once cancelled, or another job took its place. Newest first, so recent conversations open first on the other end; a device that asked (pair) is told how far it has got.
    func historyStep() async throws -> HistoryProgress {
        guard var job = historyJob else { throw CancellationError() }
        var query: [(String, String)] = job.restore.map { [("restore_grants", "1"), ("with", $0)] } ?? [("grants", "1"), ("newest", "1")]
        query += [("for", job.target.device), ("from", job.granter.device)]
        if job.before > 0 { query.append(("before", String(job.before))) }
        let todo = try await messagesGet(query)
        if let total = Self.intValue(todo["total"]) { job.total = total }
        job.walked += Self.intValue(todo["read"]) ?? 0
        job.unopenable += Self.intValue(todo["unopenable"]) ?? 0
        let listed = todo["items"] as? [[String: Any]] ?? []
        let sealed = listed.compactMap { item -> (id: Int, cipher: String)? in
            guard let id = Self.intValue(item["id"]), let cipher = item["cipher"] as? String else { return nil }
            return (id, cipher)
        }
        let granter = job.granter, target = job.target
        let grants = await Task.detached(priority: .userInitiated) {
            sealed.compactMap { item -> (id: Int, grant: [String: String])? in
                guard let grant = try? MessageCrypto.grant(item.cipher, from: granter, to: target) else { return nil }
                return (item.id, grant)
            }
        }.value
        guard historyJob?.id == job.id else { throw CancellationError() }
        job.unopenable += listed.count - grants.count
        let items: [[String: Any]] = grants.map { ["id": $0.id, "grant": $0.grant] }
        if let other = job.restore {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: items), as: UTF8.self)
            let reply = Self.object(try await messagesPost([("action", "restore_grant"), ("with", other), ("for", job.target.device), ("items", json),
                                                            ("progress", String(max(1, job.walked))), ("total", String(job.total))]))
            job.granted += (reply["granted"] as? [Any])?.count ?? 0
        } else if !items.isEmpty || (job.pair != nil && job.walked > 0) {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: items), as: UTF8.self)
            var fields = [("action", "grant"), ("for", job.target.device), ("items", json)]
            if job.pair != nil { fields += [("progress", String(job.walked)), ("total", String(job.total))] }
            let reply = Self.object(try await messagesPost(fields))
            job.granted += (reply["granted"] as? [Any])?.count ?? 0
        }
        guard historyJob?.id == job.id else { throw CancellationError() }
        let next = Self.intValue(todo["next"]) ?? 0
        let done = (todo["done"] as? Bool ?? false) || next == 0 || (job.before > 0 && next >= job.before)
        job.before = next
        guard done else {
            historyJob = job
            return HistoryProgress(granted: job.granted, unopenable: job.unopenable, walked: job.walked, total: job.total)
        }
        historyJob = nil
        if job.backup, let account = messageKey?.account { UnfinishedBackup.set(nil, account: account) }
        // Everything is sent: the other device waits only for this, so a dropped connection is given a few more tries, and isn't said to have failed.
        if let pair = job.pair { await sayDone([("action", "pair_done"), ("device", pair), ("unopenable", String(job.unopenable))]) }
        if let other = job.restore {
            await sayDone([("action", "restore_done"), ("with", other), ("device", job.target.device)])
            conversationAsks[other] = nil
        }
        let received = job.target.device == messageKey?.key.device
        if received { historyReceived() }
        return HistoryProgress(granted: job.granted, unopenable: job.unopenable, walked: job.walked, total: job.total, done: true, received: received)
    }

    private func sayDone(_ fields: [(String, String)]) async {
        for wait in [0, 2, 6] {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            do {
                _ = try await messagesPost(fields)
                return
            } catch AccountError.network {
            } catch { return }
        }
    }

    func cancelHistory() {
        historyJob = nil
    }

    var historyBusy: Bool { historyJob != nil }
    /// Whose conversation the job sending this player's copy is for.
    var historyRestoring: String? { historyJob?.restore }

    func historyReceived() {
        opened = [:]
        lateSlots = []
        frankedBySlot = [:]
        signers = [:]
    }

    /// The words opened so far (and what goes with them), at openedLimit or on a memory warning: opened again as they are needed. `franked`, what a report of a message on screen needs, keeps its newest.
    private func letGoOfOpened() {
        opened = [:]
        lateSlots = []
        frankedBySlot = [:]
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
        conversationAsks = [:]
        historyJob = nil
        ownRecovery = []
        opened = [:]
        lateSlots = []
        frankedBySlot = [:]
        franked = [:]
        signers = [:]
        me = nil
    }

    private static func openedKey(_ cipher: String, _ context: MessageCrypto.Context) -> String {
        cipher + "|" + context.sender + "|" + context.recipient + "|" + context.nonce
    }

    /// openMessage's key for it: by context when there is one.
    private func slot(_ cipher: String, _ context: MessageCrypto.Context?) -> String {
        context.map { Self.openedKey(cipher, $0) } ?? cipher + "|"
    }

    private func signersOf(_ cipher: String, slot: String) -> MessageCrypto.Signers {
        if let known = signers[slot] { return known }
        let found = MessageCrypto.signers(cipher, device: messageKey?.key.device)
        signers[slot] = found
        return found
    }

    /// Keyed by envelope and what it was opened as: an edit is a new envelope, and the same envelope said to be something else is opened again. Without a context (no `me` yet) only a v1 envelope opens.
    /// `late`: a reseal (r: 1).
    private func openMessage(_ cipher: String, key: MessageCrypto.DeviceKey?, context: MessageCrypto.Context?) -> (text: String, late: Bool)? {
        let slot = slot(cipher, context)
        if let known = opened[slot] { return (known, lateSlots.contains(slot)) }
        guard let key, let got = try? MessageCrypto.opening(cipher, with: key, context: context) else { return nil }
        keep(got, in: slot)
        return (got.text, got.resealed)
    }

    private func keep(_ got: MessageCrypto.Opened, in slot: String) {
        if opened.count >= Self.openedLimit { letGoOfOpened() }
        opened[slot] = got.text
        if got.resealed { lateSlots.insert(slot) }
        if let franking = got.franking { frankedBySlot[slot] = (got.words, franking) }
    }

    /// A page of encrypted messages is opened off the main thread, so a first load doesn't hold up scrolling and taps; what `reveal` then asks for is already in `opened`. A few are not worth the hop.
    private func preopen(_ messages: [DirectMessage], key: MessageCrypto.DeviceKey?, partner: String) async {
        await preopen(messages.compactMap { message in
            guard !message.deleted, let cipher = message.cipher,
                  let ctx = context(fromMe: message.fromMe, partner: partner, nonce: message.nonce) else { return nil }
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
        if out.deleted { MessageSearchIndex.remove(id: out.id) }
        guard !out.deleted, let cipher = out.cipher else { return out }
        let ctx = context(fromMe: out.fromMe, partner: partner, nonce: out.nonce)
        if let got = openMessage(cipher, key: key, context: ctx) {
            out.text = got.text
            out.late = got.late
            out.sealed = false
            if let ctx, out.id > 0, let sealed = frankedBySlot[Self.openedKey(cipher, ctx)] { franked[out.id] = sealed }
            if out.kind == nil { MessageSearchIndex.add(player: partner, message: out) }
        } else {
            out.text = ""
            out.sealed = true
            if key != nil { MessageSearchIndex.unreadable(player: partner, id: out.id) }
        }
        return out
    }

    private func wordsPost(_ playerID: String, text: String, fields: [(String, String)], seal: Bool = false,
                           nonce: String = "", plainOk: Bool = false) async throws -> Data {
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
                let cipher: String
                do {
                    cipher = try MessageCrypto.seal(text, for: (conversationKeys[playerID] ?? MessageKeys()).all + [own], from: key,
                                                    context: MessageCrypto.Context(sender: me, recipient: playerID, nonce: nonce))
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
            } catch let refusal as MessageRefusal
                where (refusal.reason == "keys_changed" || refusal.reason == "encryption_required") && refusal.keys != nil {
                conversationKeys[playerID] = refusal.keys
                if let e2ee = refusal.e2ee { conversationE2ee[playerID] = e2ee.on }
                if refusal.sealed { seal = true }
            }
        }
        throw MessageRefusal(reason: "keys_changed")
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

    /// `text`: an encrypted message as this device opened it, since the site can't read it.
    func reportMessage(_ messageID: Int, reason: ReportReason, note: String, text: String = "") async throws {
        guard messageID > 0 else { throw MessageRefusal(reason: "not_found") }
        let note = MessageText.prefix(MessageText.cleaned(note), scalars: 500)
        let sealed = franked[messageID]
        _ = try await messagesPost([("action", "report"), ("message", String(messageID)),
                                    ("reason", reason.rawValue), ("note", note),
                                    ("text", sealed?.words ?? MessageText.prefix(MessageText.cleaned(text), scalars: MessageText.maxLength)),
                                    ("franking", sealed?.franking ?? "")])
    }

    private func messagesPost(_ fields: [(String, String)]) async throws -> Data {
        try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.appMessages)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody(fields + [("csrf", csrf)])
            let (data, response) = try await self.sendNative(request)
            return try Self.messagesBody(data, status: response.statusCode)
        }
    }

    // MARK: - Tower Versus

    /// A challenge from a friend, from its notification. Tower does the rest.
    func answerChallenge(_ matchID: String, accept: Bool) async throws {
        guard GameQuery.isMatchID(matchID) else { throw AccountError.unavailable("not_found") }
        try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.appVersus)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody([("action", "respond"), ("id", matchID), ("accept", accept ? "1" : "0"),
                                              ("csrf", csrf)])
            let (data, response) = try await self.send(request)
            _ = try Self.versusBody(data, status: response.statusCode)
        }
    }

    nonisolated static func versusBody(_ data: Data, status: Int) throws -> Data {
        let reply = nativeReply(data)
        if reply?.ok == false, reply?.reason == "bad_csrf" { throw AccountError.staleToken }
        return try nativeBody(data, reply: reply, status: status)
    }

    // MARK: - Push notifications

    /// A token another account had here becomes this one's.
    /// timeZone: the device's IANA zone, for the site's 8PM daily reward reminder.
    func registerPush(token: String, environment: String, timeZone: String = TimeZone.current.identifier,
                      broadcast: Bool = true, reminders: Bool = true, scores: Bool = true) async throws {
        try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.appPush)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody([("action", "register"), ("token", token),
                                              ("environment", environment), ("timezone", timeZone),
                                              ("broadcast", broadcast ? "1" : "0"),
                                              ("reminders", reminders ? "1" : "0"),
                                              ("scores", scores ? "1" : "0"), ("csrf", csrf)])
            let (data, response) = try await self.sendNative(request)
            _ = try Self.messagesBody(data, status: response.statusCode)
        }
    }

    func unregisterPush(token: String) async throws {
        var request = URLRequest(url: SiteURLs.appPush)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("action", "unregister"), ("token", token)])
        let (data, response) = try await sendNative(request)
        _ = try Self.messagesBody(data, status: response.statusCode)
    }

    /// A MessageRefusal for the reasons the screens explain.
    nonisolated static func messagesBody(_ data: Data, status: Int) throws -> Data {
        let reply = nativeReply(data)
        if status == 429 && reply == nil { throw AccountError.rateLimited }
        guard let reply, !reply.ok, let reason = reply.reason else {
            return try nativeBody(data, reply: reply, status: status)
        }
        switch reason {
        case "no_session": throw AccountError.signedOut
        case "csrf": throw AccountError.staleToken
        case _ where MessageRefusal.reasons.contains(reason):
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let extra = try? JSONDecoder().decode(RefusalKeys.self, from: data)
            throw MessageRefusal(reason: reason, maxLength: intValue(object?["max_length"]) ?? MessageText.maxLength,
                                 keys: extra?.keys, e2ee: extra?.e2ee, sealed: extra?.sealed ?? false,
                                 attemptsLeft: intValue(object?["attempts_left"]), status: status, kept: object?["kept"] as? Bool ?? false)
        default:
            if (500...599).contains(status) { throw AccountError.server(serverErrorMessage(status)) }
            throw AccountError.unavailable(reason)
        }
    }

    nonisolated static func unreadCount(_ data: Data) -> Int? {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return intValue(object?["unread"])
    }

    // MARK: - Sessions

    func sessions() async throws -> AccountSessions {
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appSessions))
        let sessions = try Self.decode(AccountSessions.self, Self.messagesBody(data, status: response.statusCode))
        remember(sessions.csrf)
        return sessions
    }

    func signOutSession(_ id: Int) async throws -> AccountSessions {
        try await sessionsPost([("action", "sign_out"), ("session", String(id))])
    }

    /// This device keeps its push token and message key; every one signed out loses theirs.
    func signOutEverywhere(includingApps apps: Bool) async throws -> AccountSessions {
        let device = await ownMessageDevice() ?? ""
        return try await sessionsPost([("action", "sign_out_all"), ("apps", apps ? "1" : "0"),
                                       ("keep_push", PushNotifications.shared.deviceToken ?? ""),
                                       ("keep_device", device)])
    }

    private func ownMessageDevice() async -> String? {
        if let messageKey { return messageKey.key.device }
        guard let account = try? await accountID() else { return nil }
        return MessageKeychain.existing(for: account)?.device
    }

    private func sessionsPost(_ fields: [(String, String)]) async throws -> AccountSessions {
        let sessions = try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.appSessions)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody(fields + [("csrf", csrf)])
            let (data, response) = try await self.sendNative(request)
            return try Self.decode(AccountSessions.self, Self.messagesBody(data, status: response.statusCode))
        }
        remember(sessions.csrf)
        return sessions
    }

    // MARK: - Feedback

    func feedbackForm() async throws -> FeedbackForm {
        if let kept = keptForm, let token, !token.isEmpty, kept.at.isFresh(for: CacheAge.feedbackForm) {
            var form = kept.form
            form.csrf = token
            return form
        }
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appFeedback))
        let reply = Self.nativeReply(data)
        var form: FeedbackForm
        if response.statusCode == 404 && reply == nil {
            form = FeedbackForm.builtIn
            form.csrf = try await snapshot().csrf
        } else {
            let body = try Self.nativeBody(data, reply: reply, status: response.statusCode)
            form = try Self.decode(FeedbackForm.self, body)
            remember(form.csrf)
        }
        if generation == OfflineStore.generation { keptForm = (form, Date()) }
        return form
    }

    private var keptForm: (form: FeedbackForm, at: Date)?

    /// As the web form's feedback.js does.
    func sendFeedback(subject: Int, message: String, wantsReply: Bool) async throws {
        let message = FeedbackForm.cleaned(message)
        try await withToken { csrf in
            try await self.change("feedback", [
                ("s", String(subject)),
                ("m", message),
                ("nr", wantsReply ? "1" : "0"),
                ("sso", "0"),
            ], csrf: csrf)
        }
    }

    // MARK: - Daily reward

    /// A day already claimed (website, another device) is not an error: it pays nothing and returns the reward as it stands.
    func claimDailyReward() async throws -> DailyClaim {
        try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.appDaily)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody([("csrf", csrf)])
            let (data, response) = try await self.sendNative(request)
            return try Self.dailyClaimReply(data, status: response.statusCode)
        }
    }

    nonisolated static func dailyClaimReply(_ data: Data, status: Int) throws -> DailyClaim {
        let reply = nativeReply(data)
        switch reply?.reason {
        case "csrf": throw AccountError.staleToken
        case "review": throw AccountError.server(String(localized: "This is a demo account for App Review, so rewards aren't saved."))
        case "claimed":
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let raw = object["daily"],
                  let json = try? JSONSerialization.data(withJSONObject: raw) else {
                throw AccountError.server(String(localized: "Today's reward is already yours. Come back tomorrow!"))
            }
            let daily = try decode(Dashboard.Daily.self, json)
            return DailyClaim(granted: 0, peppers: nil, daily: daily)
        default:
            let body = try nativeBody(data, reply: reply, status: status)
            return try decode(DailyClaim.self, body)
        }
    }

    // MARK: - Updates

    /// Public, so it goes without the session's cookies (SiteURLs.updatesAPI).
    func announcement(page: Int = 0, id: String? = nil, fresh: Bool = false) async throws -> AnnouncementReply {
        var request = URLRequest(url: SiteURLs.updatesAPI(page: page, post: id, fresh: fresh))
        request.setValue(await WebEnvironment.userAgent(), forHTTPHeaderField: "User-Agent")
        let (data, response) = try await transfer(request)
        guard let http = response as? HTTPURLResponse else { throw AccountError.network }
        guard http.statusCode == 200 else { throw AccountError.unavailable("HTTP \(http.statusCode)") }
        return try Self.decode(AnnouncementReply.self, data)
    }

    // MARK: - Save points

    /// The site's own endpoint for its dashboard's "Manage game data" dialog, not one of /v2/app/: answers {"result": Bool, "reason": String?}. `before` gives the page older than that one.
    func savePoints(before: Int? = nil) async throws -> SavePointsPage {
        let (data, response) = try await send(URLRequest(url: SiteURLs.gameHistory(before: before)))
        return try Self.decode(SavePointsPage.self, Self.gameHistoryBody(data, status: response.statusCode))
    }

    /// The site first keeps what it replaces as a save point, so the restore can be undone from the same list.
    func restoreSavePoint(_ id: Int) async throws -> RestoredSave {
        try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.gameHistory)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody([("id", String(id)), ("csrf", csrf)])
            let (data, response) = try await self.send(request)
            return try Self.decode(RestoredSave.self, Self.gameHistoryBody(data, status: response.statusCode))
        }
    }

    /// Its reasons are the ones the dashboard explains (SavePointsReason).
    nonisolated static func gameHistoryBody(_ data: Data, status: Int) throws -> Data {
        guard let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let result = reply["result"] as? Bool else {
            if status == 429 { throw AccountError.rateLimited }
            if (500...599).contains(status) { throw AccountError.server(serverErrorMessage(status)) }
            throw AccountError.unavailable("HTTP \(status)")
        }
        if result { return data }
        let reason = reply["reason"] as? String ?? ""
        switch reason {
        case "no_session": throw AccountError.signedOut
        case "csrf": throw AccountError.staleToken
        case "cooldown": throw AccountError.server(SavePointsReason.cooldown(intValue(reply["wait"]) ?? 30))
        default: throw AccountError.server(SavePointsReason.message(reason))
        }
    }

    /// 32 hex digits, no dashes.
    private nonisolated static func uuidField(_ playerID: String) throws -> String {
        guard let raw = PlayerID.raw(playerID) else { throw AccountError.server(String(localized: "That player couldn't be found.")) }
        return raw
    }


    /// One per session: forgotten at sign-out.
    private var token: String?

    private func remember(_ csrf: String) {
        if !csrf.isEmpty { token = csrf }
    }

    func forgetSession() async {
        token = nil
        keptForm = nil
        cookieJar = nil
        cookieEpoch += 1
        sessionEpoch += 1
        forgetMessages()
        for cookie in await cookieStore.allCookies() where Self.isAccountCookie(cookie) {
            await cookieStore.deleteCookie(cookie)
        }
    }

    nonisolated static func isAccountCookie(_ cookie: HTTPCookie) -> Bool {
        let name = cookie.name.lowercased()
        if name.hasPrefix("__cf") || name.hasPrefix("cf_") { return false }
        var domain = cookie.domain.lowercased()
        if domain.hasPrefix(".") { domain.removeFirst() }
        return domain == SiteURLs.appHost || domain.hasSuffix("." + SiteURLs.appHost)
    }

    func forgetToken() {
        token = nil
        keptForm = nil
    }

    private func withToken<T: Sendable>(_ body: (String) async throws -> T) async throws -> T {
        let csrf: String
        if let token, !token.isEmpty {
            csrf = token
        } else {
            csrf = try await snapshot().csrf
        }
        do {
            return try await body(csrf)
        } catch AccountError.staleToken {
            token = nil
            let fresh = try await snapshot().csrf
            return try await body(fresh)
        }
    }

    private func nativeGet<T: Decodable>(_ url: URL, as type: T.Type, keep key: OfflineStore.Key) async throws -> T {
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: url))
        let body = try Self.nativeBody(data, reply: Self.nativeReply(data), status: response.statusCode)
        let value = try Self.decode(T.self, body)
        OfflineStore.save(body, as: key, generation: generation)
        return value
    }

    nonisolated static func nativeBody(_ data: Data, reply: (ok: Bool, reason: String?)?, status: Int) throws -> Data {
        guard let reply else {
            if status == 429 { throw AccountError.rateLimited }
            if (500...599).contains(status) { throw AccountError.server(serverErrorMessage(status)) }
            throw AccountError.unavailable("HTTP \(status)")
        }
        if reply.ok { return data }
        switch reply.reason {
        case "no_session": throw AccountError.signedOut
        case "rate_limited": throw AccountError.rateLimited
        default: throw AccountError.unavailable(reply.reason ?? "HTTP \(status)")
        }
    }

    nonisolated static func serverErrorMessage(_ status: Int) -> String {
        String(localized: "Empanadas.io is having trouble right now (error \(String(status))). Try again in a bit.")
    }

    /// A long conversation is a large reply: decoded off the main thread.
    private nonisolated static func decodeOffMain<T: Decodable & Sendable>(_ type: T.Type, _ data: Data) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try decode(T.self, data) }.value
    }

    private nonisolated static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw AccountError.unavailable("unexpected reply")
        }
    }

    /// A token belongs to the session it was issued in; a blank one makes SettingsModel fetch a fresh one before changing anything.
    nonisolated static func withoutToken(_ data: Data) -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return data }
        if object["csrf"] != nil { object["csrf"] = "" }
        return (try? JSONSerialization.data(withJSONObject: object)) ?? data
    }

    /// Nil when the body isn't that (an HTML error page, a proxy's answer).
    nonisolated static func nativeReply(_ data: Data) -> (ok: Bool, reason: String?)? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let ok = object["ok"] as? Bool else { return nil }
        return (ok, object["reason"] as? String)
    }

    private func legacySnapshot() async throws -> AccountSnapshot {
        let generation = OfflineStore.generation
        let (data, response) = try await send(URLRequest(url: getDataURL("app_settings")))
        let text = plainText(data)
        switch text {
        case "no_session": throw AccountError.signedOut
        case "no_type", "unavailable", "wrong_method": throw AccountError.unavailable(text)
        default: break
        }
        do {
            let snapshot = try JSONDecoder().decode(AccountSnapshot.self, from: data)
            // As snapshot() does, so changes don't each fetch the account again for a token.
            remember(snapshot.csrf)
            OfflineStore.save(data, as: .settings, generation: generation, strippingToken: true)
            return snapshot
        } catch {
            throw AccountError.unavailable("HTTP \(response.statusCode)")
        }
    }

    /// As the account page's bindSettingSelect() sends it.
    func update(_ field: String, to value: Int, csrf: String) async throws {
        try await change("settings", [(field, String(value))], csrf: csrf)
    }

    /// The site checks the typed phrase (DELETE) itself; the Settings screen asks for it.
    func deleteAccount(confirmation: String, csrf: String) async throws {
        var account = messageKey?.account
        if account == nil { account = try? await accountID() }
        try await change("delete_account", [("cp", confirmation)], csrf: csrf)
        // Both of the account's keys: the backup's synced secret and this device's own private key, which would otherwise outlive the account (and a reinstall).
        if let account {
            MessageCloudKeychain.forget(account)
            MessageKeychain.forget(account)
            MessagePreviews.forget()
        }
        dropMessageKey()
    }

    private func change(_ action: String, _ fields: [(String, String)], csrf: String) async throws {
        var request = URLRequest(url: SiteURLs.page("/v2/account_edit.php"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("account_change", action)] + fields + [("csrf", csrf)])

        let (data, response) = try await send(request)
        if response.statusCode == 429 { throw AccountError.rateLimited }
        if (500...599).contains(response.statusCode) { throw AccountError.server(Self.serverErrorMessage(response.statusCode)) }
        guard response.statusCode == 200 else { throw AccountError.server(String(localized: "Error \(String(response.statusCode))")) }

        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if Self.intValue(reply["result"]) == 1 { return }
        let reason = reply["reason"] as? String ?? ""
        switch reason {
        case "no_session": throw AccountError.signedOut
        case "needs_captcha": throw AccountError.needsCaptcha
        case _ where Self.isStaleToken(reason): throw AccountError.staleToken
        default: throw AccountError.server(Self.stripTags(reason))
        }
    }

    nonisolated static func isStaleToken(_ reason: String) -> Bool {
        reason == "csrf" || reason.hasPrefix("Your request has expired or was invalid")
    }

    // MARK: - Signing in

    @discardableResult
    func redeemSignIn(code: String, verifier: String) async throws -> String? {
        var request = URLRequest(url: SiteURLs.appSignIn)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("code", code), ("verifier", verifier)])
        if let proof = await AppAttest.proof(for: AppAttest.signInData(code: code),
                                             challenge: { try await self.attestChallenge() },
                                             register: { try await self.registerAttestKey(keyID: $0, attestation: $1, challenge: $2) }) {
            request.setValue(proof.keyID, forHTTPHeaderField: AppAttest.keyHeader)
            request.setValue(proof.assertion, forHTTPHeaderField: AppAttest.assertionHeader)
        }

        let (data, response) = try await sendNative(request)
        if response.statusCode == 429 { throw SignInError(reason: "rate_limited") }
        guard let reply = Self.nativeReply(data) else {
            throw SignInError(reason: "HTTP \(response.statusCode)")
        }
        if reply.reason == "attestation_required" || Self.attestStatus(data) == "unknown_key" {
            AppAttest.forget()
        }
        guard reply.ok else { throw SignInError(reason: reply.reason ?? "HTTP \(response.statusCode)") }
        token = nil
        return Self.signedInUsername(data)
    }

    /// What the site made of the sign-in's App Attest assertion: valid, invalid, none or unknown_key.
    nonisolated static func attestStatus(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["attest"] as? String
    }

    private func attestChallenge() async throws -> String {
        let (data, response) = try await send(URLRequest(url: SiteURLs.appAttest))
        guard response.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let challenge = object["challenge"] as? String, !challenge.isEmpty else {
            throw SignInError(reason: "HTTP \(response.statusCode)")
        }
        return challenge
    }

    private func registerAttestKey(keyID: String, attestation: Data, challenge: String) async throws {
        var request = URLRequest(url: SiteURLs.appAttest)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("key_id", keyID), ("attestation", attestation.base64EncodedString()),
                                          ("challenge", challenge)])
        let (data, response) = try await send(request)
        guard Self.nativeReply(data)?.ok == true else {
            throw SignInError(reason: Self.nativeReply(data)?.reason ?? "HTTP \(response.statusCode)")
        }
    }

    nonisolated static func signedInUsername(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = object["account"] as? [String: Any],
              let username = account["username"] as? String, !username.isEmpty else { return nil }
        return username
    }

    /// Nil when it could not be asked.
    func isSignedIn() async -> Bool? {
        guard let result = try? await send(URLRequest(url: getDataURL("session"))) else { return nil }
        let (data, response) = result
        guard response.statusCode == 200 else { return nil }
        switch plainText(data) {
        case "1": return true
        case "no_session": return false
        default: return nil
        }
    }

    struct Ping { var ok: Bool; var status: Int; var pong: Bool }

    /// As pingSite() in the desktop app.
    func ping() async -> Ping {
        var components = URLComponents(url: SiteURLs.page("/v2/ping.php"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "usingnativeapp", value: "1"),
            URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970 * 1000))),
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 8
        guard let result = try? await send(request, retries: 1) else {
            return Ping(ok: false, status: 0, pong: false)
        }
        let (data, response) = result
        let ok = (200..<300).contains(response.statusCode)
        return Ping(ok: ok, status: response.statusCode, pong: ok && plainText(data) == "Pong!")
    }

    /// Whether anything answers there, whatever it says: one try, for AppModel.confirmOffline.
    func reachesSite() async -> Bool {
        var request = URLRequest(url: SiteURLs.page("/v2/ping.php"))
        request.timeoutInterval = 8
        return (try? await send(request, retries: 0)) != nil
    }

    // MARK: - Plumbing

    private func getDataURL(_ type: String) -> URL {
        var components = URLComponents(url: SiteURLs.page("/v2/getdata.php"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "type", value: type)]
        return components.url!
    }

    /// Set once the site turned out to be from before the move.
    private var oldAPIUntil: Date?

    private static let oldAPIRecheck: TimeInterval = 60 * 60

    private func sendNative(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, let oldURL = SiteURLs.oldNativeAPI(url) else {
            return try await send(request)
        }
        var old = request
        old.url = oldURL
        if let until = oldAPIUntil, Date() < until {
            return try await send(old)
        }
        let (data, response) = try await send(request)
        guard response.statusCode == 404, Self.nativeReply(data) == nil else { return (data, response) }
        let (oldData, oldResponse) = try await send(old)
        if oldResponse.statusCode != 404 || Self.nativeReply(oldData) != nil {
            oldAPIUntil = Date().addingTimeInterval(Self.oldAPIRecheck)
        }
        return (oldData, oldResponse)
    }

    private func send(_ request: URLRequest, retries: Int = AccountAPI.retryDelays.count) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw AccountError.network }
        var request = request
        let epoch = sessionEpoch
        let cookies = await siteCookies().filter { Self.cookie($0, appliesTo: url) }
        for (name, value) in HTTPCookie.requestHeaderFields(with: cookies) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue(await WebEnvironment.userAgent(), forHTTPHeaderField: "User-Agent")

        let (data, response) = try await transfer(request, retries: retries)
        guard let http = response as? HTTPURLResponse else { throw AccountError.network }
        reached?()

        // Not one from before a sign-out: its cookies would put the old session back.
        if epoch == sessionEpoch, let fields = http.allHeaderFields as? [String: String], let responseURL = http.url {
            // Only what changes: most replies send back the cookies they were sent.
            let jar = cookieJar?.cookies ?? []
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: responseURL)
            where !jar.contains(where: { Self.sameCookie($0, cookie) }) {
                // At once, not when WebKit says so: the next request (the first after a sign-in) must send it.
                cookieJar = nil
                cookieEpoch += 1
                await cookieStore.setCookie(cookie)
            }
        }
        return (data, http)
    }

    private func siteCookies() async -> [HTTPCookie] {
        guard sendsCookies else { return [] }
        if let jar = cookieJar, jar.at.isFresh(for: 60) { return jar.cookies }
        let epoch = cookieEpoch
        // WebKit's process may not answer at once in a launch for a notification's button, and the system gives that only so long: the last copy rather than nothing at all.
        guard let fetched = await Self.cookies(from: cookieStore, timeout: .seconds(4)) else {
            return cookieJar?.cookies ?? []
        }
        if epoch == cookieEpoch { cookieJar = (fetched, Date()) }
        return fetched
    }

    /// Nil if the store didn't answer in time.
    private static func cookies(from store: WKHTTPCookieStore, timeout: Duration) async -> [HTTPCookie]? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            Task { @MainActor in once.resume(await store.allCookies()) }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                once.resume(nil)
            }
        }
    }

    /// The same cookie with the same value and expiry: setting it again would change nothing.
    nonisolated static func sameCookie(_ a: HTTPCookie, _ b: HTTPCookie) -> Bool {
        a.name == b.name && a.domain.lowercased() == b.domain.lowercased() && a.path == b.path
            && a.value == b.value && a.expiresDate == b.expiresDate && a.isSecure == b.isSecure && a.isHTTPOnly == b.isHTTPOnly
    }

    /// Up to two silent retries of a read that failed or got a gateway error, so a passing blip (a VPN reconnecting, a stale pooled connection after a while away) isn't shown as a failed refresh; any failure to get an answer is AccountError.network.
    /// A cancelled task (a screen gone, the app sent to the back) throws CancellationError rather than AccountError.network, so callers don't show it as a failure.
    private func transfer(_ request: URLRequest, retries: Int = AccountAPI.retryDelays.count) async throws -> (Data, URLResponse) {
        var attempt = 0
        while true {
            let canRetry = attempt < min(retries, Self.retryDelays.count)
            let started = ContinuousClock.now
            do {
                let result = try await session.data(for: request)
                NetworkLog.shared.record(request, response: result.1, data: result.0, error: nil, started: started)
                guard canRetry, !Task.isCancelled, Self.isWorthRetrying(result.1, request) else { return result }
            } catch let error where canRetry && Self.isWorthRetrying(error, request) && !Task.isCancelled {
                NetworkLog.shared.record(request, response: nil, data: nil, error: error, started: started)
            } catch {
                NetworkLog.shared.record(request, response: nil, data: nil, error: error, started: started)
                throw Self.failure(error)
            }
            try? await Task.sleep(for: Self.retryDelays[attempt])
            try Task.checkCancellation()
            attempt += 1
        }
    }

    nonisolated static let retryDelays: [Duration] = [.seconds(1), .seconds(2.5)]

    nonisolated static func failure(_ error: Error) -> Error {
        if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
            return CancellationError()
        }
        return AccountError.network
    }

    /// On a request that changes nothing (a change may have reached the site before the connection dropped).
    nonisolated static func isWorthRetrying(_ error: Error, _ request: URLRequest) -> Bool {
        guard isRead(request), let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .timedOut,
                .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed].contains(error.code)
    }

    /// A gateway or server error page on a read, often a proxy or VPN hop rather than the site itself.
    nonisolated static func isWorthRetrying(_ response: URLResponse, _ request: URLRequest) -> Bool {
        guard isRead(request), let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return [500, 502, 503, 504].contains(status) || (520...526).contains(status)
    }

    nonisolated private static func isRead(_ request: URLRequest) -> Bool {
        (request.httpMethod ?? "GET") == "GET"
    }

    nonisolated static func cookie(_ cookie: HTTPCookie, appliesTo url: URL) -> Bool {
        guard let host = url.host(percentEncoded: false)?.lowercased() else { return false }
        if let expires = cookie.expiresDate, expires < Date() { return false }
        if cookie.isSecure && url.scheme?.lowercased() != "https" { return false }

        var domain = cookie.domain.lowercased()
        let hostOnly = !domain.hasPrefix(".")
        if !hostOnly { domain.removeFirst() }
        let domainMatches = hostOnly ? host == domain : (host == domain || host.hasSuffix("." + domain))

        let path = url.path(percentEncoded: true).isEmpty ? "/" : url.path(percentEncoded: true)
        let folder = cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/"
        return domainMatches && (path == cookie.path || path.hasPrefix(folder))
    }

    nonisolated static func formBody(_ fields: [(String, String)]) -> Data {
        // ASCII only: CharacterSet.alphanumerics would let "é" through unencoded.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return fields
            .map { name, value in
                let name = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
                let value = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
                return name + "=" + value
            }
            .joined(separator: "&")
            .data(using: .utf8)!
    }

    private func plainText(_ data: Data) -> String {
        String(decoding: data.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    /// The site's reasons are written for SweetAlert and may carry <br> and <b>.
    nonisolated static func stripTags(_ html: String) -> String {
        html.replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
private final class ResumeOnce<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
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

/// Remembered by account and player between launches, so a new device is said in the conversation (MessageThread.newDevices).
enum MessageDeviceBook {
    static let key = "messageDevices"
    static let encryptedKey = "messageEncrypted"

    /// Seen encrypted here, so a plain-text send asks first (the site saying it is off isn't taken alone).
    @MainActor
    static func wasEncrypted(account: Int, player: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: encryptedKey) ?? []).contains(String(account) + ":" + player)
    }

    @MainActor
    static func setEncrypted(_ on: Bool, account: Int, player: String) {
        let slot = String(account) + ":" + player
        var all = UserDefaults.standard.stringArray(forKey: encryptedKey) ?? []
        guard all.contains(slot) != on else { return }
        if on { all.append(slot) } else { all.removeAll { $0 == slot } }
        UserDefaults.standard.set(all, forKey: encryptedKey)
    }

    private struct Entry: Codable, Equatable {
        var theirs: [String]
        var mine: [String]
    }

    /// The last copy read or written and what it decoded to. A conversation polls every few seconds and each poll asked for the whole book twice and wrote it back unchanged; now it is decoded only when the stored bytes differ (UserDefaults keeps them in memory, so comparing is cheap) and written only when an entry changed.
    @MainActor private static var cached: (data: Data, all: [String: Entry])?

    @MainActor
    private static func book() -> [String: Entry] {
        guard let data = UserDefaults.standard.data(forKey: key) else {
            cached = nil
            return [:]
        }
        if let cached, cached.data == data { return cached.all }
        let all = (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
        cached = (data, all)
        return all
    }

    @MainActor
    private static func save(_ all: [String: Entry]) {
        guard let data = try? JSONEncoder().encode(all) else { return }
        UserDefaults.standard.set(data, forKey: key)
        cached = (data, all)
    }

    @MainActor
    static func known(account: Int, player: String) -> (theirs: [String], mine: [String]) {
        let entry = book()[String(account) + ":" + player]
        return (entry?.theirs ?? [], entry?.mine ?? [])
    }

    /// Every friend's, by their id (MessagePreviews).
    @MainActor
    static func theirs(account: Int) -> [String: [String]] {
        let prefix = String(account) + ":"
        var out: [String: [String]] = [:]
        for (slot, entry) in book() where slot.hasPrefix(prefix) { out[String(slot.dropFirst(prefix.count))] = entry.theirs }
        return out
    }

    /// Nil the first time; what is seen now is remembered.
    @MainActor
    static func newDevices(account: Int, player: String, keys: MessageKeys, own: String?, ownRecovery: Set<String> = []) -> NewDevices? {
        var all = book()
        let slot = String(account) + ":" + player
        let was = all[slot]
        let theirs = keys.theirs.map(\.device)
        let mine = keys.mine.map(\.device).filter { $0 != own }
        func union(_ a: [String], _ b: [String]) -> [String] {
            var seen = Set<String>()
            return Array((a + b).filter { seen.insert($0).inserted }.suffix(40))
        }
        let now = Entry(theirs: union(was?.theirs ?? [], theirs), mine: union(was?.mine ?? [], mine))
        if now != was {
            all[slot] = now
            save(all)
            MessagePreviews.sync()
        }
        guard let was else { return nil }
        func added(_ list: [MessageKeys.Device], _ seen: [String], recovery: Bool) -> Int {
            list.filter { ($0.recovery ?? false) == recovery && $0.device != own && !ownRecovery.contains($0.device) && !seen.contains($0.device) }.count
        }
        let fresh = NewDevices(theirs: added(keys.theirs, was.theirs, recovery: false), mine: added(keys.mine, was.mine, recovery: false),
                               theirsRecovery: added(keys.theirs, was.theirs, recovery: true) > 0,
                               mineRecovery: added(keys.mine, was.mine, recovery: true) > 0)
        // Only the other player's: the player's own devices and backup are in Encrypted Messages.
        return fresh.theirs > 0 || fresh.theirsRecovery ? fresh : nil
    }
}

/// The backup key this device made and is still filling, by account. Never one the site names: it would be given every message.
enum UnfinishedBackup {
    private static let key = "messageBackupUnfinished"

    static func target(account: Int) -> MessageKeys.Device? {
        guard let left = (UserDefaults.standard.dictionary(forKey: key) as? [String: [String]])?[String(account)], left.count == 2 else { return nil }
        return MessageKeys.Device(device: left[0], key: left[1])
    }

    static func set(_ target: MessageKeys.Device?, account: Int) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:]
        all[String(account)] = target.map { [$0.device, $0.key] }
        UserDefaults.standard.set(all, forKey: key)
    }
}

private struct RefusalKeys: Decodable {
    var keys: MessageKeys?
    var e2ee: ConversationEncryption?
    var sealed: Bool?
}
