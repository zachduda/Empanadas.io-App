import CryptoKit
import Foundation

/// A photo as the site keeps it, sealed: docs/MESSAGES.md there. What opens it goes in its message's envelope (MessageCrypto.Photo).
enum MessagePhoto {
    /// At once, each in a message of its own.
    static let most = 10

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
        jpegSize(picture) ?? webpSize(picture)
    }

    /// One lossy frame and nothing else, as a photo is only ever sent. By its header too.
    private static func webpSize(_ webp: Data) -> Size? {
        webp.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Size? in
            guard bytes.count >= 30, bytes[0..<4].elementsEqual("RIFF".utf8), bytes[8..<16].elementsEqual("WEBPVP8 ".utf8) else { return nil }
            func short(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
            func long(_ at: Int) -> Int { short(at) | short(at + 2) << 16 }
            let frame = long(16)
            guard long(4) == bytes.count - 8, frame + (frame & 1) == bytes.count - 20,
                  bytes[20] & 1 == 0, bytes[23] == 0x9D, bytes[24] == 0x01, bytes[25] == 0x2A else { return nil }
            return Size(width: short(26) & 0x3FFF, height: short(28) & 0x3FFF)
        }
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
