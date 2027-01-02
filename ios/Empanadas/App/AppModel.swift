import Network
import SwiftUI

enum AppTab: Hashable {
    case home
    case games
    case messages
    case leaderboard
}

enum MessagesAsk: Equatable {
    case compose
    case search
    case approve(String)
    /// Says where a friend's code is scanned from.
    case verify
}

enum SessionState: Equatable {
    case signedIn
    case signedOut
}

enum SignInProgress: Equatable {
    case idle
    case inBrowser
    case finishing
}

/// App-wide state: the session, which screen is showing, the native screens' data, and the web pages that outlive a single screen.
@MainActor
@Observable
final class AppModel {
    private(set) var session: SessionState
    var selectedTab: AppTab = .home
    /// Here so a profile link from anywhere (a site page, a deep link) can open on it.
    var homePath = NavigationPath()
    var gamesPath = NavigationPath()
    /// Here so a notification or a link can open a conversation on it.
    var messagesPath = NavigationPath()
    var leaderboardPath = NavigationPath()
    var activeGame: Game? {
        didSet {
            guard activeGame != oldValue else { return }
            gameSheet = nil
            gameRequest = nil
            // As it opens and as it closes or gives way: "Played 5 minutes ago" from the end of a long round, not its start.
            for game in [oldValue, activeGame].compactMap({ $0 }) { played(game) }
            // One can go on for ten seconds.
            Haptics.rumble(ms: 0)
            if oldValue != nil && activeGame == nil { gameClosed() }
        }
    }
    /// What the open game was asked to open to (Tower Versus). GamePlayerView loads it, into a player already open too; new each time, so the same link twice loads twice.
    private(set) var gameRequest: GameRequest?
    /// The Games tab's "Played 2 hours ago" and last-played pill.
    private(set) var lastPlayed: [Game: Date]
    /// Here so another tab can open it on a game's board (showLeaderboard).
    var leaderboardGame: Game = .spin
    /// Tower's board under it: today's Daily Tower rather than the tallest towers.
    var leaderboardDaily = false
    /// Its boards rank only the player's friends.
    var leaderboardFriends = false
    var popup: WebPage?
    var webSheet: WebLink?
    /// Presented over the game player, which sits over everything else, so it needs a sheet of its own.
    var gameSheet: WebLink?
    private(set) var isOnline = true
    /// Bumped when the network changes under a connection that stays up (a VPN coming up, Wi-Fi to cellular): pages that failed to load try again.
    private(set) var connectionChanges = 0

    /// Here rather than in the views so they outlive a tab switch, go with the session, and are made once: a model made as a view's @State is rebuilt (and rereads its saved copy) whenever the view is.
    let dashboard: DashboardModel
    let leaderboard: LeaderboardModel
    let friendsLeaderboard: LeaderboardModel
    var shownLeaderboard: LeaderboardModel { leaderboardFriends ? friendsLeaderboard : leaderboard }
    let messagesLock = MessagesLock()
    let settings: SettingsModel
    let updates: UpdatesModel
    /// Typed on Send Feedback and not sent, for when it opens again. Not kept past a sign-out or the app's end.
    @ObservationIgnored var feedbackDraft: FeedbackDraft?
    let gameCenter: GameCenter
    /// saveGamesForOffline
    let offlineGames: OfflineGames
    /// Settings' Server Status row, and the warning RootView puts up when something is wrong (watchServerStatus).
    let serverStatus: ServerStatus
    /// Which of the dashboard's alert banners were dismissed here (AlertBanners).
    let alerts: AlertCenter
    /// What Jeff sent, put up by RootView.
    let gifts = JeffGifts()
    var showingStatusPage = false
    /// Bumped to close the sheets the screens put up themselves (closesOnNavigation).
    private(set) var sheetsClosed = 0
    /// Work a sheet must finish (sending message history): it stays up, and a lock on Messages waits until it is done.
    @ObservationIgnored var sheetIsBusy = false {
        didSet {
            guard !sheetIsBusy, lockWaits else { return }
            lockWaits = false
            messagesLock.lock()
        }
    }
    @ObservationIgnored private var lockWaits = false
    @ObservationIgnored private var gameAfterSheets: Task<Void, Never>?
    /// A link or notification opened while signed out, for after the sign-in.
    @ObservationIgnored private var heldRoute: (route: NativeRoute, at: Date)?

    /// 0 follows the device, 1 light, 2 dark.
    var theme: Int {
        didSet { UserDefaults.standard.set(theme, forKey: Preferences.themeKey) }
    }

    /// The welcome screen is the whole screen and navy, like the site's sign-in pages and launch screen; the status bar over it is white whatever the theme.
    var interfaceStyle: UIUserInterfaceStyle {
        if session == .signedOut { return .dark }
        switch theme {
        case 1: return .light
        case 2: return .dark
        default: return .unspecified
        }
    }

