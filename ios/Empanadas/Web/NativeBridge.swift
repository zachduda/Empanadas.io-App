import CoreHaptics
import UIKit
import WebKit

/// The iOS counterpart of the desktop app's preload.js. Every message must come from the main frame of the page this bridge belongs to, and that frame must be on empanadas.io. A popup inherits its opener's configuration, this handler included, so the web view check is what keeps a provider's sign-in page from reaching it.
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

        case "rumble":
            Haptics.rumble(ms: (args["ms"] as? NSNumber)?.intValue ?? 0)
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
            // Only from the game player, so a page elsewhere cannot close a game it is not part of.
            guard case .game? = page.ownRoute else { return (false, nil) }
            app.closeGame()
            return (true, nil)

        case "ownCloseButton":
            // Spin's own close button (data-app-close): the player leaves its native one off.
            guard case .game? = page.ownRoute else { return (false, nil) }
            page.ownsCloseButton()
            return (true, nil)

        case "achievement":
            // An achievement just earned, or (quiet) one the save already had, for Game Center. Only from the Spin player, and only one the app knows.
            guard case .game(.spin, _)? = page.ownRoute,
                  let name = args["id"] as? String, let achievement = SpinAchievement(rawValue: name) else {
                return (false, nil)
            }
            app.gameCenter.unlock(achievement, banner: args["quiet"] as? Bool != true)
            return (true, nil)

        case "share":
            // Only the site's own pages: not a way to put arbitrary links in front of the player under the app's name.
            guard let string = args["url"] as? String, let url = URL(string: string), SiteURLs.isAppURL(url) else {
                return (false, nil)
            }
            app.share(url)
            return (true, nil)

        case "refreshGame":
            // Tower Versus on a version mismatch: the current copy of the game, opened again to the match.
            guard case .game(let game, _)? = page.ownRoute, game == .tower else { return (false, nil) }
            guard app.isOnline else { return (["ok": false, "reason": "offline"], nil) }
            guard page.mayRefreshGame() else { return (["ok": false, "reason": "too_soon"], nil) }
            let query = (args["query"] as? String).flatMap { GameQuery.of(query: $0, for: game) }
            let synced = await app.offlineGames.refresh(game)
            page.load(game.url(query))
            return (["ok": true, "synced": synced], nil)

        case "ping":
            let result = await app.account.ping()
            return (["ok": result.ok, "status": result.status, "pong": result.pong], nil)

        case "clearCache":
            guard app.canSaveGamesForOffline || !app.offlineGames.isSaved else {
                return (["ok": false, "reason": "offline"], nil)
            }
            await WebEnvironment.clearCache()
            app.cacheCleared()
            return (["ok": true], nil)

        case "cacheSize":
            return (["bytes": await WebEnvironment.cacheSize()], nil)

        case "pageColor":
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

    // Kept and prepared: Spin asks for a tap on every manual spin, many a second, and a prepared generator avoids the Taptic Engine's warm-up lag.
    @MainActor private static let light = UIImpactFeedbackGenerator(style: .light)
    @MainActor private static let medium = UIImpactFeedbackGenerator(style: .medium)
    @MainActor private static let heavy = UIImpactFeedbackGenerator(style: .heavy)
    @MainActor private static let selection = UISelectionFeedbackGenerator()
    @MainActor private static let notification = UINotificationFeedbackGenerator()

    @MainActor private static var engine: CHHapticEngine?
    @MainActor private static var rumblePlayer: CHHapticAdvancedPatternPlayer?

    /// A continuous buzz of `ms` (capped at 10 s); 0 stops one. Falls back to a single heavy tap without Core Haptics.
    @MainActor
    static func rumble(ms: Int) {
        stopRumble()
        guard ms > 0, isEnabled else { return }
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            heavy.impactOccurred()
            return
        }
        do {
            if engine == nil {
                let created = try CHHapticEngine()
                // Stopped by itself once a rumble ends, rather than kept running for the rest of the game.
                created.isAutoShutdownEnabled = true
                // Core Haptics may call these from another thread; each goes to the main actor itself.
                created.stoppedHandler = { @Sendable _ in Task { @MainActor in engine = nil } }
                created.resetHandler = { @Sendable in Task { @MainActor in engine = nil } }
                engine = created
            }
            guard let engine else { return }
            try engine.start()
            let event = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.4)
                ],
                relativeTime: 0,
                duration: Double(min(ms, 10_000)) / 1000)
            let player = try engine.makeAdvancedPlayer(with: CHHapticPattern(events: [event], parameters: []))
            try player.start(atTime: CHHapticTimeImmediate)
            rumblePlayer = player
        } catch {
            heavy.impactOccurred()
        }
    }

    @MainActor
    private static func stopRumble() {
        try? rumblePlayer?.stop(atTime: CHHapticTimeImmediate)
        rumblePlayer = nil
    }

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
    /// 0 for Auto, else a cap (FrameRate).
    static let frameRateKey = "games.frameRate"
    /// The app's own Low Power Mode (PowerMode).
    static let lowPowerKey = "lowPowerMode"
    static let signedInKey = "signedIn"
    /// Signed out in the app, but the site has not been told yet.
    static let signOutPendingKey = "signOutPending"
    static let themeKey = "theme"
    static let gameCenterScoresKey = "gameCenterScores"
    /// And by which version of the app (OfflineGamesRecord).
    static let offlineGamesSavedAtKey = "offlineGames.savedAt"
    static let offlineGamesVersionKey = "offlineGames.version"
    static let updatesSeenKey = "updates.lastSeen"
    static let playHistoryKey = "games.lastPlayed"
    static let serverStatusDismissedKey = "serverStatus.dismissed"
    /// Advanced settings: ask the leaderboard for the normally excluded account.
    static let showZachKey = "leaderboard.showZach"
    /// AppAlert keys (AlertCenter).
    static let alertsDismissedKey = "alerts.dismissed"
    static let statusPageColorKey = "statusPage.background"
}
