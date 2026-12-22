import Foundation

@MainActor
@Observable
final class LeaderboardModel {
    private(set) var board: Leaderboard?
    private(set) var updatedAt: Date?
    private(set) var isLoading = false
    private(set) var error: AccountError?
    @ObservationIgnored private var generation = 0
    private let slow = SlowRefresh()
    var isSlow: Bool { slow.isSlow }

    init() {
        restore()
    }

    private func restore() {
        guard let saved = OfflineStore.load(Leaderboard.self, .leaderboard) else { return }
        board = saved.value
        updatedAt = saved.savedAt
    }

    func load(app: AppModel, maxAge: TimeInterval = 0) async {
        if error == nil, let updatedAt, Date().timeIntervalSince(updatedAt) < maxAge { return }
        guard !isLoading else { return }
        let generation = self.generation
        isLoading = true
        slow.begin()
        // Not for a request from before a sign-out: reset() has already cleared it, and the next account's first load may be under way.
        defer {
            if generation == self.generation {
                isLoading = false
                slow.end()
            }
        }

        do {
            let fresh = try await app.account.leaderboard()
            guard generation == self.generation else { return }
            board = fresh
            updatedAt = Date()
            error = nil
        } catch let failure as AccountError {
            guard generation == self.generation, !Task.isCancelled else { return }
            if failure == .signedOut { app.observe(.unsure) }
            error = failure
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            self.error = .network
        }
    }

    /// For a changed setting: a request already out has the old one, so its answer is dropped.
    func reload(app: AppModel) async {
        generation += 1
        isLoading = false
        await load(app: app)
    }

    /// When the site's shared cache will have a new build, as the web leaderboard paces itself.
    var pollInterval: TimeInterval {
        board?.pollInterval ?? 30
    }

    /// The rest of pollInterval, counted from when the boards were read. Asking sooner only gets the same build again.
    var nextPoll: TimeInterval {
        guard error == nil, let updatedAt else { return pollInterval }
        let left = pollInterval - Date().timeIntervalSince(updatedAt)
        return left > 1 ? left : pollInterval
    }

    func reset() {
        generation += 1
        board = nil
        updatedAt = nil
        error = nil
        // A request still out for the last account would otherwise hold off the next one's first load (load() waits while one is loading).
        isLoading = false
        slow.end()
    }
}
