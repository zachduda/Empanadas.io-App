import CryptoKit
import Foundation
import UIKit
import WebKit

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
        MessagePreviews.sync()
    }

    /// Every friend this account's conversation with was seen encrypted (MessagePreviews).
    @MainActor
    static func encrypted(account: Int) -> [String] {
        let prefix = String(account) + ":"
        return (UserDefaults.standard.stringArray(forKey: encryptedKey) ?? []).filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }.sorted()
    }

    private struct Entry: Codable, Equatable {
        var theirs: [String]
        var mine: [String]
        /// New, and not said in the conversation yet.
        var unsaid: [String]?
        /// In a group, whose: by raw uuid, with `theirs` empty.
        var who: [String: [String]]?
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
        for (slot, entry) in book() where slot.hasPrefix(prefix) {
            let with = String(slot.dropFirst(prefix.count))
            guard let who = entry.who else { out[with] = entry.theirs; continue }
            for (member, devices) in who { out[MessagePreviewStore.slot(group: with, member: member)] = devices }
        }
        return out
    }

    @MainActor
    static func known(account: Int, group: String) -> (who: [String: [String]], mine: [String]) {
        let entry = book()[String(account) + ":" + group]
        return (entry?.who ?? [:], entry?.mine ?? [])
    }

    /// newDevices() for everyone in a group, said by whose they are. Not for someone who was just added.
    @MainActor
    static func newDevices(account: Int, group: String, keys: [String: [MessageKeys.Device]], me: String?, own: String?, ownRecovery: Set<String> = []) -> NewDevices? {
        var all = book()
        let slot = String(account) + ":" + group
        let was = all[slot]
        let waiting = Set(was?.unsaid ?? [])
        func fresh(_ list: [MessageKeys.Device], _ seen: [String]?) -> [MessageKeys.Device] {
            guard let seen else { return [] }
            return list.filter { $0.device != own && !ownRecovery.contains($0.device) && (waiting.contains($0.device) || !seen.contains($0.device)) }
        }
        var who = was?.who ?? [:]
        var mine = was?.mine ?? []
        var newMine: [MessageKeys.Device] = []
        var theirs: [String: [String]] = [:]
        for (member, list) in keys {
            if member == me {
                newMine = fresh(list, was?.mine)
                mine = Array((mine + list.map(\.device).filter { $0 != own && !mine.contains($0) }).suffix(40))
            } else {
                let had = who[member]
                let new = fresh(list, had)
                if !new.isEmpty { theirs[member] = new.map(\.device) }
                who[member] = Array(((had ?? []) + list.map(\.device).filter { !(had ?? []).contains($0) }).suffix(40))
            }
        }
        let unsaid = Set(theirs.values.joined() + newMine.map(\.device)).sorted()
        let now = Entry(theirs: [], mine: mine, unsaid: unsaid.isEmpty ? nil : unsaid, who: who)
        if now != was {
            all[slot] = now
            save(all)
            MessagePreviews.sync()
        }
        guard !unsaid.isEmpty else { return nil }
        return NewDevices(theirs: theirs.count, mine: newMine.filter { $0.recovery != true }.count,
                          mineRecovery: newMine.contains { $0.recovery == true }, who: theirs.keys.sorted())
    }

    /// Nil the first time. What is seen now is remembered, and new ones come back until taken(): a search or a reply from a notification asks for the keys too, and shows nothing.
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
        let waiting = Set(was?.unsaid ?? [])
        func added(_ list: [MessageKeys.Device], _ seen: [String]?) -> [MessageKeys.Device] {
            guard let seen else { return [] }
            return list.filter { $0.device != own && !ownRecovery.contains($0.device) && (waiting.contains($0.device) || !seen.contains($0.device)) }
        }
        // Yours are said too: one you didn't add can read what you send.
        let newTheirs = added(keys.theirs, was?.theirs), newMine = added(keys.mine, was?.mine)
        let unsaid = Set((newTheirs + newMine).map(\.device)).sorted()
        let now = Entry(theirs: union(was?.theirs ?? [], theirs), mine: union(was?.mine ?? [], mine), unsaid: unsaid.isEmpty ? nil : unsaid)
        if now != was {
            all[slot] = now
            save(all)
            MessagePreviews.sync()
        }
        guard !unsaid.isEmpty else { return nil }
        func count(_ list: [MessageKeys.Device], recovery: Bool) -> Int { list.filter { ($0.recovery ?? false) == recovery }.count }
        return NewDevices(theirs: count(newTheirs, recovery: false), mine: count(newMine, recovery: false),
                          theirsRecovery: count(newTheirs, recovery: true) > 0, mineRecovery: count(newMine, recovery: true) > 0)
    }

    /// Got It. The viewer's own are then known in every conversation.
    @MainActor
    static func taken(account: Int, player: String) {
        var all = book()
        let slot = String(account) + ":" + player
        guard let entry = all[slot], let unsaid = entry.unsaid else { return }
        let mine = unsaid.filter(entry.mine.contains)
        for (other, was) in all where other.hasPrefix(String(account) + ":") {
            let left = other == slot ? [] : (was.unsaid ?? []).filter { !mine.contains($0) }
            all[other]?.mine = Array((was.mine + mine.filter { !was.mine.contains($0) }).suffix(40))
            all[other]?.unsaid = left.isEmpty ? nil : left
        }
        save(all)
    }
}

/// Friends whose code the viewer compared (VerifyFriendView), by account and player.
extension MessageDeviceBook {
    static let verifiedKey = "messageVerified"

    /// Every device and backup messages were sealed for then.
    struct Verified: Codable, Equatable {
        var theirs: [String]
        var mine: [String]
    }

    enum Check: Equatable {
        case none, verified
        /// Whose have one that wasn't there then.
        case changed(theirs: Bool, mine: Bool)
    }

    @MainActor
    private static func verified() -> [String: Verified] {
        UserDefaults.standard.data(forKey: verifiedKey).flatMap { try? JSONDecoder().decode([String: Verified].self, from: $0) } ?? [:]
    }

    @MainActor
    private static func save(_ all: [String: Verified]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: verifiedKey)
    }

    @MainActor
    static func check(account: Int, player: String, keys: MessageKeys, own: String?) -> Check {
        guard let then = verified()[String(account) + ":" + player] else { return .none }
        let theirs = keys.theirs.contains { !then.theirs.contains($0.device) }
        let mine = keys.mine.contains { $0.device != own && !then.mine.contains($0.device) }
        return theirs || mine ? .changed(theirs: theirs, mine: mine) : .verified
    }

    /// Nil: no longer.
    @MainActor
    static func setVerified(_ devices: Verified?, account: Int, player: String) {
        var all = verified()
        all[String(account) + ":" + player] = devices
        save(all)
    }

    /// The viewer's own, for every friend they verified.
    @MainActor
    static func trustOwn(_ devices: [String], account: Int) {
        var all = verified()
        for (slot, then) in all where slot.hasPrefix(String(account) + ":") { all[slot]?.mine = Set(then.mine).union(devices).sorted() }
        save(all)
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
