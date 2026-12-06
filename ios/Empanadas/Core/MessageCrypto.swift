import CommonCrypto
import CryptoKit
import Foundation
import Security

// End-to-end encrypted direct messages, as the site's
// html/Content/Code/JS/dm_e2ee.js and the desktop app's lib/dme2ee.js do it.
// Every device has its own P-256 key pair; the site keeps only the public
// halves. A message is sealed with a fresh AES-256-GCM key, and that key is
// sealed for each device of both players:
//
//     {"v":3, "epk": <one-time key>, "spk": <sending device's key>, "c": <nonce|ciphertext|tag>,
//      "k": {<device id>: <nonce|sealed key|tag>}, "m": <commitment>}
//
// All base64url without padding. A device id is the first 16 bytes of
// SHA-256 over the raw (x9.63) public key, in hex. c seals a franking key (32
// bytes) | the words' length (2 bytes, big-endian) | the words (UTF-8) |
// zeros, to a multiple of `pad` bytes, so its size says little. m is
// HMAC-SHA256 under the franking key over Context.committed: a reader checks
// it before showing anything, and a report hands the site the words and the
// franking key, so it can check the sender sent exactly those. c is sealed
// with additional data Context.dataV3 ("empanadas-dm/v3", the sender's and
// the recipient's uuids and the message's nonce, a line each, then m), so an
// envelope moved to another conversation, direction or message doesn't open.
// Each sealed key comes from HKDF-SHA256 over ECDH(one-time, device) |
// ECDH(sending device, device) (salt: epk | spk | the device's key, info:
// keyInfoV3) with SHA-256(c) as additional data: only the sending device (or
// the device it is for) could have made it, and only for that c.
//
// History on a new device: g, beside k, holds grants, {<device id>: {e, s, k}}: the
// message key sealed again, later, by a key of the same player that opens it (a
// device, or the Message Recovery key), for one more of theirs. As k's, with a
// one-time key e and the granting key s, info grantInfo. The recovery key's private
// half is sealed under a PIN (PBKDF2-SHA256, then HKDF into an auth key the site
// checks and a wrap key it never sees).
//
// Still opened, from clients before them: v2 (no m, no padding, bound to
// Context.data, info keyInfoV2) and v1 (no spk; ECDH(one-time, device) alone,
// salt epk | device key, info keyInfo, nothing bound).

enum MessageCrypto {
    static let keyInfo = Data("empanadas-dm/v1/key".utf8)
    static let keyInfoV2 = Data("empanadas-dm/v2/key".utf8)
    static let keyInfoV3 = Data("empanadas-dm/v3/key".utf8)
    static let grantInfo = Data("empanadas-dm/grant".utf8)
    static let recoveryIterations = 600_000
    static let pinMin = 4
    static let pinMax = 32
    static let pinSuggested = 6
    static let pairAlphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    static let pairLength = 10
    /// What v3 pads to (DM_PAD on the site).
    static let pad = 256

    /// Who the site says sent a message to whom, under which nonce: what a v2
    /// envelope is bound to.
    struct Context: Equatable, Sendable {
        let sender: String
        let recipient: String
        let nonce: String

        init(sender: String, recipient: String, nonce: String?) {
            self.sender = Self.player(sender)
            self.recipient = Self.player(recipient)
            self.nonce = nonce ?? ""
        }

        static func player(_ id: String) -> String {
            id.replacingOccurrences(of: "-", with: "").lowercased()
        }

        var isValid: Bool {
            [sender, recipient].allSatisfy { $0.count == 32 && $0.allSatisfy(\.isHexDigit) }
        }

        var data: Data {
            Data(("empanadas-dm/v2\n" + sender + "\n" + recipient + "\n" + nonce).utf8)
        }

        func dataV3(_ commitment: Data) -> Data {
            Data(("empanadas-dm/v3\n" + sender + "\n" + recipient + "\n" + nonce + "\n").utf8) + commitment
        }

        /// What m is over (dmCommitment() on the site).
        func committed(_ words: Data) -> Data {
            Data(("empanadas-dm/v3/commit\n" + sender + "\n" + recipient + "\n" + nonce + "\n").utf8) + words
        }
    }

    /// An opened envelope: `text` to show (MessageText.shown); `words` exactly
    /// as sealed and `franking` (v3) for a report the site can check.
    struct Opened: Equatable, Sendable {
        let text: String
        let words: String
        let franking: String?
        let version: Int
    }

    /// This device's key for one account.
    struct DeviceKey {
        let privateKey: P256.KeyAgreement.PrivateKey

