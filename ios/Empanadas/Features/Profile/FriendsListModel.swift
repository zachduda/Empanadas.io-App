import Foundation

/// Your Friends on Find Friends. The dashboard's ten show at once (everyone, for most players); past them the site sends a page at a time.
@MainActor
@Observable
final class FriendsListModel {
    struct Ask: Equatable {
        let query: String
        let onlineFirst: Bool
        /// Bumped to ask again for the same.
        let round: Int
    }

    /// The next page is asked for with this many rows still to scroll to.
    static let ahead = 10
    static let onlineFirstKey = "friends.onlineFirst"

    var query = ""
    var onlineFirst: Bool = UserDefaults.standard.object(forKey: FriendsListModel.onlineFirstKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(onlineFirst, forKey: Self.onlineFirstKey) }
    }
    /// Not kept: left on, it would hide friends another day.
    var onlineOnly = false
    private(set) var friends: [PlayerProfile.Friend] = []
    private(set) var total = 0
    private(set) var online = 0
    private(set) var hasMore = false
    private(set) var failed = false
    private(set) var isLoading = false
    /// Bumped as a page ends: the end of the list asks for the next if it is still on screen.
    private(set) var loads = 0
    private var round = 0

    /// Everyone listed so far, to search while the site is asked.
    @ObservationIgnored private var known = PlayerProfile.Friends()
    /// `known` is all of them: searched and sorted here, without the site.
    @ObservationIgnored private var isComplete = false
    /// The dashboard lists them all, so its refresh is this list's too.
    @ObservationIgnored private var isWhole = false
    @ObservationIgnored private var isSavedCopy = false
    @ObservationIgnored private var refreshedAt: Date?
    /// What `friends` is the site's answer to.
    @ObservationIgnored private var answered: Ask?
    @ObservationIgnored private var asking: Ask?
    @ObservationIgnored private var page = 0
    @ObservationIgnored private var at = 0
    @ObservationIgnored private var generation = 0

    var ask: Ask {
        Ask(query: trimmed, onlineFirst: onlineFirst || isFiltered, round: round)
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isFiltered: Bool { onlineOnly && trimmed.isEmpty }

    var shown: [PlayerProfile.Friend] { isFiltered ? friends.filter { $0.state == "online" } : friends }

    /// Whoever is online comes first, so nobody after the first friend offline is.
    var hasMoreToShow: Bool {
        guard isFiltered, answered == ask, let last = friends.last else { return hasMore }
        return hasMore && ["online", "idle"].contains(last.state)
    }

    /// As the dashboard is read. Pages already loaded stay unless how many friends there are has changed.
    func show(_ top: Dashboard.Friends) {
        let whole = top.list.count >= top.total
        let changed = top.total != total
        let isFirst = known.list.isEmpty
        total = top.total
        online = top.online
        isWhole = whole
        guard whole || changed || isFirst else { return }
        known.list = top.list.map(PlayerProfile.Friend.init)
        isComplete = whole
        startOver()
        if !isFirst { round += 1 }
    }

    func load(app: AppModel) async {
        let ask = self.ask
        if total == 0 || answered == ask || isLoading && asking == ask { return }
        startOver()
        guard !isComplete else { return }
        await fetch(ask, page: 0, after: ask.query.isEmpty ? .zero : .milliseconds(350), app: app)
    }

    func isNearEnd(_ friend: PlayerProfile.Friend) -> Bool {
        hasMoreToShow && shown.suffix(Self.ahead).contains { $0.id == friend.id }
    }

    func loadMore(app: AppModel) async {
        guard hasMore, !failed, !isLoading else { return }
        await fetch(ask, page: answered == ask ? page + 1 : 0, app: app)
    }

    func retryMore() { failed = false }

    /// A minute for each page there is to ask for, up to five.
    var refreshInterval: TimeInterval { CacheAge.dashboard * Double(min(page + 1, 5)) }

    /// Who is online now: the pages listed are asked for again and take their place together. One that fails leaves them as they are.
    func refresh(app: AppModel, maxAge: TimeInterval = 0) async {
        guard app.isOnline, !isWhole, !isLoading, refreshedAt?.isFresh(for: maxAge) != true else { return }
        let ask = self.ask
        let everyone = isComplete
        guard everyone || answered == ask else {
            if failed { round += 1 }
            return
        }
        generation += 1
        let generation = self.generation
        isLoading = true
        asking = ask
        defer {
            if generation == self.generation {
                isLoading = false
                loads += 1
            }
        }
        do {
            var fresh: [PlayerProfile.Friend] = []
            var seen: Set<String> = []
            var next = 0
            var at = 0
            var found: FriendsPage
            repeat {
                found = try await app.account.friends(matching: everyone ? "" : ask.query, onlineFirst: ask.onlineFirst, page: next, at: at)
                guard generation == self.generation, ask == self.ask else { return }
                fresh += found.friends.filter { seen.insert($0.id).inserted }
                at = found.at
                next += 1
            } while found.hasMore && (everyone || next <= page)

            total = found.total
            online = found.online
            self.at = at
            page = next - 1
            isSavedCopy = false
            refreshedAt = Date()
            if everyone {
                // One who came online between two pages moved to a page already read.
                know(fresh, over: fresh.count < total ? known.list : [])
                isComplete = known.list.count >= total
                showKnown()
                if !isComplete { answered = nil }
            } else {
                know(fresh, over: known.list)
                friends = fresh
                hasMore = found.hasMore
                completeIfAll(ask)
            }
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            if error as? AccountError == .signedOut { app.observe(.unsure) }
        }
    }

    func reconnected() {
        if isSavedCopy {
            isSavedCopy = false
            isComplete = false
            round += 1
        }
        failed = false
    }

    /// Who is known already, until the site answers. A request under way is dropped.
    private func startOver() {
        generation += 1
        isLoading = false
        answered = nil
        failed = false
        showKnown()
    }

    private func showKnown() {
        friends = known.accepted(matching: query, onlineFirst: ask.onlineFirst)
        hasMore = !isComplete
    }

    private func fetch(_ ask: Ask, page: Int, after pause: Duration = .zero, app: AppModel) async {
        generation += 1
        let generation = self.generation
        isLoading = true
        asking = ask
        defer {
            if generation == self.generation {
                isLoading = false
                loads += 1
            }
        }
        do {
            if pause > .zero { try await Task.sleep(for: pause) }
            guard app.isOnline else { throw AccountError.network }
            let found = try await app.account.friends(matching: ask.query, onlineFirst: ask.onlineFirst, page: page, at: page == 0 ? 0 : at)
            guard generation == self.generation, ask == self.ask else { return }
            let before = page == 0 ? [] : friends
            let seen = Set(before.map(\.id))
            friends = before + found.friends.filter { !seen.contains($0.id) }
            know(found.friends, over: known.list)
            total = found.total
            online = found.online
            hasMore = found.hasMore
            at = found.at
            self.page = page
            answered = ask
            if page == 0 { refreshedAt = Date() }
            completeIfAll(ask)
            if !app.isLowDataMode { ImageStore.shared.warm(found.friends.compactMap(\.pictureURL)) }
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            let failure = error as? AccountError ?? .network
            if failure == .signedOut { app.observe(.unsure) }
            // A site from before friends.php.
            if failure == .unavailable("HTTP 404"), let all = try? await app.account.profile().friends {
                guard generation == self.generation else { return }
                know(all.accepted, over: [])
                isComplete = true
            } else if page == 0, let saved = OfflineStore.load(PlayerProfile.self, .profile)?.value.friends {
                guard generation == self.generation else { return }
                // Whoever was online then may not be now.
                know(known.list, over: saved.accepted.map(\.withoutPresence))
                isComplete = known.list.count >= total
                isSavedCopy = true
            }
            if page == 0 || isComplete { showKnown() }
            failed = !isComplete
        }
    }

    private func completeIfAll(_ ask: Ask) {
        guard ask.query.isEmpty, !hasMore, friends.count >= total else { return }
        known.list = friends
        isComplete = true
    }

    private func know(_ fresh: [PlayerProfile.Friend], over older: [PlayerProfile.Friend]) {
        let ids = Set(fresh.map(\.id))
        known.list = fresh + older.filter { !ids.contains($0.id) }
    }
}
