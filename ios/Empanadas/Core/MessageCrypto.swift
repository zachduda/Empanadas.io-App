import CommonCrypto
import CryptoKit
import Foundation
import Security

enum MessageCrypto {
    static let keyInfo = Data("empanadas-dm/v1/key".utf8)
    static let keyInfoV2 = Data("empanadas-dm/v2/key".utf8)
    static let keyInfoV3 = Data("empanadas-dm/v3/key".utf8)
    static let grantInfo = Data("empanadas-dm/grant".utf8)
    static let grantBind = Data("empanadas-dm/grant/sealer".utf8)
    static let recoveryIterations = 600_000
    static let recoveryIterationsRange = 100_000...10_000_000
    static let pinMin = 4
    static let pinMax = 32
    /// A new Backup PIN; one set before it still unlocks.
    static let newPinMin = 6
    static let pairAlphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    static let pairLength = 10
    /// March 1, 2027: askers use pairSlowTag from then on, once clients that only match the quick one are gone.
    static let pairSlowFrom = Date(timeIntervalSince1970: 1_803_859_200)
    static let pairIterations = 600_000
    /// A device's code (80 bits): too long to find another key that shows the same.
    static let deviceCodeLength = 16
    /// DM_PAD on the site.
    static let pad = 256
    /// DM_PHOTO_PAD, and the longest photo still under DM_PHOTO_MAX_BYTES once sealed.
    static let photoPad = 16_384
    static let photoMax = 115 * photoPad
    /// Pixels a side: a bigger one is refused, as every client does.
    static let photoSide = 4096
    /// December 19, 2026, when the site stopped taking v1 and v2, was over everywhere.
    static let oldUntil = Date(timeIntervalSince1970: 1_797_768_000)

    /// What a v2 envelope is bound to.
    struct Context: Equatable, Sendable {
        let sender: String
        let recipient: String
        let nonce: String
        /// v1 and v2 open only for a message from before the site stopped taking them.
        let takesOld: Bool

        init(sender: String, recipient: String, nonce: String?, sent: Date? = nil) {
            self.sender = Self.player(sender)
            self.recipient = Self.player(recipient)
            self.nonce = nonce ?? ""
            takesOld = sent.map { $0.timeIntervalSince1970 > 0 && $0 < oldUntil } ?? false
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

        func dataV3(_ commitment: Data, reseal: Bool = false) -> Data {
            Data(((reseal ? "empanadas-dm/v3/reseal" : "empanadas-dm/v3") + "\n" + sender + "\n" + recipient + "\n" + nonce + "\n").utf8) + commitment
        }

        /// dmCommitment() on the site.
        func committed(_ words: Data, reseal: Bool = false) -> Data {
            Data(((reseal ? "empanadas-dm/v3/reseal/commit" : "empanadas-dm/v3/commit") + "\n" + sender + "\n" + recipient + "\n" + nonce + "\n").utf8) + words
        }

        /// What a photo's p is bound to.
        func photo(_ commitment: Data) -> Data {
            Data(("empanadas-dm/v3/photo\n" + sender + "\n" + recipient + "\n" + nonce + "\n").utf8) + commitment
        }

        /// dmPhotoFranking() on the site.
        func photoCommitted(_ info: Data) -> Data {
            Data(("empanadas-dm/v3/photo/commit\n" + sender + "\n" + recipient + "\n" + nonce + "\n").utf8) + info
        }
    }

    /// What opens a message's photo (the site's docs/MESSAGES.md), with `seed` for a report the site can check.
    struct Photo: Codable, Equatable, Hashable, Sendable {
        let key: String
        /// Of the sealed bytes the site keeps.
        let sha256: String
        let bytes: Int
        let width: Int
        let height: Int
        var seed = ""

        private enum CodingKeys: String, CodingKey { case key, sha256, bytes, width, height, seed }

        init(key: String, sha256: String, bytes: Int, width: Int, height: Int, seed: String = "") {
            self.key = key
            self.sha256 = sha256
            self.bytes = bytes
            self.width = width
            self.height = height
            self.seed = seed
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(String.self, forKey: .key)
            sha256 = try c.decode(String.self, forKey: .sha256)
            bytes = try c.decode(Int.self, forKey: .bytes)
            width = try c.decode(Int.self, forKey: .width)
            height = try c.decode(Int.self, forKey: .height)
            seed = try c.decodeIfPresent(String.self, forKey: .seed) ?? ""
        }

