import Foundation

/// The last good answer from each of the app's own endpoints, so the native screens open with something on them at launch and offline. Stores the reply exactly as the site sent it and decodes it the same way as a fresh one, so there is no second format to keep in step. Cleared at sign-out. On the main actor: the copy in memory and the generation are shared by every screen.
@MainActor
enum OfflineStore {
    enum Key: String, CaseIterable {
        case dashboard
        case leaderboard
        case friendsLeaderboard
        case settings
        case profile
    }

    struct Entry {
        let data: Data
        let savedAt: Date?
    }

    /// Application Support rather than Caches: the system empties Caches when space runs low, which is exactly when it would be wanted. Not backed up.
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var url = base.appending(path: "Offline", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()

    private static func file(_ key: Key) -> URL {
        directory.appending(path: key.rawValue + ".json", directoryHint: .notDirectory)
    }

    /// In UserDefaults rather than read off the file: file timestamps are a required-reason API (PrivacyInfo.xcprivacy) and UserDefaults is already declared.
    private static func savedAtKey(_ key: Key) -> String {
        "offline.savedAt." + key.rawValue
    }

    /// Bumped by clear(), at sign-out. A reply asked for before then is the last account's and is not saved for the next one.
    private(set) static var generation = 0

    /// SwiftUI makes a screen's @State model (ProfileModel) again every time it rebuilds the screen, and each one opens with the saved copy.
    private static var memory: [Key: Entry] = [:]

    /// Writes and removals in order, off the main thread (the dashboard is saved every minute while Home shows). A read that goes to the disk waits behind them, so it always sees the last save.
    private static let io = DispatchQueue(label: "OfflineStore.io", qos: .utility)

    /// `generation`: OfflineStore.generation when the reply was asked for. `strippingToken`: its csrf is blanked first (AccountAPI.withoutToken), on the queue rather than the main thread.
    static func save(_ data: Data, as key: Key, generation: Int? = nil, strippingToken: Bool = false) {
        if let generation, generation != self.generation { return }
        // Read back from the disk once written: the copy kept must be the one without its token.
        memory[key] = nil
        let url = file(key)
        let savedAtKey = savedAtKey(key)
        io.async {
            let kept = strippingToken ? AccountAPI.withoutToken(data) : data
            do {
                try kept.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                UserDefaults.standard.set(Date(), forKey: savedAtKey)
            } catch {
                // Only a copy: the screen still has the live answer.
            }
        }
    }

    static func load(_ key: Key) -> Entry? {
        if let entry = memory[key] { return entry }
        let url = file(key)
        guard let data = io.sync(execute: { try? Data(contentsOf: url) }) else { return nil }
        let savedAt = UserDefaults.standard.object(forKey: savedAtKey(key)) as? Date
        let entry = Entry(data: data, savedAt: savedAt)
        memory[key] = entry
        return entry
    }

    /// Nil if there is none or it no longer decodes (an app update changed the model).
    static func load<T: Decodable>(_ type: T.Type, _ key: Key) -> (value: T, savedAt: Date?)? {
        guard let entry = load(key), let value = try? JSONDecoder().decode(T.self, from: entry.data) else {
            return nil
        }
        return (value, entry.savedAt)
    }

    /// One known not to be this account's (DashboardModel's check of whose dashboard came back).
    static func remove(_ key: Key) {
        memory[key] = nil
        let url = file(key)
        let savedAtKey = savedAtKey(key)
        // Behind any save still being written, which would otherwise put it back.
        io.sync {
            try? FileManager.default.removeItem(at: url)
            UserDefaults.standard.removeObject(forKey: savedAtKey)
        }
    }

    static func clear() {
        generation += 1
        memory = [:]
        MessageSearchIndex.clear()
        MessageCache.clear()
        let files = Key.allCases.map { (file($0), savedAtKey($0)) }
        io.sync {
            for (url, savedAtKey) in files {
                try? FileManager.default.removeItem(at: url)
                UserDefaults.standard.removeObject(forKey: savedAtKey)
            }
        }
    }
}
