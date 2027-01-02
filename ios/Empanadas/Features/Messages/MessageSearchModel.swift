import Foundation
import SwiftUI

/// The site's results for what it can read (AccountAPI.searchMessages) plus the encrypted conversations this device opened (MessageSearchIndex), newest first. Each encrypted conversation the site names is walked back a page at a time, so all of it can be found here, then kept up with what came since.
@MainActor
@Observable
final class MessageSearchModel {
    struct Hit: Identifiable, Equatable {
        var id: Int { message.id }
        let person: MessagePerson
        let message: DirectMessage
        let onDevice: Bool
        var group: MessageGroup?
        /// In a group, by name.
        var writer: String?
    }

    private(set) var searched = "" {
        didSet { if searched != oldValue { terms = MessageSearchIndex.terms(searched) ?? [] } }
    }
    private(set) var terms: [String] = []
    private(set) var hits: [Hit] = []
    private(set) var isSearching = false
    private(set) var isLoadingMore = false
    private(set) var moreFailed = false
    private(set) var hasMore = false
    private(set) var tooShort = false
    private(set) var offline = false
    /// More may turn up.
    private(set) var indexing = false
    private(set) var unsearchable = 0
    @ObservationIgnored private var site: [Hit] = []
    @ObservationIgnored private var next: Int?
    @ObservationIgnored private var walking: Task<Void, Never>?
    @ObservationIgnored private var people: [Conversation] = []
    @ObservationIgnored private var asked = ""
    /// Encrypted conversations still to walk, in order. One named while a walk is under way joins it rather than being dropped.
    @ObservationIgnored private var toWalk: [String] = []
    /// The latest merge's: an earlier one answering after it is dropped.
    @ObservationIgnored private var mergeTicket = 0

    static let walkPause: Duration = .milliseconds(800)

    static func trimmed(_ query: String) -> String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func search(_ q: String, app: AppModel, people: [Conversation]) async {
        self.people = people
        asked = q
        guard MessageSearchIndex.terms(q) != nil else {
            if !hits.isEmpty { hits = [] }
            site = []
            next = nil
            hasMore = false
            tooShort = false
            isSearching = false
            searched = q
            return
        }
        isSearching = true
        // Not an earlier one's end, while this one still looks.
        defer { if q == asked { isSearching = false } }
        var encrypted: [String] = []
        do {
            let answer = try await app.account.searchMessages(q)
            guard q == asked else { return }
            site = answer.results.map { Hit(person: $0.with, message: $0.message, onDevice: false) }
            next = answer.next
            hasMore = answer.hasMore
            tooShort = answer.tooShort
            offline = false
            encrypted = answer.encrypted
        } catch {
            guard !Task.isCancelled, q == asked else { return }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            site = []
            next = nil
            hasMore = false
            tooShort = false
            offline = true
        }
        searched = q
        moreFailed = false
        await merge()
        if !encrypted.isEmpty { walk(encrypted, app: app) }
    }

    func loadMore(app: AppModel) async {
        guard hasMore, !isLoadingMore, let before = next else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let q = searched
        moreFailed = false
        let answer: MessageSearch
        do {
            answer = try await app.account.searchMessages(q, before: before)
        } catch {
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            if q == searched, !(error is CancellationError) { moreFailed = true }
            return
        }
        guard q == searched else { return }
        let known = Set(site.map(\.id))
        site += answer.results.filter { !known.contains($0.message.id) }.map { Hit(person: $0.with, message: $0.message, onDevice: false) }
        next = answer.next
        hasMore = answer.hasMore
        await merge()
    }

    /// Here ones go with the site's page they fall in, so pages stay in order; offline, all of them.
    private func merge() async {
        mergeTicket += 1
        let ticket = mergeTicket
        let query = searched
        let floor = hasMore && !offline ? next ?? 0 : 0
        let found = await MessageSearchIndex.searchInBackground(query, after: floor)
        // A newer search or page has been asked for meanwhile: its merge will say.
        guard ticket == mergeTicket, query == searched else { return }
        if unsearchable != found.unsearchable { unsearchable = found.unsearchable }
        var seen = Set(site.map(\.id))
        var all = site
        for hit in found.hits where !seen.contains(hit.id) {
            seen.insert(hit.id)
            all.append(Hit(person: person(hit.player), message: DirectMessage(id: hit.id, fromMe: hit.fromMe, text: hit.text, sent: hit.sent),
                           onDevice: true, group: hit.sender.map { _ in group(hit.player) },
                           writer: hit.sender.flatMap { MessageSearchIndex.person(player: $0)?.username }))
        }
        all.sort { $0.id > $1.id }
        if all != hits { hits = all }
    }

