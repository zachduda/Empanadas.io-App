import SwiftUI
import WebKit

struct StatusPageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    /// As @State's initial value it would be made (web view and all) every time the view was.
    @State private var page: StatusPage?

    var body: some View {
        NavigationStack {
            ZStack {
                Color(uiColor: page?.backgroundColor ?? .systemBackground)
                    .ignoresSafeArea()
                if let page {
                    WebViewContainer(webView: page.webView)
                        .opacity(page.hasContent && page.loadError == nil ? 1 : 0)
                }
                if let page, page.loadError != nil {
                    failure(page)
                } else if page?.hasContent != true {
                    ProgressView()
                        .controlSize(.large)
                        .environment(\.colorScheme, page?.colorScheme ?? colorScheme)
                }
            }
            .animation(.easeOut(duration: 0.25), value: page?.hasContent)
            .animation(.easeOut(duration: 0.25), value: page?.backgroundColor)
            .navigationTitle("Server Status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if page?.canGoBack == true {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            page?.goBack()
                        } label: {
                            Label("Back", systemImage: "chevron.backward")
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .modifier(StatusPageBars(page: page))
        }
        .onAppear {
            if page == nil { page = StatusPage() }
        }
        .onChange(of: model.isOnline) { _, online in
            if online, let page, page.loadError != nil { page.reload() }
        }
    }

    private func failure(_ page: StatusPage) -> ConnectionErrorView {
        if !model.isOnline {
            return ConnectionErrorView(
                title: String(localized: "You're Offline"),
                message: String(localized: "The status page will load once you're back online."),
                systemImage: "wifi.slash"
            ) { page.reload() }
        }
        return ConnectionErrorView(
            title: String(localized: "Couldn't Load the Status Page"),
            message: String(localized: "Check your connection and try again."),
            systemImage: "wifi.exclamationmark"
        ) { page.reload() }
    }
}

private struct StatusPageBars: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let page: StatusPage?

    func body(content: Content) -> some View {
        let pageScheme = page?.colorScheme
        let scheme = pageScheme == colorScheme ? nil : pageScheme
        return content
            .toolbarBackground(Color(uiColor: page?.backgroundColor ?? .systemBackground), for: .navigationBar)
            .toolbarBackground(scheme == nil ? Visibility.automatic : .visible, for: .navigationBar)
            .toolbarColorScheme(scheme, for: .navigationBar)
    }
}

@MainActor
@Observable
final class StatusPage: NSObject {
    @ObservationIgnored let webView: WKWebView

    private(set) var hasContent = false
    private(set) var canGoBack = false
    private(set) var loadError: Error?

    private(set) var backgroundColor: UIColor?
    private(set) var colorScheme: ColorScheme?

    @ObservationIgnored private var host: String?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var refreshTimeout: Task<Void, Never>?
    @ObservationIgnored private var crashes = 0

    private static let timeout: TimeInterval = 20

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.dataDetectorTypes = []
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.addUserScript(Self.nativeLook)
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.bouncesZoom = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        #if DEBUG
        webView.isInspectable = true
        #endif

        let refresh = UIRefreshControl()
        refresh.tintColor = .secondaryLabel
        refresh.addTarget(self, action: #selector(pulledToRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh

        observation = webView.observe(\.canGoBack) { [weak self] webView, _ in
            MainActor.assumeIsolated { self?.canGoBack = webView.canGoBack }
        }
        // So the sheet opens in it rather than white and changing once the page draws.
        if let saved = UserDefaults.standard.string(forKey: Preferences.statusPageColorKey) {
            paint(saved)
        }
        load()
    }

    func reload() {
        loadError = nil
        if webView.url == nil {
            load()
        } else {
            webView.reload()
        }
    }

    func goBack() {
        if webView.canGoBack { webView.goBack() }
    }

    private func load() {
        loadError = nil
        webView.load(URLRequest(url: ServerStatus.page, timeoutInterval: Self.timeout))
    }

