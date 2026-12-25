import Foundation

// Built into the app and its Home Screen widget alike (project.yml).

/// Written by the app to the App Group whenever any of this changes (HomeScreenWidget in the app); the widget has none of the app's own code or data and draws everything from it. None while signed out.
struct GamesSnapshot: Codable, Equatable {
    struct Entry: Codable, Equatable, Identifiable {
        /// The empanadas-io://play/<id> link.
        var id: String
        var title: String
        var subtitle: String
        var systemImage: String
        /// 0xRRGGBB.
        var tint: UInt32
        /// Already worded and formatted by the app ("280K"). Empty before the app has had a dashboard.
        var stats: [Stat]
        var lastPlayed: Date?
    }

    struct Stat: Codable, Equatable {
        var label: String
        var text: String
    }

    var games: [Entry]

    /// The first, when none has been played in the app yet.
    var featured: Entry? {
        games.filter { $0.lastPlayed != nil }
            .max { ($0.lastPlayed ?? .distantPast) < ($1.lastPlayed ?? .distantPast) } ?? games.first
    }

    /// Has to be in both targets' entitlements, and registered for the team (ios/README.md).
    static let appGroup = "group.io.empanadas.app"
    static let key = "widget.games"

    static var defaults: UserDefaults? { UserDefaults(suiteName: appGroup) }

    static func decode(_ data: Data?) -> GamesSnapshot? {
        data.flatMap { try? JSONDecoder().decode(GamesSnapshot.self, from: $0) }
    }

    /// The same snapshot always comes out the same, so the app can tell whether anything the widget shows has changed.
    func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(self)
    }

    static func load() -> GamesSnapshot? {
        decode(defaults?.data(forKey: key))
    }

    static func playURL(_ id: String) -> URL {
        URL(string: "empanadas-io://play/\(id)") ?? homeURL
    }

    static let homeURL = URL(string: "empanadas-io://home")!
}

enum LastPlayed {
    /// A time ahead of `now` (the clock was changed) is just now, not "in 2 hours".
    static func label(_ date: Date, now: Date = Date(), locale: Locale = .autoupdatingCurrent) -> String {
        let seconds = now.timeIntervalSince(date)
        guard seconds >= 60 else { return String(localized: "Played just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .full
        return String(localized: "Played \(formatter.localizedString(for: date, relativeTo: now))")
    }
}
