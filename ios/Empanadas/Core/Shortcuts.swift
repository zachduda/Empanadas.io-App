import AppIntents

/// The games this player has, from what the app last wrote for its widget: one in early access only for those let in.
struct GameChoice: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Game"
    static let defaultQuery = GameChoiceQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ game: Game) {
        id = game.rawValue
        name = game.title
    }

    static func open(_ snapshot: GamesSnapshot? = .load()) -> [GameChoice] {
        let games = snapshot?.games.compactMap { Game(rawValue: $0.id) } ?? []
        return (games.isEmpty ? Game.open(goop: false) : games).map(GameChoice.init)
    }
}

struct GameChoiceQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [GameChoice] {
        GameChoice.open().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [GameChoice] {
        GameChoice.open().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [GameChoice] {
        GameChoice.open()
    }
}

struct PlayGameIntent: AppIntent {
    static let title: LocalizedStringResource = "Play a Game"
    static let description = IntentDescription("Opens one of the games.")
    static let openAppWhenRun = true

    @Parameter(title: "Game") var game: GameChoice

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$game)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let game = Game(rawValue: game.id) { ShortcutRoutes.open(.game(game)) }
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
        AppShortcut(intent: ClaimRewardIntent(),
                    phrases: ["Claim my \(.applicationName) reward", "Claim my daily reward on \(.applicationName)", "Claim my peppers on \(.applicationName)"],
                    shortTitle: "Claim Reward", systemImageName: "flame.fill")
        AppShortcut(intent: PlayLastGameIntent(),
                    phrases: ["Jump back in to \(.applicationName)", "Jump back in on \(.applicationName)"],
                    shortTitle: "Jump Back In", systemImageName: "play.fill")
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
