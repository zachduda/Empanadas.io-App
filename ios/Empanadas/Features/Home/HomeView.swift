import SwiftUI

/// What the site's /v2/dashboard shows, read from /v2/app/dashboard.php (DashboardModel). The parts still the web's (the profile picture, verifying the address) are site pages.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// Pull to refresh has its own spinner.
    @State private var pulling = false

    var body: some View {
        @Bindable var model = model
        let dashboard = model.dashboard

        NavigationStack(path: $model.homePath) {
            ScrollView {
                VStack(spacing: 16) {
                    AlertBanners(screen: .home)

                    OfflineNotice(isOnline: model.isOnline,
                                  updatedAt: dashboard.data == nil ? nil : dashboard.updatedAt,
                                  refreshFailed: dashboard.data != nil && dashboard.error != nil,
                                  connecting: dashboard.data != nil && dashboard.isSlow && !pulling) {
                        Task { await dashboard.load(app: model) }
                    }

                    if model.isSystemLowPowerMode && !model.lowPowerNoticeDismissed {
                        LowPowerNotice { model.lowPowerNoticeDismissed = true }
                    }

                    if let data = dashboard.data {
                        DashboardContent(data: data, show: show, open: open)
                    } else if let error = dashboard.error, !dashboard.isLoading {
                        loadFailed(error)
                    } else {
                        ProgressView()
                            .controlSize(.large)
                            .frame(maxWidth: .infinity, minHeight: 320)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
                .readableWidth(ReadableWidth.wide)
                .animation(.smooth, value: model.isOnline)
                .animation(.smooth, value: dashboard.isSlow)
                .animation(.smooth, value: model.isSystemLowPowerMode && !model.lowPowerNoticeDismissed)
                .animation(.smooth, value: dashboard.data == nil)
                .animation(.smooth, value: dashboard.data?.alerts)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Home")
            .glassNavigationBar()
            .toolbar { AccountToolbar(push: { model.homePath.append($0) }) }
            .navigationDestination(for: WebLink.self) { link in
                WebDestination(url: link.url, title: link.title, interceptsRoutes: true)
            }
            .profileDestinations()
            .updatesDestinations()
            .settingsDestinations()
            .refreshable {
                pulling = true
                defer { pulling = false }
                await dashboard.reload(app: model)
                Haptics.play(dashboard.error == nil ? "light" : "error")
            }
            .task(id: scenePhase) { await keepFresh() }
            .onChange(of: model.isOnline) { _, online in
                guard online else { return }
                Task { await dashboard.load(app: model) }
                Task { await model.updates.check(app: model, maxAge: Self.updatesMaxAge) }
            }
        }
    }

    /// A refresh if the last is a minute old, then one a minute and less often the longer nothing changes (DashboardPace). The bell asks at most every ten minutes, the time the site caches the answer for.
    private func keepFresh() async {
        guard scenePhase == .active else { return }
        await model.dashboard.load(app: model, maxAge: CacheAge.dashboard)
        await model.updates.check(app: model, maxAge: Self.updatesMaxAge)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(PowerMode.paced(model.dashboard.pollInterval)))
            guard !Task.isCancelled else { return }
            // Not under a game: the cover does not stop this task. Closing the game reloads anyway (AppModel.gameClosed). Not in Low Data Mode either; pulling down still asks.
            guard model.isOnline, !model.isLowDataMode, model.activeGame == nil else { continue }
            await model.dashboard.load(app: model)
            await model.updates.check(app: model, maxAge: Self.updatesMaxAge)
        }
    }

    private static let updatesMaxAge: TimeInterval = 10 * 60

    private func show(_ route: ProfileRoute) {
        model.homePath.append(route)
    }

    private func open(_ link: WebLink) {
        model.homePath.append(link)
    }

    private func loadFailed(_ error: AccountError) -> some View {
        ContentUnavailableView {
            Label(model.isOnline ? String(localized: "Couldn't Load Your Dashboard") : String(localized: "You're Offline"),
                  systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
        } description: {
            Text(model.isOnline
                 ? error.localizedDescription
                 : String(localized: "Your dashboard shows up here once you're back online. Games you've played before still work offline."))
        } actions: {
            if model.isOnline {
                Button("Try Again") { Task { await model.dashboard.load(app: model) } }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Play a Game") { model.selectedTab = .games }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.top, 60)
    }
}

private struct DashboardContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    let data: Dashboard
    let show: (ProfileRoute) -> Void
    let open: (WebLink) -> Void

    var body: some View {
        VStack(spacing: 16) {
            HeroCard(account: data.account, pictureURL: data.pictureURL, show: show, open: open)

            dailyReward

            // Wide enough for "Lifetime Spins": on an iPad in portrait, six tiles in a row cut them short.
            BalancedGrid(minItemWidth: textSize.isAccessibilitySize ? 320 : 165, spacing: 12) {
                StatTile(title: String(localized: "Peppers"), value: data.peppers, systemImage: "flame.fill", tint: Palette.peppers)
                boardTile(.spin, String(localized: "Lifetime Spins"), data.spin.lifetime, Palette.spin)
                boardTile(.flappy, String(localized: "Flappy Best"), data.flappy.high, Palette.flappy)
                boardTile(.tower, String(localized: "Tower Best"), data.tower.high, Palette.tower)
                if data.goopOpen { boardTile(.goop, String(localized: "Goop's Galaxy Best"), data.goop.high, Palette.goop) }
                if PumpkinSeason.isNow {
                    StatTile(title: String(localized: "Pumpkins"), value: data.pumpkins, systemImage: "leaf.fill", emoji: "🎃",
                             tint: Palette.pumpkin)
                }
            }

            BalancedGrid(minItemWidth: 250, fillsLastRow: true) {
                ForEach(data.games) { game in
                    GameStatsCard(game: game, data: data) {
                        Haptics.play("light")
                        model.navigate(to: .game(game))
                    }
                    .gameMenu(game, cornerRadius: 20) {
                        model.navigate(to: .feedback(FeedbackForm.gameProblem))
                    }
                }
            }

            MasonryColumns(minColumnWidth: 340) {
                SpinChartCard(history: data.spinHistory) {
                    model.homePath.append(GameDataRoute.savePoints)
                }
                FriendsCard(friends: data.friends, show: show)
                ExperienceCard(xp: data.xp, show: show)
                if PumpkinSeason.isNow {
                    PumpkinCard(pumpkins: data.pumpkins)
                }
                PeppersCard(peppers: data.peppers)
            }

            HomeFooter()
        }
    }

    private func boardTile(_ game: Game, _ title: String, _ value: Int, _ tint: Color) -> some View {
        Button {
            Haptics.play("light")
            model.showLeaderboard(for: game)
        } label: {
            StatTile(title: title, value: value, systemImage: game.systemImage, tint: tint, opens: true)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows its leaderboard")
    }

    @ViewBuilder private var dailyReward: some View {
        if let daily = data.daily {
            DailyRewardCard(daily: daily,
                            asOf: model.dashboard.updatedAt,
                            isOnline: model.isOnline,
                            isClaiming: model.dashboard.isClaimingDaily,
                            isCovered: model.activeGame != nil) {
                claimDaily()
            }
        }
    }

    private func claimDaily() {
        Haptics.play("light")
        Task {
            do {
                let claim = try await model.dashboard.claimDaily(app: model)
                Haptics.play(claim.granted > 0 ? "success" : "warning")
                if claim.granted == 0 {
                    await Dialogs.alert(claim.spoken)
                } else {
                    // The web and desktop say it in a toast; VoiceOver was told nothing.
                    AccessibilityNotification.Announcement(claim.spoken).post()
                }
            } catch is CancellationError {
                // Already claiming.
            } catch let failure as AccountError {
                Haptics.play("error")
                if failure == .signedOut {
                    model.observe(.unsure)
                } else {
                    await Dialogs.alert(failure.localizedDescription)
                }
            } catch {
                Haptics.play("error")
                await Dialogs.alert(AccountError.network.localizedDescription)
            }
        }
    }
}

// MARK: - Cards

private struct HeroCard: View {
    let account: Dashboard.Account
    let pictureURL: URL?
    let show: (ProfileRoute) -> Void
    let open: (WebLink) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let stacked = textSize.isAccessibilitySize
        let heading = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))
        return VStack(alignment: .leading, spacing: 16) {
            heading {
                Button { open(.profilePicture) } label: {
                    BannerAvatar(url: pictureURL, size: 72)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Change profile picture")

                VStack(alignment: .leading, spacing: 4) {
                    WholeWords(String(localized: "Hey \(account.username) 👋"))
                        .font(.brand(.title, .extraBold))
                        .oneLineUntilLargeText(scale: 0.6)
                        .accessibilityAddTraits(.isHeader)
                    subtitle
                        .font(.subheadline)
                        .opacity(0.9)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(alignment: .leading, spacing: 10) { buttons }
            }

            nudge
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .waveBanner()
    }

    private var subtitle: Text {
        switch account.days {
        case ..<1: Text("Welcome to your very own Empanadas.io account!")
        default: Text(AttributedString(localized: "You've been an Empanada for \(account.days) days.").bolding(account.days.formatted()))
        }
    }

    @ViewBuilder
    private var nudge: some View {
        if !account.emailVerified {
            HeroNudge(title: String(localized: "Almost there!"),
                      message: String(localized: "Verify your email to secure the account and unlock everything."),
                      button: String(localized: "Verify Email"), systemImage: "envelope.fill") { open(.verifyEmail) }
        } else if !account.hasCustomPfp {
            HeroNudge(title: String(localized: "Make it yours."),
                      message: String(localized: "Add a profile picture so your friends know it's you."),
                      button: String(localized: "Upload Picture"), systemImage: "photo.fill") { open(.profilePicture) }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        heroButton(String(localized: "My Profile"), systemImage: "person.crop.circle") { show(.player(id: nil, name: nil)) }
        heroButton(String(localized: "Find Friends"), systemImage: "magnifyingglass") { show(.findFriends) }
    }

    private func heroButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .bannerCapsule()
        }
        .buttonStyle(.plain)
    }
}

private struct HeroNudge: View {
    let title: String
    let message: String
    let button: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(Text(title).bold()) \(message)")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: action) {
                Label(button, systemImage: systemImage)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Palette.bannerTop)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(.white, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .bannerInset()
    }
}

private struct GameStatsCard: View {
    let game: Game
    let data: Dashboard
    let play: () -> Void

    private struct Row: Identifiable {
        let label: String
        let value: Int
        var id: String { label }
    }

    private var rows: [Row] {
        switch game {
        case .spin:
            [Row(label: String(localized: "Manual spins"), value: data.spin.lifetime),
             Row(label: String(localized: "Prestige"), value: data.spin.prestige),
             Row(label: String(localized: "Ascensions"), value: data.spin.ascends)]
        case .flappy:
            [Row(label: String(localized: "Highest score"), value: data.flappy.high),
             Row(label: String(localized: "Most recent"), value: data.flappy.recent),
             Row(label: String(localized: "Rounds played"), value: data.flappy.played)]
        case .tower:
            [Row(label: String(localized: "Tallest tower"), value: data.tower.high),
             Row(label: String(localized: "Most recent"), value: data.tower.recent),
             Row(label: String(localized: "Runs played"), value: data.tower.played)]
        case .goop:
            [Row(label: String(localized: "Highest score"), value: data.goop.high),
             Row(label: String(localized: "Furthest level"), value: data.goop.furthest),
             Row(label: String(localized: "Runs played"), value: data.goop.played)]
        }
    }

    private var progress: Double {
        data.score(for: game)?.progress ?? data.spin.progress
    }

    private var meterLabel: String {
        switch game {
        case .spin: String(localized: "Prestige \(data.spin.prestige.formatted()) of 100")
        case .flappy: String(localized: "Last round vs. your best")
        case .tower: String(localized: "Last tower vs. your best")
        case .goop: String(localized: "Last run vs. your best")
        }
    }

    private var meterValue: String {
        switch game {
        case .spin: String(localized: "\(progress.formatted(.number.precision(.fractionLength(1))))% to Ascension")
        case .flappy, .tower, .goop: "\(Int(progress.rounded()))%"
        }
    }

    var body: some View {
        Button(action: play) {
            VStack(alignment: .leading, spacing: 12) {
                EndsRow {
                    Label {
                        Text(game.title).font(.brand(.headline, .semibold))
                    } icon: {
                        Image(systemName: game.systemImage).foregroundStyle(game.tint)
                    }
                } trailing: {
                    HStack(spacing: 4) {
                        Text("Play")
                        Image(systemName: "chevron.right").font(.caption.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(game.textTint)
                }

                ViewThatFits(in: .horizontal) {
                    numbers(stacked: false)
                    numbers(stacked: true)
                }

                Meter(value: progress, tint: game.tint)

                EndsRow {
                    Text(meterLabel)
                } trailing: {
                    Text(meterValue).monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(Palette.secondaryText)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays \(game.title)")
    }

    private func numbers(stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: stacked ? 10 : 6) {
            ForEach(rows) { row in
                layout {
                    Text(row.label).foregroundStyle(Palette.secondaryText)
                    if !stacked { Spacer() }
                    Text(row.value, format: .number)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
                .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FriendsCard: View {
    @Environment(AppModel.self) private var model
    let friends: Dashboard.Friends
    let show: (ProfileRoute) -> Void

    @ViewBuilder
    private func actions(_ friend: Dashboard.Friend) -> some View {
        Button { model.homePath.append(MessagesRoute.conversation(id: friend.uuid, name: friend.username)) } label: {
            Label("Message", systemImage: "bubble.left.fill")
        }
        ChallengeButton(playerID: friend.uuid)
        Button { show(.player(id: friend.uuid, name: friend.username)) } label: {
            Label("View Profile", systemImage: "person.crop.circle")
        }
    }

    private var requestsWaiting: Text {
        Text(AttributedString(localized: "\(friends.pending) friend requests waiting").bolding(friends.pending.formatted()))
    }

    var body: some View {
        Card(String(localized: "Friends"), systemImage: "person.2.fill", tint: Palette.friends,
             aside: String(localized: "\(friends.online.formatted()) online")) {
            if friends.pending > 0 {
                Button { show(.player(id: nil, name: nil)) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "person.badge.plus")
                            .accessibilityHidden(true)
                        requestsWaiting
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline)
                    .foregroundStyle(Palette.friendsText)
                    .padding(12)
                    .background(Palette.friends.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if friends.list.isEmpty {
                VStack(spacing: 10) {
                    Text("No friends here yet! 😭")
                        .foregroundStyle(Palette.secondaryText)
                    Button { show(.findFriends) } label: {
                        Label("Find People", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.friends)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } else {
                VStack(spacing: 4) {
                    ForEach(friends.list) { friend in
                        Button { show(.player(id: friend.uuid, name: friend.username)) } label: {
                            FriendRow(friend: friend)
                        }
                        .buttonStyle(.plain)
                        .disabled(friend.uuid.isEmpty)
                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contextMenu { if !friend.uuid.isEmpty { actions(friend) } }
                    }
                }
            }

            if friends.total > friends.list.count {
                Button { show(.player(id: nil, name: nil)) } label: {
                    Text("See all \(friends.total.formatted()) friends").frame(maxWidth: .infinity)
                }
                .buttonStyle(.readableBordered)
            }
        }
    }
}

private struct FriendRow: View {
    let friend: Dashboard.Friend

    var body: some View {
        HStack(spacing: 12) {
            Avatar(url: SiteURLs.resolve(friend.pfp), size: 38)
                .overlay(alignment: .bottomTrailing) {
                    PresenceDot(state: friend.state)
                        .scaledSquare(11, relativeTo: .caption)
                        .overlay(Circle().stroke(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2))
                }
            VStack(alignment: .leading, spacing: 1) {
                WholeWords(friend.username).font(.subheadline.weight(.semibold))
                Text(friend.label).font(.caption).foregroundStyle(Palette.secondaryText)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct ExperienceCard: View {
    let xp: Dashboard.Experience
    let show: (ProfileRoute) -> Void

    var body: some View {
        Card(String(localized: "Experience"), systemImage: "star.fill", tint: Palette.experience, aside: String(localized: "\(xp.total.formatted()) XP")) {
            HStack(spacing: 8) {
                Text(xp.icon)
                    .font(.title3)
                WholeWords(xp.rank)
                    .font(.brand(.title3, .bold))
            }

            Meter(value: xp.progress, tint: Palette.experience)

            EndsRow {
                if let next = xp.next, let nextRank = xp.nextRank {
                    Text("\(max(0, next - xp.total).formatted()) XP to \(nextRank)")
                } else {
                    Text("Top rank reached")
                }
            } trailing: {
                Text(xp.next == nil || xp.nextRank == nil ? "100%" : "\(Int(xp.progress.rounded()))%")
            }
            .font(.caption)
            .foregroundStyle(Palette.secondaryText)

            Button { show(.player(id: nil, name: nil)) } label: {
                Text("View Breakdown").frame(maxWidth: .infinity)
            }
            .buttonStyle(.readableBordered)
        }
    }
}

private struct PumpkinCard: View {
    let pumpkins: Int
    @ScaledMetric(relativeTo: .largeTitle) private var countSize: CGFloat = 44

    var body: some View {
        Card {
            VStack(spacing: 6) {
                Text("🎃 Pumpkin Season").font(.headline)
                Text(pumpkins, format: .number)
                    .font(.custom(Poppins.extraBold.rawValue, fixedSize: countSize))
                    .foregroundStyle(Palette.pumpkinText)
                Text("Pumpkins Collected").font(.caption).foregroundStyle(Palette.secondaryText)
                Text("Sometimes a pumpkin appears around the site. Tap it quickly and earn even more!")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct HomeFooter: View {
    var body: some View {
        let heart = Text(Image(systemName: "heart.fill")).foregroundStyle(Palette.heart)
        VStack(spacing: 4) {
            Text("Empanadas.io")
                .font(.brand(.title3, .extraBold))
            Text("Made with \(heart) by \(Text("Zach").bold())")
                .font(.caption)
                .opacity(0.9)
        }
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .waveBanner(cornerRadius: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Empanadas.io, made with love by Zach")
        .padding(.top, 10)
    }
}

private struct PeppersCard: View {
    let peppers: Int

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "flame.fill")
                    .foregroundStyle(.white)
                    .scaledSquare(36)
                    .background(Palette.peppers.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "You have \(peppers) peppers")).fontWeight(.semibold)
                    Text("As you play games you'll earn peppers. Spend them in the games to unlock neat features.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
        }
    }
}

/// The bell and the account menu in the navigation bar. `push` adds to the stack of the tab it is on.
struct AccountToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model
    let push: (any Hashable) -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            UpdatesBell(unread: model.updates.unread) { push(UpdatesRoute.all) }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { push(ProfileRoute.player(id: nil, name: nil)) } label: { Label("My Profile", systemImage: "person.crop.circle") }
                Button { push(ProfileRoute.findFriends) } label: { Label("Find Friends", systemImage: "magnifyingglass") }
                Button { push(SettingsRoute.main) } label: { Label("Settings", systemImage: "gearshape") }
            } label: {
                Avatar(url: model.dashboard.data?.pictureURL, size: 30)
            }
            .accessibilityLabel("Account")
        }
    }
}

private extension AttributedString {
    func bolding(_ part: String) -> AttributedString {
        var out = self
        if let range = out.range(of: part) { out[range].inlinePresentationIntent = .stronglyEmphasized }
        return out
    }
}
