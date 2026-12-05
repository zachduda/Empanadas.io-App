import Network
import SwiftUI

enum AppTab: Hashable {
    case home
    case games
    case messages
    case leaderboard
}

enum SessionState: Equatable {
    case signedIn
    case signedOut
}

/// Where the welcome screen is with a sign-in.
enum SignInProgress: Equatable {
    case idle
    /// Open in the system browser.
    case inBrowser
    /// Back from the browser: the app's own session is being signed in.
    case finishing
}

/// App-wide state: the session, which screen is showing, the native screens'
/// data, and the web pages that outlive a single screen. Everything a WebPage
/// cannot decide by itself comes here.
@MainActor
@Observable
final class AppModel {
    private(set) var session: SessionState
    var selectedTab: AppTab = .home
    /// What is pushed on the Home tab: a profile, Find Friends, a site page.
    /// Here so a profile link from anywhere (a site page, a deep link) can
    /// open on it.
    var homePath = NavigationPath()
    /// What is pushed on the Messages tab: a conversation, and what it opens.
    /// Here so a notification or a link can open a conversation on it.
    var messagesPath = NavigationPath()
    var activeGame: Game? {
        didSet {
            guard activeGame != oldValue else { return }
            gameSheet = nil
            // As it opens, and again as it closes or gives way to another:
            // "Played 5 minutes ago" from the end of a long round, not its
            // start.
            for game in [oldValue, activeGame].compactMap({ $0 }) { played(game) }
            if oldValue != nil && activeGame == nil { gameClosed() }
        }
    }
    /// When each game was last played here (PlayHistory): the Games tab's
    /// "Played 2 hours ago" and its last-played pill.
    private(set) var lastPlayed: [Game: Date]
    /// The board the Leaderboard tab shows. Here so another tab can open it
    /// on a game's board (showLeaderboard).
    var leaderboardGame: Game = .spin
    var popup: WebPage?
    /// A site page opened outside the tabs (see handOff).
    var webSheet: WebLink?
    /// A site page a game linked to, in a sheet over the game player (which
    /// is presented over everything else, so it needs a sheet of its own).
    var gameSheet: WebLink?
    private(set) var isOnline = true

    /// The native Home, Leaderboard and Settings tabs' data. Here rather than
    /// in the views, so it outlives a tab switch and goes with the session,
    /// and is made once: a model made as a view's @State is made again (and
    /// reads its saved copy again) every time the view is rebuilt.
    let dashboard: DashboardModel
    let leaderboard: LeaderboardModel
    let settings: SettingsModel
    /// The site's announcements, and the bell on Home.
    let updates: UpdatesModel
    /// Game Center's leaderboards, fed by the dashboard.
    let gameCenter: GameCenter
    /// Every game, saved for playing offline (saveGamesForOffline).
    let offlineGames: OfflineGames
    /// How the site's servers are, from its status page: Settings' Server
    /// Status row, and the warning RootView puts up over the app when
    /// something is wrong (watchServerStatus).
    let serverStatus: ServerStatus
    /// The full status page is up, in a sheet of its own (StatusPageView),
    /// from Settings or the warning.
    var showingStatusPage = false

    /// The account's theme setting: 0 follows the device, 1 light, 2 dark.
    var theme: Int {
        didSet { UserDefaults.standard.set(theme, forKey: Preferences.themeKey) }
    }

    /// What the window is drawn in: the theme, except on the welcome screen,
    /// which is the whole screen and navy, like the site's sign-in pages and
    /// the launch screen. The status bar over it is white whatever the theme.
    var interfaceStyle: UIUserInterfaceStyle {
        if session == .signedOut { return .dark }
        switch theme {
        case 1: return .light
        case 2: return .dark
        default: return .unspecified
        }
    }

    /// The welcome screen's sign-in, and why the last one did not finish.
    private(set) var signInProgress: SignInProgress = .idle
    var signInError: String?

