import AppIntents

/// A type of its own: Siri's list of the games, apart from Game. The same for every player, so not one in early access.
enum GameChoice: String, AppEnum {
    case spin, flappy, tower

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Game"
    static let caseDisplayRepresentations: [GameChoice: DisplayRepresentation] = [
        .spin: "Spin",
        .flappy: "Flappy",
        .tower: "Tower",
    ]
}

struct PlayGameIntent: AppIntent {
    static let title: LocalizedStringResource = "Play a Game"
    static let description = IntentDescription("Opens Spin, Flappy or Tower.")
    static let openAppWhenRun = true

    @Parameter(title: "Game") var game: GameChoice

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$game)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let game = Game(rawValue: game.rawValue) { ShortcutRoutes.open(.game(game)) }
        return .result()
    }
}

struct OpenMessagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Messages"
    static let description = IntentDescription("Opens your messages.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        ShortcutRoutes.open(.messages(nil))
        return .result()
    }
}

struct EmpanadasShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayGameIntent(),
                    phrases: ["Play \(\.$game) on \(.applicationName)", "Play \(\.$game) in \(.applicationName)", "Play a game on \(.applicationName)"],
                    shortTitle: "Play a Game", systemImageName: "gamecontroller.fill")
        AppShortcut(intent: OpenMessagesIntent(),
                    phrases: ["Open \(.applicationName) messages", "Open my messages on \(.applicationName)"],
                    shortTitle: "Open Messages", systemImageName: "bubble.left.and.bubble.right.fill")
    }
}

/// A shortcut can run before the app has built anything; held until it has.
@MainActor
enum ShortcutRoutes {
    static var handler: (@MainActor (NativeRoute) -> Void)? {
        didSet { flush() }
    }

    private static var pending: NativeRoute?

    static func open(_ route: NativeRoute) {
        pending = route
        flush()
    }

    private static func flush() {
        guard let route = pending, let handler else { return }
        pending = nil
        handler(route)
    }
}
