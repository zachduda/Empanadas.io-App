import SwiftUI
import WebKit

/// One web view and everything it is allowed to do. The navigation rules are the desktop app's (main.js, 'web-contents-created'), with native screens standing in for the site's own navigation.
@MainActor
@Observable
final class WebPage: NSObject, Identifiable {
    struct Options {
        /// Links to pages the app shows natively (dashboard, account page, games) open those screens instead.
        var interceptsRoutes = true
        /// So its own links load in place.
        var ownRoute: NativeRoute?
        var pullToRefresh = true
        /// Without a connection, load from WebKit's cache (the games: static pages whose saves are on the device, saved whole by OfflineGames).
        var loadsFromCacheOffline = false
        /// Links anywhere but the other legal page open in the browser.
        var staysOnLegalPages = false
        /// Links to native screens close this one instead (the profile picture page's Back, Back to Settings and Visit Dashboard).
        var closesOnNativeLinks = false
    }

    enum Kind {
        case main(Options)
        case popup
    }

    let id = UUID()
    let kind: Kind
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored weak var opener: WebPage?
    @ObservationIgnored var close: (() -> Void)?
    @ObservationIgnored private var bridge: NativeBridge?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var lastRequestedURL: URL?
    @ObservationIgnored private var refreshTimeout: Task<Void, Never>?
    @ObservationIgnored private var gameRefreshedAt: Date?

    private(set) var title = ""
    /// pushState included.
    private(set) var url: URL?
    /// After any redirects.
    @ObservationIgnored private var firstURL: URL?
    /// Reported by Resources/bridge.js (an element marked data-app-close): the player leaves its native close button off.
    private(set) var drawsOwnCloseButton = false
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var hasLoaded = false
    /// The first document has arrived, though the page may still be loading: when the spinner goes. hasLoaded waits for everything, a slow ad included, and the spinner sat on a page that was already readable.
    private(set) var hasContent = false
    private(set) var loadError: Error?
    /// Painted behind and around the page instead of a fixed colour.
    private(set) var pageColor: UIColor?
    /// The site draws pages in the account's theme and some always in navy, whatever the app's own mode: the bars over the page go by this (pageBars).
    private(set) var pageScheme: ColorScheme?
    private(set) var isOfflineCopy = false
    private(set) var offlineCopyMissing = false
    @ObservationIgnored private var triedCache = false
    @ObservationIgnored private var crashes: [Date] = []
    @ObservationIgnored private var connectionRetries = 0
    @ObservationIgnored private var connectionRetry: Task<Void, Never>?

    /// Out of memory, usually. Shown rather than reloaded, which only went round and round.
    struct ProcessCrashed: LocalizedError, Equatable {
        var errorDescription: String? { String(localized: "The page stopped unexpectedly.") }
    }

    struct ServerError: LocalizedError, Equatable {
        let status: Int
        var errorDescription: String? { String(localized: "Server error \(String(status))") }
    }

    /// WebKit's own is a minute, all of it under a spinner.
    nonisolated static let timeout: TimeInterval = 20

