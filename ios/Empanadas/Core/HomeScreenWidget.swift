import WidgetKit

/// Writes what it shows (GamesSnapshot) to the App Group and asks it to redraw, but only when something it shows has changed: the dashboard refreshes every minute while Home is up, and WidgetKit rations widget reloads.
@MainActor
enum HomeScreenWidget {
    static func update(dashboard: Dashboard?, lastPlayed: [Game: Date]) {
        save(snapshot(dashboard: dashboard, lastPlayed: lastPlayed))
    }

    /// The widget asks the player to sign in, rather than keep showing the last account's numbers.
    static func clear() {
        save(nil)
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

    private static func save(_ snapshot: GamesSnapshot?) {
        guard let defaults = GamesSnapshot.defaults else { return }
        let data = snapshot?.encoded()
        guard data != defaults.data(forKey: GamesSnapshot.key) else { return }
        if let data {
            defaults.set(data, forKey: GamesSnapshot.key)
        } else {
            defaults.removeObject(forKey: GamesSnapshot.key)
        }
        WidgetCenter.shared.reloadAllTimelines()
    }
}
