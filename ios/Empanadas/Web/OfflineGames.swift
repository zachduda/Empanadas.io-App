import WebKit

/// Saves every game for offline play while the app is open with a connection, so a game never opened still starts without one. A game opened offline starts from WebKit's cache (WebPage.loadFromCache), which held only files of games played online; this fills it with each game's page and every stylesheet, script, picture, sound and font it loads (OfflineAssets), fetched from a hidden web view. All web views share the default website data store, so the game player finds them.
/// Brought up to date at most every refreshInterval, asking the site whether each file changed instead of refetching, so it costs little after the first save. The desktop app does the same through the site's service worker (lib/offline.js), which WKWebView only runs for App-Bound Domains (ios/README.md).
@MainActor
@Observable
final class OfflineGames {
    /// Nil if never on this install, or the cache has been cleared since.
    private(set) var savedAt: Date?
    private(set) var isSaving = false

    var isSaved: Bool { savedAt != nil }

    static let refreshInterval: TimeInterval = 6 * 60 * 60

    /// A save that finds it has been replaced (forget()) leaves no trace.
    @ObservationIgnored private var saveID: UUID?
    @ObservationIgnored private var fetcher: GameFileFetcher?

    init() {
        savedAt = OfflineGamesRecord.savedAt
    }

    /// When the last save came back incomplete (the site partly down): the next waits retryAfter, rather than every return to the app or change of network starting the whole fetch again.
    @ObservationIgnored private var failedAt: Date?
    static let retryAfter: TimeInterval = 15 * 60

    private var isDue: Bool {
        if let failedAt, Date().timeIntervalSince(failedAt) < Self.retryAfter, failedAt <= Date() { return false }
        guard let savedAt else { return true }
        if OfflineGamesRecord.version != AppConfig.version { return true }
        return Date().timeIntervalSince(savedAt) >= Self.refreshInterval || savedAt > Date()
    }

    /// The caller checks there is a connection worth using.
    func saveIfDue() {
        guard saveID == nil, isDue else { return }
        let id = UUID()
        saveID = id
        isSaving = true
        // Asked from inside a task at sign-in (AppModel.setSession): its web view is made outside one. A stop() in between leaves nothing to start.
        WebEnvironment.outsideTask { self.start(id) }
    }

    private func start(_ id: UUID) {
        guard saveID == id else { return }
        let fetcher = GameFileFetcher()
        self.fetcher = fetcher
        Task {
            let complete = await fetcher.fetchAll()
            guard saveID == id else { return }
            saveID = nil
            self.fetcher = nil
            isSaving = false
            if complete {
                let now = Date()
                OfflineGamesRecord.saved(at: now)
                savedAt = now
                failedAt = nil
            } else {
                failedAt = Date()
            }
        }
    }

    /// The save under way stops: its requests carry the session's cookies, and an answer coming back after sign-out could put the last account's cookies back after they were deleted. The next sign-in saves again (the save didn't finish, so it is due).
    func stop() {
        saveID = nil
        isSaving = false
        fetcher?.stop()
        fetcher = nil
    }

    /// Tower Versus found its page older than the match server: asks the site whether the game's page and what it names changed, so WebKit's cache holds the current ones, and empties the memory cache, which a web view would otherwise keep using. False if the site could not be reached.
    func refresh(_ game: Game) async -> Bool {
        let fetcher = await withCheckedContinuation { continuation in
            WebEnvironment.outsideTask { continuation.resume(returning: GameFileFetcher(pages: [game.url], extras: [])) }
        }
        let complete = await fetcher.fetchAll()
        await WKWebsiteDataStore.default().removeData(ofTypes: [WKWebsiteDataTypeMemoryCache], modifiedSince: .distantPast)
        return complete
    }

    func forget() {
        stop()
        savedAt = nil
        failedAt = nil
        OfflineGamesRecord.forget()
    }
}

/// Kept across launches. The screenshot tests write it too, so their models never fetch from the site.
enum OfflineGamesRecord {
    static var savedAt: Date? {
        UserDefaults.standard.object(forKey: Preferences.offlineGamesSavedAtKey) as? Date
    }

    static var version: String? {
        UserDefaults.standard.string(forKey: Preferences.offlineGamesVersionKey)
    }

    static func saved(at date: Date = Date()) {
        UserDefaults.standard.set(date, forKey: Preferences.offlineGamesSavedAtKey)
        UserDefaults.standard.set(AppConfig.version, forKey: Preferences.offlineGamesVersionKey)
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: Preferences.offlineGamesSavedAtKey)
        UserDefaults.standard.removeObject(forKey: Preferences.offlineGamesVersionKey)
    }
}

