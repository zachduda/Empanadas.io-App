import WebKit

/// Asks the site whether the session is still signed in from a web view of
/// the app's, with exactly the cookies and user agent its pages send. A
/// native request's "no" may only mean it sent another user agent than the
/// session was signed in with (WebEnvironment.readUserAgent), so the app is
/// only signed out on this one's (AppModel.observe).
@MainActor
final class SessionCheck: NSObject, WKNavigationDelegate {
    struct Answer: Equatable {
        /// Nil when the site could not be asked.
        var signedIn: Bool?
        /// What the web view sent.
        var userAgent: String?
    }

    private var webView: WKWebView?
    private var waiting: CheckedContinuation<Answer, Never>?

    static func run(timeout: TimeInterval = 20) async -> Answer {
        await SessionCheck().run(SiteURLs.sessionCheck, timeout: timeout)
    }

    private func run(_ url: URL, timeout: TimeInterval) async -> Answer {
        await withCheckedContinuation { continuation in
            waiting = continuation
            // The web view is made outside any Swift task (see
            // WebEnvironment.readUserAgent).
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.load(url) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                MainActor.assumeIsolated { self.finish(Answer()) }
            }
        }
    }

    private func load(_ url: URL) {
        guard waiting != nil else { return }
        let webView = WKWebView(frame: .zero, configuration: WebEnvironment.makeConfiguration(bridge: false))
        webView.navigationDelegate = self
        self.webView = webView
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData))
    }

    private func finish(_ answer: Answer) {
        guard let waiting else { return }
        self.waiting = nil
        waiting.resume(returning: answer)
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
    }

    nonisolated static func signedIn(_ text: String?) -> Bool? {
        switch text?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "1": true
        case "no_session": false
        default: nil
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard navigationResponse.isForMainFrame,
              let response = navigationResponse.response as? HTTPURLResponse,
              response.statusCode == 200, let url = response.url, SiteURLs.isAppURL(url) else {
            finish(Answer())
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task {
            let text = (try? await webView.evaluateJavaScript("document.body ? document.body.innerText : ''")) as? String
            let agent = (try? await webView.evaluateJavaScript("navigator.userAgent")) as? String
            finish(Answer(signedIn: Self.signedIn(text), userAgent: agent))
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(Answer())
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(Answer())
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(Answer())
    }
}
