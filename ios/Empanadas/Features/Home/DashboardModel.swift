import Foundation

/// Opens with the last answer saved on disk (OfflineStore), so the screen is never empty at launch or offline, and replaces it whenever the site answers.
@MainActor
@Observable
final class DashboardModel {
    private(set) var data: Dashboard?
    private(set) var updatedAt: Date?
    private(set) var isLoading = false
    /// Nil once one succeeds.
    private(set) var error: AccountError?
    /// Bumped by every request and by reset(): only the newest request's answer is shown, and none asked for before a sign-out (the last account's).
    @ObservationIgnored private var generation = 0
    /// What the refresh pace goes by (DashboardPace).
    @ObservationIgnored private var unchanged = 0
    @ObservationIgnored private var expectedUsername: String?
    private let slow = SlowRefresh()
    var isSlow: Bool { slow.isSlow }

    /// Asked a second more apart each time, before it is given up as an error.
    static let mismatchRetries = 3

    /// Refreshes that failed in a row: the next comes sooner than a minute (DashboardPace.retry).
    @ObservationIgnored private var failures = 0

    var pollInterval: TimeInterval {
        failures > 0 ? DashboardPace.retry(failures: failures) : DashboardPace.interval(unchanged: unchanged)
    }

    init() {
        restore()
    }

    private func restore() {
        guard let saved = OfflineStore.load(Dashboard.self, .dashboard) else { return }
        data = saved.value
        updatedAt = saved.savedAt
        MessageStore.noteOwner(saved.value.account.uuid)
    }

    /// Switching back to the tab shouldn't refetch every time.
    func load(app: AppModel, maxAge: TimeInterval = 0) async {
        if error == nil, updatedAt?.isFresh(for: maxAge) == true { return }
        if isLoading {
            let before = updatedAt
            guard await loadEnded({ isLoading }), updatedAt == before, error == nil else { return }
        }
        await fetch(app: app)
    }

    /// After a change on the site (a friend added, a round saved): asks again even while a request is under way, since that one was sent before the change and its answer is dropped; skipped, as load() would, the dashboard showed the state from before. Also on pull down: something is expected to change, so the refresh goes back to once a minute.
    func reload(app: AppModel) async {
        unchanged = 0
        await fetch(app: app)
    }

    func expect(username: String?) {
        expectedUsername = username
    }

    /// Usernames are matched without regard to case, as the site's sign-in does.
    nonisolated static func belongs(_ dashboard: Dashboard, to username: String) -> Bool {
        dashboard.account.username.caseInsensitiveCompare(username) == .orderedSame
    }

    private func fetch(app: AppModel) async {
        guard app.session == .signedIn else { return }
        generation += 1
        let generation = self.generation
        isLoading = true
        slow.begin()
        defer {
            if generation == self.generation {
                isLoading = false
                slow.end()
            }
        }

        do {
            var fresh = try await app.account.dashboard()
            var attempts = 0
            while let expected = expectedUsername, !Self.belongs(fresh, to: expected),
                  attempts < Self.mismatchRetries {
                attempts += 1
                OfflineStore.remove(.dashboard)
                try await Task.sleep(for: .seconds(Double(attempts)))
                guard generation == self.generation, app.session == .signedIn else { return }
                fresh = try await app.account.dashboard()
            }
            guard generation == self.generation, app.session == .signedIn else { return }
            if let expected = expectedUsername {
                guard Self.belongs(fresh, to: expected) else {
                    // Nothing shown, nothing kept, and the next refresh checks again.
                    OfflineStore.remove(.dashboard)
                    error = .unavailable("signed in as someone else")
                    return
                }
                expectedUsername = nil
            }
            unchanged = fresh == data ? unchanged + 1 : 0
            data = fresh
            MessageStore.noteOwner(fresh.account.uuid)
            updatedAt = Date()
            error = nil
            failures = 0
            app.gameCenter.report(fresh)
            app.dashboardUpdated()
        } catch let failure as AccountError {
            // The screen left or the app went to the back: not a failure to show.
            guard generation == self.generation, !Task.isCancelled else { return }
            if failure == .signedOut { app.observe(.unsure) }
            error = failure
            failures += 1
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            self.error = .network
            failures += 1
        }
    }

    private(set) var isClaimingDaily = false

    /// Shows the answer at once (the streak, the balance), then asks for the whole dashboard so what is kept for offline has it too. Returns the claim, or throws why it failed.
    @discardableResult
    func claimDaily(app: AppModel) async throws -> DailyClaim {
        // A second tap is not an error to show.
        guard !isClaimingDaily else { throw CancellationError() }
        guard app.session == .signedIn else { throw AccountError.signedOut }
        isClaimingDaily = true
        defer { isClaimingDaily = false }
        let account = data?.account.uuid
        let claim = try await app.account.claimDailyReward()
        PushNotifications.shared.dailyClaimed()
        // Signed out meanwhile: not this account's to show. A refresh sent before the claim isn't a reason to drop it: its answer is older and the reload below replaces it.
        guard app.session == .signedIn, data?.account.uuid == account else { return claim }
        if var shown = data {
            shown.daily = claim.daily
            if let peppers = claim.peppers { shown.peppers = peppers }
            data = shown
            updatedAt = Date()
        }
        await reload(app: app)
        return claim
    }

    /// The balance a gift left, at once, then the whole dashboard, as claimDaily.
    func received(peppers: Int?, app: AppModel) async {
        if let peppers, var shown = data {
            shown.peppers = peppers
            data = shown
        }
        await reload(app: app)
    }

    func reset() {
        generation += 1
        unchanged = 0
        failures = 0
        expectedUsername = nil
        isLoading = false
        slow.end()
        data = nil
        updatedAt = nil
        error = nil
    }
}
