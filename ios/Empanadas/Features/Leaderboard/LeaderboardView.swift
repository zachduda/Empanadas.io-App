import SwiftUI

/// Read from /v2/app/leaderboard.php (LeaderboardModel), under the site's banner, which also picks the board. Refreshes at the pace the site's shared cache rebuilds. The Game Center button opens the same board there (GameCenter).
struct LeaderboardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var pulling = false

    private var game: Game { model.leaderboardGame }
    private var selection: Leaderboard.Board {
        game == .tower && model.leaderboardDaily ? .towerDaily : Leaderboard.Board(game)
    }

    var body: some View {
        @Bindable var model = model
        let leaderboard = model.shownLeaderboard

        NavigationStack(path: $model.leaderboardPath) {
            List {
                Section {
                    LeaderboardBanner(board: leaderboard.board, game: $model.leaderboardGame, games: model.openGames,
                                      friends: model.leaderboardFriends, daily: model.leaderboardDaily, isOnline: model.isOnline)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)

                    if !textSize.isAccessibilitySize {
                        pickers
                            .pickerStyle(.segmented)
                            .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0))
                            .listRowBackground(Color.clear)
                    }

                    let connecting = leaderboard.board != nil && leaderboard.isSlow && !pulling
                    if !model.isOnline || connecting || (leaderboard.board != nil && leaderboard.error != nil) {
                        OfflineNotice(isOnline: model.isOnline, updatedAt: leaderboard.updatedAt,
                                      refreshFailed: leaderboard.error != nil, connecting: connecting) {
                            Task { await leaderboard.load(app: model) }
                        }
                        .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0))
                        .listRowBackground(Color.clear)
                    }
                }

                // As segmentedUntilLargeText(), in a card of their own.
                if textSize.isAccessibilitySize {
                    Section { pickers.pickerStyle(.menu).tint(Palette.secondaryText) }
                }

                if let board = leaderboard.board {
                    boardSection(board)
                } else if let error = leaderboard.error, !leaderboard.isLoading {
                    Section {
                        ContentUnavailableView {
                            Label(model.isOnline ? String(localized: "Couldn't Load the Leaderboards") : String(localized: "You're Offline"),
                                  systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
                        } description: {
                            Text(model.isOnline ? error.localizedDescription : String(localized: "The scores show up here once you're back online."))
                        } actions: {
                            if model.isOnline {
                                Button("Try Again") { Task { await leaderboard.load(app: model) } }
                                    .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ProgressView()
                            .controlSize(.large)
                            .frame(maxWidth: .infinity, minHeight: 240)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .readableListWidth()
            .navigationTitle("Leaderboards")
            .glassNavigationBar()
            .toolbar {
                if let card = ScoreCard(game, dashboard: model.dashboard.data) {
                    ToolbarItem(placement: .topBarLeading) { ShareScoreButton(card: card) }
                }
                if selection != .towerDaily && (model.gameCenter.isSignedIn || model.gameCenter.canSignIn) {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { model.gameCenter.showLeaderboard(for: game) } label: {
                            Label("Game Center", systemImage: "gamecontroller")
                        }
                        .accessibilityHint("Shows this board in Game Center")
                    }
                }
                AccountToolbar { model.leaderboardPath.append($0) }
            }
            .profileDestinations()
            .updatesDestinations()
            .settingsDestinations()
            .refreshable {
                pulling = true
                defer { pulling = false }
                await leaderboard.load(app: model)
                Haptics.play(leaderboard.error == nil ? "light" : "error")
            }
            .task(id: Showing(phase: scenePhase, friends: model.leaderboardFriends)) { await keepFresh() }
            .onChange(of: model.isOnline) { _, online in
                if online { Task { await leaderboard.load(app: model) } }
            }
            .haptic(on: selection)
            .haptic(on: model.leaderboardFriends)
        }
    }

    @ViewBuilder
    private var pickers: some View {
        @Bindable var model = model
        Picker("Players", selection: $model.leaderboardFriends) {
            Text("Everyone").tag(false)
            Text("Friends").tag(true)
        }
        if game == .tower {
            Picker("Tower board", selection: $model.leaderboardDaily) {
                Text("All Time").tag(false)
                Text("Today").tag(true)
            }
        }
    }

    @ViewBuilder
    private func boardSection(_ board: Leaderboard) -> some View {
        let rows = board.rows(for: selection)
        Section {
            if rows.isEmpty {
                Text(emptyText)
                    .foregroundStyle(Palette.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else {
                ForEach(rows) { row in
                    NavigationLink(value: ProfileRoute.player(id: board.isYou(row) ? nil : row.uuid, name: row.username)) {
                        LeaderboardRow(row: row, board: selection, isYou: board.isYou(row))
                    }
                    .disabled(row.uuid.isEmpty)
                    .listRowBackground(board.isYou(row) ? game.tint.opacity(0.14) : nil)
                    .contextMenu {
                        if board.isFriends, !board.isYou(row), PlayerID.isValid(row.uuid) {
                            Button { model.leaderboardPath.append(MessagesRoute.conversation(id: row.uuid, name: row.username)) } label: {
                                Label("Message", systemImage: "bubble.left.fill")
                            }
                            ChallengeButton(playerID: row.uuid)
                        }
                    }
                }
            }
        } footer: {
            Text(footer).foregroundStyle(Palette.secondaryText)
        }

        if let own = board.ownRow(for: selection, dashboard: model.dashboard.data) {
            Section {
                NavigationLink(value: ProfileRoute.player(id: nil, name: own.username)) {
                    LeaderboardRow(row: own, board: selection, isYou: true)
                }
                .listRowBackground(game.tint.opacity(0.14))
            } header: {
                Text("Your Place").foregroundStyle(Palette.secondaryText)
            }
        }
    }

    private struct Showing: Equatable {
        let phase: ScenePhase
        let friends: Bool
    }

    private var emptyText: String {
        if model.leaderboardFriends {
            return selection == .towerDaily ? String(localized: "None of your friends have climbed today's Daily Tower yet. Be the first!")
                                            : String(localized: "None of your friends are on this board yet. Be the first!")
        }
        return selection == .towerDaily ? String(localized: "Nobody has climbed today's Daily Tower yet. Be the first!")
                                        : String(localized: "Nobody has made it onto this board yet. Be the first!")
    }

    private var footer: String {
        if selection == .towerDaily { return String(localized: "The same empanadas, wind gusts, and challenges, resetting every day at 3 AM Eastern.") }
        return model.leaderboardFriends ? String(localized: "You and your friends, whether or not your profiles are private.")
                                        : String(localized: "Private profiles keep their place, but their scores are hidden.")
    }

    private func keepFresh() async {
        guard scenePhase == .active else { return }
        let leaderboard = model.shownLeaderboard
        // The boards in hand are the site's newest until its cache is next rebuilt.
        await leaderboard.load(app: model, maxAge: leaderboard.pollInterval)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(PowerMode.paced(leaderboard.nextPoll)))
            guard !Task.isCancelled else { return }
            // See HomeView.keepFresh.
            if model.isOnline, !model.isLowDataMode, model.activeGame == nil {
                await leaderboard.load(app: model)
            }
        }
    }
}

/// The board's name, how fresh the boards are (the site's live dot), and the player's place on each, however far down (Leaderboard.place(on:)), which picks the game. Tower's place is on the board picked under it.
private struct LeaderboardBanner: View {
    let board: Leaderboard?
    @Binding var game: Game
    let games: [Game]
    let friends: Bool
    let daily: Bool
    let isOnline: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    private func shown(_ game: Game) -> Leaderboard.Board {
        game == .tower && daily ? .towerDaily : Leaderboard.Board(game)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                Image(systemName: "trophy.fill")
                    .font(.headline)
                    .scaledSquare(36, relativeTo: .headline)
                    .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                live
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(Self.title(for: shown(game)))
                    .font(.brand(.title2, .extraBold))
                    .oneLineUntilLargeText(scale: 0.7)
                    .accessibilityAddTraits(.isHeader)
                Text(friends ? String(localized: "Ranked among you and your friends.") : Self.subtitle(for: shown(game)))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }

            places
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .waveBanner(cornerRadius: 22, shadow: false)
    }

    private var places: some View {
        let columns = textSize.isAccessibilitySize ? 1 : textSize >= .xxLarge ? 2 : max(1, games.count)
        return Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            ForEach(Array(stride(from: 0, to: games.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(games[start..<min(start + columns, games.count)]) { place($0) }
                }
            }
        }
    }

    static func title(for board: Leaderboard.Board) -> String {
        switch board {
        case .spin: String(localized: "Most Manual Spins")
        case .flappy: String(localized: "Best Flappy Scores")
        case .tower: String(localized: "Tallest Towers")
        case .towerDaily: String(localized: "Today's Daily Tower")
        case .goop: String(localized: "Goop's Galaxy Aces")
        }
    }

    static func subtitle(for board: Leaderboard.Board) -> String {
        switch board {
        case .spin: String(localized: "Ranked by spins made by hand.")
        case .flappy: String(localized: "Ranked by each player's best run.")
        case .tower: String(localized: "Ranked by each player's tallest stack.")
        case .towerDaily: String(localized: "Ranked by each player's best run on today's tower.")
        case .goop: String(localized: "Ranked by each player's best run.")
        }
    }

    static func freshness(_ generated: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(generated)))
        if seconds < 10 { return String(localized: "Updated just now") }
        if seconds < 90 { return String(localized: "Updated \(seconds)s ago") }
        if seconds < 90 * 60 { return String(localized: "Updated \(Int((Double(seconds) / 60).rounded()))m ago") }
        return String(localized: "Updated \(generated.formatted(.relative(presentation: .named)))")
    }

    @ViewBuilder
    private var live: some View {
        if let generated = board?.generatedAt {
            TimelineView(.periodic(from: .now, by: 10)) { context in
                HStack(spacing: 6) {
                    Circle()
                        .fill(isOnline ? Palette.online : Color.white.opacity(0.5))
                        .frame(width: 8, height: 8)
                    Text(isOnline ? Self.freshness(generated, now: context.date) : String(localized: "Saved for offline"))
                        .lineLimit(1)
                        .shrinksToFitWidth(0.5)
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.2), in: Capsule())
            }
        }
    }

    private func place(_ option: Game) -> some View {
        let selected = option == game
        let rank = board?.place(on: shown(option))
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        // One to a line: the place goes at its end.
        let wide = textSize.isAccessibilitySize
        let layout = wide ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 2))
        return Button {
            withAnimation(.smooth) { game = option }
        } label: {
            layout {
                // Not a Label: in a List row it takes the row's layout, the symbol at one edge and the name at the other.
                HStack(spacing: 4) {
                    Image(systemName: option.systemImage)
                        .accessibilityHidden(true)
                    Text(option.title)
                }
                .font(.caption.weight(.bold))
                // A single word shrinks rather than break in two.
                .lineLimit(option.title.contains(" ") ? 2 : 1)
                .multilineTextAlignment(wide ? .leading : .center)
                .minimumScaleFactor(0.65)
                .frame(maxWidth: wide ? .infinity : nil, maxHeight: .infinity, alignment: wide ? .leading : .center)
                Text(rank.map { "#\($0.formatted())" } ?? "–")
                    .font(.brand(.headline, .extraBold))
                    .lineLimit(1)
                    .shrinksToFitWidth(0.6)
            }
            .foregroundStyle(selected ? Palette.bannerTop : Color.white)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, wide ? 12 : 4)
            .background(selected ? Color.white : Color.black.opacity(0.18), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(selected ? 0 : 0.3), lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option == .tower && daily ? String(localized: "Tower board, today") : String(localized: "\(option.title) board"))
        .accessibilityValue(rank.map { String(localized: "You're number \($0.formatted())") } ?? String(localized: "You're not on it yet"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct LeaderboardRow: View {
    let row: Leaderboard.Row
    let board: Leaderboard.Board
    let isYou: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    private var medal: Color? {
        switch row.rank {
        case 1: Palette.gold
        case 2: Palette.silver
        case 3: Palette.bronze
        default: nil
        }
    }

    var body: some View {
        // At the largest sizes, the place above the name rather than taking a third of its width.
        let line = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        line {
            Text(row.rank, format: .number)
                .font(.subheadline.weight(.heavy).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .foregroundStyle(medal == nil ? Palette.secondaryText : Color.black)
                .scaledSquare(30, relativeTo: .subheadline)
                .background {
                    if let medal {
                        Circle().fill(medal.gradient)
                    }
                }

            if !textSize.isAccessibilitySize {
                Avatar(url: row.pictureURL, size: 42)
            }

            let stacked = textSize >= .xxLarge
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        WholeWords(row.username)
                            .font(.body.weight(.semibold))
                            .oneLineUntilLargeText()
                        if isYou {
                            Text("You")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(board.game.deepTint, in: Capsule())
                        }
                    }
                    let details = row.details(for: board)
                    if !details.isEmpty {
                        // One under the other when they don't fit, with no dot left at the end of a line.
                        ViewThatFits(in: .horizontal) {
                            Text(row.detail(for: board))
                                .lineLimit(1)
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(details, id: \.self) { detail in
                                    Text(detail)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(Palette.secondaryText)
                    }
                }
                // All the width the score leaves: a Spacer would take its share first.
                .frame(maxWidth: .infinity, alignment: .leading)

                if row.isPrivate || row.score == nil {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(Palette.secondaryText)
                        .accessibilityLabel("Private")
                } else if let score = row.score {
                    VStack(alignment: stacked ? .leading : .trailing, spacing: 0) {
                        Text(score, format: .number)
                            .font(.body.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                            .shrinksToFitWidth(0.5)
                        Text(Leaderboard.unit(for: board, count: score))
                            .font(.caption2)
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var text = String(localized: "Number \(row.rank), \(row.username)")
        if isYou { text += String(localized: ", you") }
        if let score = row.score, !row.isPrivate {
            text += ", \(score.formatted()) \(Leaderboard.unit(for: board, count: score).lowercased())"
        } else {
            text += String(localized: ", private profile")
        }
        return ([text] + row.details(for: board)).joined(separator: ", ")
    }
}