    @ObservationIgnored let account: AccountAPI
    /// Signing in to the app: the whole of it, in the system browser.
    @ObservationIgnored private let signInBrowser = BrowserSession()
    @ObservationIgnored private var pendingSignIn: SignInRequest?
    /// Connecting a provider from the account page.
    @ObservationIgnored private let browserSignIn = BrowserSignIn()
    /// /v2/auth/logout.php, out of sight, until it has signed the site out.
    @ObservationIgnored private var signOutPage: WebPage?
    /// Deleting the last account's cookies after a sign-out (forgetCookies).
    /// A sign-in waits for it, so it cannot delete the new session's.
    @ObservationIgnored private var cookieCleanup: Task<Void, Never>?
    @ObservationIgnored private var backgroundPages: [WebPage] = []
    @ObservationIgnored private var checkingSession = false
    /// A session check asked for while in the background (observe).
    @ObservationIgnored private var sessionCheckDeferred = false
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    /// The connection has been heard from since launch: until then isOnline
    /// is a guess.
    @ObservationIgnored private var knowsConnection = false
    /// Waiting out offlineGrace before saying the connection is gone.
    @ObservationIgnored private var offlineCheck: Task<Void, Never>?
    /// Low Data Mode is on for the current connection: the screens stop
    /// refreshing by themselves (pulling down still asks).
    @ObservationIgnored private(set) var isLowDataMode = false

    /// `account`: the screenshot tests give it one that answers for the site.
    init(account: AccountAPI? = nil) {
        self.account = account ?? AccountAPI()
        let defaults = UserDefaults.standard
        let signedIn = defaults.bool(forKey: Preferences.signedInKey)
        session = signedIn ? .signedIn : .signedOut
        lastPlayed = signedIn ? PlayHistory.load(from: defaults) : [:]
        theme = defaults.integer(forKey: Preferences.themeKey)
        dashboard = DashboardModel()
        leaderboard = LeaderboardModel()
        settings = SettingsModel()
        updates = UpdatesModel()
        gameCenter = GameCenter()
        offlineGames = OfflineGames()
        serverStatus = ServerStatus()

        // A sign-out the site never heard about (no connection, and the app
        // was closed before there was one).
        if session == .signedOut && defaults.bool(forKey: Preferences.signOutPendingKey) {
            signOutOnSite()
        }
        monitorConnection()
        // Before the first request needs it, and outside any Swift task.
        WebEnvironment.readUserAgent()
        if session == .signedIn { gameCenter.start() }
        updateHomeScreen()
        PushNotifications.shared.app = self
        // Once a launch, so the site keeps this device's message key fresh (and friends can seal
        // for it) whether or not Messages is opened.
        if session == .signedIn { Task { try? await self.account.ownMessageKey() } }
    }

    /// A page for a screen of its own (Settings' web rows, the game player).
    func makePage(_ url: URL, interceptsRoutes: Bool = false, ownRoute: NativeRoute? = nil,
                  pullToRefresh: Bool = true, loadsFromCacheOffline: Bool = false) -> WebPage {
        WebPage(url: url, options: .init(interceptsRoutes: interceptsRoutes, ownRoute: ownRoute,
                                         pullToRefresh: pullToRefresh,
                                         loadsFromCacheOffline: loadsFromCacheOffline,
                                         staysOnLegalPages: SiteURLs.isLegalURL(url)), app: self)
    }

    // MARK: - Session

