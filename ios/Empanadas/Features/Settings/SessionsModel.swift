import Foundation

@MainActor
@Observable
final class SessionsModel {
    private(set) var data: AccountSessions?
    private(set) var isLoading = false
    private(set) var error: AccountError?
    private(set) var busy = false
    var notice: (title: String, message: String)?
    @ObservationIgnored private var generation = 0

    func refresh(app: AppModel) async {
        generation += 1
        let generation = self.generation
        isLoading = true
        defer {
            if generation == self.generation { isLoading = false }
        }
        do {
            let fresh = try await app.account.sessions()
            guard generation == self.generation else { return }
            data = fresh
            error = nil
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            let failure = error as? AccountError ?? .network
            if failure == .signedOut { app.observe(.unsure) }
            self.error = failure
        }
    }

    func signOut(_ session: AccountSession, app: AppModel) async {
        await perform(app) { try await app.account.signOutSession(session.id) }
    }

    func signOutEverywhere(includingApps apps: Bool, app: AppModel) async {
        let trusted = data?.trustedBrowsers ?? 0
        let done = await perform(app) { try await app.account.signOutEverywhere(includingApps: apps) }
        guard done else { return }
        notice = Self.signedOutNotice(includingApps: apps, keptApps: data?.hasOtherApps == true, trusted: trusted)
    }

    nonisolated static func signedOutNotice(includingApps apps: Bool, keptApps: Bool, trusted: Int) -> (title: String, message: String) {
        var message = apps ? String(localized: "Every other device will be signed out within the next 30 minutes.")
            : String(localized: "Every other browser will be signed out within the next 30 minutes.")
        if !apps && keptApps { message += " " + String(localized: "Your Empanadas.io apps are still signed in.") }
        if trusted > 0 { message += " " + String(localized: "Browsers that skipped your 2FA code will ask for it again.") }
        return (apps ? String(localized: "Signed Out Everywhere") : String(localized: "Browsers Signed Out"), message)
    }

    @discardableResult
    private func perform(_ app: AppModel, _ body: () async throws -> AccountSessions) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        generation += 1
        isLoading = false
        do {
            data = try await body()
            error = nil
            return true
        } catch {
            let failure = error as? AccountError ?? .network
            if failure == .signedOut { app.observe(.unsure) }
            notice = (String(localized: "Couldn't Sign Out"), Self.message(for: failure))
            Task { await refresh(app: app) }
            return false
        }
    }

    nonisolated static func message(for failure: AccountError) -> String {
        switch failure {
        case .network: String(localized: "Couldn't reach Empanadas.io. Check your connection and try again.")
        case .unavailable("not_found"): String(localized: "That session has already signed out.")
        case .unavailable("current"): String(localized: "To sign out this device, use Sign Out in Settings.")
        case .unavailable("tfa_required"): String(localized: "Open Two-Factor Authentication in Settings and enter your code, then try again.")
        default: failure.localizedDescription
        }
    }
}
