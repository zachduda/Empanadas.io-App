import CryptoKit
import Foundation
import UIKit
import WebKit

/// The settings the native Settings screen shows. Field names are the ones
/// account_edit.php takes with account_change=settings; values are 0/1, and
/// theme is 0 (match device), 1 (light) or 2 (dark).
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

/// Who is signed in: the "account" object of /v2/app/account.php
/// (iosAccountProfile() in the site's v2/_lib.php).
struct AccountProfile: Decodable, Equatable {
    var id: Int
    var username: String
    var email: String
    var emailVerified: Bool
    /// An address change waiting on its confirmation link.
    var pendingEmail: String?
    /// The large profile picture, as the site gives it: usually a path.
    var pfp: String?
    var pfpSmall: String?
    var hasCustomPfp: Bool
    var createdAt: String?
    var birthday: String?
    var starSign: String?
    /// Linked sign-in providers, lowercased: "google", "github", "discord".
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

    // Lenient: a field the site adds or drops later must not cost the player
    // the whole Settings screen. Only the name is required.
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

/// GET /v2/app/account.php: the account, its settings, and the csrf token that
/// changes to them go back to /v2/account_edit.php with.
///
/// Also reads the older /v2/getdata.php?type=app_settings answer, which has
/// username, email and pfp at the top level instead of an "account" object,
/// for a site that has neither /v2/app/ nor its old address, /v2/ios/.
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
    /// The site answered, but not with an account. The detail (the site's
    /// reason, or the HTTP status) is shown so a report says what went wrong.
    case unavailable(String)
    case server(String)
    case network

    var errorDescription: String? {
        switch self {
        case .signedOut: "You've been signed out."
        case .needsCaptcha: "Please complete a quick check first."
        case .rateLimited: "That's a lot of changes at once. Try again in a minute."
        case .staleToken: "Your session needs refreshing. Try again."
        case .unavailable(let detail): detail.isEmpty
            ? "Your account couldn't be loaded."
            : "Your account couldn't be loaded (\(detail))."
        case .server(let reason): reason.isEmpty ? "Something went wrong on our end. Try again!" : reason
        case .network: "Couldn't reach Empanadas.io. Check your connection."
        }
    }
}

/// Why /v2/app/signin.php would not sign the app in.
struct SignInError: LocalizedError, Equatable {
    /// The site's reason: "expired" (the code was used, too old, or not for
    /// this request), "deactivated" (the account was deleted meanwhile), or
    /// the HTTP status of an answer that was not the site's JSON.
    let reason: String

    var errorDescription: String? {
        switch reason {
        case "expired": "That sign-in took too long or was already used. Try again."
        case "deactivated": "That account was deleted. Contact us if you'd like it back."
        case "unavailable": "Accounts are switched off right now. Try again later."
        case "rate_limited": "That's a lot of tries. Wait a minute and try again."
        // The detail, so a report says what went wrong.
        default: "Something went wrong on our end (\(reason)). Try again!"
        }
    }
}

/// Native requests to the site, carrying the web views' cookies and user
/// agent so the site sees the same session.
@MainActor
final class AccountAPI {
    private let session: URLSession
    private let cookieStore: WKHTTPCookieStore
    /// This device's message key for the signed-in account, once the site has it.
    private var messageKey: (account: Int, key: MessageCrypto.DeviceKey)?
    /// Each conversation's devices, from its last answer, to seal the next message for.
    private var conversationKeys: [String: MessageKeys] = [:]
    /// Whether each conversation is end-to-end encrypted, from its last answer.
    private var conversationE2ee: [String: Bool] = [:]
    /// Messages already opened, by envelope and what it was opened as.
    private var opened: [String: String] = [:]
    /// v3: the words exactly as sealed and the franking key, by envelope and
    /// then by message id, for a report the site can check.
    private var frankedBySlot: [String: (words: String, franking: String)] = [:]
    private var franked: [Int: (words: String, franking: String)] = [:]
    /// The account's uuid, as envelopes name players (messages.php's `me`).
    private var me: String?
    /// Message Recovery keys this device set up, this launch: no note about them in conversations.
    private var ownRecovery = Set<String>()
    /// The history being sealed again (historyStep()).
    private var historyJob: HistoryJob?

    /// `protocolClasses` answer instead of the site: the screenshot tests'
    /// made-up account.
    init(protocolClasses: [AnyClass] = []) {
        let configuration = URLSessionConfiguration.ephemeral
        // Cookies live in WebKit's store, not URLSession's: they are copied in
        // for each request and any the site sets are copied back.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])
        session = URLSession(configuration: configuration)
        cookieStore = WKWebsiteDataStore.default().httpCookieStore
    }