    func observe(_ signal: SignInSignal) {
        switch signal {
        case .signedIn:
            // Nothing to do. Signed in, it says so already. Signed out, it
            // is a page still on the last account's session (a sign-out the
            // site has not heard about yet, offline): taken as a sign-in, it
            // put the app back in that account, without its cookies ever
            // being cleared. The way in is the system browser (signIn).
            break
        case .signedOut:
            // A page is on its way to /v2/auth/logout.php. It may be torn
            // down with the tabs before it gets there, so the app signs the
            // site out itself too (twice is harmless).
            setSession(.signedOut, signingOut: true)
        case .unsure:
            // The login page came up while signed in: ask the site rather
            // than throwing the player out on a guess.
            guard session == .signedIn, !checkingSession else { return }
            // In the background (a notification's action, a silent
            // notification) the web views' process may not answer, and the
            // native requests may be sending a guessed user agent: asked
            // again once the app is in front (becameActive).
            guard UIApplication.shared.applicationState == .active else {
                sessionCheckDeferred = true
                return
            }
            checkingSession = true
            Task {
                defer { checkingSession = false }
                guard await account.isSignedIn() == false else { return }
                // The native request's "no" may only be a user agent the
                // session was not signed in with: the pages' word decides.
                let page = await SessionCheck.run()
                if page.signedIn == true, let agent = page.userAgent {
                    WebEnvironment.adopt(agent)
                }
                if page.signedIn == false, session == .signedIn { setSession(.signedOut) }
            }
        }
    }

    /// The app has come to the front: a session check put off in the
    /// background runs now.
    func becameActive() {
        guard sessionCheckDeferred else { return }
        sessionCheckDeferred = false
        observe(.unsure)
    }

    /// `signingOut`: the session may still be live on the site, so the site
    /// is signed out too (signOutOnSite).
    private func setSession(_ new: SessionState, signingOut: Bool = false) {
        guard new != session else { return }
        session = new
        UserDefaults.standard.set(new == .signedIn, forKey: Preferences.signedInKey)

        switch new {
        case .signedIn:
            selectedTab = .home
            signInProgress = .idle
            signInError = nil
            pendingSignIn = nil
            gameCenter.start()
            saveGamesForOffline()
            updateHomeScreen()
            PushNotifications.shared.signedIn()
            Task { await self.refreshTheme() }
            // So friends' messages are sealed for this device from now on.
            Task { try? await self.account.ownMessageKey() }
        case .signedOut:
            sessionCheckDeferred = false
            activeGame = nil
            popup = nil
            webSheet = nil
            gameSheet = nil
            backgroundPages = []
            // Its pages carry the session's cookies (forgetCookies).
            offlineGames.stop()
            selectedTab = .home
            homePath = NavigationPath()
            messagesPath = NavigationPath()
            leaderboardGame = .spin
            account.forgetToken()
            account.forgetMessages()
            // The last account's unsent messages aren't the next one's.
            UnsentMessages.clear()
            MessageDrafts.clear()
            // What was saved describes this account; the next one must not
            // open on it.
            dashboard.reset()
            leaderboard.reset()
            settings.reset()
            ProfileCache.clear()
            unreadMessages = 0
            openConversation = nil
            unsentReply = nil
            // This device stops getting the account's notifications.
            PushNotifications.shared.signedOut()
            updates.reset()
            gameCenter.reset()
            lastPlayed = [:]
            PlayHistory.clear()
            OfflineStore.clear()
            ImageStore.shared.clear()
            updateHomeScreen()
            if signingOut {
                // The cookies go once logout.php has had them
                // (signedOutOnSite).
                signOutOnSite()
            } else {
                // The site has ended the session already.
                forgetCookies()
            }
        }
    }

    /// Signs out the way the site's own button does: by loading
    /// /v2/auth/logout.php (see signOutOnSite).
    func signOut() {
        setSession(.signedOut, signingOut: true)
    }

    /// Signs out, having the site forget this iPhone's message key and
    /// deleting it first, so encrypted messages sent after can't be read here
    /// (signing in again makes a new one, which can't read what came before).
    func signOutForgettingMessageKey() {
        Task {
            await account.forgetMessageKey()
            signOut()
        }
    }

    /// Signs the site out as well: /v2/auth/logout.php, in a page nobody sees.
    /// That ends the session and clears what the site's scripts keep about
    /// the account in the web views' storage. Kept until the page has gone
    /// on to the login page (loginPageReached), and tried again when the
    /// connection comes back, or at the next launch: a sign-out made offline
    /// happens later rather than not at all.
    private func signOutOnSite() {
        UserDefaults.standard.set(true, forKey: Preferences.signOutPendingKey)
        signOutPage = makePage(SiteURLs.logout, pullToRefresh: false)
    }