    private(set) var signInProgress: SignInProgress = .idle
    var signInError: String?

    @ObservationIgnored let account: AccountAPI
    @ObservationIgnored private let signInBrowser = BrowserSession()
    @ObservationIgnored private var pendingSignIn: SignInRequest?
    @ObservationIgnored private let browserSignIn = BrowserSignIn()
    @ObservationIgnored private var signOutPage: WebPage?
    /// A sign-in waits for it, so it can't delete the new session's.
    @ObservationIgnored private var cookieCleanup: Task<Void, Never>?
    @ObservationIgnored private var backgroundPages: [WebPage] = []
    @ObservationIgnored private var checkingSession = false
    /// A page that sent the player to the login page while the app is signed in: its own copy of the session is stale, so it is reloaded once the check says signed in.
    @ObservationIgnored private weak var staleSessionPage: WebPage?
    @ObservationIgnored private var lastStaleReload: Date?
    private(set) var forgettingMessageKey = false
    /// The ones Siri was last told of.
    @ObservationIgnored private var shortcutGames: [Game]?
    @ObservationIgnored private var sessionCheckDeferred = false
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    /// Until then isOnline is a guess.
    @ObservationIgnored private var knowsConnection = false
    @ObservationIgnored private var offlineCheck: Task<Void, Never>?
    /// The screens stop refreshing by themselves (pulling down still asks).
    @ObservationIgnored private(set) var isLowDataMode = false
    /// PowerMode: slower refreshes, games at 30 FPS with fewer effects. The system's or the app's own setting.
    private(set) var isLowPowerMode = PowerMode.isLow
    /// The system's: Home's notice, and the app's setting held on.
    private(set) var isSystemLowPowerMode = PowerMode.isSystemLow
    /// The app's setting (PowerMode.isChosen).
    var lowPowerChosen = PowerMode.isChosen {
        didSet {
            PowerMode.isChosen = lowPowerChosen
        }
    }
    /// Home's notice, until Low Power Mode next turns on.
    var lowPowerNoticeDismissed = false
    @ObservationIgnored private var powerObserver: Task<Void, Never>?

    /// The screenshot and UI tests give it one that answers for the site.
    init(account: AccountAPI? = nil) {
        self.account = account ?? AccountAPI()
        let defaults = UserDefaults.standard
        AboutMessages.markExistingInstall()
        let signedIn = defaults.bool(forKey: Preferences.signedInKey)
        session = signedIn ? .signedIn : .signedOut
        lastPlayed = signedIn ? PlayHistory.load(from: defaults) : [:]
        theme = defaults.integer(forKey: Preferences.themeKey)
        dashboard = DashboardModel()
        leaderboard = LeaderboardModel()
        friendsLeaderboard = LeaderboardModel(friends: true)
        settings = SettingsModel()
        updates = UpdatesModel()
        gameCenter = GameCenter()
        offlineGames = OfflineGames()
        serverStatus = ServerStatus()
        alerts = AlertCenter()
        self.account.reached = { [weak self] in self?.siteAnswered() }

        // A sign-out the site never heard about (no connection, and the app closed before there was one).
        if session == .signedOut && defaults.bool(forKey: Preferences.signOutPendingKey) {
            signOutOnSite()
        }
        monitorConnection()
        monitorPowerMode()
        // Before the first request needs it, and outside any Swift task.
        WebEnvironment.readUserAgent()
        if session == .signedIn, !DemoLaunch.isActive { gameCenter.start() }
        updateHomeScreen()
        PushNotifications.shared.app = self
        IntentWork.claim = { [weak self] in await self?.claimDailyFromOutside() ?? String(localized: "Open Empanadas.io to claim your reward.") }
        IntentWork.playLast = {
            ShortcutRoutes.open(GamesSnapshot.load()?.featured.flatMap { Game(rawValue: $0.id) }.map { .game($0) } ?? .games)
        }
        // Once a launch, so the site keeps this device's message key fresh (and friends can seal for it) whether or not Messages is opened.
        if session == .signedIn { Task { try? await self.account.ownMessageKey() } }
    }

    func makePage(_ url: URL, interceptsRoutes: Bool = false, ownRoute: NativeRoute? = nil,
                  pullToRefresh: Bool = true, loadsFromCacheOffline: Bool = false,
                  closesOnNativeLinks: Bool = false) -> WebPage {
        WebPage(url: url, options: .init(interceptsRoutes: interceptsRoutes, ownRoute: ownRoute,
                                         pullToRefresh: pullToRefresh,
                                         loadsFromCacheOffline: loadsFromCacheOffline,
                                         staysOnLegalPages: SiteURLs.isLegalURL(url),
                                         closesOnNativeLinks: closesOnNativeLinks), app: self)
    }