    init(url: URL?, options: Options = Options(), app: AppModel) {
        kind = .main(options)
        let configuration = WebEnvironment.makeConfiguration()
        let bridge = NativeBridge()
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: NativeBridge.name)
        if case .game? = options.ownRoute {
            if let cap = FrameRate.userScript() {
                configuration.userContentController.addUserScript(cap)
            }
            configuration.userContentController.addUserScript(GameTouch.userScript)
            configuration.userContentController.addUserScript(
                WKUserScript(source: PowerMode.markSource, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }
        webView = WKWebView(frame: .zero, configuration: configuration)
        self.bridge = bridge
        self.app = app
        super.init()
        bridge.page = self
        setUp(pullToRefresh: options.pullToRefresh)
        if let url { load(url) }
    }

    /// WebKit decides the configuration; it must be used as given.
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

    var ownRoute: NativeRoute? { options?.ownRoute }

    func updatePowerMode() {
        guard case .game? = ownRoute else { return }
        webView.evaluateJavaScript(FrameRate.updateScript())
        webView.evaluateJavaScript(PowerMode.markSource)
    }

    private func setUp(pullToRefresh: Bool) {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        if case .game? = ownRoute {
            webView.allowsBackForwardNavigationGestures = false
        } else {
            webView.allowsBackForwardNavigationGestures = true
        }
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
        forgetConnectionRetries()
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

    /// A game asking for a fresh copy of itself (NativeBridge's refreshGame): at most every 15 seconds, so a page still behind after one cannot reload over and over.
    func mayRefreshGame(now: Date = Date()) -> Bool {
        if gameRefreshedAt?.isFresh(for: 15, now: now) == true { return false }
        gameRefreshedAt = now
        return true
    }

    func reload() {
        let failed = Self.namesItsPage(loadError)
        forgetConnectionRetries()
        loadError = nil
        triedCache = false
        offlineCopyMissing = false
        if prefersCache, let url = lastRequestedURL ?? webView.url {
            loadFromCache(url)
        } else if webView.url == nil || isOfflineCopy, let url = lastRequestedURL ?? webView.url {
            isOfflineCopy = false
            webView.load(URLRequest(url: url, timeoutInterval: Self.timeout))
        } else if failed, let url = lastRequestedURL ?? webView.url {
            // The failed page was never committed: reload() would load the one before it.
            webView.load(URLRequest(url: url, timeoutInterval: Self.timeout))
        } else {
            webView.reload()
        }
    }

    /// Painted behind and around the page: the safe areas, the overscroll, the gap before it draws.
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

    /// However old, with everything it asks for. A game is there once OfflineGames has saved it or it was played online; one that isn't fails as before.
    private func loadFromCache(_ url: URL) {
        triedCache = true
        isOfflineCopy = true
        webView.load(URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad))
    }

    /// As opposed to an error the site gave. A failed TLS handshake is one too: a VPN or captive portal in the way far more often than the site's certificate.
    nonisolated static func isConnectionError(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return false }
        return [
            NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
            NSURLErrorCannotConnectToHost, NSURLErrorTimedOut, NSURLErrorDNSLookupFailed,
            NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed, NSURLErrorCallIsActive,
            NSURLErrorSecureConnectionFailed,
        ].contains(error.code)
    }

    /// `lastRequestedURL` is then the page that failed. Not after a crash, nor one of WebKit's own errors.
    nonisolated static func namesItsPage(_ error: Error?) -> Bool {
        guard let error else { return false }
        return error is ServerError || (error as NSError).domain == NSURLErrorDomain
    }

    nonisolated static let connectionRetryDelays: [Duration] = [.seconds(1), .seconds(2.5)]

    private func forgetConnectionRetries() {
        connectionRetry?.cancel()
        connectionRetry = nil
        connectionRetries = 0
    }

