import Foundation
import UIKit
import UserNotifications

struct MessageRetraction: Equatable, Sendable {
    let messageID: Int
    /// Who sent it, or the group it was in.
    let from: String?
    let badge: Int?
    let unread: Int?

    init?(userInfo: [AnyHashable: Any]) {
        guard let dm = userInfo["dm"] as? [String: Any],
              let id = (dm["retract"] as? NSNumber)?.intValue, id > 0 else { return nil }
        messageID = id
        from = ((dm["group"] ?? dm["from"]) as? String).flatMap(PlayerID.raw)
        badge = (dm["badge"] as? NSNumber)?.intValue
        unread = (dm["unread"] as? NSNumber)?.intValue
    }
}

struct MessageReadSync: Equatable, Sendable {
    let from: String
    let upTo: Int
    let badge: Int?
    let unread: Int?

    init?(userInfo: [AnyHashable: Any]) {
        guard let dm = userInfo["dm"] as? [String: Any],
              let from = dm["read"] as? String, PlayerID.isValid(from) else { return nil }
        self.from = from.lowercased()
        upTo = max(0, (dm["up_to"] as? NSNumber)?.intValue ?? 0)
        badge = (dm["badge"] as? NSNumber)?.intValue
        unread = (dm["unread"] as? NSNumber)?.intValue
    }
}

struct MessageNotification: Equatable, Sendable {
    let from: String
    let messageID: Int
    /// For what the app says about a reply.
    let name: String?
    /// Apart from the badge, which counts friend requests too.
    let unread: Int?
    /// The app's own "didn't go" notification carries it, for the conversation's box.
    let draft: String?
    /// The draft's, from when it was first tried.
    let nonce: String?
    let edited: Bool
    /// The group it was sent in, and what it is called. Nil between two players.
    let group: String?
    let groupName: String?

    /// What it opens, and what a reply goes to.
    var conversation: String { group ?? from }
    var conversationName: String? { group == nil ? name : groupName }