        var rawPublicKey: Data { privateKey.publicKey.x963Representation }
        var publicKey: String { MessageCrypto.base64URL(rawPublicKey) }
        var device: String { MessageCrypto.deviceID(rawPublicKey) }
    }

    enum Failure: Error, Equatable {
        /// Nobody to seal it for.
        case noKeys
        /// Sealed before this device had a key, or for other devices only.
        case notForDevice
        /// Damaged, tampered with, or not an envelope.
        case badPayload
        /// A grant's target that isn't the key its id names.
        case badKey
        /// Not a PIN: digits, pinMin to pinMax of them.
        case badPin
    }

    static func deviceID(_ rawPublicKey: Data) -> String {
        SHA256.hash(data: rawPublicKey).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Seals `text` for every device in `recipients` (both players'). A key
    /// whose id doesn't match it is left out. With `sender` (this device's
    /// key) and `context`, a v3 envelope, which the app always makes; without,
    /// v1 (tests only).
    static func seal(_ text: String, for recipients: [MessageKeys.Device],
                     from sender: DeviceKey? = nil, context: Context? = nil) throws -> String {
        var targets: [(id: String, raw: Data, key: P256.KeyAgreement.PublicKey)] = []
        var seen = Set<String>()
        for recipient in recipients {
            guard let raw = data(base64URL: recipient.key), raw.count == 65, raw.first == 4,
                  let key = try? P256.KeyAgreement.PublicKey(x963Representation: raw) else { continue }
            let id = deviceID(raw)
            guard id == recipient.device, seen.insert(id).inserted else { continue }
            targets.append((id, raw, key))
        }
        guard !targets.isEmpty else { throw Failure.noKeys }
        if sender != nil {
            guard let context, context.isValid else { throw Failure.badPayload }
        }
        let words = sender == nil ? text : MessageText.cleaned(text)

        let messageKey = SymmetricKey(size: .bits256)
        let box: AES.GCM.SealedBox
        var commitment: Data?
        if let context, sender != nil {
            let bytes = Data(words.utf8)
            guard bytes.count <= 0xFFFF else { throw Failure.badPayload }
            let franking = SymmetricKey(size: .bits256)
            let m = Data(HMAC<SHA256>.authenticationCode(for: context.committed(bytes), using: franking))
            var plain = franking.withUnsafeBytes { Data($0) } + Data([UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)]) + bytes
            plain.append(Data(count: (plain.count + pad - 1) / pad * pad - plain.count))
            box = try AES.GCM.seal(plain, using: messageKey, authenticating: context.dataV3(m))
            commitment = m
        } else {
            box = try AES.GCM.seal(Data(words.utf8), using: messageKey)
        }
        guard let body = box.combined else { throw Failure.badPayload }
        let once = P256.KeyAgreement.PrivateKey()
        let epk = once.publicKey.x963Representation
        let keyBytes = messageKey.withUnsafeBytes { Data($0) }
        let bound = Data(SHA256.hash(data: body))
        var sealedKeys: [String: String] = [:]
        for target in targets {
            let sealed: Data?
            if let sender {
                let wrap = try wrapKeyV2(once, target.key, sender.privateKey, target.key, salt: epk + sender.rawPublicKey + target.raw,
                                         info: keyInfoV3)
                sealed = try AES.GCM.seal(keyBytes, using: wrap, authenticating: bound).combined
            } else {
                sealed = try AES.GCM.seal(keyBytes, using: try wrapKey(once, target.key, salt: epk + target.raw)).combined
            }
            guard let sealed else { throw Failure.badPayload }
            sealedKeys[target.id] = base64URL(sealed)
        }
        var envelope: [String: Any] = ["v": sender == nil ? 1 : 3, "epk": base64URL(epk), "c": base64URL(body), "k": sealedKeys]
        if let sender { envelope["spk"] = sender.publicKey }
        if let commitment { envelope["m"] = base64URL(commitment) }
        let json = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
        return String(decoding: json, as: UTF8.self)
    }

    /// The words in an envelope, opened with this device's key and tidied as
    /// the site would have kept them (MessageText.shown).
    static func open(_ cipher: String, with key: DeviceKey, context: Context? = nil) throws -> String {
        try opening(cipher, with: key, context: context).text
    }

    /// An envelope opened with this device's key. A v2 or v3 one needs
    /// `context`, what the site says it is, and opens only if it was sealed as
    /// that; a v3 one also only if its words are what m commits to.
    static func opening(_ cipher: String, with key: DeviceKey, context: Context? = nil) throws -> Opened {
        let (object, version) = try envelope(cipher)
        guard reaches(object, key.device) else { throw Failure.notForDevice }
        do {
            guard let body = data(base64URL: object["c"] as? String) else { throw Failure.badPayload }
            let keyBytes = try messageKey(object, version: version, key: key, body: body)
            if version >= 2 {
                guard let context, context.isValid else { throw Failure.badPayload }
                let m = version == 3 ? data(base64URL: object["m"] as? String) : nil
                if version == 3 { guard m?.count == 32 else { throw Failure.badPayload } }
                let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: body), using: SymmetricKey(data: keyBytes),
                                             authenticating: m.map { context.dataV3($0) } ?? context.data)
                guard let m else {
                    guard let words = String(data: plain, encoding: .utf8) else { throw Failure.badPayload }
                    return Opened(text: MessageText.shown(words), words: words, franking: nil, version: 2)
                }
                let (franking, bytes) = try unpadded(plain)
                guard HMAC<SHA256>.isValidAuthenticationCode(m, authenticating: context.committed(bytes), using: SymmetricKey(data: franking)),
                      let words = String(data: bytes, encoding: .utf8) else { throw Failure.badPayload }
                return Opened(text: MessageText.shown(words), words: words, franking: base64URL(franking), version: 3)
            }
            let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: body), using: SymmetricKey(data: keyBytes))
            guard let words = String(data: plain, encoding: .utf8) else { throw Failure.badPayload }
            return Opened(text: MessageText.shown(words), words: words, franking: nil, version: 1)
        } catch {
            throw Failure.badPayload
        }
    }

    private static func envelope(_ cipher: String) throws -> ([String: Any], Int) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(cipher.utf8)) as? [String: Any],
              let version = object["v"] as? Int, (1...3).contains(version),
              object["k"] is [String: Any] else { throw Failure.badPayload }
        return (object, version)
    }

    private static func grant(of object: [String: Any], _ device: String) -> (e: String, s: String, k: String)? {
        guard let g = (object["g"] as? [String: Any])?[device] as? [String: Any],
              let e = g["e"] as? String, let s = g["s"] as? String, let k = g["k"] as? String else { return nil }
        return (e, s, k)
    }

    private static func reaches(_ object: [String: Any], _ device: String) -> Bool {
        (object["k"] as? [String: Any])?[device] is String || grant(of: object, device) != nil
    }

    /// Whether an envelope opens with a device's key: sealed for it (k) or granted to it since (g).
    static func reaches(_ cipher: String, device: String) -> Bool {
        guard let parsed = try? envelope(cipher) else { return false }
        return reaches(parsed.0, device)
    }

    /// The message key (32 bytes) of a parsed envelope for `key`, through k or g.
    private static func messageKey(_ object: [String: Any], version: Int, key: DeviceKey, body: Data) throws -> Data {
        let bound = Data(SHA256.hash(data: body))
        if let sealedKey = (object["k"] as? [String: Any])?[key.device] as? String {
            guard let epk = data(base64URL: object["epk"] as? String), let wrapped = data(base64URL: sealedKey) else { throw Failure.badPayload }
            let other = try P256.KeyAgreement.PublicKey(x963Representation: epk)
            if version >= 2 {
                guard let spkRaw = data(base64URL: object["spk"] as? String), spkRaw.count == 65, spkRaw.first == 4 else { throw Failure.badPayload }
                let spk = try P256.KeyAgreement.PublicKey(x963Representation: spkRaw)
                let wrap = try wrapKeyV2(key.privateKey, other, key.privateKey, spk, salt: epk + spkRaw + key.rawPublicKey,
                                         info: version == 3 ? keyInfoV3 : keyInfoV2)
                return try AES.GCM.open(AES.GCM.SealedBox(combined: wrapped), using: wrap, authenticating: bound)
            }
            return try AES.GCM.open(AES.GCM.SealedBox(combined: wrapped), using: try wrapKey(key.privateKey, other, salt: epk + key.rawPublicKey))
        }
        guard let g = grant(of: object, key.device) else { throw Failure.notForDevice }
        guard let eRaw = data(base64URL: g.e), let sRaw = data(base64URL: g.s), let wrapped = data(base64URL: g.k),
              eRaw.count == 65, eRaw.first == 4, sRaw.count == 65, sRaw.first == 4 else { throw Failure.badPayload }
        let e = try P256.KeyAgreement.PublicKey(x963Representation: eRaw)
        let s = try P256.KeyAgreement.PublicKey(x963Representation: sRaw)
        let wrap = try wrapKeyV2(key.privateKey, e, key.privateKey, s, salt: eRaw + sRaw + key.rawPublicKey, info: grantInfo)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: wrapped), using: wrap, authenticating: bound)
    }

    /// The key that granted an envelope to `device` (its id), when that is how it opens there
    /// (not sealed for it in k): one of the player's own, or the site could have made it.
    static func granter(_ cipher: String, device: String) -> String? {
        guard let parsed = try? envelope(cipher), (parsed.0["k"] as? [String: Any])?[device] == nil,
              let g = grant(of: parsed.0, device), let raw = data(base64URL: g.s) else { return nil }
        return deviceID(raw)
    }

    /// A grant (g) of an envelope for one more device of the same player:
    /// `granter` (this device's key, or the recovery key) opens its message key
    /// and seals it again for `target`, checked against its id.
    static func grant(_ cipher: String, from granter: DeviceKey, to target: MessageKeys.Device) throws -> [String: String] {
        let (object, version) = try envelope(cipher)
        guard reaches(object, granter.device) else { throw Failure.notForDevice }
        guard let raw = data(base64URL: target.key), raw.count == 65, raw.first == 4, deviceID(raw) == target.device,
              let to = try? P256.KeyAgreement.PublicKey(x963Representation: raw) else { throw Failure.badKey }
        guard let body = data(base64URL: object["c"] as? String),
              let keyBytes = try? messageKey(object, version: version, key: granter, body: body) else { throw Failure.badPayload }
        let once = P256.KeyAgreement.PrivateKey()
        let e = once.publicKey.x963Representation
        let wrap = try wrapKeyV2(once, to, granter.privateKey, to, salt: e + granter.rawPublicKey + raw, info: grantInfo)
        guard let sealed = try AES.GCM.seal(keyBytes, using: wrap, authenticating: Data(SHA256.hash(data: body))).combined else { throw Failure.badPayload }
        return ["e": base64URL(e), "s": granter.publicKey, "k": base64URL(sealed)]
    }

    // MARK: Message Recovery

    /// A recovery PIN as typed, or nil: digits only, pinMin to pinMax of them.
    static func pin(_ text: String) -> String? {
        let out = text.filter { !$0.isWhitespace && $0 != "-" }
        guard (pinMin...pinMax).contains(out.count), out.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        return out
    }

    /// What a PIN stretches to: the auth key the site checks and the wrap key it never sees.
    static func pinKeys(_ code: String, salt: Data, iterations: Int) throws -> (auth: Data, wrap: SymmetricKey) {
        guard let typed = pin(code), iterations > 0 else { throw Failure.badPin }
        let password = Data(typed.utf8)
        var master = Data(count: 32)
        let status = master.withUnsafeMutableBytes { out in
            salt.withUnsafeBytes { saltBytes in
                password.withUnsafeBytes { pw in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                         saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                                         out.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
                }
            }
        }
        guard status == Int32(kCCSuccess) else { throw Failure.badPin }
        let hk = SymmetricKey(data: master)
        master.resetBytes(in: 0..<master.count)
        let auth = HKDF<SHA256>.deriveKey(inputKeyMaterial: hk, salt: salt, info: Data("empanadas-dm/recovery/auth".utf8), outputByteCount: 32)
        let wrap = HKDF<SHA256>.deriveKey(inputKeyMaterial: hk, salt: salt, info: Data("empanadas-dm/recovery/wrap".utf8), outputByteCount: 32)
        return (auth.withUnsafeBytes { Data($0) }, wrap)
    }

    private static func recoveryData(_ publicKey: String) -> Data {
        Data(("empanadas-dm/recovery/key\n" + publicKey).utf8)
    }

    /// A new recovery key for a PIN, and what action=recovery_set takes.
    static func newRecovery(_ code: String, iterations: Int = recoveryIterations) throws -> (key: DeviceKey, request: [(String, String)]) {
        let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        let keys = try pinKeys(code, salt: salt, iterations: iterations)
        let key = DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        guard let sealed = try AES.GCM.seal(key.privateKey.rawRepresentation, using: keys.wrap, authenticating: recoveryData(key.publicKey)).combined
        else { throw Failure.badPayload }
        return (key, [("public_key", key.publicKey), ("salt", base64URL(salt)), ("iterations", String(iterations)),
                      ("auth", base64URL(keys.auth)), ("sealed", base64URL(sealed))])
    }

    /// The recovery key, from action=recovery_open's answer and the wrap key
    /// pinKeys() gave; throws badPayload when it doesn't open or isn't the key it says.
    static func openRecovery(device: String, key publicKey: String, sealed: String, wrap: SymmetricKey) throws -> DeviceKey {
        guard let raw = data(base64URL: publicKey), raw.count == 65, raw.first == 4, deviceID(raw) == device,
              let box = data(base64URL: sealed),
              let d = try? AES.GCM.open(AES.GCM.SealedBox(combined: box), using: wrap, authenticating: recoveryData(publicKey)),
              let privateKey = try? P256.KeyAgreement.PrivateKey(rawRepresentation: d),
              privateKey.publicKey.x963Representation == raw else { throw Failure.badPayload }
        return DeviceKey(privateKey: privateKey)
    }

    // MARK: Pairing

    /// A pairing code for a new device to show: pairLength characters of pairAlphabet (50 bits).
    static func newPairCode() -> String {
        String((0..<pairLength).map { _ in pairAlphabet[Int(UInt8.random(in: .min ... .max) & 31)] })
    }

    /// A pairing code as typed, or nil: case, spaces and dashes don't matter, O reads as 0, I and L as 1.
    static func pairCode(_ text: String) -> String? {
        let out = String(text.uppercased().filter { !$0.isWhitespace && $0 != "-" }.map { $0 == "O" ? "0" : ($0 == "I" || $0 == "L") ? "1" : $0 })
        guard out.count == pairLength, out.allSatisfy({ pairAlphabet.contains($0) }) else { return nil }
        return out
    }

    static func formatPairCode(_ code: String) -> String {
        String(code.prefix(5)) + "-" + String(code.dropFirst(5))
    }

    /// What a pairing QR code holds: the site's Messages with the code after the #, which is never sent.
    static func pairLink(_ code: String) -> String? {
        guard let typed = pairCode(code) else { return nil }
        return SiteURLs.site.absoluteString + "/v2/messages#pair=" + typed
    }

    /// The code in a scanned QR code (a pairLink or the code by itself), or nil.
    static func pairCode(scanned text: String) -> String? {
        if let range = text.range(of: #"[#?&]pair=[0-9A-Za-z-]+"#, options: .regularExpression) {
            return pairCode(String(text[range].drop(while: { $0 != "=" }).dropFirst()))
        }
        return pairCode(text)
    }

    /// What a new device posts with its ask: HMAC-SHA256 under the code over its key.
    static func pairTag(_ code: String, publicKey: String) -> String? {
        guard let typed = pairCode(code) else { return nil }
        return base64URL(Data(HMAC<SHA256>.authenticationCode(for: Data(("empanadas-dm/pair\n" + publicKey).utf8), using: SymmetricKey(data: Data(typed.utf8)))))
    }

    /// Whether a typed code matches an ask the site lists: its key under its id, and its tag.
    static func pairMatches(_ code: String, device: String, key publicKey: String, tag: String) -> Bool {
        guard let typed = pairCode(code), let raw = data(base64URL: publicKey), raw.count == 65, raw.first == 4,
              deviceID(raw) == device, let mac = data(base64URL: tag) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Data(("empanadas-dm/pair\n" + publicKey).utf8),
                                                      using: SymmetricKey(data: Data(typed.utf8)))
    }

    /// The device a v2 or v3 envelope was sealed on (its id), or nil for v1
    /// and anything else. Only meaningful once it has opened: opening uses
    /// that key, so an envelope that opens was sealed on that device.
    static func sealedBy(_ cipher: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(cipher.utf8)) as? [String: Any],
              let version = object["v"] as? Int, version == 2 || version == 3,
              let raw = data(base64URL: object["spk"] as? String), raw.count == 65, raw.first == 4 else { return nil }
        return deviceID(raw)
    }

    /// The franking key and the words of an opened v3 c: the length must fit,
    /// and everything after the words be zeros.
    private static func unpadded(_ plain: Data) throws -> (Data, Data) {
        let bytes = [UInt8](plain)
        guard bytes.count >= pad, bytes.count % pad == 0 else { throw Failure.badPayload }
        let length = Int(bytes[32]) << 8 | Int(bytes[33])
        guard 34 + length <= bytes.count, bytes[(34 + length)...].allSatisfy({ $0 == 0 }) else { throw Failure.badPayload }
        return (Data(bytes[0..<32]), Data(bytes[34..<(34 + length)]))
    }

    /// v2: HKDF over ECDH(a, x) | ECDH(b, y). Sealing, (one-time, device) and
    /// (sending device, device); opening, (device, one-time) and (device,
    /// sending device).
    private static func wrapKeyV2(_ a: P256.KeyAgreement.PrivateKey, _ x: P256.KeyAgreement.PublicKey,
                                  _ b: P256.KeyAgreement.PrivateKey, _ y: P256.KeyAgreement.PublicKey,
                                  salt: Data, info: Data) throws -> SymmetricKey {
        let first = try a.sharedSecretFromKeyAgreement(with: x).withUnsafeBytes { Data($0) }
        let second = try b.sharedSecretFromKeyAgreement(with: y).withUnsafeBytes { Data($0) }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: first + second), salt: salt,
                                      info: info, outputByteCount: 32)
    }

    private static func wrapKey(_ privateKey: P256.KeyAgreement.PrivateKey, _ publicKey: P256.KeyAgreement.PublicKey,
                                salt: Data) throws -> SymmetricKey {
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: publicKey)
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: keyInfo, outputByteCount: 32)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func data(base64URL text: String?) -> Data? {
        guard let text, !text.isEmpty,
              text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while padded.count % 4 != 0 { padded += "=" }
        return Data(base64Encoded: padded)
    }
}

