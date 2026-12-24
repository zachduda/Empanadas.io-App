import Foundation

/// The player's numbers beside a friend's, from the dashboard and the friend's profile.
struct FriendComparison: Equatable {
    struct Row: Equatable, Identifiable {
        let label: String
        let yours: Int
        let theirs: Int

        var id: String { label }
    }

    let rows: [Row]

    var yourWins: Int { rows.filter { $0.yours > $0.theirs }.count }
    var theirWins: Int { rows.filter { $0.theirs > $0.yours }.count }

    /// Nil when there is nothing to compare: not a friend, or their numbers are hidden.
    init?(_ profile: PlayerProfile, with dashboard: Dashboard?) {
        guard profile.relationship == .friends, !profile.player.isPrivate, let stats = profile.stats, let dashboard else { return nil }
        var all = [
            Row(label: "Experience", yours: dashboard.xp.total, theirs: profile.xp?.total ?? 0),
            Row(label: "Lifetime Spins", yours: dashboard.leaderboardScore(for: .spin), theirs: stats.spin?.lifetime ?? 0),
            Row(label: "Best Flappy", yours: dashboard.leaderboardScore(for: .flappy), theirs: stats.flappy?.high ?? 0),
            Row(label: "Tallest Tower", yours: dashboard.leaderboardScore(for: .tower), theirs: stats.tower?.high ?? 0),
            Row(label: "Peppers", yours: dashboard.peppers, theirs: stats.peppers.current),
        ]
        if dashboard.goopOpen {
            all.insert(Row(label: "Goop's Galaxy Best", yours: dashboard.leaderboardScore(for: .goop), theirs: stats.goop?.high ?? 0), at: 4)
        }
        rows = all.filter { $0.yours > 0 || $0.theirs > 0 }
        if rows.isEmpty { return nil }
    }

    var summary: String {
        if yourWins == theirWins { return "All square" }
        return yourWins > theirWins ? "You lead \(yourWins) to \(theirWins)" : "They lead \(theirWins) to \(yourWins)"
    }
}