        /// As dm_e2ee.js's photoInfo(): what is committed to, so written no other way.
        var info: String {
            "{\"key\":\"\(key)\",\"sha256\":\"\(sha256)\",\"bytes\":\(bytes),\"width\":\(width),\"height\":\(height)}"
        }

        var isValid: Bool {
            [key, sha256].allSatisfy { text in
                MessageCrypto.data(base64URL: text).map { $0.count == 32 && MessageCrypto.base64URL($0) == text } ?? false
            } && (1...MessageCrypto.photoSide).contains(width) && (1...MessageCrypto.photoSide).contains(height)
                && (1...MessageCrypto.photoMax).contains(bytes)
        }
    }

    /// Sealed in with the words, so the site can change neither (dm_e2ee.js's stamped()): when it was sent, by the sending device's clock, and `reference` of the newest message that device had from each of the two, 0 for none.
    struct Stamp: Codable, Equatable, Hashable, Sendable {
        var time: UInt32
        var own: UInt32 = 0
        var other: UInt32 = 0

        var date: Date { Date(timeIntervalSince1970: TimeInterval(time)) }
    }

    /// `words` exactly as sealed and `franking` (v3), for a report the site can check.
    struct Opened: Equatable, Sendable {
        let text: String
        let words: String
        let franking: String?
        let version: Int
        var resealed = false
        var photo: Photo?
        /// It came with one that isn't what m commits to.
        var photoBroken = false
        /// Nil from an older client.
        var stamp: Stamp?
    }

    struct DeviceKey: @unchecked Sendable {
        let privateKey: P256.KeyAgreement.PrivateKey

        var rawPublicKey: Data { privateKey.publicKey.x963Representation }
        var publicKey: String { MessageCrypto.base64URL(rawPublicKey) }
        var device: String { MessageCrypto.deviceID(rawPublicKey) }
    }

    enum Failure: Error, Equatable {
        case noKeys
        /// Sealed before this device had a key, or for other devices only.
        case notForDevice
        case badPayload
        case badKey
        case badPin
    }

    static func deviceID(_ rawPublicKey: Data) -> String {
        hex(SHA256.hash(data: rawPublicKey).prefix(16))
    }

    /// A key whose id doesn't match is left out. With `sender` (this device's key) and `context`, a v3 envelope, which the app always makes; without, v1 (tests only).
    static func seal(_ text: String, for recipients: [MessageKeys.Device], from sender: DeviceKey? = nil,
                     context: Context? = nil, photo: Photo? = nil, stamp: Stamp? = nil) throws -> String {
        try sealing(text, for: recipients, from: sender, context: context, reseal: false, photo: photo, stamp: stamp).cipher
    }

    /// An earlier plain-text message of this player's, sealed now (r: 1), and its message key, which the site checks it against.
    static func reseal(_ text: String, for recipients: [MessageKeys.Device], from sender: DeviceKey,
                       context: Context) throws -> (cipher: String, key: String) {
        let made = try sealing(text, for: recipients, from: sender, context: context, reseal: true)
        return (made.cipher, base64URL(made.key))
    }