/// This device's message key for each account, in the Keychain. Readable
/// after the first unlock (a reply from a notification seals in the
/// background) and never copied to another device or a backup.
///
/// A key is only ever made when the Keychain says there is none: any other
/// answer (locked before the first unlock, or anything else it can't do now)
/// is no key for now, asked again next time, and never a new key in place of
/// the one there, which would leave everything sealed for it unreadable here.
enum MessageKeychain {
    private static let service = "io.empanadas.app.message-key"

    /// Tests only: kept here instead, as an unsigned test host has no Keychain.
    nonisolated(unsafe) static var inMemory: [Int: Data]?
    /// Tests only: what the Keychain answers instead of the item, as a locked one would.
    nonisolated(unsafe) static var failReads: OSStatus?

    private enum Stored {
        case found(Data)
        case missing
        case unavailable
    }

    static func key(for account: Int) -> MessageCrypto.DeviceKey? {
        guard account > 0 else { return nil }
        switch read(account) {
        case .found(let raw):
            return (try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw)).map { MessageCrypto.DeviceKey(privateKey: $0) }
        case .unavailable:
            return nil
        case .missing:
            let fresh = P256.KeyAgreement.PrivateKey()
            switch add(fresh.rawRepresentation, for: account) {
            case errSecSuccess:
                return MessageCrypto.DeviceKey(privateKey: fresh)
            case errSecDuplicateItem:
                // Made meanwhile (a notification's reply, say): that one.
                guard case .found(let raw) = read(account) else { return nil }
                return (try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw)).map { MessageCrypto.DeviceKey(privateKey: $0) }
            default:
                return nil
            }
        }
    }

    /// The account's key when the Keychain has one now, never making one.
    static func existing(for account: Int) -> MessageCrypto.DeviceKey? {
        guard account > 0, case .found(let raw) = read(account) else { return nil }
        return (try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw)).map { MessageCrypto.DeviceKey(privateKey: $0) }
    }

    /// The account's key gone from the Keychain: signing out and forgetting
    /// this iPhone. The next one made can't read what was sealed for this one.
    static func forget(_ account: Int) {
        guard account > 0 else { return }
        if inMemory != nil {
            inMemory?[account] = nil
            return
        }
        SecItemDelete(query(account) as CFDictionary)
    }

    private static func query(_ account: Int) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: String(account)]
    }

    private static func read(_ account: Int) -> Stored {
        if let failReads { return failReads == errSecItemNotFound ? .missing : .unavailable }
        if let inMemory { return inMemory[account].map(Stored.found) ?? .missing }
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        switch SecItemCopyMatching(q as CFDictionary, &item) {
        case errSecSuccess: return (item as? Data).map(Stored.found) ?? .unavailable
        case errSecItemNotFound: return .missing
        default: return .unavailable
        }
    }

    /// Added, never written over: errSecDuplicateItem when there is one.
    private static func add(_ raw: Data, for account: Int) -> OSStatus {
        if inMemory != nil {
            if inMemory?[account] != nil { return errSecDuplicateItem }
            inMemory?[account] = raw
            return errSecSuccess
        }
        var q = query(account)
        q[kSecValueData as String] = raw
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil)
    }
}
