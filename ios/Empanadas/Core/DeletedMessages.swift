import Foundation
import UIKit

/// Theirs, deleted for everyone: one (MessageRetraction), some, or everything they sent up to one. In the site's silent push for many at once, `dm.gone` says whose.
struct MessagesGone: Codable, Equatable, Sendable {
    var from: String?
    var ids: [Int] = []
    var upTo = 0

    init(from: String?, ids: [Int] = [], upTo: Int = 0) {
        self.from = from
        self.ids = ids
        self.upTo = upTo
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let dm = userInfo["dm"] as? [String: Any], let from = (dm["gone"] as? String).flatMap(PlayerID.raw) else { return nil }
        let ids = (dm["ids"] as? [NSNumber] ?? []).map(\.intValue).filter { $0 > 0 }
        let upTo = ids.isEmpty ? (dm["up_to"] as? NSNumber)?.intValue ?? 0 : 0
        guard !ids.isEmpty || upTo > 0 else { return nil }
        self.init(from: from, ids: ids, upTo: upTo)
    }

    func covers(_ id: Int) -> Bool { ids.contains(id) || (id > 0 && id <= upTo) }
}

/// What this device keeps of deleted messages goes before their conversation is next opened: from search, the copies kept and the photos. Those files can't be touched while it is locked, which is when most of the pushes come, so what was deleted is noted until they can.
@MainActor
enum DeletedMessages {
    static let key = "messagesGone"
    /// The tests answer for the system.
    static var isUnlocked: @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable }
    private static var unlockWatch: Task<Void, Never>?

    private struct Waiting: Codable {
        var owner: String
        var gone: [MessagesGone]
    }

    static func add(_ gone: MessagesGone) async {
        guard let owner = MessageStore.owner else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(Waiting(owner: owner, gone: Array((waiting() + [gone]).suffix(200)))), forKey: key)
        await flush()
    }

    private static func waiting() -> [MessagesGone] {
        guard let data = UserDefaults.standard.data(forKey: key), let kept = try? JSONDecoder().decode(Waiting.self, from: data),
              kept.owner == MessageStore.owner else { return [] }
        return kept.gone
    }

    static func flush() async {
        let all = waiting()
        guard !all.isEmpty else { return }
        guard isUnlocked() else { return watchForUnlock() }
        UserDefaults.standard.removeObject(forKey: key)
        for gone in all {
            for id in MessageSearchIndex.remove(gone) { MessagePhotos.shared.forget(messageID: id) }
            MessageCache.remove(gone)
        }
        // The app may be suspended again right after.
        await MessageCache.written()
    }

    private static func watchForUnlock() {
        guard unlockWatch == nil else { return }
        unlockWatch = Task { @MainActor in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.protectedDataDidBecomeAvailableNotification) { break }
            unlockWatch = nil
            await flush()
        }
    }

    /// At sign-out.
    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
