import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// The photos picked for one conversation's next messages, made ready while the caption is typed. Kept while the app runs, as one just taken with the camera is nowhere else.
@MainActor
@Observable
final class PhotoDraft {
    /// A picture's bytes, wherever they come from.
    typealias Picture = @Sendable () async throws -> Data?

    struct Item: Identifiable {
        let id = UUID()
        /// Nil until it is ready to go.
        var ready: PhotoEncoder.Prepared?
        /// How far it has got, 0 to 1.
        var progress = 0.0
    }

    private(set) var items: [Item] = []
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The one being made ready, called off if it is taken out.
    @ObservationIgnored private var making: (item: Item.ID, job: Task<PhotoEncoder.Prepared, Error>)?

    private static var drafts: [String: PhotoDraft] = [:]

    static func of(_ playerID: String) -> PhotoDraft {
        let key = PlayerID.raw(playerID) ?? playerID.lowercased()
        if let known = drafts[key] { return known }
        let draft = PhotoDraft()
        drafts[key] = draft
        return draft
    }

    /// At sign-out.
    static func clear() {
        for draft in drafts.values { draft.clear() }
        drafts = [:]
    }

    var room: Int { MessagePhoto.most - items.count }
    var isReady: Bool { items.allSatisfy { $0.ready != nil } }

    /// One after another, so a few large ones never take the memory of all at once.
    func add(_ pictures: [Picture], maxBytes: Int?, webp: Bool, failed: @escaping @MainActor (String) -> Void) {
        if pictures.count > room { failed(String(localized: "Up to \(MessagePhoto.most) photos at a time.")) }
        let taken = pictures.prefix(max(0, room)).map { (item: Item(), picture: $0) }
        guard !taken.isEmpty else { return }
        items += taken.map { $0.item }
        let previous = work
        work = Task {
            await previous?.value
            for (item, picture) in taken where items.contains(where: { $0.id == item.id }) {
                do {
                    let job = Task {
                        try await Self.prepare(picture, maxBytes: maxBytes, webp: webp) { done in
                            Task { @MainActor in self.advance(item.id, to: done) }
                        }
                    }
                    making = (item.id, job)
                    let ready = try await job.value
                    if let index = items.firstIndex(where: { $0.id == item.id }) { items[index].ready = ready }
                } catch {
                    guard items.contains(where: { $0.id == item.id }) else { continue }
                    remove(item)
                    failed((error as? PhotoEncoder.Trouble) == .tooLarge ? MessageRefusal.text("too_large") : String(localized: "That picture couldn't be opened."))
                }
            }
        }
    }

    /// Never back, as what doesn't fit is tried again.
    func advance(_ id: Item.ID, to done: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }), done > items[index].progress else { return }
        items[index].progress = done
    }

    private nonisolated static func prepare(_ picture: Picture, maxBytes: Int?, webp: Bool, progress: @escaping PhotoEncoder.Progress) async throws -> PhotoEncoder.Prepared {
        guard let data = try await picture() else { throw PhotoEncoder.Trouble.unreadable }
        progress(0.1)
        return try PhotoEncoder.prepare(data, maxBytes: maxBytes, webp: webp, progress: progress)
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        if making?.item == item.id { making?.job.cancel() }
    }

    /// What is ready, in the order picked, and nothing left behind.
    func take() -> [PhotoEncoder.Prepared] {
        defer { items = [] }
        return items.compactMap(\.ready)
    }

    func clear() {
        items = []
        making?.job.cancel()
    }
}

/// A picture dragged in from another app.
struct DroppedPhoto: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { DroppedPhoto(data: $0) }
    }
}