/// A blank page of the site's own, at https://empanadas.io, because WebKit keeps a cached file for the site whose page asked for it: the game player, on the same site, finds them.
@MainActor
private final class GameFileFetcher: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private let pages: [URL]
    private let extras: [URL]
    private var opening: CheckedContinuation<Bool, Never>?
    private var stopped = false

    /// Each round's files are read for the files they name, up to this many rounds: pages, then their stylesheets and scripts, then the fonts in those (Google Fonts' stylesheet, then its font files).
    private static let rounds = 4

    init(pages: [URL] = OfflineAssets.pages, extras: [URL] = OfflineAssets.builtInScript) {
        self.pages = pages
        self.extras = extras
        webView = WKWebView(frame: .zero, configuration: WebEnvironment.makeConfiguration(bridge: false))
        super.init()
        webView.navigationDelegate = self
    }

    /// False if any of the site's could not be fetched (no connection, site down); Google Fonts not answering doesn't count, since the games fall back to a system font.
    func fetchAll() async -> Bool {
        guard !stopped, await open() else { return false }

        let pages = Set(self.pages)
        var seen = Set<URL>()
        var complete = true
        var next = self.pages + extras

        for _ in 0..<Self.rounds {
            let batch = next.filter { seen.insert($0).inserted }
            guard !batch.isEmpty else { break }
            let reads = batch.filter { pages.contains($0) || OfflineAssets.namesMoreFiles($0) }
            guard !stopped, let results = await fetch(batch, reading: reads), !stopped else { return false }

            next = []
            for (url, result) in zip(batch, results) {
                if SiteURLs.isAppURL(url) && Self.failed(result, isPage: pages.contains(url)) {
                    complete = false
                }
                guard let text = result.text else { continue }
                if pages.contains(url) {
                    next += OfflineAssets.named(inPage: text, at: url)
                } else if OfflineAssets.isStylesheet(url) {
                    next += OfflineAssets.named(inStylesheet: text, at: url)
                } else if OfflineAssets.isScript(url) {
                    next += OfflineAssets.named(inScript: text, at: url)
                }
            }
        }
        return complete
    }

    private struct FetchResult {
        let status: Int
        /// For the ones asked to be read.
        let text: String?
    }

    /// A 404 is not that: a file the games no longer ask for, with nothing to save.
    private static func failed(_ result: FetchResult, isPage: Bool) -> Bool {
        if result.status == 0 || result.status >= 500 { return true }
        return isPage && !(200..<300).contains(result.status)
    }

    // Runs in the blank page: fetches every file a few at a time and returns each one's status, and the text of those in `reads`. cache: 'no-cache' asks the site whether a saved copy is still current (a 304 keeps it) rather than trusting it or refetching. Every body is read to the end so WebKit has all of it to keep.
    private static let script = """
        const wanted = new Set(reads);
        const results = new Array(urls.length);
        let next = 0;
        async function one(url) {
          try {
            const response = await fetch(url, {
              cache: 'no-cache',
              credentials: 'same-origin',
              signal: AbortSignal.timeout(30000),
            });
            if (response.ok && wanted.has(url)) {
              return { status: response.status, text: await response.text() };
            }
            await response.arrayBuffer();
            return { status: response.status, text: null };
          } catch (error) {
            return { status: 0, text: null };
          }
        }
        async function worker() {
          while (next < urls.length) {
            const index = next++;
            results[index] = await one(urls[index]);
          }
        }
        await Promise.all(Array.from({ length: Math.min(6, urls.length) }, worker));
        return results;
        """

    /// Nil if the page could not run the script (its process went away).
    private func fetch(_ urls: [URL], reading reads: [URL]) async -> [FetchResult]? {
        let arguments: [String: Any] = [
            "urls": urls.map(\.absoluteString),
            "reads": reads.map(\.absoluteString),
        ]
        guard let value = try? await webView.callAsyncJavaScript(Self.script, arguments: arguments, contentWorld: .page),
              let list = value as? [[String: Any]], list.count == urls.count else { return nil }
        return list.map { item in
            FetchResult(status: (item["status"] as? NSNumber)?.intValue ?? 0, text: item["text"] as? String)
        }
    }

    /// Leaving the page ends its fetches: the script's callAsyncJavaScript then fails and fetchAll() returns false.
    func stop() {
        guard !stopped else { return }
        stopped = true
        opened(false)
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    // MARK: - The blank page

    private func open() async -> Bool {
        await withCheckedContinuation { continuation in
            opening = continuation
            webView.loadHTMLString("<!doctype html><title>Empanadas.io</title>", baseURL: SiteURLs.site)
        }
    }

    private func opened(_ success: Bool) {
        opening?.resume(returning: success)
        opening = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        opening != nil || stopped ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        opened(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        opened(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        opened(false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        opened(false)
    }
}
