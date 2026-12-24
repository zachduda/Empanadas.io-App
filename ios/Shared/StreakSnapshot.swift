import Foundation

/// The daily reward for the Streak widget, written by the app as GamesSnapshot is. In dates rather than seconds left, so it comes due and lapses without the app.
struct StreakSnapshot: Codable, Equatable {
    enum State: Equatable {
        case claimed, due, lapsed
    }

    var streak: Int
    /// What the next claim pays while the streak lasts.
    var reward: Int
    var claimed: Bool
    var dueAt: Date?
    var lapsesAt: Date?

    static let key = "widget.streak"

    static func load() -> StreakSnapshot? {
        GamesSnapshot.defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(StreakSnapshot.self, from: $0) }
    }

    func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(self)
    }

    func state(at now: Date) -> State {
        if let lapsesAt, now >= lapsesAt { return .lapsed }
        guard claimed else { return .due }
        return dueAt.map { now >= $0 } == true ? .due : .claimed
    }

    func streak(at now: Date) -> Int {
        state(at: now) == .lapsed ? 0 : streak
    }

    /// When what it shows changes by itself.
    func changes(after now: Date) -> [Date] {
        [claimed ? dueAt : nil, lapsesAt].compactMap { $0 }.filter { $0 > now }.sorted()
    }
}
