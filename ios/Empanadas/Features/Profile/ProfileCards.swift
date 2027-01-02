import SwiftUI

struct ProfileExperienceCard: View {
    let xp: PlayerProfile.Experience
    /// Unless the banner already does.
    let showsTotal: Bool
    let days: Int?

    @State private var showsBreakdown = false
    @ScaledMetric(relativeTo: .title) private var badgeSize: CGFloat = 52

    var body: some View {
        Card(String(localized: "Experience"), systemImage: "star.fill", tint: Palette.experience) {
            HStack(spacing: 12) {
                Text(xp.icon.isEmpty ? "⭐️" : xp.icon)
                    .font(.title)
                    .frame(width: badgeSize, height: badgeSize)
                    .background(Palette.experience.opacity(0.15), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    WholeWords(xp.rank)
                        .font(.brand(.title3, .bold))
                        .oneLineUntilLargeText(scale: 0.7)
                    if !xp.range.isEmpty {
                        Text(xp.range)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
                Spacer(minLength: 8)
                if showsTotal {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(xp.total, format: .number)
                            .font(.brand(.title2, .extraBold))
                            .lineLimit(1)
                            .shrinksToFitWidth(0.6)
                            .contentTransition(.numericText(value: Double(xp.total)))
                        Text("Total XP")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
            }
            .accessibilityElement(children: .combine)

            Meter(value: xp.progress, tint: Palette.experience,
                  label: xp.nextRank.map { String(localized: "Progress to \($0)") } ?? String(localized: "Rank progress"))

            EndsRow {
                if let next = xp.next, let nextRank = xp.nextRank {
                    Text("\(max(0, next - xp.total).formatted()) XP to \(nextRank)")
                } else {
                    Text("Top Rank Reached")
                }
            } trailing: {
                if let days {
                    Text(String(localized: "Member for \(days) days"))
                }
            }
            .font(.caption)
            .foregroundStyle(Palette.secondaryText)

            if xp.breakdown.isEmpty {
                Text("No XP earned yet. Play games to earn XP!")
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondaryText)
            } else {
                DisclosureGroup(isExpanded: $showsBreakdown) {
                    ViewThatFits(in: .horizontal) {
                        breakdown(stacked: false)
                        breakdown(stacked: true)
                    }
                    .padding(.top, 8)
                } label: {
                    Text("What Earned It").multilineTextAlignment(.leading)
                }
                .font(.subheadline.weight(.semibold))
                .tint(Palette.successText)
            }
        }
    }

    private func breakdown(stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: stacked ? 10 : 6) {
            ForEach(xp.breakdown) { part in
                layout {
                    Text(part.label)
                    if !stacked { Spacer() }
                    HStack {
                        Text("\(part.xp.formatted()) XP")
                            .fontWeight(.semibold)
                        Text("\(part.percent)%")
                            .foregroundStyle(Palette.secondaryText)
                            .frame(minWidth: 40, alignment: .trailing)
                    }
                    .monospacedDigit()
                }
                .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Two to a row, as the dashboard's tiles are.
struct ComparisonCard: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let comparison: FriendComparison
    let username: String

    var body: some View {
        Card(String(localized: "You and \(username)"), systemImage: "chart.bar.fill", tint: Palette.friends) {
            Text(comparison.summary)
                .font(.subheadline)
                .foregroundStyle(Palette.secondaryText)
            VStack(spacing: 10) {
                HStack {
                    Text("You").frame(maxWidth: .infinity, alignment: .leading)
                    Text(username).lineLimit(1).shrinksToFitWidth(0.6).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Palette.secondaryText)
                .accessibilityElement(children: .combine)
                ForEach(comparison.rows) { row($0) }
            }
        }
    }

    private func row(_ row: FriendComparison.Row) -> some View {
        let stacked = textSize.isAccessibilitySize
        let label = Text(row.label)
            .font(.caption)
            .foregroundStyle(Palette.secondaryText)
            .multilineTextAlignment(.center)
        return VStack(spacing: 2) {
            if stacked { label }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                number(row.yours, leads: row.yours > row.theirs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !stacked { label }
                number(row.theirs, leads: row.theirs > row.yours)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.label): you \(row.yours.formatted()), \(username) \(row.theirs.formatted())")
    }

    private func number(_ value: Int, leads: Bool) -> some View {
        Text(GameStat.format(value))
            .font(.brand(.headline, leads ? .extraBold : .semibold))
            .foregroundStyle(leads ? Palette.friendsText : Palette.secondaryText)
            .lineLimit(1)
            .shrinksToFitWidth(0.6)
    }
}

struct ProfileStatsCard: View {
    let stats: PlayerProfile.Stats
    let username: String
    let isSelf: Bool

    private struct Row: Identifiable {
        let label: String
        let value: Int
        var id: String { label }
    }

    @ScaledMetric(relativeTo: .subheadline) private var tileSize: CGFloat = 24
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Card(String(localized: "Stats"), systemImage: "trophy.fill", tint: Color(hex: 0xFF9D47)) {
            if !stats.hasPlayed && stats.peppers.lifetime == 0 {
                Text(isSelf ? String(localized: "You haven't played any games, yet!") : String(localized: "\(username) hasn't played any games, yet!"))
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else {
                VStack(spacing: 10) {
                    game(.spin, stats.spin.map {
                        [Row(label: String(localized: "Lifetime Manual Spins"), value: $0.lifetime),
                         Row(label: String(localized: "Current Spins"), value: $0.current),
                         Row(label: String(localized: "Ascensions"), value: $0.ascends),
                         Row(label: String(localized: "Prestige"), value: $0.prestige)]
                    })
                    game(.flappy, stats.flappy.map {
                        [Row(label: String(localized: "Highest Score"), value: $0.high),
                         Row(label: String(localized: "Rounds Played"), value: $0.played),
                         Row(label: String(localized: "Most Recent"), value: $0.recent)]
                    })
                    game(.tower, stats.tower.map { tower in
                        var rows = [Row(label: String(localized: "Tallest Tower"), value: tower.high),
                                    Row(label: String(localized: "Runs Played"), value: tower.played),
                                    Row(label: String(localized: "Most Recent"), value: tower.recent)]
                        if let streak = tower.bestStreak { rows.append(Row(label: String(localized: "Best Perfect Streak"), value: streak)) }
                        if let perfects = tower.perfects { rows.append(Row(label: String(localized: "Perfect Drops"), value: perfects)) }
                        return rows
                    })
                    if let cat = stats.goop {
                        game(.goop, goopRows(cat))
                    }
                    section(String(localized: "Peppers"), systemImage: nil, tint: Palette.peppers, rows: [
                        Row(label: String(localized: "Current Peppers"), value: stats.peppers.current),
                        Row(label: String(localized: "Lifetime Peppers"), value: stats.peppers.lifetime),
                    ])
                    if PumpkinSeason.isNow {
                        section(String(localized: "Halloween"), systemImage: "leaf.fill", tint: Palette.pumpkin, rows: [
                            Row(label: String(localized: "Pumpkins Collected"), value: stats.pumpkins),
                        ])
                    }
                }
            }
        }
    }

    private func goopRows(_ cat: PlayerProfile.Stats.Score) -> [Row] {
        var rows = [Row(label: String(localized: "Highest Score"), value: cat.high),
                    Row(label: String(localized: "Runs Played"), value: cat.played),
                    Row(label: String(localized: "Most Recent"), value: cat.recent)]
        if let furthest = cat.furthest { rows.append(Row(label: String(localized: "Furthest Level"), value: furthest)) }
        if let rats = cat.rats { rows.append(Row(label: String(localized: "Rats Blasted"), value: rats)) }
        return rows
    }

    private func game(_ game: Game, _ rows: [Row]?) -> some View {
        section(game.title, systemImage: game.systemImage, tint: game.tint, rows: rows,
                empty: String(localized: "No \(game.title) progress yet"))
    }

    /// The pepper when there is no symbol.
    private func section(_ title: String, systemImage: String?, tint: Color, rows: [Row]?,
                         empty: String = "") -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: tileSize, height: tileSize)
                        .background(tint.gradient, in: RoundedRectangle(cornerRadius: tileSize * 0.3, style: .continuous))
                        .accessibilityHidden(true)
                } else {
                    PepperTile(radius: tileSize * 0.3)
                        .frame(width: tileSize, height: tileSize)
                }
                Text(title)
                    .font(.brand(.subheadline, .semibold))
            }

            if let rows, textSize >= .accessibility3 {
                // Half the width would break "Ascensions" in two.
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { cell($0) }
                }
            } else if let rows {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(stride(from: 0, to: rows.count, by: 2)), id: \.self) { start in
                        HStack(alignment: .top, spacing: 12) {
                            cell(rows[start])
                            if start + 1 < rows.count {
                                cell(rows[start + 1])
                            } else {
                                Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                            }
                        }
                    }
                }
            } else {
                Text(empty)
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func cell(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(row.value, format: .number)
                .font(.brand(.headline, .bold))
                .lineLimit(1)
                .shrinksToFitWidth(0.6)
            Text(row.label)
                .font(.caption)
                .foregroundStyle(Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.label), \(row.value.formatted())")
    }
}

struct StarSignCard: View {
    let sign: PlayerProfile.StarSign

    @ScaledMetric(relativeTo: .title) private var tileSize: CGFloat = 56

    var body: some View {
        Card {
            RowOrStack(alignment: .top, spacing: 14) {
                Text(sign.symbol.isEmpty ? "✨" : sign.symbol)
                    .font(.largeTitle)
                    .frame(width: tileSize, height: tileSize)
                    .background(
                        LinearGradient(colors: [Palette.friends.opacity(0.24), Palette.chart.opacity(0.16)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Star Sign")
                        .font(.caption2.weight(.bold))
                        .textCase(.uppercase)
                        .tracking(0.8)
                        .foregroundStyle(Palette.secondaryText)
                    Text(sign.name)
                        .font(.brand(.title3, .bold))
                    if !sign.blurb.isEmpty {
                        Text(sign.blurb)
                            .font(.subheadline)
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