    private static func sealing(_ text: String, for recipients: [MessageKeys.Device], from sender: DeviceKey?,
                                context: Context?, reseal: Bool, photo: Photo? = nil, stamp: Stamp? = nil) throws -> (cipher: String, key: Data) {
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
        var sealedPhoto: Data?
        if let context, sender != nil {
            let bytes = Data(words.utf8)
            let seed = stamp.map(stamped) ?? SymmetricKey(size: .bits256)
            let info = photo.map { Data($0.info.utf8) }
            let franking = info.map { SymmetricKey(data: HMAC<SHA256>.authenticationCode(for: context.photoCommitted($0), using: seed)) } ?? seed
            let m = Data(HMAC<SHA256>.authenticationCode(for: context.committed(bytes, reseal: reseal), using: franking))
            box = try AES.GCM.seal(padded(franking, bytes), using: messageKey, authenticating: context.dataV3(m, reseal: reseal))
            commitment = m
            if let info { sealedPhoto = try AES.GCM.seal(padded(seed, info), using: messageKey, authenticating: context.photo(m)).combined }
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
        if reseal, commitment != nil { envelope["r"] = 1 }
        if let sealedPhoto { envelope["p"] = base64URL(sealedPhoto) }
        let json = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
        return (String(decoding: json, as: UTF8.self), keyBytes)
    }

    static func open(_ cipher: String, with key: DeviceKey, context: Context? = nil) throws -> String {
        try opening(cipher, with: key, context: context).text
    }

    /// `context` is what the site says it is: v2 or v3 opens only if sealed as that, v3 only if its words are what m commits to, and v1 or v2 only if it `takesOld`.
    static func opening(_ cipher: String, with key: DeviceKey, context: Context? = nil) throws -> Opened {
        let (object, version) = try envelope(cipher)
        guard version == 3 || context?.takesOld == true else { throw Failure.badPayload }
        guard reaches(object, key.device) else { throw Failure.notForDevice }
        do {
            guard let body = data(base64URL: object["c"] as? String) else { throw Failure.badPayload }
            let keyBytes = try messageKey(object, version: version, key: key, body: body).bytes
            if version >= 2 {
                guard let context, context.isValid else { throw Failure.badPayload }
                let m = version == 3 ? data(base64URL: object["m"] as? String) : nil
                let reseal = object["r"] as? Int == 1
                if version == 3 { guard m?.count == 32 else { throw Failure.badPayload } }
                let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: body), using: SymmetricKey(data: keyBytes),
                                             authenticating: m.map { context.dataV3($0, reseal: reseal) } ?? context.data)
                guard let m else {
                    guard let words = String(data: plain, encoding: .utf8) else { throw Failure.badPayload }
                    return Opened(text: MessageText.shown(words), words: words, franking: nil, version: 2)
                }
                let (franking, bytes) = try unpadded(plain)
                guard HMAC<SHA256>.isValidAuthenticationCode(m, authenticating: context.committed(bytes, reseal: reseal), using: SymmetricKey(data: franking)),
                      let words = String(data: bytes, encoding: .utf8) else { throw Failure.badPayload }
                var opened = Opened(text: MessageText.shown(words), words: words, franking: base64URL(franking), version: 3, resealed: reseal)
                if let p = object["p"], object["r"] == nil {
                    opened.photo = try? photo(p, key: SymmetricKey(data: keyBytes), commitment: m, franking: franking, context: context)
                    opened.photoBroken = opened.photo == nil
                }
                if !reseal { opened.stamp = stamp(in: opened.photo.flatMap { data(base64URL: $0.seed) } ?? franking) }
                return opened
            }
            let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: body), using: SymmetricKey(data: keyBytes))
            guard let words = String(data: plain, encoding: .utf8) else { throw Failure.badPayload }
            return Opened(text: MessageText.shown(words), words: words, franking: nil, version: 1)
        } catch {
            throw Failure.badPayload
        }
    }

    private static func photo(_ sealed: Any, key: SymmetricKey, commitment: Data, franking: Data, context: Context) throws -> Photo {
        guard let box = data(base64URL: sealed as? String) else { throw Failure.badPayload }
        let (seed, info) = try unpadded(AES.GCM.open(AES.GCM.SealedBox(combined: box), using: key, authenticating: context.photo(commitment)))
        guard HMAC<SHA256>.isValidAuthenticationCode(franking, authenticating: context.photoCommitted(info), using: SymmetricKey(data: seed)),
              var photo = try? JSONDecoder().decode(Photo.self, from: info), photo.isValid, Data(photo.info.utf8) == info else { throw Failure.badPayload }
        photo.seed = base64URL(seed)
        return photo
    }

    /// A message as a later one names it.
    static func reference(_ context: Context) -> UInt32 {
        number(SHA256.hash(data: Data(("empanadas-dm/v3/reference\n" + context.sender + "\n" + context.recipient + "\n" + context.nonce).utf8)).prefix(4))
    }

    private static func number(_ bytes: some Sequence<UInt8>) -> UInt32 {
        bytes.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func stampMark(_ bytes: Data) -> Data {
        Data(SHA256.hash(data: Data("empanadas-dm/v3/stamp\n".utf8) + bytes).prefix(4))
    }

    /// 16 random bytes | time | own | other | mark, 4 bytes each.
    private static func stamped(_ stamp: Stamp) -> SymmetricKey {
        var bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0.prefix(16)) }
        for number in [stamp.time, stamp.own, stamp.other] { withUnsafeBytes(of: number.bigEndian) { bytes.append(contentsOf: $0) } }
        return SymmetricKey(data: bytes + stampMark(bytes))
    }

    /// Nil for bytes that are only random.
    private static func stamp(in seed: Data) -> Stamp? {
        let bytes = [UInt8](seed)
        guard bytes.count == 32, Data(bytes[28...]) == stampMark(Data(bytes[..<28])) else { return nil }
        return Stamp(time: number(bytes[16..<20]), own: number(bytes[20..<24]), other: number(bytes[24..<28]))
    }

    /// Who a group's messages are sealed as being for, so one never passes for a message between two players (dmGroupContext() on the site).
    static func groupContext(_ id: String) -> String {
        hex(SHA256.hash(data: Data(("empanadas-dm/group\n" + Context.player(id)).utf8)).prefix(16))
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func envelope(_ cipher: String) throws -> ([String: Any], Int) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(cipher.utf8)) as? [String: Any] else { throw Failure.badPayload }
        return try envelope(object)
    }

    private static func envelope(_ object: [String: Any]) throws -> ([String: Any], Int) {
        guard let version = object["v"] as? Int, (1...3).contains(version),
              object["k"] is [String: Any] else { throw Failure.badPayload }
        if let r = object["r"] {
            guard version == 3, let n = r as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue == 1 else { throw Failure.badPayload }
        }
        return (object, version)
    }

    private static func grant(of object: [String: Any], _ device: String) -> (e: String, s: String, k: String)? {
        guard let g = (object["g"] as? [String: Any])?[device] as? [String: Any],
              let e = g["e"] as? String, let s = g["s"] as? String, let k = g["k"] as? String else { return nil }
        return (e, s, k)
    }

    /// The message key sealed for it, which is used before a grant. Asked the same way by whatever opens one and whatever says who granted it.
    private static func sealedKey(of object: [String: Any], _ device: String) -> String? {
        (object["k"] as? [String: Any])?[device] as? String
    }

    private static func reaches(_ object: [String: Any], _ device: String) -> Bool {
        sealedKey(of: object, device) != nil || grant(of: object, device) != nil
    }

    static func reaches(_ cipher: String, device: String) -> Bool {
        guard let parsed = try? envelope(cipher) else { return false }
        return reaches(parsed.0, device)
    }

    /// `sure`: it vouches for spk (every way but a grant from before grantNonce).
    private static func messageKey(_ object: [String: Any], version: Int, key: DeviceKey, body: Data) throws -> (bytes: Data, sure: Bool) {
        let bound = Data(SHA256.hash(data: body))
        if let sealedKey = sealedKey(of: object, key.device) {
            guard let epk = data(base64URL: object["epk"] as? String), let wrapped = data(base64URL: sealedKey) else { throw Failure.badPayload }
            let other = try P256.KeyAgreement.PublicKey(x963Representation: epk)
            if version >= 2 {
                guard let spkRaw = data(base64URL: object["spk"] as? String), spkRaw.count == 65, spkRaw.first == 4 else { throw Failure.badPayload }
                let spk = try P256.KeyAgreement.PublicKey(x963Representation: spkRaw)
                let wrap = try wrapKeyV2(key.privateKey, other, key.privateKey, spk, salt: epk + spkRaw + key.rawPublicKey,
                                         info: version == 3 ? keyInfoV3 : keyInfoV2)
                return (try AES.GCM.open(AES.GCM.SealedBox(combined: wrapped), using: wrap, authenticating: bound), true)
            }
            return (try AES.GCM.open(AES.GCM.SealedBox(combined: wrapped), using: try wrapKey(key.privateKey, other, salt: epk + key.rawPublicKey)), true)
        }
        guard let g = grant(of: object, key.device) else { throw Failure.notForDevice }
        guard let eRaw = data(base64URL: g.e), let sRaw = data(base64URL: g.s), let wrapped = data(base64URL: g.k),
              eRaw.count == 65, eRaw.first == 4, sRaw.count == 65, sRaw.first == 4 else { throw Failure.badPayload }
        let e = try P256.KeyAgreement.PublicKey(x963Representation: eRaw)
        let s = try P256.KeyAgreement.PublicKey(x963Representation: sRaw)
        let salt = eRaw + sRaw + key.rawPublicKey
        let wrap = try wrapKeyV2(key.privateKey, e, key.privateKey, s, salt: salt, info: grantInfo)
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: wrapped), using: wrap, authenticating: bound)
        let bind = try wrapKeyV2(key.privateKey, e, key.privateKey, s, salt: salt, info: grantBind)
        let expected = try grantNonce(bind, object, version: version)
        let sure = wrapped.prefix(4) == expected.prefix(4)
        if sure, wrapped.prefix(12) != expected { throw Failure.badPayload }
        return (bytes, sure)
    }

    /// A grant's nonce names who sealed the envelope: 4 bytes that say so, then 8 of a MAC over spk. The site can change neither without the grant failing to open, and older clients read it as any nonce. The wrap key is used once, so it needn't be random.
    private static func grantNonce(_ bind: SymmetricKey, _ object: [String: Any], version: Int) throws -> Data {
        var spk = Data()
        if version >= 2 {
            guard let raw = data(base64URL: object["spk"] as? String) else { throw Failure.badPayload }
            spk = raw
        }
        let mark = Data(HMAC<SHA256>.authenticationCode(for: Data("bound".utf8), using: bind))
        let sealer = Data(HMAC<SHA256>.authenticationCode(for: Data("sealer\n".utf8) + spk, using: bind))
        return Data(mark.prefix(4)) + Data(sealer.prefix(8))
    }

    /// When that is how it opens there (not sealed for it in k): one of the player's own, or the site could have made it.
    static func granter(_ cipher: String, device: String) -> String? {
        guard let parsed = try? envelope(cipher), sealedKey(of: parsed.0, device) == nil,
              let g = grant(of: parsed.0, device), let raw = data(base64URL: g.s) else { return nil }
        return deviceID(raw)
    }

    /// `granter` (this device's key or the recovery key) opens the message key and seals it again for `target`, checked against its id. With `context`, for a friend's device, only one sealed as that, whatever the site says (v1 names nobody).
    static func grant(_ cipher: String, from granter: DeviceKey, to target: MessageKeys.Device, context: Context? = nil) throws -> [String: String] {
        let (object, version) = try envelope(cipher)
        guard reaches(object, granter.device) else { throw Failure.notForDevice }
        if let context {
            guard version > 1 else { throw Failure.badPayload }
            _ = try opening(cipher, with: granter, context: context)
        }
        guard let raw = data(base64URL: target.key), raw.count == 65, raw.first == 4, deviceID(raw) == target.device,
              let to = try? P256.KeyAgreement.PublicKey(x963Representation: raw) else { throw Failure.badKey }
        guard let body = data(base64URL: object["c"] as? String),
              let opened = try? messageKey(object, version: version, key: granter, body: body) else { throw Failure.badPayload }
        let once = P256.KeyAgreement.PrivateKey()
        let e = once.publicKey.x963Representation
        let salt = e + granter.rawPublicKey + raw
        let wrap = try wrapKeyV2(once, to, granter.privateKey, to, salt: salt, info: grantInfo)
        var nonce = AES.GCM.Nonce()
        if opened.sure {
            let bind = try wrapKeyV2(once, to, granter.privateKey, to, salt: salt, info: grantBind)
            nonce = try AES.GCM.Nonce(data: grantNonce(bind, object, version: version))
        }
        guard let sealed = try AES.GCM.seal(opened.bytes, using: wrap, nonce: nonce,
                                            authenticating: Data(SHA256.hash(data: body))).combined else { throw Failure.badPayload }
        return ["e": base64URL(e), "s": granter.publicKey, "k": base64URL(sealed)]
    }

    // MARK: Message Recovery

    static func pin(_ text: String) -> String? {
        let out = text.filter { !$0.isWhitespace && $0 != "-" }
        guard (pinMin...pinMax).contains(out.count), out.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return out
    }

    static func pinKeys(_ code: String, salt: Data, iterations: Int) throws -> (auth: Data, wrap: SymmetricKey) {
        // The site's word on iterations is checked: too few would let it guess the PIN cheaply.
        guard let typed = pin(code), recoveryIterationsRange.contains(iterations) else { throw Failure.badPin }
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

    static func newRecovery(_ code: String, iterations: Int = recoveryIterations) throws -> (key: DeviceKey, request: [(String, String)]) {
        let key = DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        return (key, try rewrapRecovery(key, code: code, iterations: iterations))
    }

    /// The same recovery key under a new PIN (recovery_set's fields): Change PIN keeps its passkeys, iCloud Keychain copy and history.
    static func rewrapRecovery(_ key: DeviceKey, code: String, iterations: Int = recoveryIterations) throws -> [(String, String)] {
        let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        let keys = try pinKeys(code, salt: salt, iterations: iterations)
        let sealed = try sealRecovery(key, wrap: keys.wrap)
        return [("public_key", key.publicKey), ("salt", base64URL(salt)), ("iterations", String(iterations)),
                ("auth", base64URL(keys.auth)), ("sealed", base64URL(sealed))]
    }

    static func sealRecovery(_ key: DeviceKey, wrap: SymmetricKey) throws -> Data {
        guard let sealed = try AES.GCM.seal(key.privateKey.rawRepresentation, using: wrap, authenticating: recoveryData(key.publicKey)).combined
        else { throw Failure.badPayload }
        return sealed
    }

    static func newCloudSecret() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// The iCloud Keychain secret's auth key (the site checks it) and wrap key, for one recovery key.
    static func cloudKeys(_ secret: Data, device: String) throws -> (auth: Data, wrap: SymmetricKey) {
        try secretKeys(secret, device: device, kind: "cloud")
    }

    /// A passkey's PRF output's auth key and wrap key, for one recovery key (dm_e2ee.js passkeyKeys).
    static func passkeyKeys(_ prf: Data, device: String) throws -> (auth: Data, wrap: SymmetricKey) {
        try secretKeys(prf, device: device, kind: "passkey")
    }

    private static func secretKeys(_ secret: Data, device: String, kind: String) throws -> (auth: Data, wrap: SymmetricKey) {
        guard secret.count == 32 else { throw Failure.badKey }
        let ikm = SymmetricKey(data: secret)
        let salt = Data(device.utf8)
        let auth = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data("empanadas-dm/recovery/\(kind)/auth".utf8), outputByteCount: 32)
        let wrap = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data("empanadas-dm/recovery/\(kind)/wrap".utf8), outputByteCount: 32)
        return (auth.withUnsafeBytes { Data($0) }, wrap)
    }

    /// The PRF input every passkey is asked for.
    static let prfSalt = Data(SHA256.hash(data: Data("empanadas-dm/recovery/prf".utf8)))

    /// recovery_passkey_set's device, auth and sealed (the credential goes beside them).
    static func passkeyFields(_ key: DeviceKey, prf: Data) throws -> [(String, String)] {
        let keys = try passkeyKeys(prf, device: key.device)
        return [("device", key.device), ("auth", base64URL(keys.auth)), ("sealed", base64URL(try sealRecovery(key, wrap: keys.wrap)))]
    }

    /// The recovery key sealed again under the iCloud Keychain secret: recovery_set's or recovery_cloud_set's cloud_auth and cloud_sealed.
    static func cloudFields(_ key: DeviceKey, secret: Data) throws -> [(String, String)] {
        let keys = try cloudKeys(secret, device: key.device)
        return [("cloud_auth", base64URL(keys.auth)), ("cloud_sealed", base64URL(try sealRecovery(key, wrap: keys.wrap)))]
    }

    /// Throws badPayload when it doesn't open or isn't the key it says.
    static func openRecovery(device: String, key publicKey: String, sealed: String, wrap: SymmetricKey) throws -> DeviceKey {
        guard let raw = data(base64URL: publicKey), raw.count == 65, raw.first == 4, deviceID(raw) == device,
              let box = data(base64URL: sealed),
              let d = try? AES.GCM.open(AES.GCM.SealedBox(combined: box), using: wrap, authenticating: recoveryData(publicKey)),
              let privateKey = try? P256.KeyAgreement.PrivateKey(rawRepresentation: d),
              privateKey.publicKey.x963Representation == raw else { throw Failure.badPayload }
        return DeviceKey(privateKey: privateKey)
    }

    // MARK: Pairing

    /// 50 bits.
    static func newPairCode() -> String {
        String((0..<pairLength).map { _ in pairAlphabet[Int(UInt8.random(in: .min ... .max) & 31)] })
    }

    /// Case, spaces and dashes don't matter; O reads as 0, I and L as 1.
    static func pairCode(_ text: String) -> String? {
        let out = String(text.uppercased().filter { !$0.isWhitespace && $0 != "-" }.map { $0 == "O" ? "0" : ($0 == "I" || $0 == "L") ? "1" : $0 })
        guard out.count == pairLength, out.allSatisfy({ pairAlphabet.contains($0) }) else { return nil }
        return out
    }

    static func formatPairCode(_ code: String) -> String {
        String(code.prefix(5)) + "-" + String(code.dropFirst(5))
    }

    /// A device id (32 lowercase hex) as a code both players can compare: its first 80 bits in pairAlphabet.
    static func deviceCode(_ device: String) -> String {
        guard device.count == 32, device.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return "" }
        let bits = device.prefix(20).flatMap { character -> [Int] in
            let v = character.hexDigitValue ?? 0
            return [v >> 3 & 1, v >> 2 & 1, v >> 1 & 1, v & 1]
        }
        return String((0..<deviceCodeLength).map { i in pairAlphabet[bits[i * 5..<i * 5 + 5].reduce(0) { $0 << 1 | $1 }] })
    }

    /// Four groups of four.
    static func formatDeviceCode(_ code: String) -> String {
        stride(from: 0, to: code.count, by: 4).map { String(code.dropFirst($0).prefix(4)) }.joined(separator: "-")
    }

    /// What the other player read out is the code of `device`; typed as pairCode reads it.
    static func deviceCodeMatches(_ text: String, device: String) -> Bool {
        let typed = String(text.uppercased().filter { !$0.isWhitespace && $0 != "-" }.map { $0 == "O" ? "0" : ($0 == "I" || $0 == "L") ? "1" : $0 })
        let code = deviceCode(device)
        return !code.isEmpty && typed == code
    }

    /// What two friends compare so neither takes the site's word for the other's devices: a deviceCode for each player, over every device messages are sealed for, the lower uuid's first, so both see the same. "" without devices for both.
    static func verifyCode(_ a: (player: String, devices: [String]), _ b: (player: String, devices: [String])) -> String {
        let sides = [a, b].map { side in
            (player: Context.player(side.player),
             devices: Set(side.devices).filter { $0.count == 32 && $0.allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase } }.sorted())
        }
        guard sides.allSatisfy({ $0.player.count == 32 && !$0.devices.isEmpty }) else { return "" }
        return sides.sorted { $0.player < $1.player }.map { side in
            deviceCode(hex(SHA256.hash(data: Data((["empanadas-dm/verify", side.player] + side.devices).joined(separator: "\n").utf8)).prefix(16)))
        }.joined()
    }

    static func verifyCode(scanned text: String) -> String? {
        guard let range = text.range(of: "[#?&]verify=[0-9A-Z]+", options: .regularExpression) else { return nil }
        let code = text[range].drop { $0 != "=" }.dropFirst()
        return code.count == 2 * deviceCodeLength ? String(code) : nil
    }

    static func pairCode(scanned text: String) -> String? {
        if let range = text.range(of: #"[#?&]pair=[0-9A-Za-z-]+"#, options: .regularExpression) {
            return pairCode(String(text[range].drop(while: { $0 != "=" }).dropFirst()))
        }
        return pairCode(text)
    }

    /// The site holds the tag, so a slow one keeps it from trying every code while the ask is open.
    private static func pairSlowTag(_ typed: String, publicKey: String) -> Data? {
        let password = Data(typed.utf8), salt = Data(("empanadas-dm/pair/2\n" + publicKey).utf8)
        var out = Data(count: 32)
        let status = out.withUnsafeMutableBytes { bytes in
            salt.withUnsafeBytes { saltBytes in
                password.withUnsafeBytes { pw in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                         saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(pairIterations),
                                         bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
                }
            }
        }
        return status == Int32(kCCSuccess) ? out : nil
    }

    static func pairAsksSlow(at now: Date = Date()) -> Bool { now >= pairSlowFrom }

    static func pairTag(_ code: String, publicKey: String, slow: Bool = pairAsksSlow()) -> String? {
        guard let typed = pairCode(code) else { return nil }
        if slow { return pairSlowTag(typed, publicKey: publicKey).map(base64URL) }
        return base64URL(Data(HMAC<SHA256>.authenticationCode(for: Data(("empanadas-dm/pair\n" + publicKey).utf8), using: SymmetricKey(data: Data(typed.utf8)))))
    }

    static func pairMatches(_ code: String, device: String, key publicKey: String, tag: String) -> Bool {
        guard let typed = pairCode(code), let raw = data(base64URL: publicKey), raw.count == 65, raw.first == 4,
              deviceID(raw) == device, let mac = data(base64URL: tag) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Data(("empanadas-dm/pair\n" + publicKey).utf8),
                                                      using: SymmetricKey(data: Data(typed.utf8)))
            || pairSlowTag(typed, publicKey: publicKey) == mac
    }

    /// Nil for v1 and anything else. Only meaningful once opened: an envelope that opens was sealed on that device.
    static func sealedBy(_ cipher: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(cipher.utf8)) as? [String: Any],
              let version = object["v"] as? Int, version == 2 || version == 3,
              let raw = data(base64URL: object["spk"] as? String), raw.count == 65, raw.first == 4 else { return nil }
        return deviceID(raw)
    }

    /// Who sealed it and who granted it to `device`, as sealedBy and granter say, from one parse of the envelope (each parsed it again).
    struct Signers: Equatable, Sendable {
        var sealer: String?
        var granter: String?
    }

    static func signers(_ cipher: String, device: String?) -> Signers {
        guard let object = try? JSONSerialization.jsonObject(with: Data(cipher.utf8)) as? [String: Any] else { return Signers() }
        var out = Signers()
        if let version = object["v"] as? Int, version == 2 || version == 3,
           let raw = data(base64URL: object["spk"] as? String), raw.count == 65, raw.first == 4 {
            out.sealer = deviceID(raw)
        }
        // As granter(), which only reads envelopes envelope() accepts.
        if let device, sealedKey(of: object, device) == nil, (try? envelope(object)) != nil,
           let g = grant(of: object, device), let raw = data(base64URL: g.s) {
            out.granter = deviceID(raw)
        }
        return out
    }

    /// Key | length | words | zeros, to a multiple of `pad`.
    private static func padded(_ key: SymmetricKey, _ words: Data) throws -> Data {
        guard words.count <= 0xFFFF else { throw Failure.badPayload }
        var plain = key.withUnsafeBytes { Data($0) } + Data([UInt8(words.count >> 8), UInt8(words.count & 0xFF)]) + words
        plain.append(Data(count: (plain.count + pad - 1) / pad * pad - plain.count))
        return plain
    }

    /// The length must fit and everything after the words be zeros.
    private static func unpadded(_ plain: Data) throws -> (Data, Data) {
        let bytes = [UInt8](plain)
        guard bytes.count >= pad, bytes.count % pad == 0 else { throw Failure.badPayload }
        let length = Int(bytes[32]) << 8 | Int(bytes[33])
        guard 34 + length <= bytes.count, bytes[(34 + length)...].allSatisfy({ $0 == 0 }) else { throw Failure.badPayload }
        return (Data(bytes[0..<32]), Data(bytes[34..<(34 + length)]))
    }

    /// v2: HKDF over ECDH(a, x) | ECDH(b, y): sealing uses (one-time, device) and (sending device, device); opening the reverse.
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

