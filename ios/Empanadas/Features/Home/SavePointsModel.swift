import Foundation

/// The account's save points as far down as they have been read, the account as it is now to compare them with, and restoring one (/v2/gamehistory.php). Not kept for offline: a restore needs the site anyway, and the list is read afresh each time as a game may have saved since.
@MainActor
@Observable
final class SavePointsModel {
    private(set) var current: SaveStats?
    private(set) var points: [SavePoint] = []
    private(set) var before: Int?
    private(set) var isLoading = false
    private(set) var error: AccountError?
    /// The next page's; what is listed stays.
    private(set) var moreError: AccountError?
    private(set) var restoring: Int?
    /// Bumped by every answer the list takes: its end asks for the next page again each time it is on screen.
    private(set) var loads = 0
    /// Bumped by every read from the top: only the newest one's requests are kept.
    @ObservationIgnored private var generation = 0

    var hasMore: Bool { before != nil }

    var hasSpinOnly: Bool { points.contains { !$0.full } }

    /// As the screen opens, on pull down, and after a restore (which adds a save point at the top).
    func refresh(app: AppModel) async {
        generation += 1
        let generation = self.generation
        isLoading = true
        moreError = nil
        defer {
            if generation == self.generation { isLoading = false }
        }

        do {
            let page = try await app.account.savePoints()
            guard generation == self.generation else { return }
            current = page.current
            points = page.points
            before = page.before
            error = nil
            loads += 1
        } catch {
            failed(error, generation: generation, app: app)
        }
    }

    func loadMore(app: AppModel) async {
        guard let before, !isLoading else { return }
        let generation = self.generation
        isLoading = true
        defer {
            if generation == self.generation { isLoading = false }
        }

        do {
            let page = try await app.account.savePoints(before: before)
            guard generation == self.generation else { return }
            current = page.current
            // A game saving meanwhile adds rows at the top, not in here; but a row is never listed twice.
            let listed = Set(points.map(\.id))
            points += page.points.filter { !listed.contains($0.id) }
            self.before = page.before
            loads += 1
        } catch {
            failed(error, generation: generation, app: app, more: true)
        }
    }

    /// The end of the list asks again once it is back on screen.
    func retryMore() { moreError = nil }

    private func failed(_ error: Error, generation: Int, app: AppModel, more: Bool = false) {
        // Left the screen: it reads again when it comes back.
        guard generation == self.generation, !Task.isCancelled else { return }
        let failure = error as? AccountError ?? .network
        if failure == .signedOut { app.observe(.unsure) }
        if more { moreError = failure } else { self.error = failure }
    }

    /// Nil when it went through, else what to tell the player. Afterwards the list is read again (what was replaced is now the newest save point) and so is Home, whose every number was the old save's.
    func restore(_ point: SavePoint, app: AppModel) async -> String? {
        guard restoring == nil else { return nil }
        restoring = point.id
        let result: Result<RestoredSave, Error>
        do {
            let restored = try await app.account.restoreSavePoint(point.id)
            result = .success(restored)
        } catch {
            result = .failure(error)
        }
        restoring = nil

        switch result {
        case .success(let restored):
            current = restored.current
            Task { await app.dashboard.reload(app: app) }
            Task { await self.refresh(app: app) }
            return nil
        case .failure(let error):
            let failure = error as? AccountError ?? .network
            if failure == .signedOut { app.observe(.unsure) }
            Task { await self.refresh(app: app) }
            return failure == .network
                ? String(localized: "Couldn't reach Empanadas.io. Check your connection and try again.")
                : failure.localizedDescription
        }
    }
}
