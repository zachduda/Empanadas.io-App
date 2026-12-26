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

    /// The longest JPEG that still fits what the site takes once sealed.
    static func room(maxBytes: Int?) -> Int {
        min(MessageCrypto.photoMax, max(0, maxBytes ?? .max) / MessageCrypto.photoPad * MessageCrypto.photoPad)
    }

    static func seal(_ jpeg: Data) throws -> (sealed: Data, photo: MessageCrypto.Photo) {
        guard let size = size(of: jpeg), size.isShown, jpeg.count <= MessageCrypto.photoMax else { throw MessageCrypto.Failure.badPayload }
        let key = SymmetricKey(size: .bits256)
        let pad = MessageCrypto.photoPad
        let plain = jpeg + Data(count: (jpeg.count + pad - 1) / pad * pad - jpeg.count)
        guard let sealed = try AES.GCM.seal(plain, using: key, authenticating: bound).combined else { throw MessageCrypto.Failure.badPayload }
        return (sealed, MessageCrypto.Photo(key: MessageCrypto.base64URL(key.withUnsafeBytes { Data($0) }),
                                            sha256: MessageCrypto.base64URL(Data(SHA256.hash(data: sealed))),
                                            bytes: jpeg.count, width: size.width, height: size.height))
    }

    /// The JPEG, or a throw for anything the sender didn't commit to. Never laxer than the site's dmPhotoOpen(): a photo it can't open can't be reported.
    static func open(_ sealed: Data, _ photo: MessageCrypto.Photo) throws -> Data {
        guard photo.isValid, MessageCrypto.base64URL(Data(SHA256.hash(data: sealed))) == photo.sha256,
              let key = MessageCrypto.data(base64URL: photo.key),
              let plain = try? AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: SymmetricKey(data: key), authenticating: bound),
              photo.bytes <= plain.count, plain.dropFirst(photo.bytes).allSatisfy({ $0 == 0 }) else { throw MessageCrypto.Failure.badPayload }
        let jpeg = Data(plain.prefix(photo.bytes))
        guard size(of: jpeg) == Size(width: photo.width, height: photo.height) else { throw MessageCrypto.Failure.badPayload }
        return jpeg
    }

    /// By its first frame header, before anything decodes it.
    static func size(of jpeg: Data) -> Size? {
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