/// Readable after the first unlock (a notification reply seals in the background), never copied to another device or a backup. A key is made only when the Keychain says there is none: any other answer (locked before first unlock, or anything it can't do now) is no key for now, never a new key in place of the one there, which would leave everything sealed for it unreadable here.
enum MessageKeychain {
    private static let service = "io.empanadas.app.message-key"

    /// Tests only: an unsigned test host has no Keychain.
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

    /// The account whose key this session made or loaded, kept across launches until sign-out (AccountAPI.forgetMessages), so Sign Out and Forget can delete it without a connection.
    static var sessionAccount: Int? {
        get {
            let value = UserDefaults.standard.integer(forKey: sessionAccountKey)
            return value > 0 ? value : nil
        }
        set {
            if let newValue, newValue > 0 {
                UserDefaults.standard.set(newValue, forKey: sessionAccountKey)
            } else {
                UserDefaults.standard.removeObject(forKey: sessionAccountKey)
            }
        }
    }

    private static let sessionAccountKey = "messageKey.account"

    static func existing(for account: Int) -> MessageCrypto.DeviceKey? {
        guard account > 0, case .found(let raw) = read(account) else { return nil }
        return (try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw)).map { MessageCrypto.DeviceKey(privateKey: $0) }
    }

    /// Signing out and forgetting this iPhone: the next key can't read what was sealed for this one.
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

