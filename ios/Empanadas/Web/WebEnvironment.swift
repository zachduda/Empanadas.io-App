import UIKit
import WebKit

/// How every web view in the app is set up. All of them share the default
/// website data store, so the cookies a sign-in sets in one are there in the
/// rest, and the games keep the same localStorage (the same save) everywhere.
@MainActor
enum WebEnvironment {
    /// `bridge`: whether pages get window.empanadasApp. Every page the
    /// player sees does; OfflineGames' blank page has no use for it.
    static func makeConfiguration(bridge: Bool = true) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.applicationNameForUserAgent = AppConfig.userAgentSuffix
        // Always the mobile site, iPad included. In its default (recommended)
        // mode an iPad web view asks for desktop pages with a Mac user agent,
        // chosen page by page and narrower in Split View, while
        // readUserAgent() reads one from a web view that never loads
        // anything. The session is tied to the user agent (checkSession() on
        // the site), so the native requests must send exactly what the pages
        // send.
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.dataDetectorTypes = []
        // The sign-in buttons call window.open() after a fetch, which is no
        // longer inside the tap that started it.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        allowFullFrameRate(configuration.preferences)
        if bridge {
            configuration.userContentController.addUserScript(bridgeScript)
        }
        return configuration
    }

    /// WebKit holds requestAnimationFrame to 60 a second by default ("Prefer
    /// Page Rendering Updates near 60fps"), so on a 120Hz ProMotion screen the
    /// games drew half the frames it could show. The preference has no public
    /// setting: it is found by its key among WebKit's features and turned off,
    /// and a WebKit without it is left alone. Info.plist's
    /// CADisableMinimumFrameDurationOnPhone lets the app go past 60Hz at all.
    private static func allowFullFrameRate(_ preferences: WKPreferences) {
        let cls: AnyClass = WKPreferences.self
        let list = NSSelectorFromString("_features")
        let set = NSSelectorFromString("_setEnabled:forFeature:")
        guard let listMethod = class_getClassMethod(cls, list),
              let setMethod = class_getInstanceMethod(cls, set) else { return }
        typealias Features = @convention(c) (AnyClass, Selector) -> Unmanaged<NSArray>?
        typealias SetEnabled = @convention(c) (WKPreferences, Selector, Bool, NSObject) -> Void
        let features = unsafeBitCast(method_getImplementation(listMethod), to: Features.self)
        let setEnabled = unsafeBitCast(method_getImplementation(setMethod), to: SetEnabled.self)
        guard let all = features(cls, list)?.takeUnretainedValue() as? [NSObject] else { return }
        for feature in all where (feature.value(forKey: "key") as? String) == "PreferPageRenderingUpdatesNear60FPSEnabled" {
            setEnabled(preferences, set, false, feature)
        }
    }

    /// Resources/bridge.js, which defines window.empanadasApp on the site's
    /// pages. Main frame only: a third-party iframe never sees it, and
    /// NativeBridge refuses messages from anywhere but the site regardless.
    private static let bridgeScript: WKUserScript = {
        let source: String
        if let url = Bundle.main.url(forResource: "bridge", withExtension: "js"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            source = text.replacingOccurrences(of: "__APP_VERSION__", with: AppConfig.version)
        } else {
            assertionFailure("bridge.js is missing from the app bundle")
            source = ""
        }
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    }()

    /// The user agent as last read, and the iOS and app versions it was read
    /// under (readUserAgent).
    private static let userAgentKey = "web.userAgent"
    private static let userAgentStampKey = "web.userAgent.stamp"

    /// The one read of the user agent, shared by every request that asks
    /// for it, including those that ask while it is still on its way.
    private static var userAgentRead: Task<String, Never>?

    /// Which read userAgentRead is, so one that failed lets go of it only if
    /// nothing replaced it meanwhile (adopt).
    private static var readID = UUID()

    /// Reads the user agent from a web view of its own, once. Called at
    /// launch (AppModel.init), outside any Swift task: a web view made
    /// inside one may set off the system's "unsafeForcedSync called from
    /// Swift Concurrent context" log. The first requests start together;
    /// each reading it for itself would make a web view of its own.
    @discardableResult
    static func readUserAgent() -> Task<String, Never> {
        if let userAgentRead { return userAgentRead }
        // The one read last time, while it is still the one a web view would
        // give: it only changes with iOS or with the app (its suffix). That
        // spares making a web view, and starting its processes, at every
        // launch, before anything needs one.
        let defaults = UserDefaults.standard
        if defaults.string(forKey: userAgentStampKey) == userAgentStamp,
           let saved = defaults.string(forKey: userAgentKey), !saved.isEmpty {
            let read = Task { saved }
            userAgentRead = read
            return read
        }
        let first = WKWebView(frame: .zero, configuration: makeConfiguration())
        let id = UUID()
        readID = id
        let read = Task {
            if let agent = await agent(of: first) { return agent }
            // A launch in the background (a notification, the first after an
            // update) may get no answer from the web view's process at once.
            for _ in 0..<2 {
                if let agent = await agent(of: await makeProbe(after: 1.5)) { return agent }
            }
            // Read again at the next request, rather than send a guess for
            // the rest of the launch: the session is tied to the user agent.
            if readID == id { userAgentRead = nil }
            return estimatedUserAgent(saved: UserDefaults.standard.string(forKey: userAgentKey),
                                      suffix: AppConfig.userAgentSuffix,
                                      systemVersion: UIDevice.current.systemVersion,
                                      isPad: UIDevice.current.userInterfaceIdiom == .pad)
        }
        userAgentRead = read
        return read
    }

    /// The user agent a web view of the app's reported for itself
    /// (SessionCheck): what the native requests send from now on.
    static func adopt(_ agent: String) {
        guard !agent.isEmpty else { return }
        readID = UUID()
        userAgentRead = Task { agent }
        save(agent)
    }

    private static var userAgentStamp: String {
        UIDevice.current.systemVersion + " " + AppConfig.userAgentSuffix
    }

    private static func save(_ agent: String) {
        UserDefaults.standard.set(agent, forKey: userAgentKey)
        UserDefaults.standard.set(userAgentStamp, forKey: userAgentStampKey)
    }

    private static func agent(of probe: WKWebView) async -> String? {
        guard let agent = (try? await probe.evaluateJavaScript("navigator.userAgent")) as? String,
              !agent.isEmpty else { return nil }
        save(agent)
        return agent
    }

    /// A probe made outside any Swift task (see readUserAgent).
    private static func makeProbe(after delay: TimeInterval) async -> WKWebView {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated {
                    continuation.resume(returning: WKWebView(frame: .zero, configuration: makeConfiguration()))
                }
            }
        }
    }

    /// The best guess when no web view answered: the last one read with
    /// this version's token, which is right when only the app was updated.
    nonisolated static func estimatedUserAgent(saved: String?, suffix: String,
                                               systemVersion: String, isPad: Bool) -> String {
        if let saved, let range = saved.range(of: #"EmpanadasiOS/\S+ native-app"#, options: .regularExpression) {
            return saved.replacingCharacters(in: range, with: suffix)
        }
        let os = systemVersion.replacingOccurrences(of: ".", with: "_")
        let device = isPad ? "iPad; CPU OS \(os)" : "iPhone; CPU iPhone OS \(os)"
        return "Mozilla/5.0 (\(device) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 \(suffix)"
    }

    /// The user agent the web views send. Native requests to the site must
    /// send the same one: checkSession() on the site ties a session to the
    /// user agent it was started with.
    static func userAgent() async -> String {
        await readUserAgent().value
    }

    /// Empties the caches but keeps cookies and local storage, so the player
    /// stays signed in and keeps their game saves. Same as clearAppCache() in
    /// the desktop app. The games saved for offline go too
    /// (AppModel.cacheCleared saves them again).
    static func clearCache() async {
        let types: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeFetchCache,
            WKWebsiteDataTypeOfflineWebApplicationCache,
        ]
        await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
    }

    /// How much clearCache() would free, in bytes. WebKit does not report
    /// sizes, so this adds up its cache folders on disk: the HTTP cache
    /// (NetworkCache), the fetch cache (CacheStorage) and the old application
    /// cache, wherever this iOS version keeps them under Library. Cookies,
    /// local storage and the app's own picture cache are not counted.
    static func cacheSize() async -> Int64 {
        await Task.detached(priority: .utility) { WebEnvironment.measureCaches() }.value
    }

    /// The walk itself, off the main actor. Synchronous: a directory
    /// enumerator cannot be iterated in an async context.
    private nonisolated static func measureCaches() -> Int64 {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let folders: Set<String> = ["NetworkCache", "CacheStorage", "OfflineWebApplicationCache", "ApplicationCache"]
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        var total: Int64 = 0
        for root in [library.appending(path: "Caches"), library.appending(path: "WebKit")] {
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { continue }
            for case let file as URL in files {
                guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                      file.pathComponents.contains(where: folders.contains) else { continue }
                total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
            }
        }
        return total
    }
}
