import WidgetKit

/// Writes what the widgets show (GamesSnapshot, StreakSnapshot) to the App Group and asks it to redraw, but only when something it shows has changed: the dashboard refreshes every minute while Home is up, and WidgetKit rations widget reloads.
@MainActor
enum HomeScreenWidget {
    /// `asOf`: when the dashboard was read, which its times left count from.
    static func update(dashboard: Dashboard?, asOf: Date?, lastPlayed: [Game: Date]) {
        save(snapshot(dashboard: dashboard, lastPlayed: lastPlayed), streak: streak(dashboard?.daily, asOf: asOf))
    }

    /// The widget asks the player to sign in, rather than keep showing the last account's numbers.
    static func clear() {
        save(nil, streak: nil)
    }

    nonisolated static func snapshot(dashboard: Dashboard?, lastPlayed: [Game: Date]) -> GamesSnapshot {
        GamesSnapshot(games: (dashboard?.games ?? Game.open(goop: false)).map { game in
            GamesSnapshot.Entry(
                id: game.rawValue,
                title: game.title,
                subtitle: game.subtitle,
                systemImage: game.systemImage,
                tint: game.deepTintHex,
                stats: dashboard?.quickStats(for: game).map { GamesSnapshot.Stat(label: $0.label, text: $0.text) } ?? [],
                lastPlayed: lastPlayed[game]
            )
        })
    }

    /// To the minute: each refresh counts the same moment a second or so apart.
    nonisolated static func streak(_ daily: Dashboard.Daily?, asOf: Date?) -> StreakSnapshot? {
        guard let daily else { return nil }
        func at(_ seconds: Int?) -> Date? {
            guard let seconds, let asOf else { return nil }
            return Date(timeIntervalSince1970: ((asOf.timeIntervalSince1970 + Double(seconds)) / 60).rounded() * 60)
        }
        return StreakSnapshot(streak: daily.streak, reward: daily.claimed ? daily.tomorrow : daily.reward, claimed: daily.claimed,
                              dueAt: daily.claimed ? at(daily.nextIn) : nil,
                              lapsesAt: daily.claimed ? at(daily.nextIn.map { $0 + 86_400 }) : at(daily.resetsIn))
    }

    private static func save(_ snapshot: GamesSnapshot?, streak: StreakSnapshot?) {
        guard let defaults = GamesSnapshot.defaults else { return }
        var changed = false
        for (key, data) in [(GamesSnapshot.key, snapshot?.encoded()), (StreakSnapshot.key, streak?.encoded())]
        where data != defaults.data(forKey: key) {
            defaults.set(data, forKey: key)
            changed = true
        }
        guard changed else { return }
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) { ControlCenter.shared.reloadAllControls() }
    }
}
