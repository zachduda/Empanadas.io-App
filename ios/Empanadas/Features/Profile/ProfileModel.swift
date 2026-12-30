import SwiftUI

/// Every tab's navigation stack shows these (profileDestinations()), so a profile can be opened from a profile wherever it is.
enum ProfileRoute: Hashable {
    /// The name is the title until the profile loads.
    case player(id: String?, name: String?)
    case findFriends
}

extension View {
    /// Messages too (messagesDestinations()): a friend's profile has a Message button, and a conversation a View Profile.
    func profileDestinations() -> some View {
        navigationDestination(for: ProfileRoute.self) { route in
            switch route {
            case .player(let id, let name): ProfileView(id: id, name: name)
            case .findFriends: FindFriendsView()
            }
        }
        .messagesDestinations()
    }
}

@MainActor
@Observable
final class ProfileModel {
    let id: String?
    private(set) var profile: PlayerProfile?
    private(set) var updatedAt: Date?
    private(set) var isLoading = false
    private(set) var error: AccountError?
    /// The profile id a change is being sent for, or "bio". Buttons wait while one is.
    private(set) var working: String?
    var actionError: String?
    var needsCaptcha = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var stale = false
    private let slow = SlowRefresh()
    var isSlow: Bool { slow.isSlow }

    init(id: String?) {
        self.id = id.flatMap { $0.isEmpty ? nil : $0 }
        if let id = self.id {
            if let kept = ProfileCache.entry(for: id) {
                profile = kept.profile
                updatedAt = kept.readAt
            }
        } else if let saved = OfflineStore.load(PlayerProfile.self, .profile) {
            profile = saved.value
            updatedAt = saved.savedAt
        }
    }

    /// No such player, or one who deactivated their account.
    var isMissing: Bool {
        error == .unavailable("not_found")
    }

    /// The next load asks again however fresh: the player went to change something on the site.
    func invalidate() {
        stale = true
    }

    func load(app: AppModel, maxAge: TimeInterval = 0) async {
        if !stale, error == nil, updatedAt?.isFresh(for: maxAge) == true { return }
        if isLoading {
            let before = updatedAt
            guard await loadEnded({ isLoading }), updatedAt == before, error == nil else { return }
        }
        await fetch(app: app)
    }

    /// Asks even while a request is under way, whose answer is then dropped: a load started as the screen opened (My Profile opens with the saved copy, so its buttons work at once) was sent before a change.
    private func fetch(app: AppModel) async {
        generation += 1
        stale = false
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
            let fresh = try await app.account.profile(id: id)
            guard generation == self.generation, app.session == .signedIn else { return }
            profile = fresh
            updatedAt = Date()
            error = nil
            if let id { ProfileCache.keep(fresh, for: id) }
            if fresh.isSelf, let friends = fresh.friends {
                Spotlight.show(.friend, friends.accepted.map { .init(playerID: $0.playerID, name: $0.username) },
                               complete: friends.total <= friends.accepted.count)
            }
        } catch let failure as AccountError {
            guard generation == self.generation, !Task.isCancelled else { return }
            if failure == .signedOut { app.observe(.unsure) }
            error = failure
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            self.error = .network
        }
    }

    // MARK: - Friends

    func addFriend(_ playerID: String, app: AppModel) async {
        await perform(playerID, app: app, haptic: "success") {
            try await app.account.addFriend(playerID)
        }
    }

    func answer(_ playerID: String, accept: Bool, app: AppModel) async {
        await perform(playerID, app: app, haptic: accept ? "success" : "light") {
            try await app.account.answerFriendRequest(from: playerID, accept: accept)
            PushNotifications.shared.friendRequestAnswered(from: playerID)
        }
    }

    func remove(_ playerID: String, app: AppModel) async {
        await perform(playerID, app: app, haptic: "light") {
            try await app.account.removeFriend(playerID)
        }
    }

    /// Shows the new status at once and reads the profile again behind it, so the editor closes as soon as it is saved.
    func saveBio(_ text: String, app: AppModel) async -> Bool {
        guard working == nil else { return false }
        working = "bio"
        defer { working = nil }
        do {
            try await app.account.updateBio(text)
            Haptics.play("success")
            let line = AccountAPI.bioLine(text)
            profile?.player.bio = line.isEmpty ? nil : line
            Task { await fetch(app: app) }
            return true
        } catch {
            report(error, app: app)
            return false
        }
    }

    @discardableResult
    private func perform(_ key: String, app: AppModel, haptic: String,
                         _ change: () async throws -> Void) async -> Bool {
        guard working == nil else { return false }
        working = key
        defer { working = nil }
        do {
            try await change()
            Haptics.play(haptic)
            // Empties ProfileCache: this profile is read again below, the others when next opened.
            app.friendsChanged()
            await fetch(app: app)
            return true
        } catch {
            report(error, app: app)
            return false
        }
    }

    private func report(_ error: Error, app: AppModel) {
        Haptics.play("error")
        switch error as? AccountError {
        case .signedOut?:
            app.observe(.unsure)
        case .needsCaptcha?:
            needsCaptcha = true
        case let error?:
            actionError = error.localizedDescription
        case nil:
            actionError = AccountError.network.localizedDescription
        }
    }
}
