import SwiftUI

enum GamesRoute: Hashable {
    /// With the subject to start on (FeedbackForm.gameProblem for Report a Problem), or nil for the form's default.
    case feedback(reason: Int?)
}

/// The one played last to jump back into, a card for each game with when it was last played here, the player's place on its leaderboard and three of their numbers (the dashboard's), and Send Feedback at the bottom. A card plays its game in the full-screen player; held, it offers the board, Game Center and Report a Problem.
struct GamesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        @Bindable var model = model

        NavigationStack(path: $model.gamesPath) {
            ScrollView {
                // So "Played 2 minutes ago" moves on by itself.
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    content(now: context.date)
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
                .readableWidth(ReadableWidth.wide)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .tabTitle("Games")
            .glassNavigationBar()
            .toolbar {
                AccountToolbar { model.gamesPath.append($0) }
            }
            .profileDestinations()
            .updatesDestinations()
            .settingsDestinations()
            .navigationDestination(for: GamesRoute.self) { route in
                switch route {
                case .feedback(let reason): FeedbackView(reason: reason)
                }
            }
            .refreshable {
                await refresh(maxAge: 0, asked: true)
                Haptics.play(model.dashboard.error == nil ? "light" : "error")
            }
            // Brought up to date if whatever Home and the Leaderboard tab last read was a while ago.
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await refresh(maxAge: CacheAge.dashboard, boards: CacheAge.gamesLeaderboard)
            }
            .animation(.smooth, value: model.isOnline)
            .animation(.smooth, value: model.lastPlayed)
            .animation(.smooth, value: model.dashboard.data?.alerts)
        }
    }

    private func content(now: Date) -> some View {
        let dashboard = model.dashboard.data
        let latest = PlayHistory.latest(model.lastPlayed.filter { model.openGames.contains($0.key) })?.game
        return VStack(spacing: 16) {
            ColumnTitle("Games")
                .padding(.bottom, -6)

            AlertBanners(screen: .games)

            if !model.isOnline {
                offlineNotice
            }

            // One a row on a phone; side by side where they fit, as on Home.
            BalancedGrid(minItemWidth: 260, fillsLastRow: true) {
                ForEach(model.openGames) { game in
                    card(game, dashboard: dashboard, now: now, isLatest: game == latest)
                }
            }

            links
        }
    }

    private var offlineNotice: some View {
        Label(model.offlineGames.isSaved
              ? String(localized: "You're offline. Your games are saved on this device, and your progress syncs when you're back.")
              : String(localized: "You're offline. Games you've played before still work, and your progress syncs when you're back."),
              systemImage: "wifi.slash")
            .font(.subheadline)
            .foregroundStyle(Palette.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func card(_ game: Game, dashboard: Dashboard?, now: Date, isLatest: Bool) -> some View {
        Button {
            play(game)
        } label: {
            GameCard(game: game, stats: dashboard?.quickStats(for: game),
                     status: status(of: game, dashboard: dashboard, now: now), rank: rank(in: game),
                     isLatest: isLatest)
        }
        .buttonStyle(PressableCardStyle())
        .hoverEffect(.lift)
        .gameMenu(game, cornerRadius: GameCard.cornerRadius) {
            model.gamesPath.append(GamesRoute.feedback(reason: FeedbackForm.gameProblem))
        }
        .accessibilityHint("Plays \(game.title)")
    }

    /// Nothing for a game played only elsewhere (website, desktop app), whose time the app doesn't know.
    private func status(of game: Game, dashboard: Dashboard?, now: Date) -> GameCard.Status? {
        if let date = model.lastPlayed[game] { return .played(PlayHistory.label(date, now: now)) }
        if let dashboard, !dashboard.hasPlayed(game) { return .new }
        return nil
    }

    private func rank(in game: Game) -> Int? {
        guard let rank = model.leaderboard.board?.place(on: Leaderboard.Board(game)), rank > 0 else { return nil }
        return rank
    }

    /// The leaderboards are a tab of their own; each card's menu opens its game's board. Versus opens Tower on its friends list.
    private var links: some View {
        VStack(spacing: 0) {
            Button {
                model.navigate(to: .game(.tower, .friends))
            } label: {
                LinkRow(title: String(localized: "New! Tower Versus"), detail: String(localized: "Go 'panada to 'panada with your buddies. Tallest tower wins! (Beta)"),
                        systemImage: "bolt.fill", tint: Game.tower.deepTint)
            }
            .accessibilityHint("Opens Tower on your friends list")
            Divider()
                .padding(.leading, textSize.isAccessibilitySize ? 0 : 48)
            NavigationLink(value: GamesRoute.feedback(reason: nil)) {
                LinkRow(title: String(localized: "Send Feedback"), detail: String(localized: "Found a bug or got an idea? We'd love to hear it."),
                        systemImage: "bubble.left.and.bubble.right.fill", tint: Palette.friends)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func play(_ game: Game) {
        model.navigate(to: .game(game))
    }

    /// `boards`: how old the leaderboards may be. Only the player's place on each is shown here, which moves slowly.
    /// `asked`: pulled down, which tries whatever the app thinks of the connection.
    private func refresh(maxAge: TimeInterval, boards: TimeInterval? = nil, asked: Bool = false) async {
        guard model.isOnline || asked else { return }
        await model.dashboard.load(app: model, maxAge: maxAge)
        await model.leaderboard.load(app: model, maxAge: boards ?? maxAge)
    }
}

private struct GameCard: View {
    enum Status {
        case played(String)
        /// Anywhere.
        case new
    }

    let game: Game
    /// Nil until there is a dashboard.
    let stats: [GameStat]?
    let status: Status?
    let rank: Int?
    /// Its "Played ..." pill stands out, in place of a separate Jump Back In card.
    var isLatest = false
    @Environment(\.dynamicTypeSize) private var textSize

    static let cornerRadius: CGFloat = 22
    private static let shape = RoundedRectangle(cornerRadius: GameCard.cornerRadius, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if status != nil || rank != nil {
                badges
            }
            // In a row beside taller cards, the numbers line up along the bottom.
            Spacer(minLength: 0)
            numbers
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { backdrop }
        .clipShape(Self.shape)
        .contentShape(Self.shape)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var header: some View {
        if textSize.isAccessibilitySize {
            HStack(alignment: .top) {
                tile
                Spacer(minLength: 8)
                playMark
            }
            titles
        } else {
            HStack(alignment: .top, spacing: 14) {
                tile
                titles
                Spacer(minLength: 8)
                playMark
            }
        }
    }

    private var tile: some View {
        Image(systemName: game.systemImage)
            .font(.title2.weight(.semibold))
            .scaledSquare(56, relativeTo: .title2)
            .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityHidden(true)
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(game.title)
                .font(.brand(.title3, .extraBold))
            Text(game.subtitle)
                .font(.footnote)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var playMark: some View {
        Image(systemName: "play.fill")
            .font(.subheadline.weight(.bold))
            .foregroundStyle(game.deepTint)
            .scaledSquare(36, relativeTo: .subheadline)
            .background(.white, in: Circle())
            .accessibilityHidden(true)
    }

    private var badges: some View {
        RowOrStack(spacing: 8) {
            switch status {
            case .played(let text)? where isLatest:
                Label(text, systemImage: "clock.fill")
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .shrinksToFitWidth(0.5)
                    .foregroundStyle(game.deepTint)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.white, in: Capsule())
                    .accessibilityLabel("\(text), last of your games")
            case .played(let text)?:
                pill(text, systemImage: "clock.fill")
            case .new?:
                pill(String(localized: "Not Played Yet"), systemImage: "sparkles")
            case nil:
                EmptyView()
            }
            if let rank {
                pill("#\(rank.formatted())", systemImage: "trophy.fill")
                    .accessibilityLabel("Number \(rank.formatted()) on the leaderboard")
            }
        }
    }

    private func pill(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .shrinksToFitWidth(0.5)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.black.opacity(0.18), in: Capsule())
    }

    /// On a darker band so they read on every game's colour. Dashes until the dashboard has come.
    private var numbers: some View {
        let shown = stats ?? Dashboard(account: .init()).quickStats(for: game)
        let stacked = textSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            ForEach(Array(shown.enumerated()), id: \.element.label) { index, stat in
                if index > 0, !stacked {
                    Rectangle()
                        .fill(.white.opacity(0.25))
                        .frame(width: 1, height: 28)
                }
                VStack(spacing: 2) {
                    Text(stats == nil ? "–" : stat.text)
                        .font(.brand(.headline, .extraBold))
                        .lineLimit(1)
                        .shrinksToFitWidth(0.7)
                        .contentTransition(.numericText(value: Double(stat.value)))
                    Text(stat.label)
                        .font(.caption2.weight(.medium))
                        .oneLineUntilLargeText()
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(stats == nil ? stat.label : "\(stat.label) \(stat.value.formatted())")
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 4)
        .background(.black.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// Opaque: the old fade to transparent took on the page behind it (lighter in light mode, darker in dark) and hurt the white text's contrast.
    private var backdrop: some View {
        ZStack(alignment: .bottomTrailing) {
            game.deepTint
            LinearGradient(colors: [.clear, .black.opacity(0.18)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: game.systemImage)
                .font(.system(size: 132, weight: .bold))
                .foregroundStyle(.white.opacity(0.1))
                .rotationEffect(.degrees(-14))
                .offset(x: 28, y: 22)
                .accessibilityHidden(true)
        }
    }
}

private struct LinkRow: View {
    let title: String
    let detail: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            RowOrStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .scaledSquare(36)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.body.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .foregroundStyle(.primary)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct PressableCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Links back to the dashboard close it; links to another game switch to that one.
struct GamePlayerView: View {
    @Environment(AppModel.self) private var model
    let game: Game

    @State private var page: WebPage?

    var body: some View {
        @Bindable var model = model

        ZStack(alignment: .topLeading) {
            // Out to the screen's edges, around the camera housing and home indicator too, never a band of blue.
            PageBackdrop(page: page)

            if let page {
                WebViewContainer(webView: page.webView)
                    .ignoresSafeArea()
                if page.loadError != nil {
                    if page.offlineCopyMissing {
                        ConnectionErrorView(
                            title: String(localized: "Not Saved for Offline Yet"),
                            message: String(localized: "\(game.title) is saved for offline play the next time the app is open with a connection."),
                            systemImage: "icloud.slash"
                        ) { page.reload() }
                    } else if page.loadError is WebPage.ProcessCrashed {
                        ConnectionErrorView(
                            title: String(localized: "\(game.title) Stopped"),
                            message: String(localized: "It closed unexpectedly, more than once. Try again."),
                            systemImage: "exclamationmark.triangle"
                        ) { page.reload() }
                    } else {
                        ConnectionErrorView(offersStatus: true) { page.reload() }
                    }
                } else if !page.hasContent {
                    ProgressView()
                        .controlSize(.large)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            // Flappy and Tower have their own close button (Game.hasOwnCloseButton); a second would sit across from it. Spin draws one only in the app and says so (WebPage.drawsOwnCloseButton); an older Spin keeps this one. It still shows until the game is up and whenever it failed to load, so there is always a way out.
            if showsNativeClose {
                closeButton
            }
        }
        .accessibilityAction(.escape) { model.closeGame() }
        .persistentSystemOverlays(.hidden)
        // A swipe in from an edge shows its grabber first, so a stray one doesn't leave mid-round.
        .defersSystemGestures(on: .all)
        .sheet(item: $model.gameSheet) { WebSheetView(link: $0) }
        .onAppear {
            if page == nil {
                page = model.makePage(game.url(asked?.query), interceptsRoutes: true, ownRoute: .game(game), pullToRefresh: false,
                                      loadsFromCacheOffline: true)
                page?.webView.scrollView.bounces = false
            }
        }
        // Tower Versus's match or challenge, asked for while the player was already up.
        .onChange(of: model.gameRequest) { _, request in
            guard let request, request.game == game, let page else { return }
            page.load(game.url(request.query))
        }
        .onChange(of: model.isLowPowerMode) { _, _ in page?.updatePowerMode() }
        // A game that failed to load starts once there is a connection to load it over.
        .onChange(of: model.isOnline) { _, online in
            if online, let page, let error = page.loadError, WebPage.isConnectionError(error) { page.reload() }
        }
        .onChange(of: model.connectionChanges) { _, _ in
            if let page, let error = page.loadError, WebPage.isConnectionError(error) { page.reload() }
        }
    }

    private var asked: GameRequest? {
        model.gameRequest.flatMap { $0.game == game ? $0 : nil }
    }

    private var showsNativeClose: Bool {
        guard let page, page.loadError == nil else { return true }
        if page.drawsOwnCloseButton { return false }
        return !(game.hasOwnCloseButton && page.hasLoaded)
    }

    private var closeButton: some View {
        Button {
            model.closeGame()
        } label: {
            // Glass over whatever the game draws there.
            Image(systemName: "xmark")
                .font(.headline.weight(.bold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(.regularMaterial, in: Circle())
                // 44 points to tap (Apple's minimum) around the 36 drawn: a miss mid-game was a tap on the game.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .padding(.leading, 12)
        .padding(.top, 4)
        .accessibilityLabel("Close \(game.title)")
    }
}