    private func person(_ player: String) -> MessagePerson {
        if let shown = people.first(where: { PlayerID.raw($0.with.playerID) == player }) { return shown.with }
        if let kept = MessageSearchIndex.person(player: player) { return MessagePerson(playerID: player, username: kept.username, pfp: kept.pfp) }
        return MessagePerson(playerID: player, username: String(localized: "Player"))
    }

    private func group(_ id: String) -> MessageGroup {
        people.first { PlayerID.raw($0.with.playerID) == id }?.group ?? MessageGroup(id: id)
    }

    private func walk(_ players: [String], app: AppModel) {
        for player in players where !toWalk.contains(player) { toWalk.append(player) }
        guard walking == nil else { return }
        let generation = MessageSearchIndex.generation
        walking = Task { [weak self] in
            while !Task.isCancelled, Self.mayWalk(app), let player = self?.nextToWalk() {
                var at = MessageSearchIndex.progress(player: player)
                // Walked before it was noted how far up that reached: once more, as there may be gaps.
                if MessageSearchIndex.reached(player: player) == 0 { at = (nil, false) }
                var finished = false
                while !Task.isCancelled, generation == MessageSearchIndex.generation, Self.mayWalk(app) {
                    if self?.indexing == false { self?.indexing = true }
                    if at.done {
                        let reached = MessageSearchIndex.reached(player: player)
                        guard reached > 0, let thread = try? await app.account.thread(with: player, after: reached, peek: true),
                              generation == MessageSearchIndex.generation, let newest = thread.messages.map(\.id).max(), newest > reached else {
                            finished = true
                            break
                        }
                        MessageSearchIndex.setReached(player: player, newest)
                        await self?.merge()
                        guard thread.hasNewer else {
                            finished = true
                            break
                        }
                        try? await Task.sleep(for: Self.walkPause)
                        continue
                    }
                    guard let thread = try? await app.account.thread(with: player, before: at.before, peek: true) else { break }
                    guard generation == MessageSearchIndex.generation else { break }
                    let oldest = thread.messages.map(\.id).filter { $0 > 0 }.min()
                    if at.before == nil, let newest = thread.messages.map(\.id).max() { MessageSearchIndex.setReached(player: player, newest) }
                    at = (oldest, !thread.hasMore || oldest == nil)
                    MessageSearchIndex.setProgress(player: player, before: at.before, done: at.done)
                    await self?.merge()
                    try? await Task.sleep(for: Self.walkPause)
                }

                if !finished, !Task.isCancelled, generation == MessageSearchIndex.generation, !Self.mayWalk(app) {
                    self?.toWalk.insert(player, at: 0)
                    break
                }
            }

            guard !Task.isCancelled else { return }
            self?.indexing = false
            self?.walking = nil
            await self?.merge()
        }
    }

    private static func mayWalk(_ app: AppModel) -> Bool {
        app.isOnline && !app.isLowDataMode
    }

    private func nextToWalk() -> String? {
        toWalk.isEmpty ? nil : toWalk.removeFirst()
    }

    static func marked(_ text: String, terms: [String]) -> AttributedString {
        let chars = Array(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        var folded: [Character] = []
        var owner: [Int] = []
        for (i, ch) in chars.enumerated() {
            for f in MessageSearchIndex.fold(String(ch)) {
                folded.append(f)
                owner.append(i)
            }
        }
        var hit = [Bool](repeating: false, count: chars.count)
        for term in terms.map({ Array($0) }) where !term.isEmpty && term.count <= folded.count {
            var at = 0
            while at <= folded.count - term.count {
                if Array(folded[at..<(at + term.count)]) == term {
                    for j in at..<(at + term.count) { hit[owner[j]] = true }
                    at += term.count
                } else {
                    at += 1
                }
            }
        }
        let first = hit.firstIndex(of: true) ?? 0
        let start = first > 40 ? first - 30 : 0
        var out = AttributedString(start > 0 ? "\u{2026}" : "")
        var i = start
        while i < chars.count {
            var j = i
            while j < chars.count && hit[j] == hit[i] { j += 1 }
            var part = AttributedString(String(chars[i..<j]))
            if hit[i] {
                part.backgroundColor = Color.yellow.opacity(0.35)
                part.foregroundColor = .primary
            }
            out += part
            i = j
        }
        return out
    }
}