    /// `forgettingCookies`: false only from a sign-in, which deletes them
    /// itself (finishSignIn).
    private func signedOutOnSite(forgettingCookies: Bool = true) {
        UserDefaults.standard.set(false, forKey: Preferences.signOutPendingKey)
        if forgettingCookies { forgetCookies() }
        // Not released here: this runs inside the page's own delegate
        // callback.
        let finished = signOutPage
        Task { @MainActor in
            if self.signOutPage === finished { self.signOutPage = nil }
        }
    }

    /// Deletes the last account's cookies from WebKit's store, at a sign-out
    /// rather than at the next sign-in: until then a page opened from the
    /// welcome screen, or a web view of the last session's still loading,
    /// went on as that account, and could set its cookies again after the
    /// sign-in had deleted them. The new session's first dashboard was then
    /// the last account's. Not while a sign-out is still to reach the site:
    /// logout.php needs them to end the session (signOutOnSite).
    private func forgetCookies() {
        guard session == .signedOut else { return }
        let previous = cookieCleanup
        cookieCleanup = Task {
            await previous?.value
            await account.forgetSession()
        }
    }

    /// The site deleted the account: its session is gone with it.
    func accountDeleted() {
        setSession(.signedOut)
    }

    /// The account's theme, from the site. Settings brings it in whenever it
    /// loads, but that may be days away, and the theme can be changed on the
    /// website too: until then the app was light while every site page in
    /// it was dark, or the other way round.
    ///
    /// Not when the account was read within `maxAge` seconds: every return
    /// to the app (from the system browser, a glance at a notification) asked
    /// for the whole account again. The answer is Settings' too, so the tab
    /// does not ask for its own a moment later.
    func refreshTheme(maxAge: TimeInterval = 0) async {
        guard session == .signedIn, isOnline, !settings.isFresh(maxAge) else { return }
        // Signed out meanwhile, and perhaps in again: not this account's.
        let generation = OfflineStore.generation
        guard let snapshot = try? await account.snapshot(),
              session == .signedIn, generation == OfflineStore.generation else { return }
        settings.adopt(snapshot)
        if theme != snapshot.settings.theme { theme = snapshot.settings.theme }
    }

    /// The player has been to the site's picture page: their picture may be
    /// a new one at the same address, so the copies kept are let go
    /// (ImageStore) and the screens that show it read again.
    func pictureMayHaveChanged() {
        guard session == .signedIn else { return }
        let own = [dashboard.data?.pictureURL, settings.snapshot?.pictureURL,
                   SiteURLs.resolve(settings.snapshot?.account.pfpSmall),
                   OfflineStore.load(PlayerProfile.self, .profile)?.value.player.pictureURL]
        ImageStore.shared.forget(own.compactMap { $0 })
        Task {
            guard session == .signedIn, isOnline else { return }
            await dashboard.reload(app: self)
            await refreshTheme()
        }
    }

    // MARK: - Navigation

    func navigate(to route: NativeRoute) {
        // A link followed in the web sheet (WebSheetView intercepts routes)
        // goes to a screen under the sheet, or a game player that cannot be
        // presented while the sheet is: the sheet goes, so the screen shows.
        webSheet = nil
        switch route {
        case .home:
            activeGame = nil
            selectedTab = .home
        case .games:
            activeGame = nil
            selectedTab = .games
        case .leaderboard:
            activeGame = nil
            selectedTab = .leaderboard
        case .settings:
            guard session == .signedIn else { return }
            activeGame = nil
            selectedTab = .home
            homePath = NavigationPath()
            homePath.append(SettingsRoute.main)
        case .game(let game):
            guard session == .signedIn else { return }
            activeGame = game
        case .profile(let id):
            show(.player(id: id, name: nil))
        case .findFriends:
            show(.findFriends)
        case .feedback(let reason):
            guard session == .signedIn else { return }
            // In a sheet, which WebSheetView draws natively: over the game
            // when one is up (Spin's Report a Problem), so closing it goes
            // back to the game, and over the tabs otherwise.
            let link = WebLink(url: SiteURLs.feedback(reason: reason), title: "Send Feedback")
            if activeGame != nil {
                gameSheet = link
            } else {
                webSheet = link
            }
        case .updates(let post):
            guard session == .signedIn else { return }
            activeGame = nil
            selectedTab = .home
            homePath.append(post.map { UpdatesRoute.post($0) } ?? .all)
        case .messages(let id):
            guard session == .signedIn else { return }
            activeGame = nil
            selectedTab = .messages
            // The inbox, with the conversation on it: Back goes to the inbox
            // whatever the tab was showing before.
            messagesPath = NavigationPath()
            if let id { messagesPath.append(MessagesRoute.conversation(id: id, name: nil)) }
        }
    }

