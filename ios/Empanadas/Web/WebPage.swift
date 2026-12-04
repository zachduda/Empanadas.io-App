import SwiftUI
import WebKit

/// One web view and everything it is allowed to do. The navigation rules are
/// the desktop app's (main.js, 'web-contents-created'), with native screens
/// standing in for the site's own navigation.
@MainActor
@Observable
final class WebPage: NSObject, Identifiable {
    struct Options {
        /// Taps on links to pages the app shows natively (the dashboard, the
        /// account page, the games) open those screens instead.
        var interceptsRoutes = true
        /// The screen this page already is, so its own links load in place.
        var ownRoute: NativeRoute?
        var pullToRefresh = true
        /// Without a connection, load from the copy WebKit's cache already
        /// has (the games: static pages that keep their saves on the device,
        /// saved there whole by OfflineGames).
        var loadsFromCacheOffline = false
        /// The privacy policy or terms: links anywhere but the other one
        /// open in the browser.
        var staysOnLegalPages = false
    }

    enum Kind {
        case main(Options)
        /// A window the site opened: a sign-in, 2FA or captcha step. No
        /// bridge, and limited to the site, the providers and the SSO hosts.
        case popup
    }

    let id = UUID()
    let kind: Kind
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored weak var app: AppModel?
    /// For a popup, the page that opened it.
    @ObservationIgnored weak var opener: WebPage?
    @ObservationIgnored private var bridge: NativeBridge?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var lastRequestedURL: URL?

    private(set) var title = ""
    /// Where the page is now, pushState included.
    private(set) var url: URL?
    /// The page it first arrived at, after any redirects.
    @ObservationIgnored private var firstURL: URL?
    /// The page drew its own way out of the game player (an element marked
    /// data-app-close, reported by Resources/bridge.js), so the player
    /// leaves its native close button off.
    private(set) var drawsOwnCloseButton = false
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var hasLoaded = false
    /// The page has started to draw (its first document has arrived), though
    /// it may still be loading: when the spinner over it goes. hasLoaded
    /// waits for everything on the page, a slow ad included, and the spinner
    /// sat on a page that was already there to read.
    private(set) var hasContent = false
    private(set) var loadError: Error?
    /// The page's background colour, as it reported it. What the space around
    /// the page is painted, rather than a fixed colour.
    private(set) var pageColor: UIColor?
    /// Whether that colour is light or dark. The site draws its pages in the
    /// account's theme, and some always in navy, whatever the app's own light
    /// or dark: the bars over the page go by this (pageBars).
    private(set) var pageScheme: ColorScheme?
    /// Showing the copy from WebKit's cache because there was no connection.
    private(set) var isOfflineCopy = false
    /// The cached copy was tried too, and there was none.
    private(set) var offlineCopyMissing = false
    @ObservationIgnored private var triedCache = false
    /// When the page's process last died, lately (webViewWebContentProcessDidTerminate).
    @ObservationIgnored private var crashes: [Date] = []

    /// The page's process keeps dying (out of memory, usually). Shown rather
    /// than loaded again, which only went round and round.
    struct ProcessCrashed: LocalizedError, Equatable {
        var errorDescription: String? { "The page stopped unexpectedly." }
    }

    /// The site answered a page with a 5xx. Shown with its status, so a
    /// report says what went wrong, rather than the site's error page (or
    /// Cloudflare's, which is often blank).
    struct ServerError: LocalizedError, Equatable {
        let status: Int
        var errorDescription: String? { "Server error \(status)" }
    }

    /// How long a page may take to start answering before it counts as
    /// unreachable. WebKit's own is a minute, all of it under a spinner.
    nonisolated static let timeout: TimeInterval = 20

