import CryptoKit
import Foundation

/// A photo as the site keeps it, sealed: docs/MESSAGES.md there. What opens it goes in its message's envelope (MessageCrypto.Photo).
enum MessagePhoto {
    /// At once, each in a message of its own.
    static let most = 10
    /// In one that moves, as every client makes them: one with more is refused, as drawing it could take minutes.
    static let mostFrames = 300

    private static let bound = Data("empanadas-dm/photo".utf8)

    struct Size: Equatable, Sendable {
        let width: Int
        let height: Int

        var isShown: Bool {
            (1...MessageCrypto.photoSide).contains(width) && (1...MessageCrypto.photoSide).contains(height)
        }
    }

    /// The longest picture that still fits what the site takes once sealed.
    static func room(maxBytes: Int?) -> Int {
        min(MessageCrypto.photoMax, max(0, maxBytes ?? .max) / MessageCrypto.photoPad * MessageCrypto.photoPad)
    }

    static func seal(_ picture: Data) throws -> (sealed: Data, photo: MessageCrypto.Photo) {
        guard let size = size(of: picture), size.isShown, picture.count <= MessageCrypto.photoMax else { throw MessageCrypto.Failure.badPayload }
        let key = SymmetricKey(size: .bits256)
        let pad = MessageCrypto.photoPad
        let plain = picture + Data(count: (picture.count + pad - 1) / pad * pad - picture.count)
        guard let sealed = try AES.GCM.seal(plain, using: key, authenticating: bound).combined else { throw MessageCrypto.Failure.badPayload }
        return (sealed, MessageCrypto.Photo(key: MessageCrypto.base64URL(key.withUnsafeBytes { Data($0) }),
                                            sha256: MessageCrypto.base64URL(Data(SHA256.hash(data: sealed))),
                                            bytes: picture.count, width: size.width, height: size.height))
    }

    /// The picture, or a throw for anything the sender didn't commit to. Never laxer than the site's dmPhotoOpen(): a photo it can't open can't be reported.
    static func open(_ sealed: Data, _ photo: MessageCrypto.Photo) throws -> Data {
        guard photo.isValid, MessageCrypto.base64URL(Data(SHA256.hash(data: sealed))) == photo.sha256,
              let key = MessageCrypto.data(base64URL: photo.key),
              let plain = try? AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: SymmetricKey(data: key), authenticating: bound),
              photo.bytes <= plain.count, plain.dropFirst(photo.bytes).allSatisfy({ $0 == 0 }) else { throw MessageCrypto.Failure.badPayload }
        let picture = Data(plain.prefix(photo.bytes))
        guard size(of: picture) == Size(width: photo.width, height: photo.height) else { throw MessageCrypto.Failure.badPayload }
        return picture
    }

    static func size(of picture: Data) -> Size? {
        jpegSize(picture) ?? film(picture)?.size
    }

    /// A WebP as a photo is only ever sent.
    struct Film: Sendable {
        let size: Size
        /// How often it plays, 0 for ever.
        var plays = 1
        /// Of one that moves: the first is all of it, each other goes over those before.
        var frames: [Frame] = []
    }

    struct Frame: Sendable {
        let x: Int
        let y: Int
        let size: Size
        /// In milliseconds.
        var delay: Int
        /// A whole file of its own.
        let webp: Data
    }

    /// One lossy frame, or several of one that moves, and nothing else. By its headers too.
    static func film(_ webp: Data) -> Film? {
        webp.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Film? in
            func short(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
            func three(_ at: Int) -> Int { short(at) | Int(bytes[at + 2]) << 16 }
            func long(_ at: Int) -> Int { short(at) | short(at + 2) << 16 }
            func named(_ at: Int, _ name: String) -> Bool { bytes[at..<at + 4].elementsEqual(name.utf8) }
            func frame(_ at: Int, _ end: Int) -> Size? {
                guard end - at >= 18, named(at, "VP8 "), long(at + 4) + (long(at + 4) & 1) == end - at - 8,
                      bytes[at + 8] & 1 == 0, bytes[at + 11] == 0x9D, bytes[at + 12] == 0x01, bytes[at + 13] == 0x2A else { return nil }
                return Size(width: short(at + 14) & 0x3FFF, height: short(at + 16) & 0x3FFF)
            }
            guard bytes.count >= 30, named(0, "RIFF"), named(8, "WEBP"), long(4) == bytes.count - 8 else { return nil }
            guard named(12, "VP8X") else { return frame(12, bytes.count).map { Film(size: $0) } }
            guard bytes.count >= 86, long(16) == 10, long(20) == 2, named(30, "ANIM"), long(34) == 6 else { return nil }
            var film = Film(size: Size(width: three(24) + 1, height: three(27) + 1), plays: short(42))
            var at = 44
            while at < bytes.count {
                guard film.frames.count < mostFrames, bytes.count - at >= 42, named(at, "ANMF"), bytes[at + 23] == 2 else { return nil }
                let end = at + 8 + long(at + 4), x = three(at + 8) * 2, y = three(at + 11) * 2
                guard end <= bytes.count, let size = frame(at + 24, end), size == Size(width: three(at + 14) + 1, height: three(at + 17) + 1),
                      x + size.width <= film.size.width, y + size.height <= film.size.height, at > 44 || size == film.size else { return nil }
                let alone = riff(Data("WEBP".utf8) + Data(bytes[(at + 24)..<end]))
                film.frames.append(Frame(x: x, y: y, size: size, delay: three(at + 20), webp: alone))
                at = end
            }
            return film
        }
    }

    /// The file film() reads.
    static func joined(_ film: Film) -> Data {
        var out = Data("WEBPVP8X".utf8)
        func add(_ value: Int, _ bytes: Int) { out.append(little(value, bytes)) }
        add(10, 4)
        add(2, 4)
        add(film.size.width - 1, 3)
        add(film.size.height - 1, 3)
        out.append(contentsOf: "ANIM".utf8)
        add(6, 4)
        add(0xFFFF_FFFF, 4)
        add(film.plays, 2)
        for frame in film.frames {
            out.append(contentsOf: "ANMF".utf8)
            add(frame.webp.count + 4, 4)
            add(frame.x / 2, 3)
            add(frame.y / 2, 3)
            add(frame.size.width - 1, 3)
            add(frame.size.height - 1, 3)
            add(min(frame.delay, 0xFF_FFFF), 3)
            add(2, 1)
            out.append(frame.webp.dropFirst(12))
        }
        return riff(out)
    }

    private static func riff(_ inside: Data) -> Data {
        Data("RIFF".utf8) + little(inside.count, 4) + inside
    }

    private static func little(_ value: Int, _ bytes: Int) -> Data {
        Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
    }

    /// By its first frame header, before anything decodes it.
    private static func jpegSize(_ jpeg: Data) -> Size? {
        jpeg.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Size? in
            guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF else { return nil }
            func word(_ at: Int) -> Int { Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
            var at = 2
            while at + 9 < bytes.count, bytes[at] == 0xFF {
                let marker = bytes[at + 1]
                if marker == 0xFF {
                    at += 1
                    continue
                }
                if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) {
                    return Size(width: word(at + 7), height: word(at + 5))
                }
                let length = word(at + 2)
                if marker < 0xC0 || (0xD0...0xDA).contains(marker) || length < 2 { return nil }
                at += 2 + length
            }
            return nil
        }
    }
}
