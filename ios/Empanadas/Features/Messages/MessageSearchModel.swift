import Foundation
import SwiftUI

/// Search Messages, above the inbox: the site's results for what it can read
/// (AccountAPI.searchMessages), with the encrypted conversations this device
/// opened (MessageSearchIndex), newest first. A search walks each encrypted
/// conversation the site names back a page at a time, so all of it can be
/// found here, then keeps up with what came since.
@MainActor
@Observable
final class MessageSearchModel {
    struct Hit: Identifiable, Equatable {
        var id: Int { message.id }
        let person: MessagePerson
        let message: DirectMessage
        /// Encrypted, found on this device.
        let onDevice: Bool
    }

    var query = ""
    /// What the results are for.
    private(set) var searched = ""
    private(set) var hits: [Hit] = []
    private(set) var isSearching = false
    private(set) var isLoadingMore = false
    private(set) var hasMore = false
    private(set) var tooShort = false
    private(set) var offline = false
    /// Still walking encrypted conversations back: more may turn up.
    private(set) var indexing = false
    private(set) var unsearchable = 0
    @ObservationIgnored private var site: [Hit] = []
    @ObservationIgnored private var next: Int?
    @ObservationIgnored private var walking: Task<Void, Never>?
    @ObservationIgnored private var people: [Conversation] = []

    static let walkPause: Duration = .milliseconds(800)

    var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isActive: Bool { !trimmed.isEmpty }
    var terms: [String] { MessageSearchIndex.terms(searched) ?? [] }

    func search(app: AppModel, people: [Conversation]) async {
        self.people = people
        let q = trimmed
        guard MessageSearchIndex.terms(q) != nil else {
            hits = []
            searched = q
            return
        }
        isSearching = true
        defer { isSearching = false }
        var encrypted: [String] = []
        do {
            let answer = try await app.account.searchMessages(q)
            guard q == trimmed else { return }
            site = answer.results.map { Hit(person: $0.with, message: $0.message, onDevice: false) }
            next = answer.next
            hasMore = answer.hasMore
            tooShort = answer.tooShort
            offline = false
            encrypted = answer.encrypted
        } catch {
            guard !Task.isCancelled, q == trimmed else { return }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            site = []
            next = nil
            hasMore = false
            tooShort = false
            offline = true
        }
        searched = q
        merge()
        if !encrypted.isEmpty { walk(encrypted, app: app) }
    }

    func loadMore(app: AppModel) async {
        guard hasMore, !isLoadingMore, let before = next else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let q = searched
        guard let answer = try? await app.account.searchMessages(q, before: before), q == searched else { return }
        let known = Set(site.map(\.id))
        site += answer.results.filter { !known.contains($0.message.id) }.map { Hit(person: $0.with, message: $0.message, onDevice: false) }
        next = answer.next
        hasMore = answer.hasMore
        merge()
    }

    /// The site's results with those found here: here ones go with the site's
    /// page they fall in, so pages stay in order; offline, all of them.
    private func merge() {
        let floor = hasMore && !offline ? next ?? 0 : 0
        let found = MessageSearchIndex.search(searched, after: floor)
        unsearchable = found.unsearchable
        var seen = Set(site.map(\.id))
        var all = site
        for hit in found.hits where !seen.contains(hit.id) {
            seen.insert(hit.id)
            all.append(Hit(person: person(hit.player), message: DirectMessage(id: hit.id, fromMe: hit.fromMe, text: hit.text, sent: hit.sent),
                           onDevice: true))
        }
        hits = all.sorted { $0.id > $1.id }
    }

    private func person(_ player: String) -> MessagePerson {
        if let shown = people.first(where: { PlayerID.raw($0.with.playerID) == player }) { return shown.with }
        if let kept = MessageSearchIndex.person(player: player) { return MessagePerson(playerID: player, username: kept.username, pfp: kept.pfp) }
        return MessagePerson(playerID: player, username: "Player")
    }

    private func walk(_ players: [String], app: AppModel) {
        guard walking == nil else { return }
        let generation = MessageSearchIndex.generation
        walking = Task { [weak self] in
            for player in players {
                var at = MessageSearchIndex.progress(player: player)
                while !Task.isCancelled, generation == MessageSearchIndex.generation, app.isOnline {
                    self?.indexing = true
                    if at.done {
                        // Caught up with what came since it was walked.
                        let newest = MessageSearchIndex.newest(player: player)
                        if newest > 0 { _ = try? await app.account.thread(with: player, after: newest, peek: true) }
                        break
                    }
                    // peek: walked to search it, not opened, so one taken out of the inbox stays out of it.
                    guard let thread = try? await app.account.thread(with: player, before: at.before, peek: true) else { break }
                    guard generation == MessageSearchIndex.generation else { break }
                    let oldest = thread.messages.map(\.id).filter { $0 > 0 }.min()
                    at = (oldest, !thread.hasMore || oldest == nil)
                    MessageSearchIndex.setProgress(player: player, before: at.before, done: at.done)
                    self?.merge()
                    try? await Task.sleep(for: Self.walkPause)
                }
            }
            self?.indexing = false
            self?.walking = nil
            self?.merge()
        }
    }

    func stop() {
        walking?.cancel()
        walking = nil
        indexing = false
    }

    /// A result's words: around the first match, every match marked.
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
