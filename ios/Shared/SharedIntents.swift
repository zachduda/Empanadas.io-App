import AppIntents

/// The buttons the widget and Control Center show, in both targets. The app does the work: it sets these as it starts.
@MainActor
enum IntentWork {
    /// What to say about how it went.
    static var claim: (@MainActor () async -> String)?
    static var playLast: (@MainActor () -> Void)?
}

/// A LiveActivityIntent because the system runs those in the app, which has the session, without opening it.
struct ClaimRewardIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Claim Daily Reward"
    static let description = IntentDescription("Claims today's peppers and keeps your streak going.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let said = await IntentWork.claim?() ?? String(localized: "Open Empanadas.io to claim your reward.")
        return .result(dialog: IntentDialog(stringLiteral: said))
    }
}

/// The Friends and Leaderboard widgets' button: WidgetKit draws a widget again after its button is pressed, which asks the site.
struct RefreshWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct PlayLastGameIntent: AppIntent {
    static let title: LocalizedStringResource = "Jump Back In"
    static let description = IntentDescription("Opens the game you played last.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentWork.playLast?()
        return .result()
    }
}