    /// A profile or Find Friends, on the Home tab, over whatever it was
    /// showing.
    private func show(_ route: ProfileRoute) {
        guard session == .signedIn else { return }
        activeGame = nil
        selectedTab = .home
        homePath.append(route)
    }

    /// A friend was added, accepted or let go: the dashboard's friends card
    /// and counts should say so.
    /// The task is the dashboard's reload, for a caller that must wait for
    /// it (a notification's Accept, before the app is suspended again).
    @discardableResult
    func friendsChanged() -> Task<Void, Never> {
        // Every profile kept says where the player stands with its owner.
        ProfileCache.clear()
        return Task {
            guard session == .signedIn, isOnline else { return }
            await dashboard.reload(app: self)
        }
    }

    /// Leaves the full-screen game player, back to whichever tab opened it.
    func closeGame() {
        activeGame = nil
    }

    /// The Leaderboard tab, on one game's board.
    func showLeaderboard(for game: Game) {
        leaderboardGame = game
        navigate(to: .leaderboard)
    }

    private func played(_ game: Game) {
        guard session == .signedIn else { return }
        lastPlayed[game] = Date()
        PlayHistory.save(lastPlayed)
        updateHomeScreen()
    }

    /// A round just ended: its save reaches the site a moment after the
    /// player closes, and the dashboard should show it.
    private func gameClosed() {
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard session == .signedIn, isOnline else { return }
            await dashboard.reload(app: self)
        }
    }

    /// Opens a site page a game linked to (Spin's account button, Report a
    /// Problem) over the game, so closing it goes back to the game. Loaded in
    /// the player, it replaced the game, with no way back but closing it.
    func openOverGame(_ url: URL) {
        gameSheet = WebLink(url: url)
    }

    /// Opens a site page over the tabs, in a sheet of its own.
    func openWeb(_ url: URL, title: String? = nil) {
        webSheet = WebLink(url: url, title: title ?? "Empanadas.io")
    }

    /// A popup reached a page that belongs in the app proper: a screen the
    /// app draws, or else the page itself in a sheet. The login page is
    /// neither (loginPageReached).
    func handOff(_ url: URL) {
        guard session == .signedIn else { return }
        if SiteURLs.isPath(url, in: SiteURLs.loginPaths) {
            observe(.unsure)
        } else if let route = NativeRoute.of(url) {
            navigate(to: route)
        } else {
            openWeb(url)
        }
    }

    func presentPopup(_ page: WebPage) {
        popup = page
    }

    func openPopup(_ url: URL) {
        let page = WebPage(popupWith: WebEnvironment.makeConfiguration(), app: self)
        page.load(url)
        presentPopup(page)
    }

    func dismissPopup(_ page: WebPage) {
        if popup === page { popup = nil }
        backgroundPages.removeAll { $0 === page }
    }

    /// Keeps a page alive without showing it, long enough for it to finish.
    func runInBackground(_ page: WebPage) {
        backgroundPages.append(page)
        Task {
            try? await Task.sleep(for: .seconds(20))
            backgroundPages.removeAll { $0 === page }
        }
    }

    func openExternally(_ url: URL) {
        guard ["https", "mailto", "tel", "sms"].contains(url.scheme?.lowercased() ?? "") else { return }
        UIApplication.shared.open(url)
    }

    func share(_ url: URL) {
        ShareSheet.present([url])
    }

    // MARK: - Signing in

    /// "Yup!" or "Nope." on the welcome screen. The whole sign-in happens in
    /// the system browser, on the site's own pages (the username step or Pick
    /// a Username, passkeys, Google/GitHub/Discord, 2FA), where Safari's
    /// AutoFill and the player's saved passkeys work. None of that reaches a
    /// web view of the app's. See SignInRequest.
    func signIn(_ mode: SignInMode) {
        guard session == .signedOut, signInProgress == .idle else { return }
        guard isOnline else {
            signInError = "You're offline. Signing in needs a connection."
            return
        }
        let request = SignInRequest(mode: mode)
        pendingSignIn = request
        signInError = nil
        signInProgress = .inBrowser
        let opened = signInBrowser.open(request.url) { [weak self] link in
            self?.browserClosed(on: link)
        }
        if !opened {
            signInProgress = .idle
            signInError = "The sign-in window couldn't open. Try again."
        }
    }

    private func browserClosed(on link: URL?) {
        if let link {
            finishSignIn(link)
        } else if signInProgress == .inBrowser {
            // Closed. The request is kept: a sign-in can still finish in
            // Safari (a provider's own app handing back to it), which opens
            // the app with the link.
            signInProgress = .idle
        }
    }

    /// Back from the browser with empanadas-io://signin?code=. The code and
    /// the request's verifier sign the app's own session in.
    private func finishSignIn(_ link: URL) {
        guard session == .signedOut, signInProgress != .finishing else { return }
        guard let request = pendingSignIn, request.isFresh(), let code = SiteURLs.signInCode(link) else {
            // Not a sign-in this app started, or one it gave up on.
            if signInProgress == .inBrowser { signInProgress = .idle }
            return
        }
        pendingSignIn = nil
        signInProgress = .finishing
        signInError = nil
        // Still up when the link came the long way round, through Safari.
        signInBrowser.cancel()
        Task {
            await waitForSignOutOnSite()
            // Whether or not that landed, the last account's cookies go: the
            // new session must be the only one the site is sent. After any
            // deletion still under way from the sign-out, which would
            // otherwise run on into the new session's cookies.
            await cookieCleanup?.value
            cookieCleanup = nil
            await account.forgetSession()
            let username: String?
            do {
                username = try await account.redeemSignIn(code: code, verifier: request.verifier)
            } catch {
                signInProgress = .idle
                signInError = (error as? LocalizedError)?.errorDescription ?? "Something went wrong. Try again!"
                Haptics.play("error")
                return
            }
            Haptics.play("success")
            // Before Home asks for it: the first dashboard must be this
            // account's (DashboardModel.expect).
            dashboard.expect(username: username)
            setSession(.signedIn)
            // What the site's scripts keep about the account in the web
            // views' storage (SiteURLs.signedInHandoff). It goes on to the
            // dashboard, which confirms the session (SignInSignal).
            runInBackground(makePage(SiteURLs.signedInHandoff, pullToRefresh: false))
        }
    }

    /// A sign-out still on its way to the site would end the session this
    /// sign-in is about to start. It gets a moment to land; one that cannot
    /// (no connection) is dropped, since signing in replaces the session
    /// anyway.
    private func waitForSignOutOnSite() async {
        for _ in 0..<50 {
            guard let page = signOutPage, page.loadError == nil else { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let page = signOutPage {
            page.webView.stopLoading()
            signedOutOnSite(forgettingCookies: false)
        }
    }

    /// A page of the app's went for the login page, which never shows in the
    /// app: signing in happens in the system browser (signIn).
    func loginPageReached(from page: WebPage) {
        if page === signOutPage {
            // logout.php has signed the site out and is moving on.
            signedOutOnSite()
            return
        }
        switch session {
        case .signedIn:
            // The site sent a page there: the session may have ended. Ask,
            // rather than throw the player out on a guess.
            observe(.unsure)
        case .signedOut:
            // A link on a page opened from the welcome screen (the privacy
            // policy, the terms): the welcome screen is the way in.
            webSheet = nil
        }
    }

    // MARK: - Connecting a provider

    func startBrowserSignIn(_ url: URL, from page: WebPage) {
        browserSignIn.origin = page.isPopup ? page.opener : page
        browserSignIn.start(url) { [weak self] link in
            self?.finishBrowserSignIn(link)
        }
    }

    private func finishBrowserSignIn(_ link: URL) {
        guard browserSignIn.isExpecting, let url = SiteURLs.authRedeemURL(link) else { return }
        let origin = browserSignIn.origin
        browserSignIn.finish()
        popup = nil

        // Back to the page that started it (the account page), or a sheet
        // of its own if that is gone.
        if let origin, origin.webView.window != nil {
            origin.load(url)
        } else if session == .signedIn {
            openWeb(url)
        }
    }

    // MARK: - Deep links and quick actions

    func open(_ url: URL) {
        guard url.scheme?.lowercased() == AppConfig.urlScheme, url.absoluteString.count <= 2048 else { return }

        if SiteURLs.isAuthDeepLink(url) {
            finishBrowserSignIn(url)
        } else if SiteURLs.isSignInDeepLink(url) {
            finishSignIn(url)
        } else if let route = NativeRoute.of(deepLink: url) {
            navigate(to: route)
        }
    }

    func performQuickAction(_ type: String) {
        let prefix = QuickActions.playPrefix
        guard type.hasPrefix(prefix), let game = Game(rawValue: String(type.dropFirst(prefix.count))) else { return }
        navigate(to: .game(game))
    }

    // MARK: - The Home Screen

    /// The icon's quick actions and the widget, for the session and the play
    /// history as they are now.
    private func updateHomeScreen() {
        guard session == .signedIn else {
            QuickActions.show([], jumpBackIn: nil)
            HomeScreenWidget.clear()
            return
        }
        QuickActions.show(PlayHistory.ordered(lastPlayed), jumpBackIn: PlayHistory.latest(lastPlayed)?.game)
        HomeScreenWidget.update(dashboard: dashboard.data, lastPlayed: lastPlayed)
    }

    /// A fresh dashboard: the widget's numbers.
    func dashboardUpdated() {
        guard session == .signedIn else { return }
        HomeScreenWidget.update(dashboard: dashboard.data, lastPlayed: lastPlayed)
        if let unread = dashboard.data?.messagesUnread { unreadMessages = max(0, unread) }
        updateBadge()
    }

    // MARK: - Messages

    /// Direct messages waiting to be read, for the badge on Home's Messages
    /// button: the dashboard's count, then the Messages screens' own as they
    /// read and mark read.
    private(set) var unreadMessages = 0

    func setUnreadMessages(_ count: Int?) {
        guard let count, session == .signedIn else { return }
        unreadMessages = max(0, count)
        updateBadge()
    }

    /// What waits on the player, as the site's notifications count it for
    /// the app icon's badge (pushCounts() in its v2/_push.php), and the
    /// desktop app's Dock badge: messages unread and friend requests to
    /// answer.
    var badgeCount: Int {
        unreadMessages + (dashboard.data?.friends.pending ?? 0)
    }

    private func updateBadge() {
        guard session == .signedIn else { return }
        PushNotifications.shared.setBadge(badgeCount)
    }

    /// The player whose conversation is on screen: its notifications aren't
    /// shown while it is (PushNotifications).
    @ObservationIgnored var openConversation: String?

    /// Counts the notifications that came for the conversation on screen
    /// (and weren't shown): it asks for what's new at once rather than at
    /// its next poll.
    var openConversationNudges = 0

    /// A reply from a notification that didn't go, for its conversation's
    /// box: set by a tap on the app's notification saying so.
    @ObservationIgnored var unsentReply: (playerID: String, text: String)?

    /// The unsent reply to `playerID`, once.
    func takeUnsentReply(for playerID: String) -> String? {
        guard let reply = unsentReply, PlayerID.same(reply.playerID, playerID) else { return nil }
        unsentReply = nil
        return reply.text
    }

    // MARK: - Offline games

    /// Saves every game for offline play, if it is time to (OfflineGames):
    /// each game's page and everything it loads, into WebKit's cache, which
    /// a game opened without a connection starts from. So a game works
    /// offline without ever having been opened online. Asked as the app
    /// comes to the front, when it signs in and when the connection comes
    /// or changes. Not in Low Data Mode: the first save is several megabytes,
    /// most of them sound.
    func saveGamesForOffline() {
        guard session == .signedIn, knowsConnection, isOnline, !isLowDataMode else { return }
        offlineGames.saveIfDue()
    }

    /// Settings' Clear Cache emptied WebKit's cache, and the saved games with
    /// it: they are saved again, fresh.
    func cacheCleared() {
        offlineGames.forget()
        saveGamesForOffline()
    }

    // MARK: - Server status

    /// Keeps the server status fresh for as long as the caller runs (a
    /// .task: RootView's while the app is in front, Settings' more often
    /// while its row is showing): asked now, unless the last answer is under
    /// a minute old, then every `interval` seconds. Not offline, and in Low
    /// Data Mode only the once.
    func watchServerStatus(every interval: TimeInterval) async {
        var asked = false
        while !Task.isCancelled {
            if isOnline, !asked || !isLowDataMode {
                await serverStatus.refresh()
                asked = true
            }
            try? await Task.sleep(for: .seconds(interval))
        }
    }

    // MARK: - Connection

    /// The screens' first requests go out at launch, before the connection
    /// has been heard from, and may have failed while it was coming up: once
    /// it is confirmed, whichever did are asked again.
    private func retryLaunchFailures() {
        // Signed in or not: the welcome screen warns about an outage too.
        if serverStatus.level == .unknown { Task { await serverStatus.refresh() } }
        guard session == .signedIn else { return }
        if dashboard.error != nil { Task { await dashboard.load(app: self) } }
        if leaderboard.error != nil { Task { await leaderboard.load(app: self) } }
        if settings.loadError != nil { Task { await settings.load(app: self) } }
        if updates.error != nil, !updates.isLoading { Task { await updates.refresh(app: self) } }
    }

    /// How long the connection has to stay gone before the app says so. The
    /// path drops for a moment on a network handover, and as the app comes
    /// back to the front: not long enough to tell the player they're offline.
    static let offlineGrace: Duration = .seconds(3)

    private func monitorConnection() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let lowData = path.isConstrained
            Task { @MainActor in self?.pathChanged(online: online, lowData: lowData) }
        }
        pathMonitor.start(queue: .main)
    }

    private func pathChanged(online: Bool, lowData: Bool) {
        let firstAnswer = !knowsConnection
        knowsConnection = true
        isLowDataMode = lowData
        offlineCheck?.cancel()
        offlineCheck = nil
        if online {
            if !isOnline {
                setOnline(true, haptic: !firstAnswer)
            } else if firstAnswer {
                // isOnline was a guess until now, and a right one, so the
                // screens see no change to retry on.
                retryLaunchFailures()
            }
            // The first answer at launch included: the games are saved as
            // soon as there is a connection to save them with.
            saveGamesForOffline()
        } else if isOnline {
            offlineCheck = Task { [weak self] in
                try? await Task.sleep(for: Self.offlineGrace)
                guard let self, !Task.isCancelled, self.pathMonitor.currentPath.status != .satisfied else { return }
                self.offlineCheck = nil
                self.setOnline(false, haptic: !firstAnswer)
            }
        }
    }

    private func setOnline(_ online: Bool, haptic: Bool) {
        isOnline = online
        if haptic { Haptics.play(online ? "light" : "warning") }
        guard online else { return }
        // Back online: retry whatever failed while it was not. The native
        // screens refresh themselves when they are showing.
        if let page = signOutPage, page.loadError != nil { page.reload() }
        // What was asked offline failed, and the servers may have changed meanwhile.
        Task { await serverStatus.refresh(force: true) }
    }
}
