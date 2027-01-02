import Foundation

/// A reward sent from the site's admin (/v2/admin/rewards), as the dashboard lists it.
struct JeffGift: Decodable, Equatable, Identifiable, Sendable {
    struct Item: Decodable, Equatable, Sendable {
        var kind: String
        var amount: Int
        /// English, for a kind this version doesn't know.
        var siteLabel = ""
        /// Waits for the Spin game to take it.
        var isForSpin = false

        enum CodingKeys: String, CodingKey { case kind, amount, label, game }

        init(kind: String, amount: Int, siteLabel: String = "", isForSpin: Bool = false) {
            self.kind = kind
            self.amount = amount
            self.siteLabel = siteLabel
            self.isForSpin = isForSpin
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decode(String.self, forKey: .kind)
            amount = try c.decode(Int.self, forKey: .amount)
            siteLabel = c.lenient(.label, "")
            isForSpin = c.lenient(.game, "") == "spin"
        }

        var label: String {
            switch kind {
            case "peppers": amount == 1 ? String(localized: "Pepper") : String(localized: "Peppers")
            case "spins": amount == 1 ? String(localized: "Spin") : String(localized: "Spins")
            case "auto_spinners": amount == 1 ? String(localized: "Auto Spinner") : String(localized: "Auto Spinners")
            case "pumpkins": amount == 1 ? String(localized: "Pumpkin") : String(localized: "Pumpkins")
            default: siteLabel
            }
        }
    }

    private struct LenientItem: Decodable {
        let item: Item?

        init(from decoder: Decoder) throws {
            item = try? Item(from: decoder)
        }
    }

    var id: Int
    var title = ""
    var message = ""
    var items: [Item]

    enum CodingKeys: String, CodingKey { case id, title, message, items }

    init(id: Int, title: String = "", message: String = "", items: [Item]) {
        self.id = id
        self.title = title
        self.message = message
        self.items = items
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        title = c.lenient(.title, "")
        message = c.lenient(.message, "")
        items = c.lenient(.items, [LenientItem]()).compactMap(\.item).filter { $0.amount > 0 }
        if items.isEmpty {
            throw DecodingError.dataCorruptedError(forKey: .items, in: c, debugDescription: "nothing in it")
        }
    }

    var heading: String { title.isEmpty ? String(localized: "Jeff sent you a gift!") : title }
}

struct JeffGiftClaim: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        /// taken: on another device or the website. gone: turned off or over.
        case claimed, taken, gone
    }

    let outcome: Outcome
    /// The balance after it.
    var peppers: Int?
}

/// Which gift is up (JeffGiftView), one at a time. Only what the site just sent is offered, never a kept dashboard's.
@MainActor
@Observable
final class JeffGifts {
    enum Phase: Equatable {
        case offered, claiming, claimed, over(String), failed(String)
    }

    /// "Later" is until the next launch, or this long in an app left open.
    static let later: TimeInterval = 12 * 3600

    private(set) var shown: JeffGift?
    private(set) var phase = Phase.offered
    @ObservationIgnored private var waiting: [JeffGift] = []
    @ObservationIgnored private var settled: Set<Int> = []
    /// Claimed without hearing back: the site may have given it.
    @ObservationIgnored private var unheard: Set<Int> = []
    @ObservationIgnored private var putOff: [Int: Date] = [:]
    @ObservationIgnored private var following: Task<Void, Never>?

    func offer(_ gifts: [JeffGift], now: Date = Date()) {
        waiting = gifts.filter { gift in
            gift.id != shown?.id && !settled.contains(gift.id) && putOff[gift.id].map { $0 <= now } ?? true
        }
        if shown == nil, following == nil { next() }
    }

    private func next() {
        guard !waiting.isEmpty else { return }
        phase = .offered
        shown = waiting.removeFirst()
    }

    func close(now: Date = Date()) {
        guard let gift = shown else { return }
        switch phase {
        case .claiming: return
        case .offered, .failed: putOff[gift.id] = now.addingTimeInterval(Self.later)
        case .claimed, .over: break
        }
        shown = nil
        guard !waiting.isEmpty else { return }
        // Once this one has left the screen.
        following = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            following = nil
            if shown == nil { next() }
        }
    }

    func claim(app: AppModel) async {
        guard let gift = shown else { return }
        switch phase {
        case .offered, .failed: phase = .claiming
        case .claiming, .claimed, .over: return
        }
        do {
            let claim = try await app.account.claimGift(gift.id)
            guard shown?.id == gift.id, app.session == .signedIn else { return }
            settled.insert(gift.id)
            switch claim.outcome {
            case .claimed: phase = .claimed
            case .taken: phase = unheard.contains(gift.id) ? .claimed : .over(String(localized: "You already have this one."))
            case .gone: phase = .over(String(localized: "This one isn't available anymore."))
            }
            if claim.outcome != .gone { await app.dashboard.received(peppers: claim.peppers, app: app) }
        } catch {
            guard shown?.id == gift.id else { return }
            if AccountError.isOutage(error) { unheard.insert(gift.id) }
            if (error as? AccountError) == .signedOut { app.observe(.unsure) }
            phase = .failed(error.localizedDescription)
        }
    }

    func reset() {
        following?.cancel()
        following = nil
        waiting = []
        settled = []
        unheard = []
        putOff = [:]
        shown = nil
        phase = .offered
    }
}
