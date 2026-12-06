// GameKit's types (GKLocalPlayer, which a score is submitted for) are not
// marked Sendable yet.
@preconcurrency import GameKit
import UIKit

extension Game {
    /// Each has to exist in App Store Connect under exactly this ID (ios/README.md, "Game Center").
    var gameCenterLeaderboardID: String {
        "io.empanadas.app.leaderboard." + rawValue
    }
}

extension Dashboard {
    /// The number the site's board ranks by (leaderboardBuild() in v2/_lib.php), so both boards agree: lifetime Spins, and the best Flappy and Tower rounds.
    func leaderboardScore(for game: Game) -> Int {
        switch game {
        case .spin: spin.lifetime
        case .flappy: flappy.high
        case .tower: tower.high
        }
    }
}

/// Under the names the site gives them (givea() in its _spin.js, which also saves them). Each has to exist in App Store Connect under its gameCenterID (ios/README.md, "Game Center"). One the site adds later is skipped until added to both.
enum SpinAchievement: String, CaseIterable {
    case firstSpin = "first_spin"
    case firstMedal = "first_medal"
    case oneThousand = "one_thousand"
    case tenThousand = "ten_thousand"
    case fiftyThousand = "fifty_thousand"
    case prestigeOne = "prestige_one"
    case prestigeTwo = "prestige_two"
    case prestigeFive = "prestige_five"
    case prestigeTen = "prestige_ten"
    case prestigeTwentyFive = "prestige_twentyfive"
    case prestigeFifty = "prestige_fifty"
    case prestigeHundred = "prestige_hundred"
    case ascendOne = "ascend_one"
    case ascendTwo = "ascend_two"
    case ascendThree = "ascend_three"
    case ascendFour = "ascend_four"
    case ascendFive = "ascend_five"
    case ascendHundred = "ascend_hundred"
    case ascendOneThousand = "ascend_one_thousand"
    case superstarSpinner = "superstar_spinner"
    case firstAutoSpinner = "first_autospinner"
    case firstBurnt = "first_burnt"
    case secondBurnt = "second_burnt"
    case tenBurnt = "ten_burnt"
    case twentyFiveBurnt = "twentyfive_burnt"
    case oneHundredBurnt = "onehundred_burnt"
    case gimmeSpace = "gimme_space"
    case debugNerd = "debug_nerd"
    case buyExtinguisher = "buy_extinguisher"

    /// Like a leaderboard's, it can never be changed or reused once made.
    var gameCenterID: String {
        "io.empanadas.app.achievement.spin." + rawValue
    }
}

/// Scores are the site's, not the games': each fresh dashboard (DashboardModel) brings the numbers and what changed since the last report goes to Game Center, so it is the Leaderboard tab's ranking and a best set on the website or desktop app gets there too.
/// Spin achievements go the same way: the dashboard lists those the site saved, and the game tells the app the moment one is earned (window.empanadasApp.achievement, NativeBridge) so the banner comes up mid-play. Those already had (the game names them as its save loads) and the dashboard's go quietly.
/// A player not signed in to Game Center gets GameKit's sign-in screen only when they ask (signIn: Settings, or the Leaderboard tab's button).
@MainActor
@Observable
final class GameCenter {
    private(set) var isSignedIn = false
    private(set) var playerName: String?
    /// signInController.
    private(set) var canSignIn = false
    @ObservationIgnored private var signInController: UIViewController?

    /// On unless they turned it off.
    var postsScores: Bool {
        didSet {
            UserDefaults.standard.set(postsScores, forKey: Preferences.gameCenterScoresKey)
            if postsScores {
                flush()
                flushAchievements()
            }
        }
    }

    @ObservationIgnored private var started = false
    /// Until reported.
    @ObservationIgnored private var pending: [String: Int] = [:]
    @ObservationIgnored private var isReporting = false
    /// Until reported.
    @ObservationIgnored private var pendingAchievements: [String: Bool] = [:]
    @ObservationIgnored private var isReportingAchievements = false
    /// Bumped by reset(), as DashboardModel's: what failed to go out before a sign-out isn't kept.
    @ObservationIgnored private var generation = 0

    init() {
        postsScores = UserDefaults.standard.object(forKey: Preferences.gameCenterScoresKey) as? Bool ?? true
    }

    /// GameKit calls the handler again whenever that changes (signed in or out in the Settings app).
    func start() {
        guard !started else { return }
        started = true
        // GameKit may call it from another thread; it goes to the main actor itself.
        GKLocalPlayer.local.authenticateHandler = { @Sendable [weak self] controller, _ in
            Task { @MainActor in self?.authenticated(controller) }
        }
    }

    private func authenticated(_ controller: UIViewController?) {
        signInController = controller
        canSignIn = controller != nil
        let player = GKLocalPlayer.local
        isSignedIn = player.isAuthenticated
        playerName = player.isAuthenticated ? player.displayName : nil
        flush()
        flushAchievements()
    }

    func signIn() {
        guard let controller = signInController else { return }
        signInController = nil
        canSignIn = false
        Dialogs.present(controller)
    }