    @objc private func pulledToRefresh(_ sender: UIRefreshControl) {
        reload()
        refreshTimeout?.cancel()
        refreshTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(StatusPage.timeout))
            guard !Task.isCancelled else { return }
            self?.endRefreshing()
        }
    }

    private func endRefreshing() {
        guard let refresh = webView.scrollView.refreshControl, refresh.isRefreshing else { return }
        refresh.endRefreshing()
    }

    private func reveal() async {
        await readBackground()
        hasContent = true
    }

    /// The body's, or the document's if see-through, or white if both are. Kept for next time.
    private func readBackground() async {
        let script = """
        [document.body, document.documentElement].filter(Boolean)
            .map(function (element) { return getComputedStyle(element).backgroundColor; }).join('|')
        """
        guard let answer = (try? await webView.evaluateJavaScript(script)) as? String else { return }
        let found = answer.split(separator: "|").map(String.init).first { part in
            guard let color = CSSColor(part) else { return false }
            return !color.isTransparent
        }
        let css = found ?? "rgb(255, 255, 255)"
        UserDefaults.standard.set(css, forKey: Preferences.statusPageColorKey)
        paint(css)
    }

    private func paint(_ css: String) {
        guard let parsed = CSSColor(css), !parsed.isTransparent else { return }
        let color = UIColor(red: parsed.red, green: parsed.green, blue: parsed.blue, alpha: 1)
        guard color != backgroundColor else { return }
        backgroundColor = color
        colorScheme = parsed.isDark ? .dark : .light
        webView.underPageBackgroundColor = color
    }

    // MARK: - Where it may go

    /// Over https. Before it has drawn anything, wherever its first load redirects (nothing can have been tapped yet).
    private func allows(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let target = url.host()?.lowercased() else { return false }
        guard let host else { return true }
        return target == host || target == ServerStatus.page.host()?.lowercased()
    }

    /// An embedded chart, a captcha. None gets anything of the app's.
    private static func allowsSubframe(_ url: URL) -> Bool {
        ["https", "about", "blob", "data"].contains(url.scheme?.lowercased() ?? "")
    }

    /// A navigation this page refused (decidePolicyFor). Only defined in WebKit's C headers.
    private static let frameLoadInterruptedByPolicyChange = 102

    private func handle(_ error: Error) {
        endRefreshing()
        let error = error as NSError
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" && error.code == Self.frameLoadInterruptedByPolicyChange { return }
        loadError = error
    }

    // MARK: - Looking native

    /// Put in before the page's own styles so they apply from the first paint. Class names are Statuspage's hosted-page markup; a missing one changes nothing.
    private static let nativeLook: WKUserScript = {
        let css = """
        .updates-dropdown-container, .show-updates-dropdown, #show-updates-dropdown,
        .powered-by, a[href*="atlassian.com"] { display: none !important; }
        .masthead a, .logo-container a { pointer-events: none !important; }
        html { -webkit-tap-highlight-color: transparent; -webkit-text-size-adjust: 100%; }
        body { -webkit-user-select: none !important; -webkit-touch-callout: none !important; }
        input, textarea { -webkit-user-select: auto !important; }
        body, body *:not(i):not([class*="icon"]) {
            font-family: -apple-system, system-ui, sans-serif !important;
        }
        """
        let source = """
        (function () {
          var style = document.createElement('style');
          style.textContent = `\(css)`;
          function addStyle() {
            if (!document.documentElement) return false;
            document.documentElement.appendChild(style);
            return true;
          }
          if (!addStyle()) {
            new MutationObserver(function (records, observer) {
              if (addStyle()) observer.disconnect();
            }).observe(document, { childList: true });
          }
          function fitWidth() {
            var viewport = document.querySelector('meta[name="viewport"]');
            if (!viewport) {
              viewport = document.createElement('meta');
              viewport.name = 'viewport';
              (document.head || document.documentElement).appendChild(viewport);
            }
            viewport.content = 'width=device-width, initial-scale=1';
          }
          if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', fitWidth);
          } else {
            fitWidth();
          }
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }()
}

extension StatusPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        // createWebViewWith decides those.
        guard let frame = navigationAction.targetFrame else { return .allow }
        guard frame.isMainFrame else { return Self.allowsSubframe(url) ? .allow : .cancel }
        if url.scheme == "about" { return .allow }
        return allows(url) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard navigationResponse.isForMainFrame, let status = (navigationResponse.response as? HTTPURLResponse)?.statusCode,
              (500...599).contains(status) else { return .allow }
        endRefreshing()
        loadError = WebPage.ServerError(status: status)
        return .cancel
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loadError = nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if host == nil { host = webView.url?.host()?.lowercased() }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            await self?.reveal()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadError = nil
        endRefreshing()
        Task { await reveal() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handle(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handle(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        crashes += 1
        // Not round and round on a page that takes its process down.
        if crashes > 2 { handle(URLError(.unknown)) } else { reload() }
    }
}

extension StatusPage: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, host != nil, allows(url) {
            webView.load(URLRequest(url: url, timeoutInterval: Self.timeout))
        }
        return nil
    }
}
