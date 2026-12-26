import Foundation

/// The site's announcements, read from its public API one post at a time as the player scrolls, and whether anything was posted since the player last looked.
/// What the player has seen is kept on the device: the newest post's id when the feed last opened (Preferences.updatesSeenKey). The first time, the newest counts as seen, as the site starts a new account with everything read: the bell is for what is posted from then on.
@MainActor
@Observable
final class UpdatesModel {
    private(set) var posts: [Announcement] = []
    /// Nil until the site has said.
    private(set) var total: Int?
    private(set) var nextPage = 0
    /// Bumped by every answer the feed takes: the end of the feed asks for the next post again each time while on screen.
    private(set) var loads = 0
    private(set) var isLoading = false
    /// Nil once one succeeds.
    private(set) var error: AccountError?
    /// The bell's dot.
    private(set) var unread = 0

    /// When the feed opened: the ones above are marked New.
    private var seenWhenOpened: String?
    private var unreadWhenOpened = 0

    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var checkedAt: Date?
    @ObservationIgnored private var isChecking = false
    /// While both are the same, the count is too and isn't asked for again.
    @ObservationIgnored private var counted: (newest: String, seen: String, unread: Int)?
    /// Only the answers to the newest read's requests are kept.
    @ObservationIgnored private var generation = 0

    private var lastSeen: String? {
        get { UserDefaults.standard.string(forKey: Preferences.updatesSeenKey) }
        set { UserDefaults.standard.set(newValue, forKey: Preferences.updatesSeenKey) }
    }

    var hasMore: Bool {
        guard let total else { return false }
        return nextPage < total
    }

    var newCount: Int {
        Self.newCount(ids: posts.map(\.id), seen: seenWhenOpened, unread: unreadWhenOpened)
    }

    // MARK: - The bell

    /// At most every `maxAge` seconds: the site caches the answer for ten minutes anyway.
    func check(app: AppModel, maxAge: TimeInterval = 0) async {
        if checkedAt?.isFresh(for: maxAge) == true { return }
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let generation = self.generation

        guard let newest = try? await app.account.announcement(), generation == self.generation else { return }
        checkedAt = Date()
        guard let latest = newest.post else {
            unread = 0
            return
        }
        guard let seen = lastSeen else {
            lastSeen = latest.id
            unread = 0
            return
        }
        guard latest.id != seen else {
            unread = 0
            return
        }
        if let counted, counted.newest == latest.id, counted.seen == seen {
            unread = counted.unread
            return
        }
        // Where it now sits.
        let reply = try? await app.account.announcement(id: seen)
        guard lastSeen == seen, generation == self.generation else { return }
        unread = Self.unread(newest: latest.id, seen: seen, seenAt: reply.flatMap { $0.post == nil ? nil : $0.page })
        // Not a guess made because the site couldn't be asked.
        if reply != nil { counted = (latest.id, seen, unread) }
    }

    /// Given the newest post's id, the newest they had seen, and how many posts are newer than that one (nil when it has been taken down).
    nonisolated static func unread(newest: String?, seen: String?, seenAt: Int?) -> Int {
        guard let newest, let seen, newest != seen else { return 0 }
        guard let seenAt else { return 1 }
        return max(1, seenAt)
    }

    /// The ones above the newest the player had seen. Until the feed is read down to that one (or if it was taken down), as many as the bell counted, and at least the newest.
    nonisolated static func newCount(ids: [String], seen: String?, unread: Int) -> Int {
        guard let seen, !ids.isEmpty else { return 0 }
        if let index = ids.firstIndex(of: seen) { return index }
        return min(ids.count, max(1, unread))
    }

    /// The newest post opened by itself (a link, a notification) is read, if it is the only new one.
    func opened(_ id: String, app: AppModel) async {
        // Posted since the bell last asked, as one whose notification was tapped usually is.
        if counted?.newest != id {
            guard await loadEnded({ isChecking }) else { return }
            await check(app: app, maxAge: 60)
        }
        guard unread == 1, counted?.newest == id else { return }
        lastSeen = id
        unread = 0
    }

    // MARK: - The feed

    /// Read from the top, unless that was a few minutes ago and nothing new came since. Coming back from a profile opened from a post keeps the place.
    func open(app: AppModel) async {
        if error == nil, unread == 0, !posts.isEmpty, loadedAt?.isFresh(for: 300) == true { return }
        seenWhenOpened = lastSeen
        unreadWhenOpened = unread
        await refresh(app: app)
    }

    /// As it opens and pulled down (`fresh`, past the site's cache). Opening it reads the newest post: the bell goes quiet until the next.
    func refresh(app: AppModel, fresh: Bool = false) async {
        generation += 1
        let generation = self.generation
        isLoading = true
        error = nil
        defer {
            if generation == self.generation { isLoading = false }
        }

        do {
            let reply = try await app.account.announcement(fresh: fresh)
            guard generation == self.generation else { return }
            posts = reply.post.map { [$0] } ?? []
            total = reply.post == nil ? 0 : reply.total
            nextPage = 1
            loadedAt = Date()
            if let newest = reply.post { lastSeen = newest.id }
            unread = 0
            loads += 1
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            self.error = error as? AccountError ?? .network
        }
    }

    /// What has been seen is the device's (lastSeen) and stays.
    func reset() {
        generation += 1
        posts = []
        total = nil
        nextPage = 0
        isLoading = false
        error = nil
        unread = 0
        seenWhenOpened = nil
        unreadWhenOpened = 0
        loadedAt = nil
        checkedAt = nil
        counted = nil
    }

    func loadMore(app: AppModel) async {
        guard hasMore, !isLoading else { return }
        let generation = self.generation
        let page = nextPage
        isLoading = true
        error = nil
        defer {
            if generation == self.generation { isLoading = false }
        }

        do {
            let reply = try await app.account.announcement(page: page)
            guard generation == self.generation else { return }
            nextPage = page + 1
            if let post = reply.post {
                total = reply.total
                // Something posted since the feed was read moves every post down one: this one is already showing.
                if !posts.contains(where: { $0.id == post.id }) { posts.append(post) }
            } else {
                // Some were taken down meanwhile.
                total = page
            }
            loads += 1
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            self.error = error as? AccountError ?? .network
        }
    }
}