    // MARK: - Session

    func observe(_ signal: SignInSignal) {
        switch signal {
        case .signedIn:
            break
        case .signedOut:
            // May be torn down with the tabs before it gets there, so the app signs the site out itself too (twice is harmless).
            setSession(.signedOut, signingOut: true)
        case .unsure:
            // Ask the site rather than throw the player out on a guess.
            guard session == .signedIn, !checkingSession else { return }
            // In the background the web views' process may not answer and native requests may send a guessed user agent: asked again once the app is in front (becameActive).
            guard UIApplication.shared.applicationState == .active else {
                sessionCheckDeferred = true
                return
            }
            checkingSession = true
            Task {
                defer { checkingSession = false }
                guard await account.isSignedIn() == false else {
                    reloadStaleSessionPage()
                    return
                }
                // The native "no" may only be a user agent the session wasn't signed in with: the pages' word decides.
                let page = await SessionCheck.run()
                if page.signedIn == true, let agent = page.userAgent {
                    WebEnvironment.adopt(agent)
                    reloadStaleSessionPage()
                }
                if page.signedIn == false, session == .signedIn { setSession(.signedOut) }
            }
        }
    }

    private func reloadStaleSessionPage() {
        guard session == .signedIn, let page = staleSessionPage else { return }
        staleSessionPage = nil
        // Once a minute at most: a page whose cookie really is gone would land on the login page again.
        if lastStaleReload?.isFresh(for: 60) == true { return }
        lastStaleReload = Date()
        page.reload()
    }

    func wentToBackground() {
        if sheetIsBusy { lockWaits = true } else { messagesLock.lock() }
    }