    /// A page of the app's own, with the bridge.
    init(url: URL?, options: Options = Options(), app: AppModel) {
        kind = .main(options)
        let configuration = WebEnvironment.makeConfiguration()
        let bridge = NativeBridge()
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: NativeBridge.name)
        if case .game? = options.ownRoute, let cap = FrameRate.userScript() {
            configuration.userContentController.addUserScript(cap)
        }
        webView = WKWebView(frame: .zero, configuration: configuration)
        self.bridge = bridge
        self.app = app
        super.init()
        bridge.page = self
        setUp(pullToRefresh: options.pullToRefresh)
        if let url { load(url) }
    }

    /// A window the site opened. WebKit decides the configuration; it must be
    /// used as given.
    init(popupWith configuration: WKWebViewConfiguration, app: AppModel) {
        kind = .popup
        webView = WKWebView(frame: .zero, configuration: configuration)
        self.app = app
        super.init()
        setUp(pullToRefresh: false)
    }

    var isPopup: Bool {
        if case .popup = kind { return true }
        return false
    }

    private var options: Options? {
        if case .main(let options) = kind { return options }
        return nil
    }

    /// The native screen this page is, if any.
    var ownRoute: NativeRoute? { options?.ownRoute }

    private func setUp(pullToRefresh: Bool) {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        #if DEBUG
        webView.isInspectable = true
        #endif

        if pullToRefresh {
            let refresh = UIRefreshControl()
            refresh.tintColor = .secondaryLabel
            refresh.addTarget(self, action: #selector(pulledToRefresh(_:)), for: .valueChanged)
            webView.scrollView.refreshControl = refresh
        }

        observations = [
            webView.observe(\.title) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.title = webView.title ?? "" }
            },
            webView.observe(\.url) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.url = webView.url }
            },
            webView.observe(\.isLoading) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.isLoading = webView.isLoading }
            },
            webView.observe(\.canGoBack) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.canGoBack = webView.canGoBack }
            },
        ]
    }

    // MARK: - Loading

    func load(_ url: URL) {
        lastRequestedURL = url
        loadError = nil
        triedCache = false
        offlineCopyMissing = false
        if prefersCache {
            loadFromCache(url)
        } else {
            isOfflineCopy = false
            webView.load(URLRequest(url: url, timeoutInterval: Self.timeout))
        }
    }

    func reload() {
        let failedOnServer = loadError is ServerError
        loadError = nil
        triedCache = false
        offlineCopyMissing = false
        if prefersCache, let url = lastRequestedURL ?? webView.url {
            loadFromCache(url)
        } else if webView.url == nil || isOfflineCopy, let url = lastRequestedURL ?? webView.url {
            // A copy from the cache, or nothing at all: go to the site.
            isOfflineCopy = false
            webView.load(URLRequest(url: url, timeoutInterval: Self.timeout))
        } else if failedOnServer, let url = lastRequestedURL ?? webView.url {
            // The page that failed was never committed: reload() would load
            // the one before it.
            webView.load(URLRequest(url: url, timeoutInterval: Self.timeout))
        } else {
            webView.reload()
        }
    }

    /// The page's background, from the bridge. Painted behind and around the
    /// page: the safe areas, the overscroll, the gap before it draws.
    func setPageColor(_ css: CSSColor) {
        let color = UIColor(red: css.red, green: css.green, blue: css.blue, alpha: 1)
        guard color != pageColor else { return }
        pageColor = color
        pageScheme = css.isDark ? .dark : .light
        webView.backgroundColor = color
        webView.scrollView.backgroundColor = color
        webView.underPageBackgroundColor = color
    }

    private var prefersCache: Bool {
        (options?.loadsFromCacheOffline ?? false) && app?.isOnline == false
    }

    /// Loads whatever WebKit's cache has for the page, however old: the page
    /// and, while it loads, everything it asks for. A game is there once
    /// OfflineGames has saved it, or it was played online; one that is not
    /// fails as before.
    private func loadFromCache(_ url: URL) {
        triedCache = true
        isOfflineCopy = true
        webView.load(URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad))
    }

    /// Errors that mean "no way to the site", as opposed to one it gave.
    nonisolated static func isConnectionError(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return false }
        return [
            NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
            NSURLErrorCannotConnectToHost, NSURLErrorTimedOut, NSURLErrorDNSLookupFailed,
            NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed, NSURLErrorCallIsActive,
        ].contains(error.code)
    }

    /// Still on the page it was opened with. A title the screen gave it only
    /// fits that page: a profile opened as "pal" is someone else's profile
    /// once a link on it is followed.
    var isOnFirstPage: Bool {
        guard let firstURL, let url else { return true }
        return url.host() == firstURL.host() && SiteURLs.normalizedPath(url) == SiteURLs.normalizedPath(firstURL)
    }

    func ownsCloseButton() {
        drawsOwnCloseButton = true
    }

    func goBack() {
        if webView.canGoBack { webView.goBack() }
    }

    @objc private func pulledToRefresh(_ sender: UIRefreshControl) {
        reload()
        // The spinner stays until the page has answered (endRefreshing):
        // ended here, it snapped away before the reload had begun. And no
        // longer than a page may take, should nothing ever answer.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(WebPage.timeout))
            self?.endRefreshing()
        }
    }

    /// The pull-to-refresh spinner, once the page it asked for has loaded or
    /// failed.
    private func endRefreshing() {
        guard let refresh = webView.scrollView.refreshControl, refresh.isRefreshing else { return }
        refresh.endRefreshing()
    }

    /// WebKitErrorFrameLoadInterruptedByPolicyChange: a navigation the policy
    /// delegate cancelled. Only defined in WebKit's C headers, not in WKError.
    private static let frameLoadInterruptedByPolicyChange = 102

    private func handle(_ error: Error) {
        endRefreshing()
        let error = error as NSError
        // A navigation this page cancelled itself, or replaced with another.
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" && error.code == Self.frameLoadInterruptedByPolicyChange { return }
        if error.domain == NSURLErrorDomain, let failing = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL {
            lastRequestedURL = failing
        }
        // No connection: a game can still start from the copy in the cache.
        if options?.loadsFromCacheOffline == true, Self.isConnectionError(error), let url = lastRequestedURL {
            if !triedCache {
                loadFromCache(url)
                return
            }
            offlineCopyMissing = true
        }
        loadError = error
    }

    // MARK: - Navigation rules

    /// Subframes (ads, Cloudflare's captcha) may load anything over https.
    /// They never get the bridge: it is main-frame only, and NativeBridge
    /// checks the frame of every message.
    private static func allowsSubframe(_ url: URL) -> Bool {
        ["https", "about", "blob", "data"].contains(url.scheme?.lowercased() ?? "")
    }

    private func mainPolicy(_ url: URL, _ action: WKNavigationAction, _ options: Options) -> WKNavigationActionPolicy {
        guard let app else { return .cancel }
        if url.scheme == "about" { return .allow }

        if SiteURLs.isBrowserSignInURL(url) {
            app.startBrowserSignIn(url, from: self)
            return .cancel
        }

        if options.staysOnLegalPages, firstURL != nil, !SiteURLs.isLegalURL(url) {
            app.openExternally(url)
            return .cancel
        }

        if SiteURLs.isAppURL(url) {
            // The login page never shows in the app, whatever sent a page
            // there (a link, a redirect, a session that ended): signing in
            // happens in the system browser, where AutoFill and the player's
            // passkeys work.
            if SiteURLs.isPath(url, in: SiteURLs.loginPaths) {
                app.loginPageReached(from: self)
                return .cancel
            }
            if options.interceptsRoutes, action.navigationType == .linkActivated,
               let route = NativeRoute.of(url), route != options.ownRoute {
                app.navigate(to: route)
                return .cancel
            }
            // A game leaving for the homepage or the dashboard, by script as
            // much as by link: its own close button does that. Close the
            // player rather than load the site's homepage inside it.
            if case .game? = options.ownRoute, SiteURLs.isGameExitURL(url) {
                app.closeGame()
                return .cancel
            }
            if SiteURLs.isPath(url, in: SiteURLs.logoutPaths) {
                app.observe(.signedOut)
                return .allow
            }
            // A link from a game to another page of the site: over the game.
            if opensOverGame(url, options), action.navigationType == .linkActivated {
                app.openOverGame(url)
                return .cancel
            }
            return .allow
        }

        // A provider page the site redirected to (an older sign-in flow, or
        // linking an account): give it a popup, never this page.
        if SiteURLs.isAuthURL(url), action.navigationType != .linkActivated {
            app.openPopup(url)
            return .cancel
        }

        // Anything else leaves the app. The SSO roundabout hosts do not: they
        // only exist to sign the player in to a browser, and there is none.
        if !SiteURLs.isSSOURL(url) {
            app.openExternally(url)
        }
        return .cancel
    }

    /// A page of the site a game links to that is not a game (Spin's account
    /// button and Report a Problem). Shown over the game rather than in its
    /// place, where the player has no way back to it.
    private func opensOverGame(_ url: URL, _ options: Options) -> Bool {
        guard case .game? = options.ownRoute else { return false }
        return Game.of(url) == nil && !SiteURLs.isGameExitURL(url) && !SiteURLs.isPath(url, in: SiteURLs.logoutPaths)
    }

    private func popupPolicy(_ url: URL) -> WKNavigationActionPolicy {
        guard let app else { return .cancel }
        if url.scheme == "about" { return .allow }

        if SiteURLs.isBrowserSignInURL(url) {
            app.startBrowserSignIn(url, from: self)
            app.dismissPopup(self)
            return .cancel
        }

        if !SiteURLs.isPopupURL(url) {
            app.openExternally(url)
            if webView.url == nil || webView.url?.scheme == "about" {
                app.dismissPopup(self)
            }
            return .cancel
        }

        // The sign-in is over: the page belongs in the app, not the popup.
        if SiteURLs.isHandoffURL(url) {
            app.handOff(url)
            app.dismissPopup(self)
            return .cancel
        }
        return .allow
    }
}

