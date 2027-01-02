import WidgetKit

/// Writes what the widgets show (GamesSnapshot, StreakSnapshot, FriendsSnapshot, BoardsSnapshot) to the App Group and asks them to redraw, but only when something they show has changed: the dashboard refreshes every minute while Home is up, and WidgetKit rations widget reloads.
@MainActor
enum HomeScreenWidget {
    /// `asOf`: when the dashboard was read, which its times left count from.
    static func update(dashboard: Dashboard?, asOf: Date?, lastPlayed: [Game: Date]) {
        save(snapshot(dashboard: dashboard, lastPlayed: lastPlayed), streak: streak(dashboard?.daily, asOf: asOf))
        if let friends = dashboard?.friends, let asOf, Self.friends(friends, asOf: asOf).save(FriendsSnapshot.key) {
            WidgetCenter.shared.reloadTimelines(ofKind: FriendsSnapshot.kind)
        }
    }

    static func update(board: Leaderboard, asOf: Date, dashboard: Dashboard?) {
        GamesSnapshot.defaults?.set(UserDefaults.standard.bool(forKey: Preferences.showZachKey), forKey: BoardsSnapshot.showsZachKey)
        if boards(board, dashboard: dashboard, asOf: asOf).save(BoardsSnapshot.key(friends: board.isFriends)) {
            WidgetCenter.shared.reloadTimelines(ofKind: BoardsSnapshot.kind)
        }
    }

    /// The widgets ask the player to sign in, rather than keep showing the last account's numbers.
    static func clear() {
        keyChecked = nil
        WidgetKey.save(nil)
        for key in [FriendsSnapshot.key, BoardsSnapshot.key(friends: false), BoardsSnapshot.key(friends: true), BoardsSnapshot.showsZachKey] {
            GamesSnapshot.defaults?.removeObject(forKey: key)
        }
        WidgetPictures.clear()
        save(nil, streak: nil)
    }

    private static var keyChecked: Date?

    /// What the widgets ask the site with while the app is closed (WidgetSite): once signed in, monthly, and when a widget found its own had ended.
    static func keepKey(for player: String, account: AccountAPI) async {
        guard !player.isEmpty, keyChecked.map({ Date().timeIntervalSince($0) > 600 }) != false else { return }
        let checked = Date()
        keyChecked = checked
        let agent = await WebEnvironment.userAgent()
        if var kept = WidgetKey.load(), kept.player == player, Date().timeIntervalSince(kept.since) < WidgetKey.renewsAfter {
            kept.agent = agent
            WidgetKey.save(kept)
            return
        }
        // Signed out meanwhile, or in as someone else: clear() has been.
        guard let key = try? await account.widgetKey(), keyChecked == checked else { return }
        WidgetKey.save(WidgetKey(key: key, player: player, agent: agent, since: Date()))
        for kind in [FriendsSnapshot.kind, BoardsSnapshot.kind] { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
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

    nonisolated static func friends(_ friends: Dashboard.Friends, asOf: Date) -> FriendsSnapshot {
        FriendsSnapshot(total: friends.total, online: friends.online, friends: friends.list.prefix(FriendsSnapshot.limit).map {
            .init(id: $0.uuid, name: $0.username, picture: $0.defaultPfp ? nil : SiteURLs.resolve($0.pfp), state: $0.state, label: $0.label)
        }, asOf: asOf)
    }

    nonisolated static func boards(_ board: Leaderboard, dashboard: Dashboard?, asOf: Date) -> BoardsSnapshot {
        func row(_ row: Leaderboard.Row, isYou: Bool) -> BoardsSnapshot.Row {
            BoardsSnapshot.Row(rank: row.rank, id: row.uuid, name: row.username, picture: row.defaultPfp ? nil : row.pictureURL,
                               score: row.isPrivate ? nil : row.score, isYou: isYou)
        }
        return BoardsSnapshot(boards: Dictionary(uniqueKeysWithValues: Leaderboard.Board.allCases.map { name in
            var own = board.ownRow(for: name, dashboard: dashboard)
            own?.defaultPfp = dashboard?.account.hasCustomPfp != true
            return (name.rawValue, BoardsSnapshot.Board(board.rows(for: name).map { row($0, isYou: board.isYou($0)) }, own: own.map { row($0, isYou: true) }))
        }), asOf: asOf)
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
