import Foundation

/// Searches are asked for as the player types (FindFriendsView waits for a pause), and an answer for a search that has since changed is dropped.
@MainActor
@Observable
final class FindFriendsModel {
    var query = ""
    private(set) var results: [PlayerSearch.Result] = []
    private(set) var searched: String?
    private(set) var hasMore = false
    private(set) var isSearching = false
    private(set) var error: AccountError?
    /// The next page's; what is listed stays.
    private(set) var moreError: AccountError?
    /// Bumped as a search or a page ends: the end of the list asks for the next page if it is still on screen.
    private(set) var loads = 0
    /// Who asked to be friends. Nil until the site has said.
    private(set) var requests: [PlayerProfile.Friend]?
    private(set) var working: String?
    var actionError: String?
    var needsCaptcha = false

    @ObservationIgnored private var page = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var requestsAsked = 0
    /// Friends when the search was answered. One added or accepted since stays among the results, where it was tapped.
    private var friendIDs: Set<String> = []
    /// Typing a letter and taking it back, or returning to an earlier search, asks nothing.
    @ObservationIgnored private var kept: [String: (found: PlayerSearch, at: Date)] = [:]

    var term: String? { PlayerSearch.term(query) }
    var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The player's friends the search is for, listed above everyone else.
    func friends(in list: FriendsListModel) -> [PlayerProfile.Friend] {
        let below = Set(results.map(\.id)).subtracting(friendIDs)
        return list.friends.filter { !below.contains($0.id) }
    }

    /// Friends too if the friends list couldn't be searched for them.
    func others(besides list: FriendsListModel) -> [PlayerSearch.Result] {
        let listed = list.total == 0 || list.failed ? Set(list.friends.map(\.id)) : friendIDs
        return results.filter { !(friendIDs.contains($0.id) && listed.contains($0.id)) }
    }

    func search(app: AppModel) async {
        guard let term else {
            generation += 1
            results = []
            friendIDs = []
            searched = nil
            hasMore = false
            error = nil
            moreError = nil
            isSearching = false
            return
        }
        if term == searched && error == nil { return }

        if let hit = kept[term], hit.at.isFresh(for: CacheAge.search) {
            generation += 1
            show(hit.found, for: term)
            isSearching = false
            return
        }

        generation += 1
        let generation = self.generation
        isSearching = true
        // Left set after a cancel, the spinner stayed for good when the player typed a letter and took it back: the search for what was left had already been made, so nothing ran to clear it, and loadMore() never ran again.
        defer {
            if generation == self.generation {
                isSearching = false
                loads += 1
            }
        }
        do {
            let found = try await app.account.searchPlayers(term)
            guard generation == self.generation else { return }
            if kept.count >= 50 { kept = [:] }
            kept[term] = (found, Date())
            // The box can change before this request is cancelled.
            guard term == self.term else { return }
            show(found, for: term)
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            // Not the last search's players under a new name.
            results = []
            searched = nil
            hasMore = false
            moreError = nil
            self.error = failure(error, app: app)
        }
    }

    /// Pulled down: not from the searches kept.
    func searchAgain(app: AppModel) async {
        kept = [:]
        searched = nil
        await search(app: app)
    }

    private func show(_ found: PlayerSearch, for term: String) {
        results = found.results
        friendIDs = Self.friends(found)
        hasMore = found.hasMore
        page = 0
        searched = term
        error = nil
        moreError = nil
        loads += 1
    }

    func loadMore(app: AppModel) async {
        guard hasMore, !isSearching, let searched else { return }
        let generation = self.generation
        isSearching = true
        defer {
            if generation == self.generation { isSearching = false }
        }
        do {
            let found = try await app.account.searchPlayers(searched, page: page + 1)
            guard generation == self.generation else { return }
            let seen = Set(results.map(\.id))
            results += found.results.filter { !seen.contains($0.id) }
            friendIDs.formUnion(Self.friends(found).subtracting(seen))
            hasMore = found.hasMore
            page += 1
            loads += 1
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            moreError = failure(error, app: app)
        }
    }

    private static func friends(_ found: PlayerSearch) -> Set<String> {
        Set(found.results.filter { $0.relation == .friends }.map(\.id))
    }

    /// The end of the list asks again once it is back on screen.
    func retryMore() { moreError = nil }

    private func failure(_ error: Error, app: AppModel) -> AccountError {
        let failure = error as? AccountError ?? .network
        if failure == .signedOut { app.observe(.unsure) }
        return failure
    }

    // MARK: - Friends

    func add(_ result: PlayerSearch.Result, app: AppModel) async {
        await perform(result.playerID, becomes: .outgoing, app: app) {
            try await app.account.addFriend(result.playerID)
        }
    }

    func loadRequests(app: AppModel) async {
        requestsAsked += 1
        let asked = requestsAsked
        guard let friends = try? await app.account.profile().friends, asked == requestsAsked else { return }
        requests = friends.incoming
    }

    func answer(_ playerID: String, accept: Bool, app: AppModel) async {
        await perform(playerID, becomes: accept ? .friends : .stranger, haptic: accept ? "success" : "light", app: app) {
            try await app.account.answerFriendRequest(from: playerID, accept: accept)
            PushNotifications.shared.friendRequestAnswered(from: playerID)
            // A list asked for before this still has them.
            requestsAsked += 1
            requests?.removeAll { $0.playerID == playerID }
        }
    }

    /// Rather than searching again, which would move the list under the player's finger.
    private func perform(_ playerID: String, becomes relation: Relationship, haptic: String = "success", app: AppModel,
                         _ change: () async throws -> Void) async {
        guard working == nil else { return }
        working = playerID
        defer { working = nil }
        do {
            try await change()
            Haptics.play(haptic)
            if let index = results.firstIndex(where: { $0.playerID == playerID }) {
                results[index].relation = relation
            }
            // The searches kept say where the player stood before.
            kept = [:]
            app.friendsChanged()
        } catch {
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
}
