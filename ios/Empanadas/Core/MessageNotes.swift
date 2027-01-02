import Foundation

/// Said under a message whose envelope and the site don't agree, or that has none.
enum MessageNote: Hashable {
    /// Plain text where encryption is on, as far as this device knows.
    case plain
    /// When its sender's device says it was sent, which isn't when the site does.
    case time(Date)
    /// Sent after one that shows below it.
    case order

    /// How far apart two clocks can be.
    static let drift: TimeInterval = 600
    /// Two said times this close are said once.
    private static let close: TimeInterval = 120

    /// `partner`: the other player, or the group whose `sender`s the messages name.
    static func all(in messages: [DirectMessage], encrypted: Bool, me: String?, partner: String) -> [Int: [MessageNote]] {
        var places: [UInt32: Int] = [:]
        if let me, messages.contains(where: { $0.stamp != nil }) {
            let group = messages.contains { $0.sender != nil } ? MessageCrypto.groupContext(partner) : nil
            for message in messages where message.kind == nil {
                guard let nonce = message.nonce else { continue }
                places[MessageCrypto.reference(MessageCrypto.Context(sender: message.fromMe ? me : message.sender ?? partner,
                                                                     recipient: group ?? (message.fromMe ? partner : me), nonce: nonce))] = message.id
            }
        }
        var out: [Int: [MessageNote]] = [:]
        for message in messages where message.kind == nil && !message.deleted && message.id > 0 {
            var notes: [MessageNote] = []
            if encrypted && !message.encrypted { notes.append(.plain) }
            if let stamp = message.stamp {
                if let sent = message.sent, abs(stamp.date.timeIntervalSince(sent)) > drift { notes.append(.time(stamp.date)) }
                if [stamp.own, stamp.other].contains(where: { $0 != 0 && places[$0] ?? 0 > message.id }) { notes.append(.order) }
            }
            if !notes.isEmpty { out[message.id] = notes }
        }
        return out
    }

    /// Whether this message's are said by the next one's too, which then says them for both.
    static func covers(_ next: [MessageNote], _ notes: [MessageNote]) -> Bool {
        notes.allSatisfy { note in
            next.contains {
                switch ($0, note) {
                case (.plain, .plain), (.order, .order): true
                case (.time(let next), .time(let own)): abs(next.timeIntervalSince(own)) <= close
                default: false
                }
            }
        }
    }
}