    /// Runs a session check put off in the background.
    func becameActive() {
        Task { await DeletedMessages.flush() }
        Task { await UnsentMessages.sendWaiting(app: self) }
        guard sessionCheckDeferred else { return }
        sessionCheckDeferred = false
        observe(.unsure)
    }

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
            Task { try? await self.account.ownMessageKey() }
            openHeldRoute()
        case .signedOut:
            heldRoute = nil
            signOutError = nil
            gameAfterSheets?.cancel()
            showingStatusPage = false
            sessionCheckDeferred = false
            activeGame = nil
            popup = nil
            webSheet = nil
            gameSheet = nil
            backgroundPages = []
            offlineGames.stop()
            selectedTab = .home
            homePath = NavigationPath()
            gamesPath = NavigationPath()
            messagesPath = NavigationPath()
            leaderboardPath = NavigationPath()
            leaderboardGame = .spin
            leaderboardDaily = false
            leaderboardFriends = false
            messagesAsk = nil
            messagesNote = nil
            removedConversation = nil
            feedbackDraft = nil
            messagesLock.reset()
            account.forgetToken()
            account.forgetMessages()
            NetworkLog.shared.isEnabled = false
            UnsentMessages.clear()
            MessageDrafts.clear()
            DeletedMessages.clear()
            PinnedConversations.clear()
            BackupAsk.clear()
            Spotlight.clear(.friend)
            Spotlight.clear(.chat)
            MessageSettings.known = MessageSettings()
            // The next account must not open on this one's saved data.
            dashboard.reset()
            gifts.reset()
            leaderboard.reset()
            friendsLeaderboard.reset()
            settings.reset()
            ProfileCache.clear()
            unreadMessages = 0
            seenAt = nil
            openConversation = nil
            unsentReply = nil
            PushNotifications.shared.signedOut()
            updates.reset()
            gameCenter.reset()
            lastPlayed = [:]
            PlayHistory.clear()
            OfflineStore.clear()
            ImageStore.shared.clear()
            updateHomeScreen()
            if signingOut {
                signOutOnSite()
            } else {
                forgetCookies()
            }
        }
    }

    func signOut() {
        setSession(.signedOut, signingOut: true)
    }

    /// The site forgets this iPhone's message key and it is deleted first, so encrypted messages sent after can't be read here (a new key can't read what came before).
    func signOutForgettingMessageKey() {
        // A second tap while the first is still asking the site would send the request twice.
        guard !forgettingMessageKey else { return }
        forgettingMessageKey = true
        signOutError = nil
        Task {
            defer { forgettingMessageKey = false }
            do {
                try await account.forgetMessageKey()
            } catch {
                // Still signed in rather than signed out with the key left readable here.
                Haptics.play("error")
                signOutError = error.localizedDescription
                return
            }
            signOut()
        }
    }

    /// Why Sign Out and Forget didn't go ahead (Settings shows it).
    var signOutError: String?

    private func signOutOnSite() {
        UserDefaults.standard.set(true, forKey: Preferences.signOutPendingKey)
        signOutPage = makePage(SiteURLs.logout, pullToRefresh: false)
    }

    /// `forgettingCookies`: false only from a sign-in, which deletes them itself (finishSignIn).
    private func signedOutOnSite(forgettingCookies: Bool = true) {
        UserDefaults.standard.set(false, forKey: Preferences.signOutPendingKey)
        if forgettingCookies { forgetCookies() }
        let finished = signOutPage
        Task { @MainActor in
            if self.signOutPage === finished { self.signOutPage = nil }
        }
    }

    private func forgetCookies() {
        guard session == .signedOut else { return }
        let previous = cookieCleanup
        cookieCleanup = Task {
            await previous?.value
            await account.forgetSession()
        }
    }

    func accountDeleted() {
        setSession(.signedOut)
    }

    /// Settings brings it in when it loads, but that may be days away and the theme can change on the website too (the app was light while every site page was dark). Skipped when the account was read within `maxAge` seconds: every return to the app asked for the whole account again, and the answer is Settings' too.
    func refreshTheme(maxAge: TimeInterval = 0) async {
        guard session == .signedIn, isOnline, !settings.isFresh(maxAge) else { return }
        let generation = OfflineStore.generation
        let changes = settings.changes
        guard let snapshot = try? await account.snapshot(),
              session == .signedIn, generation == OfflineStore.generation else { return }
        guard settings.adopt(snapshot, since: changes) else { return }
        if theme != snapshot.settings.theme { theme = snapshot.settings.theme }
    }

    /// Their picture may be a new one at the same address, so the copies kept are let go (ImageStore) and screens that show it reread.
    func pictureMayHaveChanged() {
        guard session == .signedIn else { return }
        let own = [dashboard.data?.pictureURL, settings.snapshot?.pictureURL,
                   SiteURLs.resolve(settings.snapshot?.account.pfpSmall)]
        ImageStore.shared.forget(own.compactMap { $0 })
        // Decoded off the main actor: only the picture's address is wanted from the whole saved profile.
        let savedProfile = OfflineStore.load(.profile)?.data
        Task {
            if let savedProfile {
                let url = await Task.detached { try? JSONDecoder().decode(PlayerProfile.self, from: savedProfile).player.pictureURL }.value
                if let url { ImageStore.shared.forget([url]) }
            }
            guard session == .signedIn, isOnline else { return }
            await dashboard.reload(app: self)
            await refreshTheme()
        }
    }

    /// Back from the site's account or verify pages: Home still said "Verify Email", or the old username, until its next refresh.
    func accountMayHaveChanged() {
        settings.invalidate()
        guard session == .signedIn, isOnline else { return }
        Task { await dashboard.reload(app: self) }
    }

    // MARK: - Navigation

    func navigate(to route: NativeRoute) {
        // It goes to a screen under any sheet, or a game player that can't be presented while one is up: the sheets go.
        closeSheets()
        switch route {
        case .home:
            activeGame = nil
            selectedTab = .home
            homePath = NavigationPath()
        case .games:
            activeGame = nil
            selectedTab = .games
            gamesPath = NavigationPath()
        case .leaderboard:
            activeGame = nil
            selectedTab = .leaderboard
            leaderboardPath = NavigationPath()
        case .board(let board, let friends):
            if openGames.contains(board.game) {
                leaderboardGame = board.game
                leaderboardDaily = board == .towerDaily
            }
            leaderboardFriends = friends
            navigate(to: .leaderboard)
        case .settings:
            guard session == .signedIn else { return }
            activeGame = nil
            selectedTab = .home
            homePath = NavigationPath()
            homePath.append(SettingsRoute.main)
        case .game(let game, let query):
            guard session == .signedIn else { return }
            openGame(game, query: query)
        case .profile(let id):
            show(.player(id: id, name: nil))
        case .findFriends:
            show(.findFriends)
        case .feedback(let reason):
            guard session == .signedIn else { return }
            // Over the game when one is up (Spin's Report a Problem), so closing goes back to it; over the tabs otherwise.
            let link = WebLink(url: SiteURLs.feedback(reason: reason), title: String(localized: "Send Feedback"))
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
            // Back goes to the inbox whatever the tab showed before.
            messagesPath = NavigationPath()
            if let id { messagesPath.append(MessagesRoute.conversation(id: id, name: nil)) }
        case .pairing(let code):
            activeGame = nil
            askMessages(.approve(code))
        case .verifying:
            activeGame = nil
            askMessages(.verify)
        }
    }

    private func closeSheets() {
        gameAfterSheets?.cancel()
        webSheet = nil
        popup = nil
        gameSheet = nil
        showingStatusPage = false
        if !sheetIsBusy { sheetsClosed += 1 }
    }

    private func openGame(_ game: Game, query: GameQuery?) {
        guard activeGame == nil, Dialogs.isPresenting else {
            showGame(game, query: query)
            return
        }
        gameAfterSheets = Task {
            await Dialogs.closed()
            guard !Task.isCancelled, !Dialogs.isPresenting, session == .signedIn else { return }
            showGame(game, query: query)
        }
    }

    private func showGame(_ game: Game, query: GameQuery?) {
        activeGame = game
        gameRequest = query.map { GameRequest(game: game, query: $0) }
    }

    static let heldRouteLife: TimeInterval = 10 * 60

    private func openHeldRoute() {
        guard let held = heldRoute else { return }
        heldRoute = nil
        if held.at.isFresh(for: Self.heldRouteLife) { navigateFromOutside(to: held.route) }
    }

    /// From outside the app (a link, a notification's tap): Home starts over from its first screen, as Settings and Messages already do, so the same link opened twice doesn't stack two copies and Back doesn't wade through whatever was left open.
    func navigateFromOutside(to route: NativeRoute) {
        guard session == .signedIn else {
            heldRoute = (route, Date())
            return
        }
        switch route {
        case .profile, .findFriends, .updates:
            homePath = NavigationPath()
        default:
            break
        }
        navigate(to: route)
    }

    /// Pushes onto the stack of the tab showing, so Back returns to it.
    func pushOnCurrentTab<V: Hashable>(_ route: V) {
        switch selectedTab {
        case .games: gamesPath.append(route)
        case .leaderboard: leaderboardPath.append(route)
        case .messages: messagesPath.append(route)
        case .home: homePath.append(route)
        }
    }

    private func show(_ route: ProfileRoute) {
        guard session == .signedIn else { return }
        activeGame = nil
        selectedTab = .home
        homePath.append(route)
    }

    /// The dashboard's friends card and counts should say so. The task is the dashboard's reload, for a caller that must wait for it (a notification's Accept, before the app is suspended).
    @discardableResult
    func friendsChanged() -> Task<Void, Never> {
        ProfileCache.clear()
        return Task {
            guard session == .signedIn, isOnline else { return }
            await dashboard.reload(app: self)
            if friendsLeaderboard.board != nil { await friendsLeaderboard.reload(app: self) }
        }
    }

    func closeGame() {
        activeGame = nil
    }

    func showLeaderboard(for game: Game) {
        leaderboardGame = game
        leaderboardDaily = false
        navigate(to: .leaderboard)
    }

    private func played(_ game: Game) {
        guard session == .signedIn else { return }
        lastPlayed[game] = Date()
        PlayHistory.save(lastPlayed)
        updateHomeScreen()
    }

    /// Its save reaches the site a moment after the player closes.
    private func gameClosed() {
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard session == .signedIn, isOnline else { return }
            await dashboard.reload(app: self)
        }
    }

    /// Loaded in the player it replaced the game with no way back but closing it.
    func openOverGame(_ url: URL) {
        gameSheet = WebLink(url: url)
    }

    func openWeb(_ url: URL, title: String? = nil) {
        webSheet = WebLink(url: url, title: title ?? "Empanadas.io")
    }

    /// A screen the app draws, else the page in a sheet. The login page is neither (loginPageReached).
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
        // Asked from WebPage's async navigation delegate, too.
        WebEnvironment.outsideTask {
            let page = WebPage(popupWith: WebEnvironment.makeConfiguration(), app: self)
            page.load(url)
            self.presentPopup(page)
        }
    }

    func dismissPopup(_ page: WebPage) {
        if popup === page { popup = nil }
        backgroundPages.removeAll { $0 === page }
    }

    func runInBackground(_ page: WebPage) {
        backgroundPages.append(page)
        Task {
            try? await Task.sleep(for: .seconds(20))
            backgroundPages.removeAll { $0 === page }
        }
    }

    func openExternally(_ url: URL) {
        guard ["https", "http", "mailto", "tel", "sms"].contains(url.scheme?.lowercased() ?? "") else { return }
        UIApplication.shared.open(url)
    }

    func share(_ url: URL) {
        ShareSheet.present([url])
    }

    // MARK: - Signing in

    func signIn(_ mode: SignInMode) {
        guard session == .signedOut, signInProgress == .idle else { return }
        guard isOnline else {
            signInError = Self.offlineSignInError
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
            signInError = String(localized: "The sign-in window couldn't open. Try again.")
        }
    }

    private func browserClosed(on link: URL?) {
        if let link {
            finishSignIn(link)
        } else if signInProgress == .inBrowser {
            // The request is kept: a sign-in can still finish in Safari (a provider's own app handing back), which opens the app with the link.
            signInProgress = .idle
        }
    }

    /// Cleared once the connection is back (setOnline), so the welcome screen doesn't go on saying so.
    static let offlineSignInError = String(localized: "You're offline. Signing in needs a connection.")

    private func finishSignIn(_ link: URL) {
        guard session == .signedOut, signInProgress != .finishing else { return }
        // No sign-in under way: a link this app didn't ask for (anything on the device can open one).
        guard let request = pendingSignIn else {
            if signInProgress == .inBrowser { signInProgress = .idle }
            return
        }
        // One the player started but that can't finish: said so, rather than leaving them on the welcome screen wondering.
        guard request.isFresh(), let code = SiteURLs.signInCode(link) else {
            pendingSignIn = nil
            signInBrowser.cancel()
            signInProgress = .idle
            signInError = request.isFresh()
                ? String(localized: "That sign-in didn't finish. Try again.")
                : String(localized: "That sign-in took too long. Try again.")
            Haptics.play("error")
            return
        }
        pendingSignIn = nil
        signInProgress = .finishing
        signInError = nil
        // Still up when the link came the long way round, through Safari.
        signInBrowser.cancel()
        Task {
            await waitForSignOutOnSite()
            // Whether or not that landed, the last account's cookies go: the new session must be the only one sent. After any deletion still under way from the sign-out, which would otherwise run into the new session's cookies.
            await cookieCleanup?.value
            cookieCleanup = nil
            await account.forgetSession()
            let username: String?
            do {
                username = try await account.redeemSignIn(code: code, verifier: request.verifier)
            } catch {
                signInProgress = .idle
                signInError = (error as? LocalizedError)?.errorDescription ?? String(localized: "Something went wrong. Try again!")
                Haptics.play("error")
                return
            }
            Haptics.play("success")
            // The first dashboard must be this account's (DashboardModel.expect).
            dashboard.expect(username: username)
            setSession(.signedIn)
            WebEnvironment.outsideTask {
                self.runInBackground(self.makePage(SiteURLs.signedInHandoff, pullToRefresh: false))
            }
        }
    }

    /// A sign-out still on its way would end the session this sign-in is about to start. It gets a moment to land; one that can't (no connection) is dropped, since signing in replaces the session anyway.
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

    func loginPageReached(from page: WebPage) {
        if page === signOutPage {
            signedOutOnSite()
            return
        }
        switch session {
        case .signedIn:
            // The session may have ended. Ask rather than throw the player out on a guess.
            staleSessionPage = page
            observe(.unsure)
        case .signedOut:
            // The welcome screen is the way in.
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

        // Back to the page that started it (the account page), or a sheet of its own if that is gone.
        if let origin, origin.webView.window != nil {
            origin.load(url)
        } else if session == .signedIn {
            openWeb(url)
        }
    }

    // MARK: - Deep links and quick actions

    func open(_ url: URL) {
        guard url.absoluteString.count <= 2048 else { return }
        if SiteURLs.isAppURL(url) {
            openSiteLink(url)
            return
        }
        guard url.scheme?.lowercased() == AppConfig.urlScheme else { return }

        if SiteURLs.isAuthDeepLink(url) {
            finishBrowserSignIn(url)
        } else if SiteURLs.isSignInDeepLink(url) {
            finishSignIn(url)
        } else if let route = NativeRoute.of(deepLink: url) {
            navigateFromOutside(to: route)
        }
    }

    /// A universal link (the site's apple-app-site-association).
    private func openSiteLink(_ url: URL) {
        if let route = NativeRoute.of(universalLink: url) {
            navigateFromOutside(to: route)
        } else if session == .signedIn, !SiteURLs.isPath(url, in: SiteURLs.loginPaths) {
            closeSheets()
            openWeb(url)
        }
    }

    func performQuickAction(_ type: String) {
        let prefix = QuickActions.playPrefix
        guard type.hasPrefix(prefix), let game = Game(rawValue: String(type.dropFirst(prefix.count))) else { return }
        navigateFromOutside(to: .game(game))
    }

    var openGames: [Game] { dashboard.data?.games ?? Game.open(goop: false) }

    private func updateHomeScreen() {
        guard session == .signedIn else {
            QuickActions.show([], jumpBackIn: nil)
            HomeScreenWidget.clear()
            return
        }
        let games = openGames
        QuickActions.show(PlayHistory.ordered(lastPlayed, games: games),
                          jumpBackIn: PlayHistory.latest(lastPlayed.filter { games.contains($0.key) })?.game)
        HomeScreenWidget.update(dashboard: dashboard.data, asOf: dashboard.updatedAt, lastPlayed: lastPlayed)
        if shortcutGames != games {
            shortcutGames = games
            EmpanadasShortcuts.updateAppShortcutParameters()
        }
    }

    /// The widget's button and Siri, without the app on screen. What it returns is said aloud.
    func claimDailyFromOutside() async -> String {
        guard session == .signedIn else { return String(localized: "Sign in to Empanadas.io first.") }
        do {
            let claim = try await dashboard.claimDaily(app: self)
            updateHomeScreen()
            return claim.spoken
        } catch is CancellationError {
            return String(localized: "Your reward is already being claimed.")
        } catch {
            if (error as? AccountError) == .signedOut { observe(.unsure) }
            return error.localizedDescription
        }
    }

    func dashboardUpdated() {
        guard session == .signedIn else { return }
        updateHomeScreen()
        if let player = dashboard.data?.account.uuid, !DemoLaunch.isActive {
            Task { await HomeScreenWidget.keepKey(for: player, account: account) }
        }
        if let friends = dashboard.data?.friends {
            Spotlight.show(.friend, friends.list.map { .init(playerID: $0.uuid, name: $0.username) }, complete: friends.total <= friends.list.count)
        }
        if !openGames.contains(leaderboardGame) { leaderboardGame = .spin }
        if let unread = dashboard.data?.messagesUnread { unreadMessages = max(0, unread) }
        gifts.offer(dashboard.data?.gifts ?? [])
        updateBadge()
    }

    // MARK: - Messages

    /// For the badge on Home's Messages button: the dashboard's count, then the Messages screens' own as they read and mark read.
    private(set) var unreadMessages = 0

    func setUnreadMessages(_ count: Int?) {
        guard let count, session == .signedIn else { return }
        unreadMessages = max(0, count)
        updateBadge()
    }

    var badgeCount: Int {
        unreadMessages + (dashboard.data?.friends.pending ?? 0)
    }

    private func updateBadge() {
        guard session == .signedIn else { return }
        PushNotifications.shared.setBadge(badgeCount)
    }

    /// Its notifications aren't shown while it is (PushNotifications).
    var openConversation: String?

    /// The open conversation, unless a game covers it (a full-screen cover leaves it "appeared").
    var visibleConversation: String? {
        activeGame == nil ? openConversation : nil
    }

    /// Notifications that came for the open conversation (and weren't shown) make it ask for what's new at once rather than at its next poll.
    var openConversationNudges = 0

    /// The inbox stays up beside the conversation (MessagesTab).
    @ObservationIgnored var messagesSideBySide = false
    /// Which screen of it set openConversation: one replaced by another of the same conversation goes after that one is up.
    @ObservationIgnored var openConversationScreen: UUID?

    /// Bumped as the open conversation gets or sends something, for an inbox beside it.
    var conversationChanges = 0

    /// Deleted from inside the conversation: the inbox under or beside it drops the row.
    var removedConversation: String?

    /// Nothing of it is kept or sent from here any more.
    func leftGroup(_ id: String) {
        UnsentMessages.forget(id)
        MessageDrafts.save("", for: id)
        MessageCache.forget(id)
        PushNotifications.shared.conversationOpened(with: id)
        removedConversation = id
    }

    /// Bumped once every message is erased: an open conversation closes and the inbox empties.
    var messagesErased = 0

    /// Bumped as more of the history arrives here: an open conversation unlocks what it can now.
    var messagesArrived = 0
    /// Went wrong once its own screen had closed (RootView).
    var messagesNote: String?

    /// Asked for from the keyboard; the inbox takes it once it is showing.
    var messagesAsk: MessagesAsk?

    func askMessages(_ ask: MessagesAsk) {
        guard session == .signedIn else { return }
        if messagesSideBySide {
            closeSheets()
            selectedTab = .messages
        } else {
            navigate(to: .messages(nil))
        }
        messagesAsk = ask
    }

    /// A notification that another device of the player's asks for their messages: the inbox asks for its code.
    var pairAsked = 0

    /// Set by a tap on the app's "didn't send" notification.
    @ObservationIgnored var unsentReply: (playerID: String, text: String, nonce: String?)?

    func takeUnsentReply(for playerID: String) -> (text: String, nonce: String?)? {
        guard let reply = unsentReply, PlayerID.same(reply.playerID, playerID) else { return nil }
        unsentReply = nil
        return (reply.text, reply.nonce)
    }

    // MARK: - Offline games

    /// Saves each game's page and everything it loads into WebKit's cache, so a game opened offline starts from it without ever having been opened online. Asked on coming to the front, sign-in, and connection changes. Not in Low Data Mode: the first save is several megabytes, mostly sound.
    func saveGamesForOffline() {
        guard session == .signedIn, canSaveGamesForOffline else { return }
        offlineGames.saveIfDue()
    }

    var canSaveGamesForOffline: Bool {
        knowsConnection && isOnline && !isLowDataMode
    }

    /// Clear Cache emptied the saved games too: they are saved again.
    func cacheCleared() {
        offlineGames.forget()
        saveGamesForOffline()
    }

    @ObservationIgnored private var seenAt: Date?
    /// The site counts a player as online for ten minutes.
    private static let seenFor: TimeInterval = 550

    /// While the app is in front: without it only a game being saved counts, and friends using the app look offline.
    func staySeen() async {
        while !Task.isCancelled {
            if let seenAt, seenAt.isFresh(for: Self.seenFor) {
                try? await Task.sleep(for: .seconds(Self.seenFor + seenAt.timeIntervalSinceNow))
            } else if let seen = await account.markSeen() {
                guard session == .signedIn else { return }
                seenAt = seen
                // Already too long ago: asked again in a while, not at once and over and over.
                if !seen.isFresh(for: Self.seenFor) { try? await Task.sleep(for: .seconds(60)) }
            } else {
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func watchServerStatus(every interval: TimeInterval) async {
        var asked = false
        while !Task.isCancelled {
            if isOnline, !asked || !isLowDataMode {
                await serverStatus.refresh()
                asked = true
            }
            try? await Task.sleep(for: .seconds(PowerMode.paced(interval)))
        }
    }

    private func retryLaunchFailures() {
        // The welcome screen warns about an outage too.
        if serverStatus.level == .unknown { Task { await serverStatus.refresh() } }
        guard session == .signedIn else { return }
        if dashboard.error != nil { Task { await dashboard.load(app: self) } }
        if leaderboard.error != nil { Task { await leaderboard.load(app: self) } }
        if friendsLeaderboard.error != nil { Task { await friendsLeaderboard.load(app: self) } }
        if settings.loadError != nil { Task { await settings.load(app: self) } }
        if updates.error != nil, !updates.isLoading { Task { await updates.refresh(app: self) } }
    }

    /// The path drops for a moment on a network handover and as the app comes to the front: not long enough to say the player is offline.
    static let offlineGrace: Duration = .seconds(3)

    private func monitorPowerMode() {
        powerObserver = Task { [weak self] in
            for await _ in PowerMode.changes {
                self?.powerModeChanged()
            }
        }
    }

    private func powerModeChanged() {
        let system = PowerMode.isSystemLow
        if system && !isSystemLowPowerMode { lowPowerNoticeDismissed = false }
        if system != isSystemLowPowerMode { isSystemLowPowerMode = system }
        let low = PowerMode.isLow
        if low != isLowPowerMode { isLowPowerMode = low }
    }

    private func monitorConnection() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            // .requiresConnection is a VPN on demand or a sleeping cellular link: the first request brings it up, so it is not offline.
            let online = path.status != .unsatisfied
            let lowData = path.isConstrained
            // Already on the main queue; a Task each could run out of order and leave the older answer standing.
            MainActor.assumeIsolated { self?.pathChanged(online: online, lowData: lowData) }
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
            } else {
                // The first answer: isOnline was a guess until now, and a right one, so the screens see no change to retry on. Later ones: the network changed under the app, and what failed on the old one is asked again.
                retryLaunchFailures()
                if !firstAnswer { connectionChanges += 1 }
            }
            saveGamesForOffline()
        } else {
            let haptic = !firstAnswer
            offlineCheck = Task { [weak self] in
                guard let self else { return }
                await self.confirmOffline(haptic: haptic)
            }
        }
    }

    static let offlineProbeLongest: TimeInterval = 30

    private func confirmOffline(haptic: Bool) async {
        if isOnline { try? await Task.sleep(for: Self.offlineGrace) }
        var wait: TimeInterval = 5
        while !Task.isCancelled {
            let reached = await account.reachesSite()
            guard !Task.isCancelled else { return }
            if reached {
                if !isOnline { setOnline(true, haptic: haptic) }
                wait = Self.offlineProbeLongest
            } else if isOnline {
                setOnline(false, haptic: haptic)
            }
            try? await Task.sleep(for: .seconds(wait))
            if !reached { wait = min(wait * 2, Self.offlineProbeLongest) }
        }
    }

    /// Any answer from the site (AccountAPI.reached) means there is a connection, whatever the system said.
    private func siteAnswered() {
        guard !isOnline else { return }
        setOnline(true, haptic: false)
    }

    private func setOnline(_ online: Bool, haptic: Bool) {
        isOnline = online
        if haptic { Haptics.play(online ? "light" : "warning") }
        guard online else { return }
        if signInError == Self.offlineSignInError { signInError = nil }
        // The native screens refresh themselves when showing.
        if let page = signOutPage, page.loadError != nil { page.reload() }
        // What was asked offline failed, and the servers may have changed meanwhile.
        Task { await serverStatus.refresh(force: true) }
        Task { await UnsentMessages.sendWaiting(app: self) }
    }
}
