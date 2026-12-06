import Foundation

/// The account's settings as the site has them, and one change at a time going back to it. A control only shows a value the site accepted: a failed change is put back. Opens with the copy AccountAPI saved last time (OfflineStore), which has no csrf token; withFreshToken fetches one before anything is changed.
@MainActor
@Observable
final class SettingsModel {
    private(set) var snapshot: AccountSnapshot?
    private(set) var updatedAt: Date?
    private(set) var isLoading = false
    private(set) var loadError: AccountError?
    /// Every control waits while one is saving: the site takes one change at a time (update_account() refuses while `active`).
    private(set) var savingField: String?
    var saveError: String?
    var needsCaptcha = false
    /// Bumped by reset(), as DashboardModel's: an answer asked for before a sign-out is the last account's.
    @ObservationIgnored private var generation = 0

    init() {
        if let saved = OfflineStore.load(AccountSnapshot.self, .settings) {
            snapshot = saved.value
            updatedAt = saved.savedAt
        }
    }

    /// Skips the request when this session's last answer is younger than `maxAge`. The copy saved last time never counts: it has no token.
    func load(app: AppModel, maxAge: TimeInterval = 0) async {
        if isFresh(maxAge) { return }
        let generation = self.generation
        isLoading = true
        defer {
            if generation == self.generation { isLoading = false }
        }
        do {
            let fresh = try await app.account.snapshot()
            guard generation == self.generation, app.session == .signedIn else { return }
            snapshot = fresh
            updatedAt = Date()
            loadError = nil
            app.theme = fresh.settings.theme
        } catch let error as AccountError {
            guard generation == self.generation, !Task.isCancelled else { return }
            if error == .signedOut { app.observe(.unsure) }
            loadError = error
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            loadError = .network
        }
    }

    func isFresh(_ maxAge: TimeInterval) -> Bool {
        guard loadError == nil, snapshot?.csrf.isEmpty == false, let updatedAt else { return false }
        return Date().timeIntervalSince(updatedAt) < maxAge
    }

    /// An answer the app read for itself (AppModel.refreshTheme): the screen takes it rather than ask again.
    func adopt(_ fresh: AccountSnapshot) {
        guard savingField == nil else { return }
        snapshot = fresh
        updatedAt = Date()
        loadError = nil
    }

    func reset() {
        generation += 1
        snapshot = nil
        updatedAt = nil
        isLoading = false
        loadError = nil
        savingField = nil
        saveError = nil
        needsCaptcha = false
    }

    func value(_ keyPath: KeyPath<AccountSettings, Int>) -> Int {
        snapshot?.settings[keyPath: keyPath] ?? 0
    }

    func set(_ keyPath: WritableKeyPath<AccountSettings, Int>, field: String, to value: Int, app: AppModel) async {
        guard let current = snapshot?.settings[keyPath: keyPath], current != value, savingField == nil else { return }
        snapshot?.settings[keyPath: keyPath] = value
        savingField = field
        defer { savingField = nil }

        do {
            try await withFreshToken(app) { csrf in
                try await app.account.update(field, to: value, csrf: csrf)
            }
            if field == "theme" { app.theme = value }
        } catch {
            snapshot?.settings[keyPath: keyPath] = current
            report(error, app: app)
        }
    }

    func deleteAccount(confirmation: String, app: AppModel) async -> Bool {
        guard savingField == nil else { return false }
        savingField = "delete_account"
        defer { savingField = nil }
        do {
            try await withFreshToken(app) { csrf in
                try await app.account.deleteAccount(confirmation: confirmation, csrf: csrf)
            }
            return true
        } catch {
            report(error, app: app)
            return false
        }
    }

    /// The site clears its CSRF token after a mismatch (checkCsrf() in account_edit.php), for instance when the web account page was opened meanwhile. Fetch the current one and try once more. With no snapshot, one is fetched first, so deleting the account never depends on Settings having loaded.
    private func withFreshToken(_ app: AppModel, _ body: (String) async throws -> Void) async throws {
        if snapshot == nil || snapshot?.csrf.isEmpty == true {
            let fresh = try await app.account.snapshot()
            if snapshot == nil {
                snapshot = fresh
            } else {
                snapshot?.csrf = fresh.csrf
            }
            loadError = nil
        }
        guard let csrf = snapshot?.csrf, !csrf.isEmpty else { throw AccountError.unavailable("") }
        do {
            try await body(csrf)
        } catch AccountError.staleToken {
            let fresh = try await app.account.snapshot()
            snapshot?.csrf = fresh.csrf
            try await body(fresh.csrf)
        }
    }

    private func report(_ error: Error, app: AppModel) {
        switch error as? AccountError {
        case .signedOut?:
            app.observe(.unsure)
        case .needsCaptcha?:
            needsCaptcha = true
        case let error?:
            saveError = error.localizedDescription
        case nil:
            saveError = AccountError.network.localizedDescription
        }
    }
}
