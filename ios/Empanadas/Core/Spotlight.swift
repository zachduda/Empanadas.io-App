import CoreSpotlight
import UniformTypeIdentifiers

/// Friends and conversations in the device's search, by name alone: never a message's words, and no conversations while Messages is locked.
@MainActor
enum Spotlight {
    enum Kind: String, Sendable {
        case friend, chat
    }

    struct Entry: Equatable, Sendable {
        let playerID: String
        let name: String
    }

    private static var last: [Kind: [Entry]] = [:]
    private static var work: Task<Void, Never>?

    /// `complete`: every one there is, so any others indexed before go.
    static func show(_ kind: Kind, _ entries: [Entry], complete: Bool) {
        let entries = entries.filter { PlayerID.isValid($0.playerID) && !$0.name.isEmpty }.sorted { $0.playerID < $1.playerID }
        guard last[kind] != entries else { return }
        last[kind] = entries
        run {
            if complete { try? await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [kind.rawValue]) }
            await index(kind, entries)
        }
    }

    static func remove(_ kind: Kind, _ playerID: String) {
        last[kind] = nil
        let id = identifier(kind, playerID)
        run { try? await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: [id]) }
    }

    static func clear(_ kind: Kind) {
        last[kind] = nil
        run { try? await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [kind.rawValue]) }
    }

    nonisolated static func identifier(_ kind: Kind, _ playerID: String) -> String {
        kind.rawValue + "/" + (PlayerID.raw(playerID) ?? playerID)
    }

    nonisolated static func route(_ identifier: String) -> NativeRoute? {
        let parts = identifier.split(separator: "/").map(String.init)
        guard parts.count == 2, let kind = Kind(rawValue: parts[0]), PlayerID.isValid(parts[1]) else { return nil }
        return kind == .friend ? .profile(parts[1]) : .messages(parts[1])
    }

    /// One after another, so a sign-out's clearing isn't overtaken by what was being added.
    private static func run(_ job: @escaping @Sendable () async -> Void) {
        let previous = work
        work = Task {
            await previous?.value
            await job()
        }
    }

    private nonisolated static func index(_ kind: Kind, _ entries: [Entry]) async {
        guard !entries.isEmpty else { return }
        let items = entries.map { entry in
            let about = CSSearchableItemAttributeSet(contentType: .contact)
            about.title = entry.name
            about.contentDescription = kind == .friend ? String(localized: "Friend on Empanadas.io") : String(localized: "Messages on Empanadas.io")
            return CSSearchableItem(uniqueIdentifier: identifier(kind, entry.playerID), domainIdentifier: kind.rawValue, attributeSet: about)
        }
        try? await CSSearchableIndex.default().indexSearchableItems(items)
    }
}