/// The Message Backup's iCloud Keychain secret, one per account. Synced to the player's other Apple devices on the same Apple ID when iCloud Keychain is on, which can't be checked: the backup's PIN stays. Signing out keeps it (deleting it here deletes it everywhere); turning the backup or its iCloud copy off, or deleting the account, forgets it.
enum MessageCloudKeychain {
    private static let service = "io.empanadas.app.message-backup"

    /// Tests only: an unsigned test host has no Keychain.
    nonisolated(unsafe) static var inMemory: [Int: Data]?

    static func secret(for account: Int) -> Data? {
        guard account > 0 else { return nil }
        if let inMemory { return inMemory[account] }
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data, data.count == 32 else { return nil }
        return data
    }

    /// The one there, or a new one. Nil when the Keychain can't keep it now.
    static func makeSecret(for account: Int) -> Data? {
        guard account > 0 else { return nil }
        if let found = secret(for: account) { return found }
        let fresh = MessageCrypto.newCloudSecret()
        if inMemory != nil {
            inMemory?[account] = fresh
            return fresh
        }
        var q = query(account)
        q[kSecValueData as String] = fresh
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        q[kSecAttrLabel as String] = "Empanadas.io Message Backup"
        switch SecItemAdd(q as CFDictionary, nil) {
        case errSecSuccess: return fresh
        case errSecDuplicateItem: return secret(for: account)
        default: return nil
        }
    }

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
         kSecAttrAccount as String: String(account),
         kSecAttrSynchronizable as String: kCFBooleanTrue as Any]
    }
}
