import Foundation

@MainActor
@Observable
final class SettingsModel {
    private(set) var snapshot: AccountSnapshot?
    private(set) var updatedAt: Date?
    private(set) var isLoading = false
    private(set) var loadError: AccountError?

    /// Each field being saved: only its own row waits, and a change to another goes at once.
    private(set) var savingFields: Set<String> = []
    var isSaving: Bool { !savingFields.isEmpty }
    func isSaving(_ field: String) -> Bool { savingFields.contains(field) }
    var saveError: String?
    var needsCaptcha = false
    var needsConfirmation = false

    @ObservationIgnored private var generation = 0
    /// Moves as each save starts and ends: an answer asked for before may not have it.
    @ObservationIgnored private(set) var changes = 0
    @ObservationIgnored private var invalidated = 0
    /// `invalidated` as the answer showing was asked for.
    @ObservationIgnored private var answered = 0
    private let slow = SlowRefresh()
    var isSlow: Bool { slow.isSlow }

    init() {
        if let saved = OfflineStore.load(AccountSnapshot.self, .settings) {
            snapshot = saved.value
            updatedAt = saved.savedAt
        }
    }

    /// Skips the request when this session's last answer is younger than `maxAge`. The copy saved last time never counts: it has no token.
    func load(app: AppModel, maxAge: TimeInterval = 0) async {
        if isFresh(maxAge) { return }
        // One at a time: a second would end the first's spinner when it finished first.
        if isLoading {
            let before = updatedAt
            guard await loadEnded({ isLoading }), updatedAt == before, loadError == nil else { return }
        }
        let generation = self.generation
        let changes = self.changes
        let invalidated = self.invalidated
        isLoading = true
        slow.begin()
        defer {
            if generation == self.generation {
                isLoading = false
                slow.end()
            }
        }
        do {
            let fresh = try await app.account.snapshot()
            guard generation == self.generation, app.session == .signedIn else { return }
            var next = fresh
            let overtaken = changes != self.changes || isSaving
            if overtaken, let current = snapshot { next.settings = current.settings }
            snapshot = next
            updatedAt = Date()
            answered = invalidated
            loadError = nil
            if !overtaken { app.theme = fresh.settings.theme }
        } catch let error as AccountError {
            guard generation == self.generation, !Task.isCancelled else { return }
            if error == .signedOut { app.observe(.unsure) }
            loadError = error
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            loadError = .network
        }
    }

    /// The next load asks again however fresh: the player went to change something on the site.
    func invalidate() {
        invalidated += 1
    }

    func isFresh(_ maxAge: TimeInterval) -> Bool {
        guard loadError == nil, answered == invalidated, snapshot?.csrf.isEmpty == false else { return false }
        return updatedAt?.isFresh(for: maxAge) == true
    }

    /// An answer the app read for itself (AppModel.refreshTheme): the screen takes it rather than ask again.
    /// False when a save overtook it.
    @discardableResult
    func adopt(_ fresh: AccountSnapshot, since changes: Int? = nil) -> Bool {
        guard savingFields.isEmpty, changes == nil || changes == self.changes else { return false }
        snapshot = fresh
        updatedAt = Date()
        loadError = nil
        return true
    }

    func reset() {
        generation += 1
        snapshot = nil
        updatedAt = nil
        isLoading = false
        slow.end()
        loadError = nil
        savingFields = []
        saveError = nil
        needsCaptcha = false
        needsConfirmation = false
    }

    func value(_ keyPath: KeyPath<AccountSettings, Int>) -> Int {
        snapshot?.settings[keyPath: keyPath] ?? 0
    }

    func set(_ keyPath: WritableKeyPath<AccountSettings, Int>, field: String, to value: Int, app: AppModel) async {
        guard let current = snapshot?.settings[keyPath: keyPath], current != value, !savingFields.contains(field) else { return }
        snapshot?.settings[keyPath: keyPath] = value
        savingFields.insert(field)
        changes += 1
        defer {
            savingFields.remove(field)
            changes += 1
        }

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

    static let deleteField = "delete_account"

    func deleteAccount(confirmation: String, app: AppModel) async -> Bool {
        guard savingFields.isEmpty else { return false }
        savingFields.insert(Self.deleteField)
        defer { savingFields.remove(Self.deleteField) }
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
        case .needsConfirmation?:
            needsConfirmation = true
        case let error?:
            saveError = error.localizedDescription
        case nil:
            saveError = AccountError.network.localizedDescription
        }
    }
}