    /// A page that never got its first document for want of a connection is asked for again, twice, before it says so: a new connection through a VPN at launch often fails once (as AccountAPI.transfer retries reads). Not after a timeout, which was a long enough wait. A game gets one try more before it starts from its saved copy, which it would otherwise keep for the whole session over a passing blip.
    private func retriesConnection(after error: NSError) -> Bool {
        let tries = options?.loadsFromCacheOffline == true ? 1 : Self.connectionRetryDelays.count
        guard !hasContent, !isPopup, !isOfflineCopy, app?.isOnline != false,
              Self.isConnectionError(error), error.code != NSURLErrorTimedOut,
              connectionRetries < tries, let url = lastRequestedURL else { return false }
        let delay = Self.connectionRetryDelays[connectionRetries]
        connectionRetries += 1
        connectionRetry?.cancel()
        connectionRetry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.loadError == nil, !self.hasContent,
                  !self.webView.isLoading, self.lastRequestedURL == url else { return }
            self.webView.load(URLRequest(url: url, timeoutInterval: WebPage.timeout))
        }
        return true
    }

    /// A title the screen gave only fits that page: a profile opened as "pal" is someone else's once a link on it is followed.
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
        // The spinner stays until the page has answered (endRefreshing): ended here it snapped away before the reload began. And no longer than a page may take, should nothing answer.
        // One timer: an earlier pull's must not end a later one's spinner.
        refreshTimeout?.cancel()
        refreshTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(WebPage.timeout))
            guard !Task.isCancelled else { return }
            self?.endRefreshing()
        }
    }

    private func endRefreshing() {
        guard let refresh = webView.scrollView.refreshControl, refresh.isRefreshing else { return }
        refresh.endRefreshing()
    }

    /// A navigation the policy delegate cancelled. Only defined in WebKit's C headers, not WKError.
    private static let frameLoadInterruptedByPolicyChange = 102

    private func handle(_ error: Error) {
        endRefreshing()
        let error = error as NSError
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" && error.code == Self.frameLoadInterruptedByPolicyChange { return }
        if error.domain == NSURLErrorDomain, let failing = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL {
            lastRequestedURL = failing
        }
        if retriesConnection(after: error) { return }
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

    /// They never get the bridge: it is main-frame only, and NativeBridge checks the frame of every message.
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
            // Whatever sent a page there (link, redirect, ended session): signing in happens in the system browser, where AutoFill and passkeys work.
            if SiteURLs.isPath(url, in: SiteURLs.loginPaths) {
                app.loginPageReached(from: self)
                return .cancel
            }
            if let close, SiteURLs.isConfirmedURL(url) {
                close()
                return .cancel
            }
            if options.closesOnNativeLinks, action.navigationType == .linkActivated,
               let close, let route = NativeRoute.of(url) {
                close()
                if route == .home { app.navigate(to: .home) }
                return .cancel
            }
            if options.interceptsRoutes, action.navigationType == .linkActivated,
               let route = NativeRoute.of(url), route != options.ownRoute {
                app.navigate(to: route)
                return .cancel
            }
            // By script as much as by link, via its own close button. Close the player rather than load the homepage inside it.
            if case .game? = options.ownRoute, SiteURLs.isGameExitURL(url) {
                app.closeGame()
                return .cancel
            }
            if SiteURLs.isPath(url, in: SiteURLs.logoutPaths) {
                app.observe(.signedOut)
                return .allow
            }
            if opensOverGame(url, options), action.navigationType == .linkActivated {
                app.openOverGame(url)
                return .cancel
            }
            return .allow
        }

        // An older sign-in flow, or linking an account: give it a popup, never this page.
        if SiteURLs.isAuthURL(url), action.navigationType != .linkActivated {
            app.openPopup(url)
            return .cancel
        }

        // The SSO roundabout hosts only exist to sign the player in to a browser, and there is none.
        if !SiteURLs.isSSOURL(url) {
            app.openExternally(url)
        }
        return .cancel
    }

    /// Spin's account button and Report a Problem: shown over the game, where the player has a way back.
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
        // createWebViewWith decides those.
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
                // mainPolicy stops the request before it gets here: never drawn.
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
        // Not for ever: a page that dies three times in a minute won't stay up the fourth, and says so (Try Again loads it once more).
        let now = Date()
        crashes = crashes.filter { $0.isFresh(for: 60, now: now) } + [now]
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

        let fromSite = !isPopup && (webView.url.map(SiteURLs.isAppURL) ?? false)

        if fromSite && SiteURLs.isBrowserSignInURL(url) {
            app.startBrowserSignIn(url, from: self)
            return nil
        }

        // As core.js used to sign out with; run out of sight rather than flashing a sheet. Today's core.js signs out with account_edit.php (account_change=logout), which the app learns of when the page next lands on the login page or a native screen is refused.
        if fromSite && SiteURLs.isPath(url, in: SiteURLs.logoutPaths) {
            let page = WebPage(popupWith: configuration, app: app)
            page.opener = self
            app.runInBackground(page)
            app.observe(.signedOut)
            return page.webView
        }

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
        guard let asker = dialogAsker(frame) else { return }
        await Dialogs.alert(message, title: asker.title)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard let asker = dialogAsker(frame) else { return false }
        return await Dialogs.confirm(message, title: asker.title)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard let asker = dialogAsker(frame) else { return nil }
        return await Dialogs.prompt(prompt, defaultText: defaultText, title: asker.title)
    }

    /// Who may put a native alert in front of the player. The site's own frames, as before, untitled; a popup's own page (a provider's sign-in) titled with its host, so it can't pass for the app. Anything else (an ad's frame) gets the answer Cancel would give, with nothing shown: a native prompt is too easy to dress up as the app asking for a password.
    private func dialogAsker(_ frame: WKFrameInfo) -> DialogAsker? {
        let origin = frame.securityOrigin
        guard origin.protocol == "https", !origin.host.isEmpty else { return nil }
        if SiteURLs.isAppHost(origin.host) { return .site }
        if isPopup, frame.isMainFrame { return .popup(host: origin.host) }
        return nil
    }

    private enum DialogAsker {
        case site
        case popup(host: String)

        var title: String? {
            switch self {
            case .site: nil
            case .popup(let host): host
            }
        }
    }

    // As the desktop app's lockDownPermissions(): the site needs no camera or microphone.
    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .deny
    }
}