    /// On iOS 17, its leaderboards.
    func showLeaderboard(for game: Game) {
        guard isSignedIn else {
            signIn()
            return
        }
        if #available(iOS 18.0, *) {
            GKAccessPoint.shared.trigger(leaderboardID: game.gameCenterLeaderboardID,
                                         playerScope: .global, timeScope: .allTime)
        } else {
            GKAccessPoint.shared.trigger(state: .leaderboards) {}
        }
    }

    // MARK: - Scores

    /// Scores go if changed, achievements if new there, now or once signed in.
    func report(_ dashboard: Dashboard) {
        for game in Game.allCases {
            pending[game.gameCenterLeaderboardID] = dashboard.leaderboardScore(for: game)
        }
        flush()
        // Quietly: earned earlier, perhaps elsewhere, and a first dashboard can bring many.
        for name in dashboard.spin.achievements {
            guard let achievement = SpinAchievement(rawValue: name) else { continue }
            pendingAchievements[achievement.gameCenterID] = pendingAchievements[achievement.gameCenterID] ?? false
        }
        flushAchievements()
    }

    /// With Game Center's banner when just earned, without for one its save already had.
    func unlock(_ achievement: SpinAchievement, banner: Bool) {
        let id = achievement.gameCenterID
        pendingAchievements[id] = banner || pendingAchievements[id] == true
        flushAchievements()
    }

    /// What failed to go out must not go later under the next account.
    func reset() {
        generation += 1
        pending = [:]
        pendingAchievements = [:]
    }

    /// Those not already on their leaderboard as last reported. A zero never is (no place on a board). A lower score than before still is, if a different account signed in: Game Center keeps the best either way.
    nonisolated static func due(_ scores: [String: Int], reported: [String: Int]) -> [String: Int] {
        scores.filter { $0.value > 0 && reported[$0.key] != $0.value }
    }

    /// Per Game Center player, so the dashboard's refresh (every minute on Home) reports only what changed. Kept across launches and sign-outs: it describes Game Center, not the account.
    private static func reportedKey(for player: GKLocalPlayer) -> String {
        "gameCenter.reported." + player.gamePlayerID
    }

    /// Kept as reportedKey's, so each is reported once.
    private static func achievedKey(for player: GKLocalPlayer) -> String {
        "gameCenter.achieved." + player.gamePlayerID
    }

    nonisolated static func due(_ achievements: [String: Bool], achieved: Set<String>) -> [String: Bool] {
        achievements.filter { !achieved.contains($0.key) }
    }

    private static func achieved(_ key: String) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    private static func reported(_ key: String) -> [String: Int] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
    }

    private func flush() {
        guard isSignedIn, postsScores, !isReporting, !pending.isEmpty else { return }
        let player = GKLocalPlayer.local
        let key = Self.reportedKey(for: player)
        let due = Self.due(pending, reported: Self.reported(key))
        pending = [:]
        guard !due.isEmpty else { return }

        isReporting = true
        let generation = self.generation
        Task {
            var sent: [String: Int] = [:]
            var failed: [String: Int] = [:]
            for (leaderboardID, score) in due {
                do {
                    try await GKLeaderboard.submitScore(score, context: 0, player: player,
                                                        leaderboardIDs: [leaderboardID])
                    sent[leaderboardID] = score
                } catch {
                    failed[leaderboardID] = score
                }
            }
            UserDefaults.standard.set(Self.reported(key).merging(sent) { _, new in new }, forKey: key)
            isReporting = false

            // Newer scores that came in meanwhile go now. One that failed (offline) waits for the next dashboard rather than going round and round.
            let arrived = !pending.isEmpty
            if generation == self.generation {
                pending.merge(failed) { newer, _ in newer }
            }
            if arrived { flush() }
        }
    }

    // MARK: - Achievements

    private func flushAchievements() {
        guard isSignedIn, postsScores, !isReportingAchievements, !pendingAchievements.isEmpty else { return }
        let player = GKLocalPlayer.local
        let key = Self.achievedKey(for: player)
        let due = Self.due(pendingAchievements, achieved: Self.achieved(key))
        pendingAchievements = [:]
        guard !due.isEmpty else { return }

        isReportingAchievements = true
        let generation = self.generation
        Task {
            let unlocked = due.map { entry -> GKAchievement in
                let achievement = GKAchievement(identifier: entry.key, player: player)
                achievement.percentComplete = 100
                achievement.showsCompletionBanner = entry.value
                return achievement
            }
            do {
                // One request for a first dashboard's many.
                try await GKAchievement.report(unlocked)
                UserDefaults.standard.set(Array(Self.achieved(key).union(due.keys)).sorted(), forKey: key)
            } catch {
                // Offline, or not in App Store Connect yet: they wait rather than going round and round.
                if generation == self.generation {
                    pendingAchievements.merge(due) { newer, _ in newer }
                }
                isReportingAchievements = false
                return
            }
            isReportingAchievements = false
            flushAchievements()
        }
    }
}