// MARK: - WKNavigationDelegate

extension WebPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        // No target frame: a new window. createWebViewWith decides those.
        guard let frame = navigationAction.targetFrame else { return .allow }
        guard frame.isMainFrame else { return Self.allowsSubframe(url) ? .allow : .cancel }

        switch kind {
        case .main(let options): return mainPolicy(url, navigationAction, options)
        case .popup: return popupPolicy(url)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if let response = navigationResponse.response as? HTTPURLResponse, let url = response.url,
           let signal = SignInSignal.of(responseURL: url, statusCode: response.statusCode,
                                        isMainFrame: navigationResponse.isForMainFrame) {
            if signal == .unsure {
                // The login page, all the same (mainPolicy stops the request
                // before it gets here): never drawn.
                app?.loginPageReached(from: self)
                return .cancel
            }
            app?.observe(signal)
        }
        if navigationResponse.isForMainFrame, let response = navigationResponse.response as? HTTPURLResponse,
           let url = response.url, Self.isServerError(response, from: url) {
            lastRequestedURL = url
            loadError = ServerError(status: response.statusCode)
            endRefreshing()
            return .cancel
        }
        return .allow
    }

    /// A 5xx from the site itself. Not a Cloudflare challenge, which comes
    /// as a 403 or a 503 and has to be drawn for the player to pass it.
    nonisolated static func isServerError(_ response: HTTPURLResponse, from url: URL) -> Bool {
        (500...599).contains(response.statusCode) && SiteURLs.isAppURL(url)
            && response.value(forHTTPHeaderField: "cf-mitigated") == nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loadError = nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if firstURL == nil { firstURL = webView.url }
        hasContent = true
        // A new document: it says again whether it has a close button.
        drawsOwnCloseButton = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        hasLoaded = true
        hasContent = true
        loadError = nil
        endRefreshing()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handle(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handle(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        endRefreshing()
        // Loaded again, as before, but not for ever: a page that dies three
        // times in a minute is not going to stay up the fourth, and says so
        // instead (Try Again loads it once more).
        let now = Date()
        crashes = crashes.filter { now.timeIntervalSince($0) < 60 } + [now]
        if crashes.count > 2 {
            loadError = ProcessCrashed()
            return
        }
        reload()
    }
}

// MARK: - WKUIDelegate

extension WebPage: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let app, let url = navigationAction.request.url, url.scheme != "about" else { return nil }

        // Only the site gets to open windows, and a popup cannot open another.
        let fromSite = !isPopup && (webView.url.map(SiteURLs.isAppURL) ?? false)

        if fromSite && SiteURLs.isBrowserSignInURL(url) {
            app.startBrowserSignIn(url, from: self)
            return nil
        }

        // A popup of /v2/auth/logout.php, as core.js used to sign out with.
        // Run it out of sight rather than flashing a sheet. Today's core.js
        // signs out with a request to account_edit.php instead
        // (account_change=logout), which the app learns of when the page
        // next lands on the login page, or a native screen is refused.
        if fromSite && SiteURLs.isPath(url, in: SiteURLs.logoutPaths) {
            let page = WebPage(popupWith: configuration, app: app)
            page.opener = self
            app.runInBackground(page)
            app.observe(.signedOut)
            return page.webView
        }

        // A sign-in window: a provider, or a script-opened page of the site's.
        if fromSite && (SiteURLs.isAuthURL(url) || (SiteURLs.isAppURL(url) && navigationAction.navigationType != .linkActivated)) {
            let page = WebPage(popupWith: configuration, app: app)
            page.opener = self
            app.presentPopup(page)
            return page.webView
        }

        if fromSite, options?.staysOnLegalPages == true, !SiteURLs.isLegalURL(url) {
            app.openExternally(url)
            return nil
        }

        // A target="_blank" link to the site: follow it here, natively, or
        // over the game.
        if fromSite && SiteURLs.isAppURL(url) {
            if let options, options.interceptsRoutes, let route = NativeRoute.of(url), route != options.ownRoute {
                app.navigate(to: route)
            } else if let options, opensOverGame(url, options) {
                app.openOverGame(url)
            } else {
                load(url)
            }
            return nil
        }

        if !SiteURLs.isAppURL(url) {
            app.openExternally(url)
        }
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) {
        app?.dismissPopup(self)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        await Dialogs.alert(message)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await Dialogs.confirm(message)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await Dialogs.prompt(prompt, defaultText: defaultText)
    }

    // Same as the desktop app's lockDownPermissions(): the site needs no
    // camera or microphone, so nothing gets one.
    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .deny
    }
}
