import UIKit
import WebKit

/// Answers window.empanadasApp (Resources/bridge.js). The iOS counterpart of
/// the desktop app's preload.js.
///
/// Every message is checked: it must come from the main frame of the page this
/// bridge belongs to, and that frame must be on empanadas.io. A popup inherits
/// its opener's configuration - this handler included - so the web view check
/// is what keeps a provider's sign-in page from reaching it.
@MainActor
final class NativeBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "empanadas"

    weak var page: WebPage?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let page, let app = page.app,
              message.webView === page.webView,
              message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == "https",
              SiteURLs.isAppHost(message.frameInfo.securityOrigin.host) else {
            return (nil, "Not allowed")
        }
        guard let body = message.body as? [String: Any], let command = body["cmd"] as? String else {
            return (nil, "Bad message")
        }
        let args = body["args"] as? [String: Any] ?? [:]

        switch command {
        case "haptic":
            Haptics.play(args["style"] as? String ?? "light")
            return (true, nil)

        case "openSettings":
            app.navigate(to: .settings)
            return (true, nil)

        case "openGame":
            guard let name = args["game"] as? String, let game = Game(rawValue: name) else {
                return (false, nil)
            }
            app.navigate(to: .game(game))
            return (true, nil)

        case "closeGame":
            // Only from the game player, so a page elsewhere cannot use it to
            // close a game it is not part of.
            guard case .game? = page.ownRoute else { return (false, nil) }
            app.closeGame()
            return (true, nil)

        case "ownCloseButton":
            // Spin's own close button (data-app-close): the player leaves
            // its native one off.
            guard case .game? = page.ownRoute else { return (false, nil) }
            page.ownsCloseButton()
            return (true, nil)

        case "achievement":
            // The Spin Game's givea(): an achievement just earned, or (quiet)
            // one its save already had, for Game Center. Only from the Spin
            // player, and only one the app knows.
            guard case .game(.spin)? = page.ownRoute,
                  let name = args["id"] as? String, let achievement = SpinAchievement(rawValue: name) else {
                return (false, nil)
            }
            app.gameCenter.unlock(achievement, banner: args["quiet"] as? Bool != true)
            return (true, nil)

        case "share":
            // Only the site's own pages: this is not a way to put arbitrary
            // links in front of the player with the app's name on them.
            guard let string = args["url"] as? String, let url = URL(string: string), SiteURLs.isAppURL(url) else {
                return (false, nil)
            }
            app.share(url)
            return (true, nil)

        case "ping":
            let result = await app.account.ping()
            return (["ok": result.ok, "status": result.status, "pong": result.pong], nil)

        case "clearCache":
            await WebEnvironment.clearCache()
            return (["ok": true], nil)

        case "cacheSize":
            return (["bytes": await WebEnvironment.cacheSize()], nil)

        case "pageColor":
            // Only ever a colour to paint around the page; anything that does
            // not parse as an opaque one is ignored.
            guard let text = args["color"] as? String, let color = CSSColor(text), !color.isTransparent else {
                return (false, nil)
            }
            page.setPageColor(color)
            return (true, nil)

        default:
            return (nil, "Unknown command")
        }
    }
}

enum Haptics {
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: Preferences.hapticsKey) as? Bool ?? true
    }

    // Kept and prepared between taps rather than made for each one: Spin asks
    // for a tap on every manual spin, many a second, and a prepared
    // generator answers without the Taptic Engine's warm-up lag.
    @MainActor private static let light = UIImpactFeedbackGenerator(style: .light)
    @MainActor private static let medium = UIImpactFeedbackGenerator(style: .medium)
    @MainActor private static let heavy = UIImpactFeedbackGenerator(style: .heavy)
    @MainActor private static let selection = UISelectionFeedbackGenerator()
    @MainActor private static let notification = UINotificationFeedbackGenerator()

    @MainActor
    static func play(_ style: String) {
        guard isEnabled else { return }
        switch style {
        case "success": notification.notificationOccurred(.success); notification.prepare()
        case "warning": notification.notificationOccurred(.warning); notification.prepare()
        case "error": notification.notificationOccurred(.error); notification.prepare()
        case "selection": selection.selectionChanged(); selection.prepare()
        case "heavy": heavy.impactOccurred(); heavy.prepare()
        case "medium": medium.impactOccurred(); medium.prepare()
        default: light.impactOccurred(); light.prepare()
        }
    }
}

enum Preferences {
    static let hapticsKey = "haptics"
    /// Settings' Game Frame Rate: 0 for Auto, else a cap (FrameRate).
    static let frameRateKey = "games.frameRate"
    static let signedInKey = "signedIn"
    /// Signed out in the app, but the site has not been told yet.
    static let signOutPendingKey = "signOutPending"
    static let themeKey = "theme"
    /// Settings' "Post Scores to Game Center" (GameCenter.postsScores).
    static let gameCenterScoresKey = "gameCenterScores"
    /// When every game was last saved for offline play, and by which version
    /// of the app (OfflineGamesRecord).
    static let offlineGamesSavedAtKey = "offlineGames.savedAt"
    static let offlineGamesVersionKey = "offlineGames.version"
    /// The newest announcement the player has seen (UpdatesModel).
    static let updatesSeenKey = "updates.lastSeen"
    /// When each game was last played in the app (PlayHistory).
    static let playHistoryKey = "games.lastPlayed"
    /// How bad the server disruption was when its warning was dismissed
    /// (ServerStatus.dismissAlert).
    static let serverStatusDismissedKey = "serverStatus.dismissed"
    /// The status page's background as last drawn (StatusPage), so its
    /// sheet opens in it.
    static let statusPageColorKey = "statusPage.background"
}