    init(from: String, messageID: Int, name: String? = nil, unread: Int? = nil, draft: String? = nil, nonce: String? = nil,
         edited: Bool = false, group: String? = nil, groupName: String? = nil) {
        self.from = from
        self.messageID = messageID
        self.name = name
        self.unread = unread
        self.draft = draft
        self.nonce = nonce
        self.edited = edited
        self.group = group
        self.groupName = groupName
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let dm = userInfo["dm"] as? [String: Any],
              let from = dm["from"] as? String, PlayerID.isValid(from) else { return nil }
        self.from = from.lowercased()
        messageID = (dm["message"] as? NSNumber)?.intValue ?? 0
        name = (dm["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        unread = (dm["unread"] as? NSNumber)?.intValue
        draft = (dm["draft"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        // The site sends an encrypted message's own, which isn't a draft's.
        nonce = draft == nil ? nil : (dm["nonce"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        edited = ((dm["edited"] as? NSNumber)?.intValue ?? 0) == 1
        group = (dm["group"] as? String).flatMap(PlayerID.raw)
        groupName = (dm["group_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    var userInfo: [String: Any] {
        var dm: [String: Any] = ["from": from, "message": messageID]
        if let name { dm["name"] = name }
        if let draft { dm["draft"] = draft }
        if let nonce { dm["nonce"] = nonce }
        if let group { dm["group"] = group }
        if let groupName { dm["group_name"] = groupName }
        return ["dm": dm]
    }

    /// thread-id.
    static func threadID(for playerID: String) -> String {
        "dm-" + (PlayerID.raw(playerID) ?? playerID.lowercased())
    }
}

struct FriendNotification: Equatable, Sendable {
    enum Kind: String, Sendable {
        case request
        case accepted
    }

    let from: String
    let name: String
    let kind: Kind

    init(from: String, name: String, kind: Kind) {
        self.from = from
        self.name = name
        self.kind = kind
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let friend = userInfo["friend"] as? [String: Any],
              let from = friend["from"] as? String, PlayerID.isValid(from) else { return nil }
        self.from = from.lowercased()
        name = friend["name"] as? String ?? ""
        kind = Kind(rawValue: friend["kind"] as? String ?? "") ?? .request
    }

    var userInfo: [String: Any] {
        ["friend": ["from": from, "name": name, "kind": kind.rawValue]]
    }

    static let threadID = "friends"
}

struct PairNotification: Equatable, Sendable {
    let device: String
    let label: String

    init(device: String, label: String) {
        self.device = device
        self.label = label
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let pair = userInfo["pair"] as? [String: Any], let device = pair["device"] as? String,
              device.count == 32, device.allSatisfy(\.isHexDigit) else { return nil }
        self.device = device.lowercased()
        label = pair["label"] as? String ?? ""
    }

    var userInfo: [String: Any] {
        ["pair": ["device": device, "label": label]]
    }

    static let threadID = "pair"
}

struct RestoreNotification: Equatable, Sendable {
    let from: String
    let name: String
    /// Restored only.
    let device: String?
    let label: String

    init(from: String, name: String, device: String? = nil, label: String = "") {
        self.from = from
        self.name = name
        self.device = device
        self.label = label
    }

    init?(userInfo: [AnyHashable: Any]) {
        let restored = userInfo["restored"] as? [String: Any]
        guard let body = restored ?? userInfo["restore"] as? [String: Any],
              let from = body["from"] as? String, PlayerID.isValid(from) else { return nil }
        self.from = from.lowercased()
        name = body["name"] as? String ?? ""
        label = body["label"] as? String ?? ""
        if restored != nil {
            guard let device = body["device"] as? String, device.count == 32, device.allSatisfy(\.isHexDigit) else { return nil }
            self.device = device.lowercased()
        } else {
            device = nil
        }
    }

    var userInfo: [String: Any] {
        if let device { return ["restored": ["from": from, "name": name, "device": device, "label": label]] }
        return ["restore": ["from": from, "name": name]]
    }

    static let threadID = "restore"
}

struct DailyNotification: Equatable, Sendable {
    let day: String
    let streak: Int
    let reward: Int

    init(day: String, streak: Int, reward: Int) {
        self.day = day
        self.streak = streak
        self.reward = reward
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let daily = userInfo["daily"] as? [String: Any], let day = daily["on"] as? String else { return nil }
        self.day = day
        streak = max(0, (daily["streak"] as? NSNumber)?.intValue ?? 0)
        reward = max(0, (daily["reward"] as? NSNumber)?.intValue ?? 0)
    }

    var userInfo: [String: Any] {
        ["daily": ["on": day, "streak": streak, "reward": reward]]
    }

    static let threadID = "daily"
}

/// "score": a friend's new best in a game passed the player's. A tap opens the game.
struct ScoreNotification: Equatable, Sendable {
    /// The site's, for all of them (_score_push.php).
    static let threadID = "score"

    let from: String
    let name: String
    let game: Game

    init(from: String, name: String, game: Game) {
        self.from = from
        self.name = name
        self.game = game
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let score = userInfo["score"] as? [String: Any],
              let from = score["from"] as? String, PlayerID.isValid(from),
              let game = (score["game"] as? String).flatMap({ Game(rawValue: $0) }) else { return nil }
        self.from = from.lowercased()
        name = score["name"] as? String ?? ""
        self.game = game
    }

    var userInfo: [String: Any] { ["score": ["from": from, "name": name, "game": game.rawValue]] }
}

/// "broadcast": the site's broadcast channel, one notification to every device that hasn't turned it off (a new announcement, an event). `post` is the announcement it is about, if any; a tap opens it, or Updates.
struct BroadcastNotification: Equatable, Sendable {
    let post: String?

    init(post: String? = nil) {
        self.post = post
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let broadcast = userInfo["broadcast"] as? [String: Any] else { return nil }
        post = (broadcast["post"] as? String).flatMap { Announcement.isID($0) ? $0 : nil }
            ?? (broadcast["post"] as? NSNumber).map(\.stringValue)
    }

    var userInfo: [String: Any] {
        ["broadcast": post.map { ["post": $0] } ?? [:]]
    }

    static let threadID = "broadcast"
}

/// "versus": a friend's Tower Versus challenge, sent when the app wasn't connected to hear it (category tower_challenge). Accept joins it in Tower, Decline turns it down, a tap opens Tower on it.
struct VersusNotification: Equatable, Sendable {
    let matchID: String
    let from: String
    let name: String
    let expires: Date?

    init(matchID: String, from: String, name: String, expires: Date? = nil) {
        self.matchID = matchID
        self.from = from
        self.name = name
        self.expires = expires
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let versus = userInfo["versus"] as? [String: Any],
              let id = versus["id"] as? String, GameQuery.isMatchID(id) else { return nil }
        matchID = id
        from = (versus["from"] as? String).flatMap(PlayerID.raw) ?? ""
        name = versus["name"] as? String ?? ""
        expires = (versus["expires"] as? NSNumber).flatMap { $0.doubleValue > 0 ? Date(timeIntervalSince1970: $0.doubleValue) : nil }
    }

    var userInfo: [String: Any] {
        var versus: [String: Any] = ["id": matchID, "from": from, "name": name]
        if let expires { versus["expires"] = Int(expires.timeIntervalSince1970) }
        return ["versus": versus]
    }

    static let threadID = "versus"
}

/// The challenge was answered (here or elsewhere) or called off: its notification goes.
struct VersusRetraction: Equatable, Sendable {
    let matchID: String

    init?(userInfo: [AnyHashable: Any]) {
        guard let versus = userInfo["versus"] as? [String: Any],
              let id = versus["retract"] as? String, GameQuery.isMatchID(id) else { return nil }
        matchID = id
    }
}

enum PushNotice: Equatable, Sendable {
    case message(MessageNotification)
    case friend(FriendNotification)
    case pair(PairNotification)
    case restore(RestoreNotification)
    case daily(DailyNotification)
    case broadcast(BroadcastNotification)
    case versus(VersusNotification)
    case score(ScoreNotification)

    init?(userInfo: [AnyHashable: Any]) {
        if let message = MessageNotification(userInfo: userInfo) {
            self = .message(message)
        } else if let friend = FriendNotification(userInfo: userInfo) {
            self = .friend(friend)
        } else if let pair = PairNotification(userInfo: userInfo) {
            self = .pair(pair)
        } else if let restore = RestoreNotification(userInfo: userInfo) {
            self = .restore(restore)
        } else if let daily = DailyNotification(userInfo: userInfo) {
            self = .daily(daily)
        } else if let broadcast = BroadcastNotification(userInfo: userInfo) {
            self = .broadcast(broadcast)
        } else if let versus = VersusNotification(userInfo: userInfo) {
            self = .versus(versus)
        } else if let score = ScoreNotification(userInfo: userInfo) {
            self = .score(score)
        } else {
            return nil
        }
    }

    var route: NativeRoute {
        switch self {
        case .message(let message): .messages(message.conversation)
        case .friend(let friend): .profile(friend.from)
        case .pair: .messages(nil)
        case .restore(let restore): restore.device == nil ? .messages(restore.from) : .messages(nil)
        case .daily: .home
        case .broadcast(let broadcast): .updates(broadcast.post)
        case .versus(let versus): .game(.tower, .match(versus.matchID))
        case .score(let score): .game(score.game)
        }
    }
}

/// The categories the site's payloads name ("category" in aps).
enum NotificationActions {
    static let messageCategory = "message"
    static let friendRequestCategory = "friend_request"
    static let towerChallengeCategory = "tower_challenge"
    static let reply = "reply"
    static let markRead = "read"
    static let accept = "accept"
    static let decline = "decline"

    static var categories: Set<UNNotificationCategory> {
        // Answering for the player needs the phone unlocked: someone holding it locked can read what the lock screen shows, and no more.
        let replyButton = UNTextInputNotificationAction(
            identifier: reply, title: String(localized: "Reply"), options: [.authenticationRequired],
            icon: UNNotificationActionIcon(systemImageName: "arrowshape.turn.up.left"),
            textInputButtonTitle: String(localized: "Send"), textInputPlaceholder: String(localized: "Message"))
        let readButton = UNNotificationAction(identifier: markRead, title: String(localized: "Mark as Read"), options: [],
                                              icon: UNNotificationActionIcon(systemImageName: "envelope.open"))
        let acceptButton = UNNotificationAction(identifier: accept, title: String(localized: "Accept"), options: [.authenticationRequired],
                                                icon: UNNotificationActionIcon(systemImageName: "person.crop.circle.badge.checkmark"))
        let declineButton = UNNotificationAction(identifier: decline, title: String(localized: "Decline"),
                                                 options: [.authenticationRequired, .destructive],
                                                 icon: UNNotificationActionIcon(systemImageName: "xmark"))
        // Accept goes straight into the match.
        let playButton = UNNotificationAction(identifier: accept, title: String(localized: "Accept"), options: [.foreground],
                                              icon: UNNotificationActionIcon(systemImageName: "bolt.fill"))
        let passButton = UNNotificationAction(identifier: decline, title: String(localized: "Decline"),
                                              options: [.authenticationRequired, .destructive],
                                              icon: UNNotificationActionIcon(systemImageName: "xmark"))
        return [
            UNNotificationCategory(identifier: messageCategory, actions: [replyButton, readButton], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: String(localized: "New message"), options: []),
            UNNotificationCategory(identifier: friendRequestCategory, actions: [acceptButton, declineButton], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: String(localized: "Friend request"), options: []),
            UNNotificationCategory(identifier: towerChallengeCategory, actions: [playButton, passButton], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: String(localized: "Tower challenge"), options: []),
        ]
    }
}

/// And which APNs it is for.
enum PushToken {
    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// A build run from Xcode gets APNs' sandbox tokens; TestFlight and the App Store production.
    static var environment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    /// What the app shows here, of the languages it has.
    static var language: String { Bundle.main.preferredLocalizations.first ?? "en" }
}

enum PushPermission: Equatable, Sendable {
    /// The inbox offers to turn them on.
    case notAsked
    case on
    /// Only the Settings app can turn them back on.
    case off
}

/// What Settings has a switch for, by the site's name for it (app/push.php).
enum PushKind: String, CaseIterable, Sendable {
    case messages
    case friends
    case challenges
    case scores
    case reminders
    case broadcast
}

@MainActor
@Observable
final class PushNotifications: NSObject {
    /// The notification center's delegate from launch (AppDelegate), before the model exists.
    static let shared = PushNotifications()

    private(set) var permission: PushPermission = .notAsked

    /// A tap that came first waits for it.
    @ObservationIgnored weak var app: AppModel? {
        didSet { openPending() }
    }

    @ObservationIgnored private var pendingTap: PushNotice?
    @ObservationIgnored private let defaults = UserDefaults.standard

    /// Kept so it can be handed back at sign-out, even after a relaunch.
    private static let tokenKey = "push.token"
    var deviceToken: String? { defaults.string(forKey: Self.tokenKey) }
    /// And when the site was last given it for the signed-in account.
    private static let sentTokenKey = "push.sentToken"
    private static let sentAtKey = "push.sentAt"
    /// The zone the site was given with it: a trip somewhere else sends it again, so the daily reminder comes at 8PM there.
    private static let sentZoneKey = "push.sentZone"
    private static let sentLanguageKey = "push.sentLanguage"
    private static func choiceKey(_ kind: PushKind) -> String { "push.\(kind.rawValue)" }
    private static let sentOffKey = "push.sentOff"
    /// Raised when the site keeps something new about the device, so an update sends it again at once: 2 links it to this sign-in, 3 says whether it wants friends' scores, 4 messages, friend requests and challenges, 5 the app's language, 6 that it shows groups.
    private static let sentVersionKey = "push.sentVersion"
    private static let version = 6
    /// Counts sign-ins and sign-outs.
    @ObservationIgnored private var signInEpoch = 0
    /// The sign-out couldn't reach the site.
    private static let unregisterKey = "push.unregisterPending"
    /// So the site's copy is kept up to date (and back if it was lost).
    static let resendAfter: TimeInterval = 7 * 24 * 60 * 60

    /// Before any arrives (AppDelegate, at launch).
    nonisolated static func registerCategories() {
        UNUserNotificationCenter.current().setNotificationCategories(NotificationActions.categories)
    }

    /// The kinds the player turned off here; the rest are on.
    private(set) var off = Set(PushKind.allCases.filter {
        UserDefaults.standard.object(forKey: PushNotifications.choiceKey($0)) as? Bool == false
    })

    func isOn(_ kind: PushKind) -> Bool { !off.contains(kind) }

    func set(_ kind: PushKind, on: Bool) {
        guard on != isOn(kind) else { return }
        if on { off.remove(kind) } else { off.insert(kind) }
        defaults.set(on, forKey: Self.choiceKey(kind))
        if kind == .reminders, !on { dailyClaimed() }
        Task { await refresh() }
    }

    // MARK: - Permission

    /// Registers with APNs when allowed and signed in. Runs at start and on coming to the front.
    func refresh() async {
        permission = await Self.currentPermission()
        // Challenges that ran out while nobody looked.
        await Self.removeDelivered(challengesBefore: Date())
        // A hand-back from the last sign-out goes first: once the token is registered for the current account it must not then arrive and take it away.
        await retryUnregister()
        if permission == .on, app?.session == .signedIn {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    /// Once. True when they said yes.
    @discardableResult
    func requestPermission() async -> Bool {
        let granted = await Self.ask()
        permission = await Self.currentPermission()
        if granted, app?.session == .signedIn {
            UIApplication.shared.registerForRemoteNotifications()
        }
        return granted
    }

    func openSystemSettings() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    // MARK: - The device token

    /// Unless the site already has it for this account and lately.
    func didRegister(_ deviceToken: Data) {
        let token = PushToken.hex(deviceToken)
        defaults.set(token, forKey: Self.tokenKey)
        guard let app, app.session == .signedIn else { return }
        let zone = TimeZone.current.identifier
        let off = self.off
        if defaults.string(forKey: Self.sentTokenKey) == token,
           defaults.string(forKey: Self.sentZoneKey) == zone,
           defaults.string(forKey: Self.sentLanguageKey) == PushToken.language,
           Set(defaults.stringArray(forKey: Self.sentOffKey) ?? []) == Set(off.map(\.rawValue)),
           defaults.integer(forKey: Self.sentVersionKey) == Self.version,
           let at = defaults.object(forKey: Self.sentAtKey) as? Date,
           at.isFresh(for: Self.resendAfter) {
            return
        }
        let epoch = signInEpoch
        Task {
            do {
                try await app.account.registerPush(token: token, environment: PushToken.environment, timeZone: zone, off: off)
                guard epoch == signInEpoch else { return await registeredLate(token) }
                // A sign-out still to hand this token back would take it from the account just given it.
                if defaults.string(forKey: Self.unregisterKey) == token {
                    defaults.removeObject(forKey: Self.unregisterKey)
                }
                defaults.set(token, forKey: Self.sentTokenKey)
                defaults.set(zone, forKey: Self.sentZoneKey)
                defaults.set(PushToken.language, forKey: Self.sentLanguageKey)
                defaults.set(off.map(\.rawValue), forKey: Self.sentOffKey)
                defaults.set(Self.version, forKey: Self.sentVersionKey)
                defaults.set(Date(), forKey: Self.sentAtKey)
                // Switched again meanwhile, and the two may have arrived either way round.
                if off != self.off { await refresh() }
            } catch {
                // Tried again at the next launch or return to the front. It may have got there all the same.
                if epoch != signInEpoch { await registeredLate(token) }
            }
        }
    }

    /// The account signed out while the site was being given its token: taken back, or given to the account signed in now.
    private func registeredLate(_ token: String) async {
        if app?.session == .signedIn {
            defaults.removeObject(forKey: Self.sentTokenKey)
            await refresh()
        } else {
            defaults.set(token, forKey: Self.unregisterKey)
            await retryUnregister()
        }
    }

    func signedIn() {
        signInEpoch += 1
        defaults.removeObject(forKey: Self.sentTokenKey)
        defaults.removeObject(forKey: Self.sentAtKey)
        Task { await refresh() }
    }

    func signedOut() {
        signInEpoch += 1
        defaults.removeObject(forKey: Self.sentTokenKey)
        defaults.removeObject(forKey: Self.sentAtKey)
        if let token = defaults.string(forKey: Self.tokenKey) {
            defaults.set(token, forKey: Self.unregisterKey)
            Task { await retryUnregister() }
        }
        Task {
            await Self.setBadge(0)
            await Self.removeDelivered(thread: nil)
        }
    }

    private func retryUnregister() async {
        guard let token = defaults.string(forKey: Self.unregisterKey), let app else { return }
        do {
            try await app.account.unregisterPush(token: token)
            if defaults.string(forKey: Self.unregisterKey) == token {
                defaults.removeObject(forKey: Self.unregisterKey)
            }
        } catch {
            // Kept for the next try.
        }
    }

    // MARK: - On screen

    /// Set whatever the permission says: the system ignores it when badges are off, and a launch for a notification's button hasn't read it yet.
    func setBadge(_ count: Int) {
        Task { await Self.setBadge(count) }
    }

    func retract(_ retraction: MessageRetraction) async {
        // A file can be removed while the device is locked.
        MessagePhotos.shared.forget(messageID: retraction.messageID)
        await DeletedMessages.add(MessagesGone(from: retraction.from, ids: [retraction.messageID]))
        await Self.removeDelivered(message: retraction.messageID)
        if let badge = retraction.badge { await Self.setBadge(badge) }
        if let unread = retraction.unread { app?.setUnreadMessages(unread) }
    }

    func retract(_ retraction: VersusRetraction) async {
        await Self.removeDelivered(challenge: retraction.matchID)
    }

    func readElsewhere(_ sync: MessageReadSync) async {
        await Self.removeRead(thread: MessageNotification.threadID(for: sync.from), upTo: sync.upTo)
        if let badge = sync.badge { await Self.setBadge(badge) }
        if let unread = sync.unread { app?.setUnreadMessages(unread) }
    }

    /// Today's is claimed, so its reminder is no longer true.
    func dailyClaimed() {
        Task { await Self.removeDelivered(thread: DailyNotification.threadID) }
    }

    /// In the app, rather than from its notification.
    func friendRequestAnswered(from playerID: String) {
        Task { await Self.removeDelivered(requestFrom: playerID) }
    }

    /// All of its notifications go: it was deleted.
    func conversationOpened(with playerID: String) {
        let thread = MessageNotification.threadID(for: playerID)
        Task { await Self.removeDelivered(thread: thread) }
    }

    /// From the inbox. A reply that didn't go stays: its words are nowhere else.
    func conversationRead(with playerID: String) {
        let thread = MessageNotification.threadID(for: playerID)
        Task { await Self.removeRead(thread: thread) }
    }

    /// On screen. A reply from a notification that didn't go, and that wasn't tapped to get here, is put in its box as its notification goes.
    func conversationShown(with playerID: String) {
        let thread = MessageNotification.threadID(for: playerID)
        Task {
            let replies = await Self.unsentReplies(thread: thread)
            if let first = replies.first {
                // Gone again meanwhile, or another still to be put back: for the next time it is opened.
                guard let app, app.session == .signedIn, app.unsentReply == nil,
                      let open = app.visibleConversation, PlayerID.same(open, playerID) else { return }
                app.unsentReply = (playerID, replies.compactMap(\.draft).joined(separator: "\n"), replies.count == 1 ? first.nonce : nil)
                app.openConversationNudges += 1
            }
            await Self.removeDelivered(thread: thread)
        }
    }

    private func open(_ notice: PushNotice) {
        pendingTap = notice
        openPending()
    }

    private func openPending() {
        guard let notice = pendingTap, let app else { return }
        pendingTap = nil
        if case .message(let message) = notice {
            if let draft = message.draft { app.unsentReply = (message.conversation, draft, message.nonce) }
            if let open = app.visibleConversation, PlayerID.same(open, message.conversation) {
                app.openConversationNudges += 1
                return
            }
        }
        app.navigateFromOutside(to: notice.route)
    }

    /// Not for the conversation on screen, which shows the message itself. Home hears of a friend request at once.
    private func presentation(for notice: PushNotice?) -> UNNotificationPresentationOptions {
        switch notice {
        case .message(let message):
            if let unread = message.unread { app?.setUnreadMessages(unread) }
            if let open = app?.visibleConversation, PlayerID.same(open, message.conversation) {
                app?.openConversationNudges += 1
                return []
            }
            // An edit's words in place of the first's: in Notification Center, without a banner.
            if message.edited { return [.list] }
        case .friend:
            app?.friendsChanged()
        case .pair(let pair):
            // Not on the device that asked; elsewhere Messages, if open, asks for the code.
            if pair.device == app?.account.ownMessageDevice { return [] }
            app?.pairAsked += 1
        case .restore(let restore):
            // Not on the device being restored, which says so in the conversation.
            if let device = restore.device, device == app?.account.ownMessageDevice { return [] }
            if restore.device == nil, let open = app?.visibleConversation, PlayerID.same(open, restore.from) {
                app?.openConversationNudges += 1
                return []
            }
        case .daily, .score:
            break
        case .broadcast:
            if let app { Task { await app.updates.check(app: app) } }
        case .versus(let versus):
            if let expires = versus.expires, expires < Date() { return [] }
        case nil:
            break
        }
        return [.banner, .list, .sound]
    }

    // MARK: - The buttons on a notification

    private func perform(_ action: String, on notice: PushNotice, text: String?, notificationID: String) async {
        switch (notice, action) {
        case (_, UNNotificationDefaultActionIdentifier):
            // Before its conversation looks for replies that didn't go: this one is on its way there already.
            if case .message(let message) = notice, message.draft != nil { await Self.removeDelivered(ids: [notificationID]) }
            open(notice)
        case (.message(let message), NotificationActions.reply):
            await reply(text ?? "", to: message)
        case (.message(let message), NotificationActions.markRead):
            await markRead(message)
        case (.friend(let friend), NotificationActions.accept):
            await answer(friend, accept: true, notificationID: notificationID)
        case (.friend(let friend), NotificationActions.decline):
            await answer(friend, accept: false, notificationID: notificationID)
        case (.versus(let versus), NotificationActions.accept):
            await answer(versus, accept: true, notificationID: notificationID)
        case (.versus(let versus), NotificationActions.decline):
            await answer(versus, accept: false, notificationID: notificationID)
        default:
            break
        }
    }

    /// Sent as the conversation's box sends it, then read. One that doesn't go says so in a notification of the app's own, which opens the conversation with the reply in its box.
    private func reply(_ text: String, to message: MessageNotification) async {
        guard let app, app.session == .signedIn else { return }
        let text = MessageText.cleaned(text)
        guard !text.isEmpty else { return }
        let nonce = MessageText.nonce()
        var failure: Error?
        for _ in 0..<2 {
            do {
                try await UnsentMessages.sendFirst(to: message.conversation, app: app)
                _ = try await app.account.sendMessage(to: message.conversation, text: text, nonce: nonce)
                failure = nil
                break
            } catch {
                failure = error
                if (error as? AccountError) != .network { break }
            }
        }
        guard let failure else {
            await markRead(message)
            return
        }
        if (failure as? AccountError) == .signedOut { app.observe(.unsure) }
        let name = message.conversationName ?? String(localized: "them")
        let why = (failure as? MessageRefusal).map {
            message.group == nil ? MessageRefusal.text($0.reason, name: name, maxLength: MessageText.maxLength) : MessageRefusal.groupText($0.reason)
        } ?? failure.localizedDescription
        let unsent = MessageNotification(from: message.from, messageID: message.messageID, name: message.name, draft: text, nonce: nonce,
                                         group: message.group, groupName: message.groupName)
        await Self.post(title: String(localized: "Your reply to \(name) wasn't sent"), body: why + " " + String(localized: "Tap to try again."), about: .message(unsent))
    }

    private func markRead(_ message: MessageNotification) async {
        guard let app, app.session == .signedIn else { return }
        if let unread = try? await app.account.markMessagesRead(from: message.conversation,
                                                                upTo: message.messageID > 0 ? message.messageID : nil) {
            app.setUnreadMessages(unread)
        }
        await Self.removeRead(thread: MessageNotification.threadID(for: message.conversation))
    }

    /// One that can't be done says why and opens their profile.
    private func answer(_ friend: FriendNotification, accept: Bool, notificationID: String) async {
        guard let app, app.session == .signedIn else { return }
        do {
            try await app.account.answerFriendRequest(from: friend.from, accept: accept)
            await Self.removeDelivered(ids: [notificationID])
            await app.friendsChanged().value
        } catch {
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            let name = friend.name
            let title = switch (accept, name.isEmpty) {
            case (true, false): String(localized: "Couldn't accept \(name)'s friend request")
            case (true, true): String(localized: "Couldn't accept their friend request")
            case (false, false): String(localized: "Couldn't decline \(name)'s friend request")
            case (false, true): String(localized: "Couldn't decline their friend request")
            }
            await Self.post(title: title,
                            body: error.localizedDescription, about: .friend(friend))
        }
    }

    /// Accept opens the match whatever the answer, and Tower says if it is over. A Decline that didn't reach the site says so.
    private func answer(_ versus: VersusNotification, accept: Bool, notificationID: String) async {
        guard let app, app.session == .signedIn else { return }
        await Self.removeDelivered(ids: [notificationID])
        do {
            try await app.account.answerChallenge(versus.matchID, accept: accept)
        } catch {
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            if !accept, let error = error as? AccountError, error == .network || error == .signedOut {
                let title = versus.name.isEmpty ? String(localized: "Couldn't decline the challenge")
                    : String(localized: "Couldn't decline \(versus.name)'s challenge")
                await Self.post(title: title, body: error.localizedDescription, about: .versus(versus))
            }
        }
        if accept { open(.versus(versus)) }
    }

    // MARK: - The notification center, away from the main actor

    private nonisolated static func currentPermission() async -> PushPermission {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .off
        default: .on
        }
    }

    private nonisolated static func ask() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    private nonisolated static func setBadge(_ count: Int) async {
        try? await UNUserNotificationCenter.current().setBadgeCount(max(0, count))
    }

    private nonisolated static func removeDelivered(thread: String?) async {
        let center = UNUserNotificationCenter.current()
        guard let thread else {
            center.removeAllDeliveredNotifications()
            return
        }
        let ids = await center.deliveredNotifications()
            .filter { $0.request.content.threadIdentifier == thread }
            .map(\.request.identifier)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    /// By "dm" "message". `upTo` 0: all of them.
    private nonisolated static func removeRead(thread: String, upTo: Int = 0) async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications()
            .filter { $0.request.content.threadIdentifier == thread && isRead($0.request.content.userInfo, upTo: upTo) }
            .map(\.request.identifier)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    /// Never the app's own about a reply that didn't go, which names the message it answers but isn't about it.
    nonisolated static func isRead(_ userInfo: [AnyHashable: Any], upTo: Int) -> Bool {
        if MessageNotification(userInfo: userInfo)?.draft != nil { return false }
        guard upTo > 0 else { return true }
        let id = ((userInfo["dm"] as? [String: Any])?["message"] as? NSNumber)?.intValue ?? 0
        return id > 0 && id <= upTo
    }

    /// Oldest first.
    private nonisolated static func unsentReplies(thread: String) async -> [MessageNotification] {
        await UNUserNotificationCenter.current().deliveredNotifications()
            .filter { $0.request.content.threadIdentifier == thread }
            .sorted { $0.date < $1.date }
            .compactMap { MessageNotification(userInfo: $0.request.content.userInfo) }
            .filter { $0.draft != nil }
    }

    private nonisolated static func removeDelivered(message id: Int) async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications()
            .filter { note in
                let about = note.request.content.userInfo["dm"] as? [String: Any]
                return (about?["message"] as? NSNumber)?.intValue == id && about?["draft"] == nil
            }
            .map(\.request.identifier)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    private nonisolated static func removeDelivered(requestFrom playerID: String) async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications()
            .filter { note in
                guard let friend = FriendNotification(userInfo: note.request.content.userInfo) else { return false }
                return friend.kind == .request && PlayerID.same(friend.from, playerID)
            }
            .map(\.request.identifier)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    private nonisolated static func removeDelivered(challenge id: String) async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications()
            .filter { VersusNotification(userInfo: $0.request.content.userInfo)?.matchID == id }
            .map(\.request.identifier)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    private nonisolated static func removeDelivered(challengesBefore now: Date) async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications()
            .filter { note in
                guard let expires = VersusNotification(userInfo: note.request.content.userInfo)?.expires else { return false }
                return expires < now
            }
            .map(\.request.identifier)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    private nonisolated static func removeDelivered(ids: [String]) async {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// Something done from a notification's button that didn't work. A tap opens what `notice` is about.
    private nonisolated static func post(title: String, body: String, about notice: PushNotice) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        switch notice {
        case .message(let message):
            content.threadIdentifier = MessageNotification.threadID(for: message.conversation)
            content.userInfo = message.userInfo
        case .friend(let friend):
            content.threadIdentifier = FriendNotification.threadID
            content.userInfo = friend.userInfo
        case .pair(let pair):
            content.threadIdentifier = PairNotification.threadID
            content.userInfo = pair.userInfo
        case .restore(let restore):
            content.threadIdentifier = RestoreNotification.threadID
            content.userInfo = restore.userInfo
        case .daily(let daily):
            content.threadIdentifier = DailyNotification.threadID
            content.userInfo = daily.userInfo
        case .broadcast(let broadcast):
            content.threadIdentifier = BroadcastNotification.threadID
            content.userInfo = broadcast.userInfo
        case .versus(let versus):
            content.threadIdentifier = VersusNotification.threadID
            content.userInfo = versus.userInfo
        case .score(let score):
            content.threadIdentifier = ScoreNotification.threadID
            content.userInfo = score.userInfo
        }
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}

/// Not the async forms: those answer the system off the main thread, and UIKit crashes there when a notification is tapped.
extension PushNotifications: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let retraction = MessageRetraction(userInfo: notification.request.content.userInfo)
        let notice = PushNotice(userInfo: notification.request.content.userInfo)
        nonisolated(unsafe) let answer = completionHandler
        Task { @MainActor in
            if let retraction {
                await retract(retraction)
                answer([])
            } else {
                answer(presentation(for: notice))
            }
        }
    }

    /// The system waits for the answer, so a button's request is finished before the app is suspended again.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let notice = PushNotice(userInfo: response.notification.request.content.userInfo)
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        let id = response.notification.request.identifier
        nonisolated(unsafe) let answer = completionHandler
        Task { @MainActor in
            if let notice { await perform(action, on: notice, text: text, notificationID: id) }
            answer()
        }
    }
}
