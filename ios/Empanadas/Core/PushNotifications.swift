import Foundation
import UIKit
import UserNotifications

// Push notifications from the site through APNs (the site's v2/_push.php): direct messages, friend requests, accepted requests, and the broadcast channel (announcements to every device, which the player can turn off). The app asks the player first (the inbox's card, or Settings), then registers with APNs at every launch while signed in and hands the site its token (/v2/app/push.php). A message has Reply and Mark as Read, a friend request Accept and Decline, all without opening the app; a tap opens the conversation or profile. One for the conversation already on screen isn't shown. At sign-out the token is handed back so the next account doesn't get the last one's.

/// "dm" beside "aps" (pushMessagePayload() in v2/_push.php). A deleted message's silent notification: retract, badge, unread.
struct MessageRetraction: Equatable, Sendable {
    let messageID: Int
    let badge: Int?
    let unread: Int?

    init?(userInfo: [AnyHashable: Any]) {
        guard let dm = userInfo["dm"] as? [String: Any],
              let id = (dm["retract"] as? NSNumber)?.intValue, id > 0 else { return nil }
        messageID = id
        badge = (dm["badge"] as? NSNumber)?.intValue
        unread = (dm["unread"] as? NSNumber)?.intValue
    }
}

/// The site's pushReadPayload(): a silent notification ("dm": read, up_to, badge, unread). That conversation's notifications come off up to the message read (all for 0), and the badge is what still waits.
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
    /// Replaces its notification quietly (the site's pushEditPayload()).
    let edited: Bool

    init(from: String, messageID: Int, name: String? = nil, unread: Int? = nil, draft: String? = nil, edited: Bool = false) {
        self.from = from
        self.messageID = messageID
        self.name = name
        self.unread = unread
        self.draft = draft
        self.edited = edited
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let dm = userInfo["dm"] as? [String: Any],
              let from = dm["from"] as? String, PlayerID.isValid(from) else { return nil }
        self.from = from.lowercased()
        messageID = (dm["message"] as? NSNumber)?.intValue ?? 0
        name = (dm["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        unread = (dm["unread"] as? NSNumber)?.intValue
        draft = (dm["draft"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        edited = ((dm["edited"] as? NSNumber)?.intValue ?? 0) == 1
    }

    var userInfo: [String: Any] {
        var dm: [String: Any] = ["from": from, "message": messageID]
        if let name { dm["name"] = name }
        if let draft { dm["draft"] = draft }
        return ["dm": dm]
    }

    /// thread-id.
    static func threadID(for playerID: String) -> String {
        "dm-" + (PlayerID.raw(playerID) ?? playerID.lowercased())
    }
}

/// "friend": pushFriendPayload() in v2/_push.php.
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

/// "pair": pushPairPayload() in v2/_push.php. Another device of the player's asks for their encrypted messages; a tap opens Messages, which asks for its code.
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

/// "restore": pushRestorePayload() in v2/_push.php, a friend on a new device asking for the player's copy of their conversation; a tap opens it. "restored": pushRestoredPayload(), a friend sending their copy to one of the player's devices (`device`), said on the others.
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

/// "daily": dailyReminderPayload() in v2/_daily_push.php. The 8PM nudge to claim today's daily reward; a tap opens Home.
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

enum PushNotice: Equatable, Sendable {
    case message(MessageNotification)
    case friend(FriendNotification)
    case pair(PairNotification)
    case restore(RestoreNotification)
    case daily(DailyNotification)
    case broadcast(BroadcastNotification)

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
        } else {
            return nil
        }
    }

    var route: NativeRoute {
        switch self {
        case .message(let message): .messages(message.from)
        case .friend(let friend): .profile(friend.from)
        case .pair: .messages(nil)
        case .restore(let restore): restore.device == nil ? .messages(restore.from) : .messages(nil)
        case .daily: .home
        case .broadcast(let broadcast): .updates(broadcast.post)
        }
    }
}

/// The categories the site's payloads name ("category" in aps).
enum NotificationActions {
    static let messageCategory = "message"
    static let friendRequestCategory = "friend_request"
    static let reply = "reply"
    static let markRead = "read"
    static let accept = "accept"
    static let decline = "decline"

    static var categories: Set<UNNotificationCategory> {
        // Answering for the player needs the phone unlocked: someone holding it locked can read what the lock screen shows, and no more.
        let replyButton = UNTextInputNotificationAction(
            identifier: reply, title: "Reply", options: [.authenticationRequired],
            icon: UNNotificationActionIcon(systemImageName: "arrowshape.turn.up.left"),
            textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        let readButton = UNNotificationAction(identifier: markRead, title: "Mark as Read", options: [],
                                              icon: UNNotificationActionIcon(systemImageName: "envelope.open"))
        let acceptButton = UNNotificationAction(identifier: accept, title: "Accept", options: [.authenticationRequired],
                                                icon: UNNotificationActionIcon(systemImageName: "person.crop.circle.badge.checkmark"))
        let declineButton = UNNotificationAction(identifier: decline, title: "Decline",
                                                 options: [.authenticationRequired, .destructive],
                                                 icon: UNNotificationActionIcon(systemImageName: "xmark"))
        return [
            UNNotificationCategory(identifier: messageCategory, actions: [replyButton, readButton], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: "New message", options: []),
            UNNotificationCategory(identifier: friendRequestCategory, actions: [acceptButton, declineButton], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: "Friend request", options: []),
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
}

enum PushPermission: Equatable, Sendable {
    /// The inbox offers to turn them on.
    case notAsked
    case on
    /// Only the Settings app can turn them back on.
    case off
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
    /// Whether the site sends this device its broadcasts; on unless turned off.
    private static let broadcastKey = "push.broadcast"
    private static let sentBroadcastKey = "push.sentBroadcast"
    /// The sign-out couldn't reach the site.
    private static let unregisterKey = "push.unregisterPending"
    /// So the site's copy is kept up to date (and back if it was lost).
    static let resendAfter: TimeInterval = 7 * 24 * 60 * 60

    /// Before any arrives (AppDelegate, at launch).
    nonisolated static func registerCategories() {
        UNUserNotificationCenter.current().setNotificationCategories(NotificationActions.categories)
    }

    var broadcasts = UserDefaults.standard.object(forKey: PushNotifications.broadcastKey) as? Bool ?? true {
        didSet {
            defaults.set(broadcasts, forKey: Self.broadcastKey)
            Task { await refresh() }
        }
    }

    // MARK: - Permission

    /// Registers with APNs when allowed and signed in. Runs at start and on coming to the front.
    func refresh() async {
        permission = await Self.currentPermission()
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
        let broadcast = broadcasts
        if defaults.string(forKey: Self.sentTokenKey) == token,
           defaults.string(forKey: Self.sentZoneKey) == zone,
           (defaults.object(forKey: Self.sentBroadcastKey) as? Bool ?? true) == broadcast,
           let at = defaults.object(forKey: Self.sentAtKey) as? Date,
           Date().timeIntervalSince(at) < Self.resendAfter {
            return
        }
        Task {
            do {
                try await app.account.registerPush(token: token, environment: PushToken.environment, timeZone: zone,
                                                 broadcast: broadcast)
                // A sign-out still to hand this token back would take it from the account just given it.
                if defaults.string(forKey: Self.unregisterKey) == token {
                    defaults.removeObject(forKey: Self.unregisterKey)
                }
                defaults.set(token, forKey: Self.sentTokenKey)
                defaults.set(zone, forKey: Self.sentZoneKey)
                defaults.set(broadcast, forKey: Self.sentBroadcastKey)
                defaults.set(Date(), forKey: Self.sentAtKey)
            } catch {
                // Tried again at the next launch or return to the front.
            }
        }
    }

    func signedIn() {
        defaults.removeObject(forKey: Self.sentTokenKey)
        defaults.removeObject(forKey: Self.sentAtKey)
        Task { await refresh() }
    }

    /// A hand-back that can't reach the site is tried again later; no session is needed for it.
    func signedOut() {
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

    /// pushRetractPayload(): a message was deleted, so its notification comes off the lock screen and Notification Center, and the badge is what still waits.
    func retract(_ retraction: MessageRetraction) async {
        await Self.removeDelivered(message: retraction.messageID)
        if let badge = retraction.badge { await Self.setBadge(badge) }
        if let unread = retraction.unread { app?.setUnreadMessages(unread) }
    }

    func readElsewhere(_ sync: MessageReadSync) async {
        await Self.removeDelivered(thread: MessageNotification.threadID(for: sync.from), upTo: sync.upTo)
        if let badge = sync.badge { await Self.setBadge(badge) }
        if let unread = sync.unread { app?.setUnreadMessages(unread) }
    }

    /// Today's is claimed, so its reminder is no longer true.
    func dailyClaimed() {
        Task { await Self.removeDelivered(thread: DailyNotification.threadID) }
    }

    func conversationOpened(with playerID: String) {
        let thread = MessageNotification.threadID(for: playerID)
        Task { await Self.removeDelivered(thread: thread) }
    }

    private func open(_ notice: PushNotice) {
        pendingTap = notice
        openPending()
    }

    private func openPending() {
        guard let notice = pendingTap, let app else { return }
        pendingTap = nil
        if case .message(let message) = notice {
            if let draft = message.draft { app.unsentReply = (message.from, draft) }
            if let open = app.openConversation, PlayerID.same(open, message.from) { return }
        }
        app.navigateFromOutside(to: notice.route)
    }

    /// Not for the conversation on screen, which shows the message itself. Home hears of a friend request at once.
    private func presentation(for notice: PushNotice?) -> UNNotificationPresentationOptions {
        switch notice {
        case .message(let message):
            if let unread = message.unread { app?.setUnreadMessages(unread) }
            if let open = app?.openConversation, PlayerID.same(open, message.from) {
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
            if restore.device == nil, let open = app?.openConversation, PlayerID.same(open, restore.from) {
                app?.openConversationNudges += 1
                return []
            }
        case .daily:
            break
        case .broadcast:
            if let app { Task { await app.updates.check(app: app) } }
        case nil:
            break
        }
        return [.banner, .list, .sound]
    }

    // MARK: - The buttons on a notification

    private func perform(_ action: String, on notice: PushNotice, text: String?, notificationID: String) async {
        switch (notice, action) {
        case (_, UNNotificationDefaultActionIdentifier):
            open(notice)
        case (.message(let message), NotificationActions.reply):
            await reply(text ?? "", to: message)
        case (.message(let message), NotificationActions.markRead):
            await markRead(message)
        case (.friend(let friend), NotificationActions.accept):
            await answer(friend, accept: true, notificationID: notificationID)
        case (.friend(let friend), NotificationActions.decline):
            await answer(friend, accept: false, notificationID: notificationID)
        default:
            break
        }
    }

    /// Sent as the conversation's box sends it, then read. One that doesn't go says so in a notification of the app's own, which opens the conversation with the reply in its box.
    private func reply(_ text: String, to message: MessageNotification) async {
        guard let app, app.session == .signedIn else { return }
        let text = MessageText.cleaned(text)
        guard !text.isEmpty else { return }
        // One nonce for both tries: if the first reached the site and only its answer was lost, the site keeps it once.
        let nonce = MessageText.nonce()
        var failure: Error?
        for _ in 0..<2 {
            do {
                _ = try await app.account.sendMessage(to: message.from, text: text, nonce: nonce)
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
        let name = message.name ?? "them"
        let why = (failure as? MessageRefusal).map { MessageRefusal.text($0.reason, name: name, maxLength: MessageText.maxLength) }
            ?? failure.localizedDescription
        let unsent = MessageNotification(from: message.from, messageID: message.messageID, name: message.name, draft: text)
        await Self.post(title: "Your reply to \(name) wasn't sent", body: why + " Tap to try again.", about: .message(unsent))
    }

    private func markRead(_ message: MessageNotification) async {
        guard let app, app.session == .signedIn else { return }
        if let unread = try? await app.account.markMessagesRead(from: message.from,
                                                                upTo: message.messageID > 0 ? message.messageID : nil) {
            app.setUnreadMessages(unread)
        }
        await Self.removeDelivered(thread: MessageNotification.threadID(for: message.from))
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
            let name = friend.name.isEmpty ? "their" : friend.name + "'s"
            await Self.post(title: "Couldn't \(accept ? "accept" : "decline") \(name) friend request",
                            body: error.localizedDescription, about: .friend(friend))
        }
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

    /// By "dm" "message".
    private nonisolated static func removeDelivered(thread: String, upTo: Int) async {
        guard upTo > 0 else {
            await removeDelivered(thread: thread)
            return
        }
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications()
            .filter { note in
                guard note.request.content.threadIdentifier == thread else { return false }
                let id = ((note.request.content.userInfo["dm"] as? [String: Any])?["message"] as? NSNumber)?.intValue ?? 0
                return id > 0 && id <= upTo
            }
            .map(\.request.identifier)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    private nonisolated static func removeDelivered(message id: Int) async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications()
            .filter { (($0.request.content.userInfo["dm"] as? [String: Any])?["message"] as? NSNumber)?.intValue == id }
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
            content.threadIdentifier = MessageNotification.threadID(for: message.from)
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
        }
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}

extension PushNotifications: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // pushDeletedPayload(): its notification goes, and this one, which only stands in for it, isn't shown.
        if let retraction = MessageRetraction(userInfo: notification.request.content.userInfo) {
            await retract(retraction)
            return []
        }
        let notice = PushNotice(userInfo: notification.request.content.userInfo)
        return await presentation(for: notice)
    }

    /// The system waits for this to return, so a button's request is finished before the app is suspended again.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard let notice = PushNotice(userInfo: response.notification.request.content.userInfo) else { return }
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        let id = response.notification.request.identifier
        await perform(action, on: notice, text: text, notificationID: id)
    }
}