    /// The signed-in account, from /v2/app/account.php. A good answer is also
    /// kept for offline use (OfflineStore), without its csrf token.
    func snapshot() async throws -> AccountSnapshot {
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appAccount))
        let reply = Self.nativeReply(data)

        // A site without the native API at either address: nginx's own 404
        // page, not our JSON.
        if response.statusCode == 404 && reply == nil {
            return try await legacySnapshot()
        }
        let body = try Self.nativeBody(data, reply: reply, status: response.statusCode)
        let snapshot = try Self.decode(AccountSnapshot.self, body)
        remember(snapshot.csrf)
        OfflineStore.save(Self.withoutToken(body), as: .settings, generation: generation)
        return snapshot
    }

    /// GET /v2/app/dashboard.php: everything on the native dashboard.
    func dashboard() async throws -> Dashboard {
        try await nativeGet(SiteURLs.appDashboard, as: Dashboard.self, keep: .dashboard)
    }

    /// GET /v2/app/leaderboard.php: the three boards.
    func leaderboard() async throws -> Leaderboard {
        try await nativeGet(SiteURLs.appLeaderboard, as: Leaderboard.self, keep: .leaderboard)
    }

    // MARK: - Profiles and friends

    /// GET /v2/app/profile.php: a player's profile, or with no id the
    /// player's own, which is also kept for offline use (without its token).
    func profile(id: String? = nil) async throws -> PlayerProfile {
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appProfile(id: id)))
        let body = try Self.nativeBody(data, reply: Self.nativeReply(data), status: response.statusCode)
        let profile = try Self.decode(PlayerProfile.self, body)
        remember(profile.csrf)
        if id == nil {
            OfflineStore.save(Self.withoutToken(body), as: .profile, generation: generation)
        }
        return profile
    }

    /// GET /v2/app/search.php: one page of players whose name has `query` in
    /// it. `query` should already be PlayerSearch.term()'s.
    func searchPlayers(_ query: String, page: Int = 0) async throws -> PlayerSearch {
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appSearch(query, page: page)))
        let body = try Self.nativeBody(data, reply: Self.nativeReply(data), status: response.statusCode)
        return try Self.decode(PlayerSearch.self, body)
    }

    /// Sends a friend request (account_change=add_friend).
    func addFriend(_ playerID: String) async throws {
        let uuid = try Self.uuidField(playerID)
        try await withToken { csrf in
            try await self.change("add_friend", [("uuid", uuid)], csrf: csrf)
        }
    }

    /// Accepts or declines a request someone sent (account_change=pending_friend).
    func answerFriendRequest(from playerID: String, accept: Bool) async throws {
        let uuid = try Self.uuidField(playerID)
        try await withToken { csrf in
            try await self.change("pending_friend", [("uuid", uuid), ("r", accept ? "1" : "0")], csrf: csrf)
        }
    }

    /// Unfriends a player, or takes back a request sent to them
    /// (account_change=delete_friend removes whatever is between the two).
    func removeFriend(_ playerID: String) async throws {
        let uuid = try Self.uuidField(playerID)
        try await withToken { csrf in
            try await self.change("delete_friend", [("uuid", uuid), ("r", "0")], csrf: csrf)
        }
    }

    /// Changes the player's status line (account_change=bio). The site keeps
    /// it to 200 characters and one line, and only once the address is
    /// verified.
    func updateBio(_ text: String) async throws {
        let line = Self.bioLine(text)
        try await withToken { csrf in
            try await self.change("bio", [("m", line)], csrf: csrf)
        }
    }

    /// One line, as the web's bio box sends it: newlines dropped.
    nonisolated static func bioLine(_ text: String) -> String {
        // By Character: "\r\n" is one line break. components(separatedBy:
        // .newlines) splits it into two scalars and left a double space.
        text.split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Messages

    /// GET /v2/app/messages.php: the inbox, newest conversation first, with
    /// each last message opened here for its preview.
    func conversations(before: Int? = nil) async throws -> Inbox {
        // The key goes to the site once a launch (AppModel), which keeps it fresh; from then on
        // the inbox names it too.
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appMessages(device: messageKey?.key.device, before: before)))
        var inbox = try Self.decode(Inbox.self, Self.messagesBody(data, status: response.statusCode))
        remember(inbox.csrf)
        noteMe(inbox.me)
        if inbox.deviceKnown == false { await registerAgain() }
        var key: MessageCrypto.DeviceKey?
        if inbox.conversations.contains(where: { $0.last.cipher != nil }) { key = try? await ownMessageKey() }
        for index in inbox.conversations.indices {
            let last = inbox.conversations[index].last
            guard !last.deleted, let cipher = last.cipher else { continue }
            let partner = PlayerID.raw(inbox.conversations[index].with.playerID) ?? ""
            if let text = openMessage(cipher, key: key, context: context(fromMe: last.fromMe, partner: partner, nonce: last.nonce)) {
                inbox.conversations[index].last.preview = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            } else {
                inbox.conversations[index].last.preview = "\u{1F512} Encrypted message"
            }
        }
        return inbox
    }

    /// GET /v2/app/messages.php?with=: one conversation, oldest first. With
    /// `after`, only what is newer than that message (an open conversation
    /// asks every few seconds), and with `since` too, what was edited or
    /// deleted since the last answer's `now`; with `before`, the page older;
    /// with `around`, the page with that message in the middle. `peek`: walked
    /// back to search it, not opened, so one taken out of the inbox stays out.
    func thread(with playerID: String, before: Int? = nil, after: Int? = nil, since: Date? = nil, around: Int? = nil,
                peek: Bool = false) async throws -> MessageThread {
        let raw = try Self.uuidField(playerID)
        let url = SiteURLs.appMessages(with: playerID, before: before, after: after, since: since, around: around, peek: peek,
                                       device: messageKey?.key.device)
        let (data, response) = try await sendNative(URLRequest(url: url))
        var thread = try Self.decode(MessageThread.self, Self.messagesBody(data, status: response.statusCode))
        remember(thread.csrf)
        noteMe(thread.me)
        conversationKeys[raw] = thread.keys
        conversationE2ee[raw] = thread.e2ee.on
        // The site didn't list this device among the account's (a registration that failed, or it
        // forgot it): handed over again, so messages are sealed for it.
        if let own = messageKey, thread.deviceKnown == false || !thread.keys.mine.contains(where: { $0.device == own.key.device }) {
            await registerAgain()
        }
        if let account = messageKey?.account {
            let fresh = MessageDeviceBook.newDevices(account: account, player: raw, keys: thread.keys, own: messageKey?.key.device,
                                                     ownRecovery: ownRecovery)
            if thread.e2ee.on { thread.newDevices = fresh }
        }
        var key: MessageCrypto.DeviceKey?
        if (thread.messages + thread.changed).contains(where: { $0.cipher != nil }) { key = try? await ownMessageKey() }
        let known = knownDevices(player: raw, keys: thread.keys)
        thread.messages = thread.messages.map { traced(reveal($0, key: key, partner: raw), known: known) }
        thread.changed = thread.changed.map { traced(reveal($0, key: key, partner: raw), known: known) }
        if thread.e2ee.on || thread.messages.contains(where: \.encrypted) { MessageSearchIndex.person(player: raw, thread.with) }
        return thread
    }

    /// GET /v2/app/messages.php?search=: what the site can read holding every
    /// word, newest first (in the conversation `with`, or all of them).
    /// `before`: the last page's `next`. Its `encrypted` says which
    /// conversations to search on this device (MessageSearchIndex).
    func searchMessages(_ text: String, with playerID: String? = nil, before: Int? = nil) async throws -> MessageSearch {
        let q = MessageText.cleaned(text)
        guard !q.isEmpty else { throw MessageRefusal(reason: "invalid") }
        let url = SiteURLs.appMessages(search: q, with: playerID.flatMap(PlayerID.raw), before: before, device: messageKey?.key.device)
        let (data, response) = try await sendNative(URLRequest(url: url))
        let answer = try Self.decode(MessageSearch.self, Self.messagesBody(data, status: response.statusCode))
        remember(answer.csrf)
        noteMe(answer.me)
        return answer
    }

    /// Every device this device has seen listed for each side of a
    /// conversation, its own included.
    private func knownDevices(player raw: String, keys: MessageKeys) -> (mine: Set<String>, theirs: Set<String>) {
        let book = messageKey.map { MessageDeviceBook.known(account: $0.account, player: raw) }
        var mine = Set(keys.mine.map(\.device) + (book?.mine ?? []))
        if let own = messageKey?.key.device { mine.insert(own) }
        return (mine, Set(keys.theirs.map(\.device) + (book?.theirs ?? [])))
    }

    /// An opened message sealed on a device that isn't one of its sender's
    /// (or a v1 envelope, which doesn't say) is marked untraced.
    private func traced(_ message: DirectMessage, known: (mine: Set<String>, theirs: Set<String>)) -> DirectMessage {
        var out = message
        guard let cipher = out.cipher, !out.sealed, !out.deleted, out.kind == nil else { return out }
        if let sealer = MessageCrypto.sealedBy(cipher) {
            // Sealed later (sent before encryption was on): by a device of either of them.
            out.untraced = out.resealed
                ? !(known.mine.contains(sealer) || known.theirs.contains(sealer))
                : !(out.fromMe ? known.mine : known.theirs).contains(sealer)
        } else {
            out.untraced = true
        }
        // Opened through a grant: only one of this player's own devices (or recovery key) gives one.
        if let own = messageKey?.key.device, let granter = MessageCrypto.granter(cipher, device: own), !known.mine.contains(granter) {
            out.untraced = true
        }
        return out
    }

    private func noteMe(_ uuid: String?) {
        if let uuid, uuid.count == 32, uuid.allSatisfy(\.isHexDigit) {
            me = uuid.lowercased()
            MessageStore.noteOwner(uuid)
        }
    }

    /// This device's key handed to the site again: it no longer has it.
    private func registerAgain() async {
        messageKey = nil
        _ = try? await ownMessageKey()
    }

    /// What the site says a message is, which a v2 envelope must have been sealed as.
    private func context(fromMe: Bool, partner: String, nonce: String?) -> MessageCrypto.Context? {
        guard let me, !partner.isEmpty else { return nil }
        return MessageCrypto.Context(sender: fromMe ? me : partner, recipient: fromMe ? partner : me, nonce: nonce)
    }

    /// POST action=send, sealed for both players' devices: the site never
    /// has the words. `nonce` is the message's own id on this device, the
    /// same for every retry of it, so the site stores it once.
    /// `replyTo`: the message it answers.
    func sendMessage(to playerID: String, text: String, nonce: String, replyTo: Int? = nil) async throws -> SentMessage {
        let to = try Self.uuidField(playerID)
        let body = MessageText.cleaned(text)
        guard MessageText.isVisible(body) else { throw MessageRefusal(reason: "empty") }
        let nonce = MessageText.isNonce(nonce) ? nonce : MessageText.nonce()
        guard MessageText.length(body) <= MessageText.maxLength else { throw MessageRefusal(reason: "too_long") }
        var fields = [("action", "send"), ("to", to), ("nonce", nonce)]
        if let replyTo, replyTo > 0 { fields.append(("reply_to", String(replyTo))) }
        let reply = try await wordsPost(to, text: body, fields: fields, nonce: nonce)
        var sent = try Self.decode(SentMessage.self, reply)
        if let cipher = sent.message.cipher {
            if let ctx = context(fromMe: sent.message.fromMe, partner: to, nonce: sent.message.nonce) { opened[Self.openedKey(cipher, ctx)] = body }
            sent.message = reveal(sent.message, key: nil, partner: to)
        }
        return sent
    }

    /// POST action=edit: one of the player's own, within a minute of sending.
    /// `encrypted`: it was, so the edit is too, whatever the conversation is now.
    /// `nonce`: the message's own, which the edit is bound to.
    func editMessage(_ messageID: Int, with playerID: String, text: String, encrypted: Bool = false,
                     nonce: String? = nil) async throws -> DirectMessage {
        let with = try Self.uuidField(playerID)
        guard messageID > 0 else { throw MessageRefusal(reason: "not_found") }
        let body = MessageText.cleaned(text)
        guard MessageText.isVisible(body) else { throw MessageRefusal(reason: "empty") }
        let reply = try await wordsPost(with, text: body, fields: [("action", "edit"), ("message", String(messageID))],
                                        seal: encrypted, nonce: nonce ?? "")
        let message = try Self.decode(ChangedMessage.self, reply).message
        guard let cipher = message.cipher else { return message }
        if let ctx = context(fromMe: message.fromMe, partner: with, nonce: message.nonce) { opened[Self.openedKey(cipher, ctx)] = body }
        return reveal(message, key: nil, partner: with)
    }

    /// POST action=e2ee: end-to-end encryption on or off, for both of them.
    /// This device's key goes first, so there is one to seal for.
    func setEncrypted(_ on: Bool, with playerID: String) async throws -> ConversationEncryption {
        let with = try Self.uuidField(playerID)
        try await ownMessageKey()
        let reply = try await messagesPost([("action", "e2ee"), ("with", with), ("on", on ? "1" : "0")])
        let e2ee = try Self.decode(EncryptionChange.self, reply).e2ee
        conversationE2ee[with] = e2ee.on
        conversationKeys[with] = nil
        return e2ee
    }

    /// Once a conversation is encrypted, one batch of what was sent before as
    /// plain text, sealed here as it was sent (by whom, to whom, under its
    /// nonce) for every device of both, and handed back: the site takes each
    /// only if it commits to the words it has. `after`: past the ones it
    /// wouldn't take. The caller asks again until `done`.
    func sealHistory(with playerID: String, after: Int = 0) async throws -> HistorySealing {
        let raw = try Self.uuidField(playerID)
        let key = try await ownMessageKey()
        var components = URLComponents(url: SiteURLs.appMessages(with: playerID, device: key.device), resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "plain", value: "1"), URLQueryItem(name: "after", value: String(max(0, after)))]
        let (data, response) = try await sendNative(URLRequest(url: components.url!))
        let batch = try Self.decode(PlainBatch.self, Self.messagesBody(data, status: response.statusCode))
        remember(batch.csrf)
        noteMe(batch.me)
        conversationKeys[raw] = batch.keys
        conversationE2ee[raw] = batch.e2ee.on
        guard batch.e2ee.on, let last = batch.plain.last?.id else {
            return HistorySealing(plainLeft: batch.plainLeft, after: after, done: true)
        }
        let own = MessageKeys.Device(device: key.device, key: key.publicKey)
        var items: [[String: Any]] = []
        for message in batch.plain {
            guard let ctx = context(fromMe: message.fromMe, partner: raw, nonce: message.nonce),
                  let cipher = try? MessageCrypto.seal(message.text, for: batch.keys.all + [own], from: key, context: ctx),
                  let got = try? MessageCrypto.opening(cipher, with: key, context: ctx), let franking = got.franking else { continue }
            let slot = Self.openedKey(cipher, ctx)
            opened[slot] = got.text
            frankedBySlot[slot] = (got.words, franking)
            items.append(["id": message.id, "cipher": cipher, "franking": franking])
        }
        guard !items.isEmpty else { return HistorySealing(plainLeft: batch.plainLeft, after: last, done: false) }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: items), as: UTF8.self)
        let reply = try Self.decode(SealedHistory.self, try await messagesPost([("action", "seal_history"), ("with", raw), ("items", json)]))
        conversationKeys[raw] = reply.keys
        // A device of theirs appeared: sealed again for it next time. Anything else refused: past it.
        let again = reply.refused.values.contains("keys_changed")
        return HistorySealing(plainLeft: reply.plainLeft, after: again ? after : last, done: reply.plainLeft == 0)
    }

    /// POST action=react: the player's reaction to a message, or "" to take it off.
    func react(to messageID: Int, with playerID: String, emoji: String) async throws -> DirectMessage {
        let with = try Self.uuidField(playerID)
        guard messageID > 0 else { throw MessageRefusal(reason: "not_found") }
        let reply = try await messagesPost([("action", "react"), ("message", String(messageID)), ("emoji", emoji)])
        let message = try Self.decode(ChangedMessage.self, reply).message
        guard message.cipher != nil else { return message }
        let key = try? await ownMessageKey()
        return reveal(message, key: key, partner: with)
    }

    /// POST action=typing: the player is typing to them, or stopped.
    func setTyping(_ on: Bool, to playerID: String) async throws {
        let with = try Self.uuidField(playerID)
        _ = try await messagesPost([("action", "typing"), ("with", with), ("on", on ? "1" : "0")])
    }

    /// POST action=delete: one of the player's own, for both of them.
    func deleteMessage(_ messageID: Int) async throws -> DirectMessage {
        guard messageID > 0 else { throw MessageRefusal(reason: "not_found") }
        // A deleted message has nothing in it to open, and isn't to be found on this device either.
        let reply = try await messagesPost([("action", "delete"), ("message", String(messageID))])
        let message = try Self.decode(ChangedMessage.self, reply).message
        MessageSearchIndex.remove(id: message.id)
        return message
    }

    /// POST action=settings: what the player shares while messaging (nil
    /// leaves one as it is).
    func messageSettings(readReceipts: Bool? = nil, typing: Bool? = nil) async throws -> MessageSettings {
        var fields = [("action", "settings")]
        if let readReceipts { fields.append(("read_receipts", readReceipts ? "1" : "0")) }
        if let typing { fields.append(("typing", typing ? "1" : "0")) }
        return try Self.decode(SettingsChange.self, try await messagesPost(fields)).settings
    }

    /// Signing out and forgetting this iPhone: the site stops sealing messages
    /// for its key, and the key is deleted from the Keychain, so nothing sent
    /// after can be read here. Signing in again makes a new one.
    func forgetMessageKey() async {
        var account = messageKey?.account
        if account == nil { account = try? await snapshot().account.id }
        if let device = messageKey?.key.device ?? account.flatMap({ MessageKeychain.existing(for: $0)?.device }) {
            _ = try? await messagesPost([("action", "forget_key"), ("device", device)])
        }
        if let account { MessageKeychain.forget(account) }
        messageKey = nil
    }

    /// This device's key, handed to the site once a launch so messages are
    /// sealed for it. Called at sign-in, and before anything is opened.
    @discardableResult
    func ownMessageKey() async throws -> MessageCrypto.DeviceKey {
        if let messageKey { return messageKey.key }
        let account = try await snapshot().account.id
        guard let key = MessageKeychain.key(for: account) else { throw AccountError.unavailable("no message key") }
        _ = try await messagesPost([("action", "register_key"), ("public_key", key.publicKey), ("label", Self.deviceLabel)])
        messageKey = (account, key)
        return key
    }

    static var deviceLabel: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }

    // MARK: - Encrypted history on a new device

    /// A device of this player's (or the Message Recovery key) that opens a
    /// message seals its key again for another of theirs: a grant.
    struct HistoryJob {
        var granter: MessageCrypto.DeviceKey
        var target: MessageKeys.Device
        var pair: String?
        var after = 0
        var granted = 0
        var unopenable = 0
    }

    struct HistoryProgress: Equatable {
        var granted = 0
        var unopenable = 0
        var done = false
        /// This device got its history: what it couldn't open is opened again.
        var received = false
    }

    struct RecoveryState: Equatable {
        var available = false
        var set = false
        var attemptsLeft: Int?
        var salt: String?
        var iterations: Int?
    }

    struct HistoryFailure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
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

    /// GET ?recovery=1: this account's Message Recovery.
    func recoveryState() async throws -> RecoveryState {
        try await ownMessageKey()
        let r = try await messagesGet([("recovery", "1")])["recovery"] as? [String: Any] ?? [:]
        return RecoveryState(available: r["available"] as? Bool ?? false, set: r["set"] as? Bool ?? false,
                             attemptsLeft: Self.intValue(r["attempts_left"]), salt: r["salt"] as? String,
                             iterations: Self.intValue(r["iterations"]))
    }

    /// Message Recovery on, or a new PIN: a new recovery key whose private
    /// half is sealed under the PIN on this device. Then historyStep() backs
    /// up what this device can read.
    func setUpRecovery(pin: String) async throws {
        guard let typed = MessageCrypto.pin(pin) else { throw MessageRefusal(reason: "invalid") }
        let key = try await ownMessageKey()
        let made = try await Task.detached(priority: .userInitiated) {
            let made = try MessageCrypto.newRecovery(typed)
            return (made.key.device, made.key.publicKey, made.request)
        }.value
        _ = try await messagesPost([("action", "recovery_set")] + made.2)
        ownRecovery.insert(made.0)
        historyJob = HistoryJob(granter: key, target: MessageKeys.Device(device: made.0, key: made.1))
    }

    func recoveryOff() async throws {
        _ = try await messagesPost([("action", "recovery_off")])
    }

    /// The recovery key back with the PIN (one of the site's tries); then
    /// historyStep() unlocks this device's history with it.
    func openRecovery(pin: String) async throws {
        guard let typed = MessageCrypto.pin(pin) else { throw MessageRefusal(reason: "invalid") }
        let key = try await ownMessageKey()
        let state = try await recoveryState()
        guard state.set, let saltText = state.salt, let salt = MessageCrypto.data(base64URL: saltText),
              let iterations = state.iterations else { throw MessageRefusal(reason: "not_found") }
        let keys = try await Task.detached(priority: .userInitiated) {
            let keys = try MessageCrypto.pinKeys(typed, salt: salt, iterations: iterations)
            return (keys.auth, keys.wrap.withUnsafeBytes { Data($0) })
        }.value
        let answer = Self.object(try await messagesPost([("action", "recovery_open"), ("auth", MessageCrypto.base64URL(keys.0))]))
        guard let device = answer["device"] as? String, let publicKey = answer["key"] as? String, let sealed = answer["sealed"] as? String,
              let recovery = try? MessageCrypto.openRecovery(device: device, key: publicKey, sealed: sealed, wrap: SymmetricKey(data: keys.1))
        else { throw HistoryFailure("Your message backup couldn't be opened.") }
        historyJob = HistoryJob(granter: recovery, target: MessageKeys.Device(device: key.device, key: key.publicKey))
    }

    /// This device asks for its history: a code to type on another device of the player's.
    func pairRequest() async throws -> (code: String, seconds: Int) {
        let key = try await ownMessageKey()
        let code = MessageCrypto.newPairCode()
        guard let tag = MessageCrypto.pairTag(code, publicKey: key.publicKey) else { throw MessageRefusal(reason: "invalid") }
        _ = try await messagesPost([("action", "register_key"), ("public_key", key.publicKey), ("label", Self.deviceLabel)])
        let reply = Self.object(try await messagesPost([("action", "pair_request"), ("device", key.device), ("tag", tag)]))
        return (MessageCrypto.formatPairCode(code), Self.intValue(reply["pair_seconds"]) ?? 900)
    }

    /// Where this device's ask is: waiting, done, expired or none.
    func pairState() async throws -> String {
        let key = try await ownMessageKey()
        return try await messagesGet([("pairing", "1"), ("device", key.device)])["state"] as? String ?? "none"
    }

    func pairCancel() async {
        guard let key = try? await ownMessageKey() else { return }
        _ = try? await messagesPost([("action", "pair_cancel"), ("device", key.device)])
    }

    /// The device showing the code the player typed, which historyStep() then
    /// sends this device's history to. The code proves the key is that
    /// device's, not one the site made.
    func pairFind(code: String) async throws -> PairAsk {
        guard MessageCrypto.pairCode(code) != nil else { throw MessageRefusal(reason: "invalid") }
        let key = try await ownMessageKey()
        let asks = try await messagesGet([("pairing", "1")])["pairing"] as? [[String: Any]] ?? []
        for ask in asks {
            guard let device = ask["device"] as? String, device != key.device, let publicKey = ask["key"] as? String,
                  let tag = ask["tag"] as? String, MessageCrypto.pairMatches(code, device: device, key: publicKey, tag: tag) else { continue }
            historyJob = HistoryJob(granter: key, target: MessageKeys.Device(device: device, key: publicKey), pair: device)
            return PairAsk(device: device, key: publicKey, label: ask["label"] as? String ?? "")
        }
        throw HistoryFailure("No device is waiting with that code. Check it, or start again on the new device.")
    }

    /// One batch of the history job: what the granter opens and the target
    /// doesn't, sealed for it. Asked again until done.
    func historyStep() async throws -> HistoryProgress {
        guard var job = historyJob else { return HistoryProgress(done: true) }
        let todo = try await messagesGet([("grants", "1"), ("for", job.target.device), ("from", job.granter.device), ("after", String(job.after))])
        job.unopenable += Self.intValue(todo["unopenable"]) ?? 0
        var items: [[String: Any]] = []
        for item in todo["items"] as? [[String: Any]] ?? [] {
            guard let id = Self.intValue(item["id"]), let cipher = item["cipher"] as? String,
                  let grant = try? MessageCrypto.grant(cipher, from: job.granter, to: job.target) else { job.unopenable += 1; continue }
            items.append(["id": id, "grant": grant])
        }
        if !items.isEmpty {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: items), as: UTF8.self)
            let reply = Self.object(try await messagesPost([("action", "grant"), ("for", job.target.device), ("items", json)]))
            job.granted += (reply["granted"] as? [Any])?.count ?? 0
        }
        let next = Self.intValue(todo["next"]) ?? 0
        let done = (todo["done"] as? Bool ?? false) || next <= job.after
        job.after = next
        guard done else {
            historyJob = job
            return HistoryProgress(granted: job.granted, unopenable: job.unopenable)
        }
        historyJob = nil
        if let pair = job.pair { _ = try? await messagesPost([("action", "pair_done"), ("device", pair)]) }
        let received = job.target.device == messageKey?.key.device
        if received { historyReceived() }
        return HistoryProgress(granted: job.granted, unopenable: job.unopenable, done: true, received: received)
    }

    func cancelHistory() {
        historyJob = nil
    }

    /// This device can read more now: what it couldn't open is opened again when shown.
    func historyReceived() {
        opened = [:]
        frankedBySlot = [:]
    }

    /// Signed out, or someone else in: the last account's key and conversations go.
    func forgetMessages() {
        messageKey = nil
        conversationKeys = [:]
        conversationE2ee = [:]
        opened = [:]
        frankedBySlot = [:]
        franked = [:]
        me = nil
    }

    private static func openedKey(_ cipher: String, _ context: MessageCrypto.Context) -> String {
        cipher + "|" + context.sender + "|" + context.recipient + "|" + context.nonce
    }

    /// Remembered by the envelope and what it was opened as: an edit is a new
    /// envelope, an inbox row says nothing of edits, and the same envelope
    /// said to be something else is opened again.
    /// Without a context (a site that doesn't say `me` yet) only a v1 envelope opens.
    private func openMessage(_ cipher: String, key: MessageCrypto.DeviceKey?, context: MessageCrypto.Context?) -> String? {
        let slot = context.map { Self.openedKey(cipher, $0) } ?? cipher + "|"
        if let known = opened[slot] { return known }
        guard let key, let got = try? MessageCrypto.opening(cipher, with: key, context: context) else { return nil }
        opened[slot] = got.text
        if let franking = got.franking { frankedBySlot[slot] = (got.words, franking) }
        return got.text
    }

    private func reveal(_ message: DirectMessage, key: MessageCrypto.DeviceKey?, partner: String) -> DirectMessage {
        var out = message
        if out.deleted { MessageSearchIndex.remove(id: out.id) }
        guard !out.deleted, let cipher = out.cipher else { return out }
        let ctx = context(fromMe: out.fromMe, partner: partner, nonce: out.nonce)
        if let text = openMessage(cipher, key: key, context: ctx) {
            out.text = text
            out.sealed = false
            if let ctx, out.id > 0, let sealed = frankedBySlot[Self.openedKey(cipher, ctx)] { franked[out.id] = sealed }
            if out.kind == nil { MessageSearchIndex.add(player: partner, message: out) }
        } else {
            out.text = ""
            out.sealed = true
            // Only once a key was tried: without one yet, it may open later.
            if key != nil { MessageSearchIndex.unreadable(player: partner, id: out.id) }
        }
        return out
    }

    /// Plain text, or once the conversation is encrypted, sealed for both
    /// players' devices and this one. Sealed again if the site says it was
    /// turned on meanwhile, or that a device is new since the last answer.
    /// `seal`: an edit of an encrypted message, sealed whatever the conversation is now.
    /// `nonce`: the message's own, which its envelope is bound to (an edit keeps the original's).
    private func wordsPost(_ playerID: String, text: String, fields: [(String, String)], seal: Bool = false,
                           nonce: String = "") async throws -> Data {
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
            do {
                return try await messagesPost(form)
            } catch let refusal as MessageRefusal
                where (refusal.reason == "keys_changed" || refusal.reason == "encryption_required") && refusal.keys != nil {
                conversationKeys[playerID] = refusal.keys
                if let e2ee = refusal.e2ee { conversationE2ee[playerID] = e2ee.on }
                if refusal.sealed { seal = true }
            }
        }
        throw MessageRefusal(reason: "keys_changed")
    }

    /// POST action=read: what `playerID` sent, up to and including message
    /// `upTo` (all of it without one), is read. Returns the messages still
    /// unread across every conversation, when the site says.
    @discardableResult
    func markMessagesRead(from playerID: String, upTo: Int? = nil) async throws -> Int? {
        let with = try Self.uuidField(playerID)
        var fields = [("action", "read"), ("with", with)]
        if let upTo, upTo > 0 { fields.append(("up_to", String(upTo))) }
        let reply = try await messagesPost(fields)
        return Self.unreadCount(reply)
    }

    /// POST action=block or unblock. Blocking also ends the friendship, and
    /// neither can message the other or send a friend request; they aren't
    /// told. Returns the unread count, when the site says.
    @discardableResult
    func setBlocked(_ playerID: String, _ blocked: Bool) async throws -> Int? {
        let with = try Self.uuidField(playerID)
        let reply = try await messagesPost([("action", blocked ? "block" : "unblock"), ("with", with)])
        return Self.unreadCount(reply)
    }

    /// POST action=mute: the conversation's notifications, for the viewer only, for a while or
    /// until turned off (`nil` unmutes). Its messages still count as unread.
    func muteConversation(_ playerID: String, for length: MuteLength?) async throws -> ConversationMute? {
        let with = try Self.uuidField(playerID)
        let reply = try await messagesPost([("action", "mute"), ("with", with), ("for", length?.field ?? "0")])
        return try Self.decode(MuteChange.self, reply).muted
    }

    /// POST action=hide: the conversation out of the viewer's inbox (and marked read) until a newer
    /// message or it is opened again. `deleteMine` also deletes everything they sent in it, for both.
    func hideConversation(_ playerID: String, deleteMine: Bool) async throws -> Int? {
        let with = try Self.uuidField(playerID)
        let reply = try await messagesPost([("action", "hide"), ("with", with), ("delete", deleteMine ? "1" : "0")])
        // What they sent in it is deleted for both: not to be found on this device either.
        if deleteMine { MessageSearchIndex.removeMine(player: with) }
        return Self.unreadCount(reply)
    }

    /// POST action=report: files a message the player received in the
    /// admin panel's User Feedback.
    /// `text`: an encrypted message as this device opened it, since the site
    /// can't read it.
    func reportMessage(_ messageID: Int, reason: ReportReason, note: String, text: String = "") async throws {
        guard messageID > 0 else { throw MessageRefusal(reason: "not_found") }
        let note = MessageText.prefix(MessageText.cleaned(note), scalars: 500)
        // v3: the words as sealed and the franking key, so the site can check them.
        let sealed = franked[messageID]
        _ = try await messagesPost([("action", "report"), ("message", String(messageID)),
                                    ("reason", reason.rawValue), ("note", note),
                                    ("text", sealed?.words ?? MessageText.prefix(MessageText.cleaned(text), scalars: MessageText.maxLength)),
                                    ("franking", sealed?.franking ?? "")])
    }

    /// One change to messages, with the session's token (and once more with
    /// a fresh one if the site has moved on).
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

    // MARK: - Push notifications

    /// POST /v2/app/push.php action=register: the account's notifications go
    /// to this device (a token another account had here becomes this one's).
    func registerPush(token: String, environment: String) async throws {
        try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.appPush)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody([("action", "register"), ("token", token),
                                              ("environment", environment), ("csrf", csrf)])
            let (data, response) = try await self.sendNative(request)
            _ = try Self.messagesBody(data, status: response.statusCode)
        }
    }

    /// POST /v2/app/push.php action=unregister: no more notifications on this
    /// device. Needs no session, so it works after the site has signed out.
    func unregisterPush(token: String) async throws {
        var request = URLRequest(url: SiteURLs.appPush)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("action", "unregister"), ("token", token)])
        let (data, response) = try await sendNative(request)
        _ = try Self.messagesBody(data, status: response.statusCode)
    }

    /// The body of a /v2/app/messages.php answer that worked, or the error
    /// it stands for: a MessageRefusal for the reasons the screens explain.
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
                                 attemptsLeft: intValue(object?["attempts_left"]), status: status)
        default:
            if (500...599).contains(status) { throw AccountError.server(serverErrorMessage(status)) }
            throw AccountError.unavailable(reason)
        }
    }

    nonisolated static func unreadCount(_ data: Data) -> Int? {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return intValue(object?["unread"])
    }

    // MARK: - Feedback

    /// GET /v2/app/feedback.php: the Send Feedback form, with the session's
    /// token. A site without the endpoint yet gets the web form's subjects
    /// (FeedbackForm.builtIn) and a token from the account endpoint.
    ///
    /// The form is kept for a few minutes (CacheAge.feedbackForm), so opening
    /// it again (Report a Problem from a game, then from Settings) asks
    /// nothing: it only changes when the site's subjects or the player's
    /// address do. The token it goes back with is the session's, which a send
    /// renews by itself when the site has moved on (withToken).
    func feedbackForm() async throws -> FeedbackForm {
        if let kept = keptForm, let token, !token.isEmpty,
           Date().timeIntervalSince(kept.at) < CacheAge.feedbackForm {
            var form = kept.form
            form.csrf = token
            return form
        }
        // Signed out while it was on its way: not the next account's form.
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

    /// The Send Feedback form as last read, and when.
    private var keptForm: (form: FeedbackForm, at: Date)?

    /// Sends feedback (account_change=feedback), as the web form's
    /// feedback.js does: the subject's code, the message, and whether a
    /// reply is wanted.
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

    /// POST /v2/app/daily.php: claims today's daily reward. A day already
    /// claimed (on the website, another device) is not an error: the answer
    /// pays nothing and carries the reward as it stands.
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

    /// A /v2/app/daily.php answer, or the error it stands for.
    nonisolated static func dailyClaimReply(_ data: Data, status: Int) throws -> DailyClaim {
        let reply = nativeReply(data)
        switch reply?.reason {
        case "csrf": throw AccountError.staleToken
        case "review": throw AccountError.server("This is a demo account for App Review, so rewards aren't saved.")
        case "claimed":
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let raw = object["daily"],
                  let json = try? JSONSerialization.data(withJSONObject: raw) else {
                throw AccountError.server("Today's reward is already yours. Come back tomorrow!")
            }
            let daily = try decode(Dashboard.Daily.self, json)
            return DailyClaim(granted: 0, peppers: nil, daily: daily)
        default:
            let body = try nativeBody(data, reply: reply, status: status)
            return try decode(DailyClaim.self, body)
        }
    }

    // MARK: - Updates

    /// GET api.empanadas.io/v1/updates.php: one announcement, the request the
    /// site's Updates page makes (SiteURLs.updatesAPI). Public, so it goes
    /// without the session's cookies, as the site's pages ask for it.
    func announcement(page: Int = 0, id: String? = nil, fresh: Bool = false) async throws -> AnnouncementReply {
        var request = URLRequest(url: SiteURLs.updatesAPI(page: page, post: id, fresh: fresh))
        request.setValue(await WebEnvironment.userAgent(), forHTTPHeaderField: "User-Agent")
        let (data, response) = try await transfer(request)
        guard let http = response as? HTTPURLResponse else { throw AccountError.network }
        guard http.statusCode == 200 else { throw AccountError.unavailable("HTTP \(http.statusCode)") }
        return try Self.decode(AnnouncementReply.self, data)
    }

    // MARK: - Save points

    /// GET /v2/gamehistory.php: the newest save points, or with `before` the
    /// page older than that one, and the account as it is now. The site's
    /// own endpoint for its dashboard's "Manage game data" dialog, rather
    /// than one of /v2/app/: it answers {"result": Bool, "reason": String?}.
    func savePoints(before: Int? = nil) async throws -> SavePointsPage {
        let (data, response) = try await send(URLRequest(url: SiteURLs.gameHistory(before: before)))
        return try Self.decode(SavePointsPage.self, Self.gameHistoryBody(data, status: response.statusCode))
    }

    /// POST /v2/gamehistory.php: puts the account's saves back the way save
    /// point `id` had them. The site first keeps what it replaces as a save
    /// point of its own, so the restore can be undone from the same list.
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

    /// The body of a /v2/gamehistory.php answer that says it worked, or the
    /// error it stands for. Its reasons are the ones the site's dashboard
    /// explains (SavePointsReason).
    nonisolated static func gameHistoryBody(_ data: Data, status: Int) throws -> Data {
        guard let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let result = reply["result"] as? Bool else {
            if status == 429 { throw AccountError.rateLimited }
            if (500...599).contains(status) { throw AccountError.server(serverErrorMessage(status)) }
            // A site without the endpoint yet: nginx's own 404 page.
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

    /// The uuid field account_edit.php takes: 32 hex digits, no dashes.
    private nonisolated static func uuidField(_ playerID: String) throws -> String {
        guard let raw = PlayerID.raw(playerID) else { throw AccountError.server("That player couldn't be found.") }
        return raw
    }

    // MARK: - The csrf token

    /// The session's csrf token as the site last handed it out, with an
    /// account or profile answer. One per session: forgotten at sign-out.
    private var token: String?

    private func remember(_ csrf: String) {
        if !csrf.isEmpty { token = csrf }
    }

    /// Deletes the site's cookies (the session, UAK) from WebKit's store,
    /// before a sign-in: the last account's could otherwise ride along with
    /// the new session's, and the site answer for the old account until a
    /// page replaced them. Cloudflare's are kept, they are not the account's.
    /// Local storage is left alone: it holds the games' saves.
    func forgetSession() async {
        token = nil
        keptForm = nil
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

    /// Runs a change with the session's token: the one last seen, else a
    /// fresh one from /v2/app/account.php. The site clears its token after a
    /// mismatch (when a web page issued a new one meanwhile), so on that the
    /// change is tried once more with a fresh one.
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

    /// One /v2/app/ endpoint, decoded, and kept in OfflineStore when good.
    private func nativeGet<T: Decodable>(_ url: URL, as type: T.Type, keep key: OfflineStore.Key) async throws -> T {
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: url))
        let body = try Self.nativeBody(data, reply: Self.nativeReply(data), status: response.statusCode)
        let value = try Self.decode(T.self, body)
        OfflineStore.save(body, as: key, generation: generation)
        return value
    }

    /// The body of a successful /v2/app/ answer, or the error it stands for.
    /// A 404 that is not our JSON is a site without the endpoint deployed; a
    /// 5xx that is not, the server (or Cloudflare in front of it) failing.
    nonisolated static func nativeBody(_ data: Data, reply: (ok: Bool, reason: String?)?, status: Int) throws -> Data {
        guard let reply else {
            if (500...599).contains(status) { throw AccountError.server(serverErrorMessage(status)) }
            throw AccountError.unavailable("HTTP \(status)")
        }
        if reply.ok { return data }
        switch reply.reason {
        case "no_session": throw AccountError.signedOut
        default: throw AccountError.unavailable(reply.reason ?? "HTTP \(status)")
        }
    }

    nonisolated static func serverErrorMessage(_ status: Int) -> String {
        "Empanadas.io is having trouble right now (error \(status)). Try again in a bit."
    }

    private nonisolated static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw AccountError.unavailable("unexpected reply")
        }
    }

    /// The reply with its csrf token blanked: what goes to disk. A token
    /// belongs to the session it was issued in, and a blank one makes
    /// SettingsModel fetch a fresh one before it changes anything.
    nonisolated static func withoutToken(_ data: Data) -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return data }
        if object["csrf"] != nil { object["csrf"] = "" }
        return (try? JSONSerialization.data(withJSONObject: object)) ?? data
    }

    /// The answer every /v2/app/ endpoint gives: {"ok": Bool, "reason": String?}.
    /// Nil when the body is not that (an HTML error page, a proxy's answer).
    nonisolated static func nativeReply(_ data: Data) -> (ok: Bool, reason: String?)? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let ok = object["ok"] as? Bool else { return nil }
        return (ok, object["reason"] as? String)
    }

    /// GET /v2/getdata.php?type=app_settings, which /v2/app/account.php replaced.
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
            OfflineStore.save(Self.withoutToken(data), as: .settings, generation: generation)
            return snapshot
        } catch {
            throw AccountError.unavailable("HTTP \(response.statusCode)")
        }
    }

    /// One account_change=settings write, as the account page's
    /// bindSettingSelect() sends it.
    func update(_ field: String, to value: Int, csrf: String) async throws {
        try await change("settings", [(field, String(value))], csrf: csrf)
    }

    /// Deletes the account: the same account_edit.php request the account
    /// page's Danger Zone sends. The site checks the typed phrase (DELETE)
    /// itself; the Settings screen asks the player for it.
    func deleteAccount(confirmation: String, csrf: String) async throws {
        try await change("delete_account", [("cp", confirmation)], csrf: csrf)
    }

    /// POST /v2/account_edit.php, the handler behind every change on the
    /// account page (update_account() in the site's accountedit JS).
    private func change(_ action: String, _ fields: [(String, String)], csrf: String) async throws {
        var request = URLRequest(url: SiteURLs.page("/v2/account_edit.php"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("account_change", action)] + fields + [("csrf", csrf)])

        let (data, response) = try await send(request)
        if response.statusCode == 429 { throw AccountError.rateLimited }
        guard response.statusCode == 200 else { throw AccountError.server("Error \(response.statusCode)") }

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

    /// account_edit.php says "csrf" when the settings token is stale, and
    /// CSRF_FAIL_MSG ("Your request has expired or was invalid. ...") for
    /// the friend and bio changes.
    nonisolated static func isStaleToken(_ reason: String) -> Bool {
        reason == "csrf" || reason.hasPrefix("Your request has expired or was invalid")
    }

    // MARK: - Signing in

    /// POST /v2/app/signin.php: signs this session (the web views' cookies)
    /// in with the code a sign-in in the browser came back with, and the
    /// verifier of the request it was for (SignInRequest). The site sets the
    /// signed-in session's cookies, which send() copies into WebKit's store.
    ///
    /// Returns the account's username as the site gives it, or nil if the
    /// answer did not include one: what the first dashboard of the session
    /// is checked against (DashboardModel.expect).
    @discardableResult
    func redeemSignIn(code: String, verifier: String) async throws -> String? {
        var request = URLRequest(url: SiteURLs.appSignIn)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("code", code), ("verifier", verifier)])

        let (data, response) = try await sendNative(request)
        if response.statusCode == 429 { throw SignInError(reason: "rate_limited") }
        guard let reply = Self.nativeReply(data) else {
            throw SignInError(reason: "HTTP \(response.statusCode)")
        }
        guard reply.ok else { throw SignInError(reason: reply.reason ?? "HTTP \(response.statusCode)") }
        token = nil
        return Self.signedInUsername(data)
    }

    /// account.username from signin.php's answer.
    nonisolated static func signedInUsername(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = object["account"] as? [String: Any],
              let username = account["username"] as? String, !username.isEmpty else { return nil }
        return username
    }

    /// Does the site still consider this session signed in? Nil when it could
    /// not be asked.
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

    /// Same request as pingSite() in the desktop app.
    func ping() async -> Ping {
        var components = URLComponents(url: SiteURLs.page("/v2/ping.php"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "usingnativeapp", value: "1"),
            URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970 * 1000))),
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 8
        guard let result = try? await send(request) else {
            return Ping(ok: false, status: 0, pong: false)
        }
        let (data, response) = result
        let ok = (200..<300).contains(response.statusCode)
        return Ping(ok: ok, status: response.statusCode, pong: ok && plainText(data) == "Pong!")
    }

    // MARK: - Plumbing

    private func getDataURL(_ type: String) -> URL {
        var components = URLComponents(url: SiteURLs.page("/v2/getdata.php"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "type", value: type)]
        return components.url!
    }

    /// Until when the native API's old address is used: set once the site
    /// turned out to be one from before the move.
    private var oldAPIUntil: Date?

    /// How long the old address is used before /v2/app/ is tried again.
    private static let oldAPIRecheck: TimeInterval = 60 * 60

    /// A request to the native API: at /v2/app/, or at its old address,
    /// /v2/ios/, when the site answers /v2/app/ with nginx's own 404 page
    /// rather than our JSON (a site from before the move), and then for
    /// oldAPIRecheck. So the app works whichever of it and the site is updated
    /// first. The API's own 404 ({"ok": false}) is an answer, never retried.
    /// Safe for the sign-in's POST too: an address the site does not have
    /// changed nothing.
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

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw AccountError.network }
        var request = request
        let cookies = await cookieStore.allCookies().filter { Self.cookie($0, appliesTo: url) }
        for (name, value) in HTTPCookie.requestHeaderFields(with: cookies) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue(await WebEnvironment.userAgent(), forHTTPHeaderField: "User-Agent")

        let (data, response) = try await transfer(request)
        guard let http = response as? HTTPURLResponse else { throw AccountError.network }

        if let fields = http.allHeaderFields as? [String: String], let responseURL = http.url {
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: responseURL) {
                await cookieStore.setCookie(cookie)
            }
        }
        return (data, http)
    }

    /// The request itself, tried once more on a failure worth retrying, and
    /// any failure to get an answer as AccountError.network.
    private func transfer(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch let error where Self.isWorthRetrying(error, request) && !Task.isCancelled {
            // Just after launch, after a while away, the connection is often
            // still coming up (the radio waking, Wi-Fi rejoining, a VPN): the
            // first request fails at once though a moment later it would not.
            try? await Task.sleep(for: .seconds(1.5))
            do {
                return try await session.data(for: request)
            } catch {
                throw AccountError.network
            }
        } catch {
            throw AccountError.network
        }
    }

    /// A failure to try once more: one before the site has answered, on a
    /// request that changes nothing (a change may have reached the site
    /// before the connection dropped). Not a timeout, which has already
    /// waited long enough.
    nonisolated static func isWorthRetrying(_ error: Error, _ request: URLRequest) -> Bool {
        guard (request.httpMethod ?? "GET") == "GET", let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
                .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed].contains(error.code)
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
        return domainMatches && path.hasPrefix(cookie.path)
    }

    nonisolated static func formBody(_ fields: [(String, String)]) -> Data {
        // ASCII only: CharacterSet.alphanumerics would let "é" through
        // unencoded.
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

    /// The site's reasons are written for SweetAlert and may carry <br> and
    /// <b>; the native alert shows plain text.
    nonisolated static func stripTags(_ html: String) -> String {
        html.replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Each conversation's devices as this device last saw them, by account and
/// player, kept between launches: a device that appears is said in the
/// conversation (MessageThread.newDevices).
enum MessageDeviceBook {
    static let key = "messageDevices"

    private struct Entry: Codable {
        var theirs: [String]
        var mine: [String]
    }

    /// Every device seen for that conversation so far, each side.
    @MainActor
    static func known(account: Int, player: String) -> (theirs: [String], mine: [String]) {
        let all = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        let entry = all[String(account) + ":" + player]
        return (entry?.theirs ?? [], entry?.mine ?? [])
    }

    /// New devices since last time, or nil (and nil the first time); what is
    /// seen now is remembered.
    @MainActor
    static func newDevices(account: Int, player: String, keys: MessageKeys, own: String?, ownRecovery: Set<String> = []) -> NewDevices? {
        let defaults = UserDefaults.standard
        var all = (defaults.data(forKey: key)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        let slot = String(account) + ":" + player
        let was = all[slot]
        let theirs = keys.theirs.map(\.device)
        let mine = keys.mine.map(\.device).filter { $0 != own }
        func union(_ a: [String], _ b: [String]) -> [String] {
            var seen = Set<String>()
            return Array((a + b).filter { seen.insert($0).inserted }.suffix(40))
        }
        all[slot] = Entry(theirs: union(was?.theirs ?? [], theirs), mine: union(was?.mine ?? [], mine))
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: key) }
        guard let was else { return nil }
        func added(_ list: [MessageKeys.Device], _ seen: [String], recovery: Bool) -> Int {
            list.filter { ($0.recovery ?? false) == recovery && $0.device != own && !ownRecovery.contains($0.device) && !seen.contains($0.device) }.count
        }
        let fresh = NewDevices(theirs: added(keys.theirs, was.theirs, recovery: false), mine: added(keys.mine, was.mine, recovery: false),
                               theirsRecovery: added(keys.theirs, was.theirs, recovery: true) > 0,
                               mineRecovery: added(keys.mine, was.mine, recovery: true) > 0)
        return fresh.theirs + fresh.mine > 0 || fresh.theirsRecovery || fresh.mineRecovery ? fresh : nil
    }
}

/// The devices a keys_changed, no_keys or encryption_required refusal names,
/// and with encryption_required, the conversation's encryption now.
private struct RefusalKeys: Decodable {
    var keys: MessageKeys?
    var e2ee: ConversationEncryption?
    var sealed: Bool?
}
