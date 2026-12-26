import AppIntents
import SwiftUI
import WidgetKit

/// The player's place on a board, and who's around them. Editing the widget picks the board, and whether it ranks everyone or their friends. A tap opens that board.
struct LeaderboardWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: BoardsSnapshot.kind, intent: BoardSettings.self, provider: LeaderboardProvider()) { entry in
            LeaderboardEntryView(entry: entry)
        }
        .configurationDisplayName("Leaderboard")
        .description("Your place on a game's leaderboard, against everyone or just your friends.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct BoardChoice: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Board"
    static let defaultQuery = BoardQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ board: WidgetBoard) {
        id = board.id
        name = board.title
    }

    static func all() -> [BoardChoice] {
        WidgetBoard.all((GamesSnapshot.load() ?? .sample).games).map(BoardChoice.init)
    }
}

struct BoardQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [BoardChoice] {
        BoardChoice.all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [BoardChoice] {
        BoardChoice.all()
    }
}

enum BoardPlayers: String, AppEnum {
    case everyone, friends

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Players"
    static let caseDisplayRepresentations: [BoardPlayers: DisplayRepresentation] = [.everyone: "Everyone", .friends: "Friends"]
}

struct BoardSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Leaderboard"
    static let description = IntentDescription("Picks the board, and who it ranks.")

    /// None is the game played last.
    @Parameter(title: "Board") var board: BoardChoice?
    @Parameter(title: "Players", default: .everyone) var players: BoardPlayers
}

struct LeaderboardEntry: TimelineEntry {
    let date: Date
    let board: WidgetBoard
    let friends: Bool
    let snapshot: BoardsSnapshot?
    var signedIn = true
    var pictures: [URL: UIImage] = [:]
}

struct LeaderboardProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> LeaderboardEntry {
        LeaderboardEntry(date: Date(), board: Self.board(nil), friends: false, snapshot: .sample)
    }

    func snapshot(for settings: BoardSettings, in context: Context) async -> LeaderboardEntry {
        let (now, board) = (Date(), Self.board(settings.board?.id))
        guard context.isPreview else { return await entry(settings, at: now) }
        let kept = BoardsSnapshot.load(BoardsSnapshot.key(friends: false)).flatMap { $0.boards[board.id]?.place == nil ? nil : $0 }
        return LeaderboardEntry(date: now, board: board, friends: false, snapshot: kept ?? .sample, pictures: await pictures(kept, board))
    }

    func timeline(for settings: BoardSettings, in context: Context) async -> Timeline<LeaderboardEntry> {
        let now = Date()
        let entry = await entry(settings, at: now)
        return Timeline(entries: [entry], policy: entry.signedIn ? .after(now.addingTimeInterval(20 * 60)) : .never)
    }

    private func entry(_ settings: BoardSettings, at now: Date) async -> LeaderboardEntry {
        let board = Self.board(settings.board?.id)
        let friends = settings.players == .friends
        guard GamesSnapshot.load() != nil else {
            return LeaderboardEntry(date: now, board: board, friends: friends, snapshot: nil, signedIn: false)
        }
        let snapshot = await WidgetSite.boards(friends: friends, now: now)
        return LeaderboardEntry(date: now, board: board, friends: friends, snapshot: snapshot, pictures: await pictures(snapshot, board))
    }

    private func pictures(_ snapshot: BoardsSnapshot?, _ board: WidgetBoard) async -> [URL: UIImage] {
        await WidgetPictures.load(snapshot?.boards[board.id]?.rows.compactMap(\.picture) ?? [])
    }

    private static func board(_ id: String?) -> WidgetBoard {
        let games = GamesSnapshot.load() ?? .sample
        let boards = WidgetBoard.all(games.games)
        return boards.first { $0.id == id } ?? boards.first { $0.id == games.featured?.id } ?? WidgetBoard.all(GamesSnapshot.sample.games)[0]
    }
}

private struct LeaderboardEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LeaderboardEntry

    var body: some View {
        LeaderboardWidgetView(board: entry.board, friends: entry.friends, snapshot: entry.snapshot, signedIn: entry.signedIn,
                              pictures: entry.pictures, now: entry.date, large: family == .systemLarge)
            .containerBackground(for: .widget) { GameBackground(tint: entry.board.tint) }
    }
}

private extension BoardsSnapshot {
    static let sample: BoardsSnapshot = {
        let scores = [48, 41, 37, 33, 30, 26, 24, 21]
        let names = ["ana", "leo", "mia", "sam", "zoe", "max", "eva", "kai"]
        let rows = zip(names, scores).enumerated().map { place, player in
            Row(rank: place + 1, id: player.0, name: player.0, score: player.1, isYou: place == 2)
        }
        return BoardsSnapshot(boards: Dictionary(uniqueKeysWithValues: ["spin", "flappy", "tower", WidgetBoard.daily, "goop"].map { ($0, Board(rows)) }), asOf: Date())
    }()
}
