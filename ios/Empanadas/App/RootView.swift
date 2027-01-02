import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var launch: LaunchPhase
    @State private var showingAboutMessages = false

    init() {
        _launch = State(initialValue: LaunchAnimation.hasPlayed ? .done : .playing)
        LaunchAnimation.hasPlayed = true
    }

    var body: some View {
        @Bindable var model = model

        Group {
            switch model.session {
            case .signedIn: MainTabView()
            case .signedOut: WelcomeView()
            }
        }
        .overlay {
            if showingAboutMessages, model.session == .signedIn {
                AboutMessagesView {
                    AboutMessages.seen = true
                    withAnimation(.smooth) { showingAboutMessages = false }
                }
                .background(Color(uiColor: .systemBackground).ignoresSafeArea())
                .accessibilityAddTraits(.isModal)
                .transition(.move(edge: .bottom))
            }
        }
        .onChange(of: launch == .done && model.session == .signedIn, initial: true) { _, ready in
            if !ready {
                showingAboutMessages = false
            } else if !AboutMessages.seen {
                withAnimation(.smooth) { showingAboutMessages = true }
            }
        }
        .overlay {
            ServerStatusAlert(level: serverStatusAlert) {
                model.serverStatus.dismissAlert()
                model.showingStatusPage = true
            } dismiss: {
                model.serverStatus.dismissAlert()
            }
        }
        .overlay {
            JeffGiftView(gift: gift, phase: model.gifts.phase) {
                Task { await model.gifts.claim(app: model) }
            } close: {
                model.gifts.close()
            }
        }
        .overlay {
            if launch != .done {
                LaunchAnimation(phase: $launch)
            }
        }
        .background { WindowStyle(style: launch == .playing ? .dark : model.interfaceStyle) }
        .onChange(of: model.activeGame, initial: true) { _, game in
            if game != nil, launch != .done { launch = .done }
            // Set here, from the one thing that says whether a game is up: going from one game to another, the old player's onDisappear could come after the new one's onAppear and let the screen dim mid-game.
            UIApplication.shared.isIdleTimerDisabled = game != nil
        }
        // The theme may have changed on the website meanwhile, and the saved games may be due an update.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            model.becameActive()
            model.saveGamesForOffline()
            await model.refreshTheme(maxAge: CacheAge.account)
        }
        // The player may have changed notifications in the Settings app, and APNs wants the device token asked for at every launch.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await PushNotifications.shared.refresh()
        }
        // Once a launch; AccountAPI keeps it after that.
        .task(id: scenePhase) {
            guard scenePhase == .active, model.session == .signedIn, model.isOnline else { return }
            _ = try? await model.account.ownMessageKey()
        }
        .task(id: scenePhase == .active && model.session == .signedIn && model.isOnline) {
            guard scenePhase == .active, model.session == .signedIn, model.isOnline, !DemoLaunch.isActive else { return }
            await model.staySeen()
        }
        // At once, then every five minutes.
        .task(id: scenePhase) {
            guard scenePhase == .active, !DemoLaunch.isActive else { return }
            await model.watchServerStatus(every: 300)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.wentToBackground() }
        }
        .onChange(of: serverStatusAlert) { old, new in
            if old == nil, new != nil { Haptics.play("warning") }
        }
        .onChange(of: model.activeGame != nil) { _, open in
            Haptics.play(open ? "medium" : "light")
        }
        .fullScreenCover(item: $model.activeGame) { game in
            GamePlayerView(game: game)
                .id(game)
        }
        .background {
            MessagesNoteAlert()
            Color.clear
                .sheet(item: $model.popup) { PopupView(page: $0) }
            Color.clear
                .sheet(item: $model.webSheet) { WebSheetView(link: $0) }
            Color.clear
                .sheet(isPresented: $model.showingStatusPage) { StatusPageView() }
        }
    }

    /// Nothing is shown over the launch animation, a game, a browser sign-in or one of the app's sheets (it comes up as they go), and not offline, where the trouble is more likely the connection.
    private var serverStatusAlert: ServerStatus.Level? {
        guard launch == .done, model.isOnline, model.activeGame == nil, model.popup == nil,
              model.webSheet == nil, !model.showingStatusPage, model.signInProgress == .idle,
              !showingAboutMessages else { return nil }
        return model.serverStatus.alertLevel
    }

    /// Nor over that, or an open conversation: it waits.
    private var gift: JeffGift? {
        guard launch == .done, model.session == .signedIn, model.activeGame == nil, model.popup == nil,
              model.webSheet == nil, !model.showingStatusPage, !showingAboutMessages,
              model.openConversation == nil, serverStatusAlert == nil else { return nil }
        return model.gifts.shown
    }
}

private struct MessagesNoteAlert: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear
            .alert("Couldn't Do That", isPresented: Binding(get: { model.messagesNote != nil }, set: { if !$0 { model.messagesNote = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.messagesNote ?? "")
            }
    }
}

/// Puts the app's light or dark, and its accent colour, on the window itself, so everything follows. preferredColorScheme has been known not to give the window back to the device's setting when it goes back to nil (Dark, then Match Device).
private struct WindowStyle: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> StyleView {
        let view = StyleView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: StyleView, context: Context) {
        view.style = style
    }

    final class StyleView: UIView {
        var style: UIUserInterfaceStyle = .unspecified {
            didSet { apply() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        private static let tint = UIColor(Palette.accent)

        private func apply() {
            guard let window else { return }
            window.tintColor = Self.tint
            if window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
        }
    }
}

struct MainTabView: View {
    @Environment(AppModel.self) private var model

    private static let tabs: [AppTab] = [.home, .games, .messages, .leaderboard]

    var body: some View {
        @Bindable var model = model

        TabView(selection: $model.selectedTab) {
            HomeView()
                .slidesBetweenTabs(Self.tabs, selection: $model.selectedTab)
                .popsTabIcon(at: Self.tabs.firstIndex(of: model.selectedTab))
                .tabItem { TabIconLabel(title: String(localized: "Home"), tab: .home, selected: model.selectedTab == .home) }
                .tag(AppTab.home)
            GamesView()
                .slidesBetweenTabs(Self.tabs, selection: $model.selectedTab)
                .popsTabIcon(at: Self.tabs.firstIndex(of: model.selectedTab))
                .tabItem { TabIconLabel(title: String(localized: "Games"), tab: .games, selected: model.selectedTab == .games) }
                .tag(AppTab.games)
            MessagesTab()
                .slidesBetweenTabs(Self.tabs, selection: $model.selectedTab)
                .popsTabIcon(at: Self.tabs.firstIndex(of: model.selectedTab))
                .tabItem { TabIconLabel(title: String(localized: "Messages"), tab: .messages, selected: model.selectedTab == .messages) }
                .badge(model.unreadMessages)
                .tag(AppTab.messages)
            LeaderboardView()
                .slidesBetweenTabs(Self.tabs, selection: $model.selectedTab)
                .popsTabIcon(at: Self.tabs.firstIndex(of: model.selectedTab))
                .tabItem { TabIconLabel(title: String(localized: "Leaderboards"), tab: .leaderboard, selected: model.selectedTab == .leaderboard) }
                .tag(AppTab.leaderboard)
        }
        .labeledContentStyle(ReadableValues())
        .haptic(on: model.selectedTab)
    }
}
