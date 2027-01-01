import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Empanadas

/// Photos in messages: sealed, sent, kept and shown.
@MainActor
final class PhotoTests: XCTestCase {
    private let player = "ab12cd34-0000-1111-2222-333344445555"

    override func setUp() async throws {
        MessageKeychain.inMemory = [:]
        OfflineStore.clear()
        MessageStore.forget()
        MessagePhotos.shared.check = { await PhotoCheck.shared.isSensitive($0) }
        PhotoSite.reset()
        UserDefaults.standard.removeObject(forKey: MessageDeviceBook.encryptedKey)
        UserDefaults.standard.set(true, forKey: Preferences.signedInKey)
    }

    override func tearDown() async throws {
        MessageKeychain.inMemory = nil
        UserDefaults.standard.removeObject(forKey: Preferences.signedInKey)
        OfflineStore.clear()
        MessageStore.forget()
    }

    private func makeApp() -> AppModel {
        AppModel(account: AccountAPI(protocolClasses: [PhotoSite.self]))
    }

    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done())
    }

    private func picture(_ width: Int = 400, _ height: Int = 300, _ color: UIColor = .systemTeal) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).jpegData(withCompressionQuality: 0.8) { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private func opened(_ app: AppModel) async -> ConversationModel {
        let conversation = ConversationModel(playerID: player, name: "Jeff")
        await conversation.load(app: app)
        return conversation
    }

    private func attach(_ pictures: [Data], to conversation: ConversationModel) async throws {
        conversation.attach(pictures.map { data -> PhotoDraft.Picture in { data } })
        try await wait { conversation.photos.items.count == pictures.count && conversation.photos.isReady }
    }

    private func isOnDisk(_ messageID: Int) -> Bool {
        MessageCache.photos.map { FileManager.default.fileExists(atPath: $0.appending(path: String(messageID)).path(percentEncoded: false)) } ?? false
    }

    // MARK: - Sealed

    /// Made by the website's dm_e2ee.js: the same bytes sealed the same way here hash to what its envelope says.
    func testOpensAPhotoTheWebsiteSent() throws {
        let key = MessageCrypto.DeviceKey(privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: try XCTUnwrap(Data(base64Encoded: "xbIhL8CDVyBKnqPJQSQ3olt5uxLFezRoNqGa/6JSECA="))))
        let context = MessageCrypto.Context(sender: "ab12cd34000011112222333344445555", recipient: "0123456789abcdef0123456789abcdef", nonce: "nonce-photo1")
        let cipher = #"{"v":3,"epk":"BAdS4y35L0gcCsGaJA4UelCzyJMfXY1F3EdzkX4lzkV9toZ_jWxyvkYkGKejbCW1T52oMnGJty5Q2ceePE9RLBM","spk":"BCjxEbDORMS-dYGwe8qTGfFzSvmqzC0zIdaYpWESfcZixagOMQrAvkaFNqHMboPo-sSuRRU6CNXXKfdnztNMS6A","c":"cMadOzqlhlUd6c5vssGCblmz6Gku2CzExHCiQl2rDBaWV6Wy3HEXoOR28mznboJar9o6Yq_u3xBF76MMmS7Pw8LAcL4X-IPbNR6IWBew4mjp3zIHaHUwip2kDyBO5k2pny4r80uso041A9EkVpfERtT1r_hYaPiZN_JgHeRoMcDGVb2PilBpijy5cM6dYaRqDr5m9Cp7MImgS700uhMJgzlJcMR0nWJQfK1rQGOBnfe95psMbVyXHWvHEOoH1pv-TcibP0ZK7chK-HT_5jDcS1lrDgKX5jajEa25PPnhhvr2TuAr4hmNiANSt1zCd0U0RBYFGAHC44uL_PCwB4X3gc_MPSOdp3YLN762tS2JBM3rvSaDV46zHb124iI","k":{"c08f623b8645a994283c89ca3e418eb0":"_r-UZaWrpeRUaU6TC7Oh99tZwU-I-dgfF972RfN4WJa_Z-5AUaJ1K7UA4w66OU3XwEC3XBWElP7qwtBJ"},"m":"fETZ5T0GyVHVk8MwXqsttPpexZgVlUz1B55KKVP30MI","p":"Amy59I6a_rI3OfrxoTRhJq6vhpZ_kvh-vxtnzJDu5D82MPzTCkHKZmIh9IVfo5DetANtVNNFuz_5DRvlbQ1CF-JFGxZcTlYPgEZ5CDTfPiUKjhoWUy3EmNniq874xm85BX-LN7t4GkTZt5ki3XC_L5TmSSI7tSTzgMpwFJppd-Ez6N-CMmIHqbZHHXIppatGjgfG1c7QDo5gkDO_6Caqkp3diSzO3eMlyamgnBaQnR_841jXz3qITXq3EKYFBwQBlAkIWxnwsi4Ms3qrcQfpOepJQ4MifDH4chHLKWE0o6hXOo7_F9r4GY8XD-Mn0CF-Go3nQLURVMRkNHKgPFTqIacyCoaxLiKfSOUVF9Pdb1O5gm6FGZ0q2e39LYY"}"#
        let got = try MessageCrypto.opening(cipher, with: key, context: context)
        XCTAssertEqual(got.text, "\u{1F4F7} the cat")
        XCTAssertFalse(got.photoBroken)
        let photo = try XCTUnwrap(got.photo)
        XCTAssertEqual([photo.bytes, photo.width, photo.height], [41, 3, 2])

        let jpeg = try XCTUnwrap(Data(base64Encoded: "/9j/4AAEAAD/wAARCAACAAMDASIAAhEBAxEBdGhlIHJlc3Qgb2YgaXQ="))
        let plain = jpeg + Data(count: MessageCrypto.photoPad - jpeg.count)
        let sealed = try AES.GCM.seal(plain, using: SymmetricKey(data: try XCTUnwrap(MessageCrypto.data(base64URL: photo.key))),
                                      nonce: AES.GCM.Nonce(data: try XCTUnwrap(Data(base64Encoded: "A9BeUR6kNilhRKPN"))),
                                      authenticating: Data("empanadas-dm/photo".utf8)).combined
        XCTAssertEqual(try MessagePhoto.open(try XCTUnwrap(sealed), photo), jpeg)

        let other = MessageCrypto.Context(sender: context.sender, recipient: context.recipient, nonce: "nonce-photo2")
        XCTAssertThrowsError(try MessageCrypto.opening(cipher, with: key, context: other))
    }

    func testOnlyThePhotoItsSenderSealedOpens() throws {
        let mine = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let theirs = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        let context = MessageCrypto.Context(sender: PhotoSite.me, recipient: PhotoSite.them, nonce: "nonce-photo1")
        let jpeg = picture()
        let made = try MessagePhoto.seal(jpeg)
        XCTAssertEqual((made.sealed.count - 28) % MessageCrypto.photoPad, 0, "its length says little")
        XCTAssertEqual([made.photo.width, made.photo.height, made.photo.bytes], [400, 300, jpeg.count])
        let devices = [MessageKeys.Device(device: theirs.device, key: theirs.publicKey)]
        let cipher = try MessageCrypto.seal(MessageText.photoWords("hi"), for: devices, from: mine, context: context, photo: made.photo)
        let photo = try XCTUnwrap(try MessageCrypto.opening(cipher, with: theirs, context: context).photo)
        XCTAssertEqual(try MessagePhoto.open(made.sealed, photo), jpeg)
        XCTAssertThrowsError(try MessagePhoto.open(try MessagePhoto.seal(jpeg).sealed, photo), "another sealing of the same picture")
        XCTAssertThrowsError(try MessagePhoto.open(made.sealed.dropLast(), photo))

        // Another message's p: its words still show, its photo doesn't.
        let second = try MessageCrypto.seal(MessageText.photoWords("hi"), for: devices, from: mine, context: context, photo: made.photo)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(cipher.utf8)) as? [String: Any])
        object["p"] = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(second.utf8)) as? [String: Any])["p"]
        let mixed = try MessageCrypto.opening(String(decoding: JSONSerialization.data(withJSONObject: object), as: UTF8.self), with: theirs, context: context)
        XCTAssertEqual(mixed.text, "\u{1F4F7} hi")
        XCTAssertNil(mixed.photo)
        XCTAssertTrue(mixed.photoBroken)
    }

    func testAPhotosWords() {
        XCTAssertEqual(MessageText.photoWords("  "), "\u{1F4F7} Photo")
        XCTAssertEqual(MessageText.photoWords("the cat"), "\u{1F4F7} the cat")
        for caption in ["", "the cat", "\u{1F4F7}\u{1F4F7} two", "\u{301}x"] {
            XCTAssertEqual(MessageText.photoCaption(MessageText.photoWords(caption)), caption)
        }
        XCTAssertEqual(MessagePreview.line("\u{1F4F7} the cat"), "\u{1F4F7} the cat")
        XCTAssertEqual(MessagePreview.line("\u{1F4F7} Photo"), String(localized: "\u{1F4F7} Photo"))
    }

    // MARK: - Made ready

    func testALargePictureIsMadeSmallerWithoutWhereItWasTaken() throws {
        let image = try XCTUnwrap(UIImage(data: picture(3000, 2000))?.cgImage)
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        // On its side, as a phone held upright takes it.
        let details: [CFString: Any] = [kCGImagePropertyOrientation: 6,
                                        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 25.8, kCGImagePropertyGPSLatitudeRef: "N"] as [CFString: Any]]
        CGImageDestinationAddImage(destination, image, details as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertNotNil(properties(data as Data)[kCGImagePropertyGPSDictionary])

        for webp in [true, false] {
            let heard = Heard()
            let ready = try PhotoEncoder.prepare(data as Data, maxBytes: nil, webp: webp) { heard.add($0) }
            XCTAssertEqual([ready.photo.width, ready.photo.height], [1080, 1620])
            let sent = try MessagePhoto.open(ready.sealed, ready.photo)
            XCTAssertEqual(type(sent), webp ? .webP : .jpeg)
            XCTAssertNil(properties(sent)[kCGImagePropertyGPSDictionary])
            XCTAssertEqual(properties(sent)[kCGImagePropertyOrientation] as? Int ?? 1, 1)
            XCTAssertGreaterThan(ready.preview.still.size.height, ready.preview.still.size.width)
            XCTAssertEqual(heard.all, heard.all.sorted())
            XCTAssertEqual(heard.all.last, 1)
            if webp { XCTAssertGreaterThan(heard.all.count, 10, "as it goes") }
        }
    }

    func testNoPhotoIsLargerThan1080p() {
        for (from, to) in [((4032, 3024), (1440, 1080)), ((3024, 4032), (1080, 1440)), ((3840, 2160), (1920, 1080)), ((10000, 1000), (1920, 192)),
                           ((1920, 1080), (1920, 1080)), ((640, 480), (640, 480)), ((9000, 1), (1920, 1))] {
            XCTAssertEqual(PhotoEncoder.fit(from.0, from.1), MessagePhoto.Size(width: to.0, height: to.1))
        }
    }

    /// Whatever the photo library, the camera, a copy or a drop gives.
    func testEveryUsualKindOfPictureIsSentAsWebP() throws {
        let image = try XCTUnwrap(UIImage(data: picture(2000, 1500, .init(red: 0.8, green: 0.2, blue: 0.1, alpha: 1)))?.cgImage)
        let made = try XCTUnwrap(CGImageDestinationCopyTypeIdentifiers() as? [String])
        for kind in [UTType.jpeg, .heic, .png, .gif, .tiff, .bmp] {
            // The simulator of an Intel Mac has no HEIC encoder.
            guard made.contains(kind.identifier) else { continue }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, kind.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { continue }
            let ready = try PhotoEncoder.prepare(data as Data, maxBytes: nil, webp: true)
            let sent = try MessagePhoto.open(ready.sealed, ready.photo)
            XCTAssertEqual(type(sent), .webP, kind.identifier)
            XCTAssertEqual([ready.photo.width, ready.photo.height], [1440, 1080], kind.identifier)
            let colour = try pixel(ready.preview.still)
            for (got, wanted) in zip(colour, [204, 51, 26]) { XCTAssertEqual(Int(got), wanted, accuracy: 8, kind.identifier) }
        }
        let webp = try XCTUnwrap(Data(base64Encoded: Self.webp))
        XCTAssertEqual(try PhotoEncoder.prepare(webp, maxBytes: nil, webp: true).photo.width, 8)
    }

    /// The website's tests have the same (dm_photos_test.mjs).
    func testOnlyOnePlainWebPFrameIsAPhoto() throws {
        let webp = try XCTUnwrap(Data(base64Encoded: Self.webp))
        XCTAssertEqual(MessagePhoto.size(of: webp), MessagePhoto.Size(width: 8, height: 6))
        let made = try MessagePhoto.seal(webp)
        XCTAssertEqual(try MessagePhoto.open(made.sealed, made.photo), webp)
        XCTAssertNotNil(ImageStore.decode(webp, side: 100))

        func changed(_ at: Int, _ byte: UInt8) -> Data {
            var data = webp
            data[at] = byte
            return data
        }
        let refused = [webp + Data([0, 0]), webp.dropLast(2), webp.prefix(29), changed(0, 0x52 + 1), changed(8, 0), changed(15, 0x4C), changed(15, 0x58),
                       changed(20, webp[20] | 1), changed(23, 0)]
        for data in refused {
            XCTAssertNil(MessagePhoto.size(of: Data(data)))
            XCTAssertThrowsError(try MessagePhoto.seal(Data(data)))
        }
    }

    /// A square going down a wall, `count` times over a second or so.
    private func gif(_ width: Int, _ height: Int, count: Int, plays: Int = 0, noisy: Bool = false) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, count, nil))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        for index in 0..<count {
            let frame = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
                UIColor(red: 0, green: 0, blue: 1, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                for spot in 0..<(noisy ? 900 : 0) {
                    UIColor(hue: CGFloat((spot * 37 + index * 11) % 100) / 100, saturation: 1, brightness: 1, alpha: 1).setFill()
                    context.fill(CGRect(x: (spot * 71 + index * 13) % width, y: (spot * 113 + index * 29) % height, width: 9, height: 9))
                }
                UIColor(red: 1, green: 0, blue: 0, alpha: 1).setFill()
                context.fill(CGRect(x: 40, y: 20 * index, width: 20, height: 20))
            }
            CGImageDestinationAddImage(destination, try XCTUnwrap(frame.cgImage), [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.08]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return PhotoEncoder.playing(data as Data, plays)
    }

    func testAGIFThatMovesStaysOneThatDoes() async throws {
        let heard = Heard()
        let ready = try PhotoEncoder.prepare(try gif(120, 160, count: 6), maxBytes: nil, webp: true) { heard.add($0) }
        XCTAssertEqual(heard.all, heard.all.sorted())
        XCTAssertEqual(heard.all.last, 1)
        let sent = try MessagePhoto.open(ready.sealed, ready.photo)
        XCTAssertEqual(ready.preview.moving, sent)
        let film = try XCTUnwrap(MessagePhoto.film(sent))
        XCTAssertEqual(film.size, MessagePhoto.Size(width: 120, height: 160))
        XCTAssertEqual(film.plays, 0)
        XCTAssertEqual(film.frames.map(\.delay), Array(repeating: 80, count: 6))
        XCTAssertEqual(MessagePhoto.joined(film), sent)
        for frame in film.frames.dropFirst() { XCTAssertLessThan(frame.size.height, 60, "only what changed") }
        let source = try XCTUnwrap(CGImageSourceCreateWithData(sent as CFData, nil))
        XCTAssertEqual(type(sent), .webP)
        XCTAssertEqual(CGImageSourceGetCount(source), 6, "for the system too")

        let player = try XCTUnwrap(FilmPlayer(sent))
        for index in 0..<6 {
            let found = await player.frame(index)
            let frame = try XCTUnwrap(found?.cgImage)
            for at in 0..<8 {
                let spot = try XCTUnwrap(frame.cropping(to: CGRect(x: 45, y: at * 20 + 5, width: 10, height: 10)))
                let colour = try pixel(UIImage(cgImage: spot))
                XCTAssertEqual(colour[0] > 128, at == index, "frame \(index) at \(at): \(colour)")
            }
        }

        // Shared as it came: a GIF of the same length.
        let made = await OpenedPhoto.gif(sent)
        let back = try XCTUnwrap(made)
        XCTAssertEqual(type(back), .gif)
        XCTAssertEqual(CGImageSourceGetCount(try XCTUnwrap(CGImageSourceCreateWithData(back as CFData, nil))), 6)
        let again = try opened(PhotoEncoder.prepare(back, maxBytes: nil, webp: true))
        XCTAssertEqual(MessagePhoto.film(again)?.frames.map(\.delay), film.frames.map(\.delay))
        XCTAssertEqual(MessagePhoto.film(again)?.plays, 0)
    }

    func testAGIFPlaysAsOftenAsItDid() async throws {
        for plays in [1, 0, 2, 4] {
            let sent = try opened(PhotoEncoder.prepare(try gif(64, 80, count: 3, plays: plays), maxBytes: nil, webp: true))
            XCTAssertEqual(MessagePhoto.film(sent)?.plays, plays)
            let made = await OpenedPhoto.gif(sent)
            let shared = try XCTUnwrap(made)
            XCTAssertEqual(PhotoEncoder.plays(shared), plays, "shared")
            XCTAssertEqual(CGImageSourceGetCount(try XCTUnwrap(CGImageSourceCreateWithData(shared as CFData, nil))), 3)
        }
        let still = try PhotoEncoder.prepare(try gif(64, 80, count: 1), maxBytes: nil, webp: true)
        XCTAssertNil(still.preview.moving)
        let jpeg = try PhotoEncoder.prepare(try gif(64, 80, count: 3), maxBytes: nil, webp: false)
        XCTAssertNil(jpeg.preview.moving, "a site that takes no WebP gets its first frame")
    }

    func testHowOftenAGIFPlaysIsReadFromTheFile() {
        let head = Data("GIF89a".utf8) + Data([1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255])
        let frame = Data([0x21, 0xF9, 4, 0, 8, 0, 0, 0, 0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x44, 1, 0])
        func loop(_ again: UInt16, _ name: String = "NETSCAPE2.0") -> Data {
            Data([0x21, 0xFF, 11]) + Data(name.utf8) + Data([3, 1, UInt8(again & 0xFF), UInt8(again >> 8), 0])
        }
        let end = Data([0x3B])
        XCTAssertEqual(PhotoEncoder.plays(head + frame + frame + end), 1)
        XCTAssertEqual(PhotoEncoder.plays(head + loop(0) + frame + frame + end), 0)
        XCTAssertEqual(PhotoEncoder.plays(head + loop(1) + frame + frame + end), 2)
        XCTAssertEqual(PhotoEncoder.plays(head + frame + loop(300, "ANIMEXTS1.0") + frame + end), 301)
        XCTAssertEqual(PhotoEncoder.plays(head + loop(0xFFFF) + frame + end), 0xFFFF)
        XCTAssertEqual(PhotoEncoder.playing(head + loop(7) + frame + end, 1), head + frame + end)
        XCTAssertEqual(PhotoEncoder.playing(head + frame + end, 4), head + loop(3) + frame + end)
        XCTAssertEqual(PhotoEncoder.plays(head + loop(3, "XMP DataXMP") + frame + end), 1)
        let whole = head + loop(3) + frame + end
        for length in 0...whole.count { XCTAssertTrue([1, 4].contains(PhotoEncoder.plays(whole.prefix(length))), "cut at \(length)") }
    }

    func testALargeGIFIsMadeToFit() throws {
        let ready = try PhotoEncoder.prepare(try gif(600, 400, count: 20, noisy: true), maxBytes: 200_000, webp: true)
        XCTAssertLessThanOrEqual(ready.sealed.count, 200_000)
        let film = try XCTUnwrap(MessagePhoto.film(try MessagePhoto.open(ready.sealed, ready.photo)))
        XCTAssertGreaterThan(film.frames.count, 4)
        XCTAssertGreaterThanOrEqual(film.size.width, 200)
        XCTAssertEqual(film.frames.reduce(0) { $0 + $1.delay }, 1600, "as long as it was")
    }

    /// The website's tests have the same (dm_photos_test.mjs).
    func testOnlyAPlainFilmIsAPhoto() throws {
        let sent = try opened(PhotoEncoder.prepare(try gif(120, 160, count: 2), maxBytes: nil, webp: true))
        let film = try XCTUnwrap(MessagePhoto.film(sent))
        let second = 44 + 12 + film.frames[0].webp.count
        func changed(_ at: Int, _ byte: UInt8) -> Data {
            var data = sent
            data[at] = byte
            return data
        }
        let refused = [sent + Data([0, 0]), sent.dropLast(2), sent.prefix(44), changed(12, 0x57), changed(20, 0x12), changed(20, 0x0A), changed(24, 0), changed(33, 0x42),
                       changed(second, 0x42), changed(second + 5, 0xFF), changed(second + 8, 0x7F), changed(second + 11, 0x7F), changed(second + 14, 0), changed(second + 23, 0),
                       changed(second + 23, 3), changed(second + 24, 0x41), changed(second + 27, 0x4C)]
        for (index, data) in refused.enumerated() { XCTAssertNil(MessagePhoto.size(of: Data(data)), "\(index)") }
    }

    private func film(_ frame: MessagePhoto.Frame, count: Int) -> Data {
        MessagePhoto.joined(MessagePhoto.Film(size: frame.size, plays: 0, frames: Array(repeating: frame, count: count)))
    }

    func testAFilmLongerThanAnyIsMadeIsRefused() throws {
        let webp = try XCTUnwrap(Data(base64Encoded: Self.webp))
        let frame = MessagePhoto.Frame(x: 0, y: 0, size: try XCTUnwrap(MessagePhoto.size(of: webp)), delay: 40, webp: webp)
        XCTAssertEqual(MessagePhoto.film(film(frame, count: MessagePhoto.mostFrames))?.frames.count, 300)
        XCTAssertNil(MessagePhoto.size(of: film(frame, count: MessagePhoto.mostFrames + 1)))
        XCTAssertNotNil(OpenedPhoto(film(frame, count: 2), side: 100)?.moving)
        let one = try XCTUnwrap(OpenedPhoto(film(frame, count: 1), side: 100))
        XCTAssertNil(one.moving, "nothing to play")
    }

    private func block(_ width: Int, _ height: Int, _ color: CGColor) throws -> Data {
        let canvas = try XCTUnwrap(PhotoEncoder.canvas(MessagePhoto.Size(width: width, height: height)))
        canvas.setFillColor(color)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(PhotoEncoder.webp(canvas, quality: 0.8))
    }

    func testAFilmIsDrawnNoLargerThanOneIsSent() async throws {
        let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        let size = MessagePhoto.Size(width: 3840, height: 128), small = MessagePhoto.Size(width: 64, height: 64)
        let picture = MessagePhoto.joined(MessagePhoto.Film(size: size, frames: [
            MessagePhoto.Frame(x: 0, y: 0, size: size, delay: 40, webp: try block(3840, 128, red)),
            MessagePhoto.Frame(x: 3776, y: 64, size: small, delay: 40, webp: try block(64, 64, blue)),
        ]))
        let player = try XCTUnwrap(FilmPlayer(picture))
        await player.draw(0)
        let shown = await player.frame(1)
        let frame = try XCTUnwrap(shown?.cgImage)
        XCTAssertEqual([frame.width, frame.height], [1920, 64])
        for (x, y, isBlue) in [(1892, 36, true), (1892, 4, false), (4, 36, false)] {
            let colour = try pixel(UIImage(cgImage: try XCTUnwrap(frame.cropping(to: CGRect(x: x, y: y, width: 24, height: 24)))))
            XCTAssertEqual(colour[2] > 128, isBlue, "\(x), \(y): \(colour)")
            XCTAssertEqual(colour[0] > 128, !isBlue, "\(x), \(y): \(colour)")
        }

        // Shared, all of a long one are in memory at once.
        let full = MessagePhoto.Frame(x: 0, y: 0, size: MessagePhoto.Size(width: 1920, height: 1080), delay: 40, webp: try block(1920, 1080, red))
        let long = try XCTUnwrap(FilmPlayer(film(full, count: MessagePhoto.mostFrames), keepsFrames: true))
        let kept = await long.frame(0)
        let first = try XCTUnwrap(kept?.cgImage)
        XCTAssertLessThan(first.width * first.height * 4 * MessagePhoto.mostFrames, 260 << 20)
        XCTAssertEqual(Double(first.width) / Double(first.height), 16 / 9, accuracy: 0.01)
        let whole = await FilmPlayer(film(full, count: MessagePhoto.mostFrames))?.frame(0)
        XCTAssertEqual(whole?.cgImage?.width, 1920, "as it was sent where each is let go of")
    }

    func testAPictureOfSeveralIsSentAsTheOneItStandsFor() throws {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 2, nil) else { throw XCTSkip("no HEIC encoder here") }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyPrimaryImage: 1] as CFDictionary)
        for color in [UIColor.red, .blue] { CGImageDestinationAddImage(destination, try XCTUnwrap(UIImage(data: picture(200, 160, color))?.cgImage), nil) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let primary = CGImageSourceGetPrimaryImageIndex(try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil)))
        let colour = try pixel(PhotoEncoder.prepare(data as Data, maxBytes: nil, webp: true).preview.still)
        XCTAssertGreaterThan(colour[primary == 0 ? 0 : 2], 200, "\(primary): \(colour)")
    }

    func testAPhotoTakenOutIsNoLongerCompressed() async throws {
        let app = makeApp()
        let conversation = await opened(app)
        let large = try gif(800, 600, count: 40, noisy: true), small = picture()
        conversation.attach([{ large }, { small }])
        try await wait { (conversation.photos.items.first?.progress ?? 0) > 0 }
        conversation.photos.remove(try XCTUnwrap(conversation.photos.items.first))
        let start = ContinuousClock.now
        try await wait { conversation.photos.isReady }
        XCTAssertEqual(conversation.photos.items.count, 1)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5), "the next one waited for it")
        XCTAssertNil(conversation.actionError)
    }

    func testAPictureFitsWhatTheSiteTakes() throws {
        // Noise, which hardly compresses.
        var pixels = [UInt8](repeating: 0, count: 2400 * 2400 * 4)
        var seed: UInt32 = 7
        for i in pixels.indices {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            pixels[i] = UInt8(truncatingIfNeeded: seed >> 24)
        }
        let context = try XCTUnwrap(CGContext(data: &pixels, width: 2400, height: 2400, bitsPerComponent: 8, bytesPerRow: 2400 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let noise = try XCTUnwrap(UIImage(cgImage: try XCTUnwrap(context.makeImage())).jpegData(compressionQuality: 0.9))
        let ready = try PhotoEncoder.prepare(noise, maxBytes: 300_000, webp: true)
        XCTAssertLessThanOrEqual(ready.sealed.count, 300_000)
        XCTAssertLessThan(ready.photo.width, 1080, "smaller until it fits")
        XCTAssertThrowsError(try PhotoEncoder.prepare(noise, maxBytes: 20_000, webp: true)) { XCTAssertEqual($0 as? PhotoEncoder.Trouble, .tooLarge) }
        XCTAssertThrowsError(try PhotoEncoder.prepare(Data("not a picture".utf8), maxBytes: nil, webp: true)) { XCTAssertEqual($0 as? PhotoEncoder.Trouble, .unreadable) }
    }

    func testWhatIsSeeThroughIsSentOnWhite() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let png = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format).pngData { _ in }
        let ready = try PhotoEncoder.prepare(png, maxBytes: nil, webp: true)
        XCTAssertGreaterThan(try pixel(ready.preview.still)[0], 250)
    }

    /// 8 by 6, from Pillow.
    private static let webp = "UklGRjoAAABXRUJQVlA4IC4AAADQAQCdASoIAAYAAcAsJaACdLoB+AADsAD+7U3f/Cr43IWt//YO/oO/oO/04AAA"

    /// What a picture averages to.
    private func pixel(_ image: UIImage) throws -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(try XCTUnwrap(image.cgImage), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Array(pixel.prefix(3))
    }

    private func opened(_ ready: PhotoEncoder.Prepared) throws -> Data {
        try MessagePhoto.open(ready.sealed, ready.photo)
    }

    private func type(_ data: Data) -> UTType? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType).flatMap { UTType($0 as String) }
    }

    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var told: [Double] = []
        var all: [Double] { lock.withLock { told } }
        func add(_ done: Double) { lock.withLock { told.append(done) } }
    }

    private func properties(_ data: Data) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return [:] }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    // MARK: - Sent

    func testAPhotoGoesUpOnceAndIsShownFromThisDevice() async throws {
        let app = makeApp()
        let conversation = await opened(app)
        XCTAssertTrue(conversation.takesPhotos)
        XCTAssertFalse(conversation.canSend)
        try await attach([picture()], to: conversation)
        XCTAssertTrue(conversation.canSend, "a photo needs no words")
        conversation.draft = "  lunch  "
        conversation.send(app: app)
        XCTAssertTrue(conversation.photos.items.isEmpty)
        XCTAssertEqual(conversation.pending.map(\.text), ["\u{1F4F7} lunch"])
        try await wait { conversation.pending.isEmpty }

        let form = try XCTUnwrap(PhotoSite.posts("send").first)
        XCTAssertNil(form["text"], "the words never go to the site")
        XCTAssertEqual(form["photo"], PhotoSite.uploads.first?.id)
        XCTAssertEqual(PhotoSite.uploads.count, 1)
        let message = try XCTUnwrap(conversation.messages.last)
        XCTAssertEqual(message.caption, "lunch")
        XCTAssertFalse(message.canEdit(serverNow: .distantPast))
        let photo = try XCTUnwrap(message.photo)
        XCTAssertNoThrow(try MessagePhoto.open(try XCTUnwrap(PhotoSite.uploads.first?.sealed), photo))
        XCTAssertTrue(UnsentMessages.load(player).isEmpty)
        XCTAssertNotNil(MessagePhotos.shared.cached(photo), "drawn at once")

        // The other player's device opens it too.
        let context = MessageCrypto.Context(sender: PhotoSite.me, recipient: PhotoSite.them, nonce: form["nonce"])
        XCTAssertEqual(try MessageCrypto.opening(try XCTUnwrap(form["cipher"]), with: PhotoSite.theirs, context: context).photo?.info, photo.info)

        try await wait { self.isOnDisk(message.id) }
        _ = try await MessagePhotos.shared.whole(message, account: app.account)
        XCTAssertEqual(PhotoSite.fetches, 0, "one's own isn't fetched back")
    }

    func testASiteThatTakesNoWebPGetsAJPEG() async throws {
        let app = makeApp()
        for (photos, kind) in [(#"{"max_bytes":1884188}"#, UTType.jpeg), (#"{"max_bytes":1884188,"webp":true}"#, .webP), (#"{"max_bytes":1884188,"webp":false}"#, .jpeg)] {
            PhotoSite.photos = photos
            let conversation = await opened(app)
            try await attach([picture()], to: conversation)
            conversation.send(app: app)
            try await wait { conversation.pending.isEmpty }
            let photo = try XCTUnwrap(conversation.messages.last?.photo)
            XCTAssertEqual(type(try MessagePhoto.open(try XCTUnwrap(PhotoSite.uploads.last?.sealed), photo)), kind)
        }
    }

    func testAPhotosProgressOnlyGrows() async throws {
        let draft = PhotoDraft()
        draft.add([{ try await Task.sleep(for: .seconds(30)); return nil }], maxBytes: nil, webp: true) { _ in }
        let item = try XCTUnwrap(draft.items.first)
        XCTAssertEqual(item.progress, 0)
        draft.advance(item.id, to: 0.6)
        draft.advance(item.id, to: 0.35)
        XCTAssertEqual(draft.items.first?.progress, 0.6)
        XCTAssertFalse(draft.isReady)
        draft.clear()
        draft.advance(item.id, to: 0.7)
        XCTAssertTrue(draft.items.isEmpty)
    }

    func testAfterALostConnectionOnlyTheMessageGoesAgain() async throws {
        let app = makeApp()
        let conversation = await opened(app)
        try await attach([picture()], to: conversation)
        PhotoSite.drops = ["send"]
        conversation.send(app: app)
        try await wait { conversation.pending.first?.waiting != nil }
        let nonce = try XCTUnwrap(conversation.pending.first?.nonce)
        XCTAssertNotNil(UnsentMessages.load(player).first?.uploaded)

        conversation.sendWaiting(app: app)
        try await wait { conversation.pending.isEmpty }
        XCTAssertEqual(PhotoSite.uploads.count, 1)
        XCTAssertEqual(PhotoSite.posts("send").map { $0["nonce"] }, [nonce, nonce])
        XCTAssertEqual(PhotoSite.posts("send").map { $0["photo"] }, [PhotoSite.uploads[0].id, PhotoSite.uploads[0].id])
    }

    func testAPhotoStillGoingUpWhenItsConversationIsLeftOrOpenedGoesUpOnce() async throws {
        let app = makeApp()
        let conversation = await opened(app)
        try await attach([picture()], to: conversation)
        PhotoSite.held = "photo"
        conversation.send(app: app)
        try await wait { PhotoSite.isHolding }
        let inbox = Task { await UnsentMessages.sendWaiting(app: app) }
        let again = await opened(app)
        XCTAssertEqual(again.pending.count, 1)
        try await Task.sleep(for: .milliseconds(200))
        PhotoSite.release()
        await inbox.value
        try await wait { conversation.pending.isEmpty && again.pending.isEmpty }
        XCTAssertEqual(PhotoSite.uploads.count, 1)
        XCTAssertEqual(PhotoSite.posts("send").count, 1)
        XCTAssertEqual(again.messages.count, 1)
        XCTAssertTrue(UnsentMessages.load(player).isEmpty)
    }

    func testAPhotoLostOnTheWayIsNotSentUpWithEveryAnswer() async throws {
        UnsentMessages.pauses = [60]
        defer { UnsentMessages.pauses = [5, 15, 45] }
        let app = makeApp()
        let conversation = await opened(app)
        try await attach([picture()], to: conversation)
        PhotoSite.drops = ["photo"]
        conversation.send(app: app)
        try await wait { conversation.pending.first?.waiting != nil }
        await conversation.poll(app: app)
        try await UnsentMessages.sendFirst(to: player, app: app)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(PhotoSite.uploads.count, 1, "nor does it hold a reply typed on a notification")
        XCTAssertNotNil(conversation.pending.first?.waiting)
        conversation.backOnline(app: app)
        try await wait { conversation.pending.isEmpty }
        XCTAssertEqual(PhotoSite.uploads.count, 2)
        XCTAssertEqual(PhotoSite.posts("send").count, 1)
    }

    func testAMessageWhoseAnswerWasLostIsShownOnce() async throws {
        let app = makeApp()
        let conversation = await opened(app)
        try await attach([picture()], to: conversation)
        PhotoSite.drops = ["send"]
        conversation.send(app: app)
        try await wait { conversation.pending.first?.waiting != nil }
        let lost = try XCTUnwrap(UnsentMessages.load(player).first)

        await conversation.poll(app: app)
        XCTAssertTrue(conversation.pending.isEmpty)
        XCTAssertEqual(conversation.messages.map(\.nonce), [lost.nonce])
        XCTAssertTrue(UnsentMessages.load(player).isEmpty)
        XCTAssertEqual(PhotoSite.posts("send").count, 1, "the site has it")

        UnsentMessages.keep(PendingMessage(nonce: lost.nonce, text: lost.text, at: Date().addingTimeInterval(-700)), for: player)
        let again = await opened(app)
        XCTAssertTrue(again.pending.isEmpty, "not one to send by hand")
        XCTAssertTrue(UnsentMessages.load(player).isEmpty)
    }

    func testADeviceAddedSinceTheFriendWasVerifiedIsAskedAbout() async throws {
        UserDefaults.standard.removeObject(forKey: MessageDeviceBook.verifiedKey)
        defer { UserDefaults.standard.removeObject(forKey: MessageDeviceBook.verifiedKey) }
        PhotoSite.encrypted = true
        let app = makeApp()
        let conversation = await opened(app)
        func say(_ words: String) {
            conversation.draft = words
            conversation.send(app: app)
        }
        conversation.setVerified(try await app.account.friendCode(player).devices, app: app)
        XCTAssertEqual(conversation.check, .verified)
        say("one")
        try await wait { conversation.pending.isEmpty }

        PhotoSite.another = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())
        await conversation.poll(app: app)
        XCTAssertEqual(conversation.check, .changed(theirs: true, mine: false))
        say("two")
        say("three")
        try await wait { conversation.pending.filter { $0.failed != nil }.count == 2 }
        XCTAssertEqual(PhotoSite.posts("send").count, 1)
        let ask = try XCTUnwrap(conversation.consent)
        XCTAssertEqual(ask.reason, "devices_changed")
        await conversation.agree(to: ask, app: app)
        XCTAssertTrue(conversation.pending.isEmpty)
        XCTAssertEqual(conversation.check, .none)
        XCTAssertEqual(conversation.messages.map(\.text), ["one", "two", "three"])

        conversation.setVerified(try await app.account.friendCode(player).devices, app: app)
        say("four")
        try await wait { conversation.pending.isEmpty }
        XCTAssertNil(conversation.consent)
    }

    func testAPhotoTheSiteLetGoOfGoesUpAgainOnce() async throws {
        let app = makeApp()
        let conversation = await opened(app)
        try await attach([picture()], to: conversation)
        PhotoSite.refusals = ["send": ["photo_gone"]]
        conversation.send(app: app)
        try await wait { conversation.pending.isEmpty }
        XCTAssertEqual(PhotoSite.uploads.count, 2)
        XCTAssertEqual(PhotoSite.uploads[0].sealed, PhotoSite.uploads[1].sealed)

        try await attach([picture(100, 100)], to: conversation)
        PhotoSite.refusals = ["send": ["photo_gone", "photo_gone"]]
        conversation.send(app: app)
        try await wait { conversation.pending.first?.failed != nil }
        XCTAssertEqual(conversation.pending.first?.refused, "photo_gone")
        XCTAssertEqual(PhotoSite.uploads.count, 4)
    }

    func testSeveralGoInOrderAndTheFirstTakesTheWordsAndTheReply() async throws {
        let app = makeApp()
        PhotoSite.receive("look at this")
        let conversation = await opened(app)
        conversation.startReplying(try XCTUnwrap(conversation.messages.first))
        try await attach([picture(100, 100), picture(200, 100), picture(300, 100)], to: conversation)
        conversation.draft = "all three"
        conversation.send(app: app)
        try await wait { conversation.pending.isEmpty }
        let sent = conversation.messages.suffix(3)
        XCTAssertEqual(sent.map { $0.photo?.width }, [100, 200, 300])
        XCTAssertEqual(sent.map(\.caption), ["all three", "", ""])
        XCTAssertEqual(PhotoSite.posts("send").map { $0["reply_to"] }, ["1", nil, nil])
    }

    func testNoMoreThanTenAtATime() async throws {
        let app = makeApp()
        let conversation = await opened(app)
        let small = picture(20, 20)
        conversation.attach(Array(repeating: { small }, count: 12))
        XCTAssertEqual(conversation.photos.items.count, 10)
        try await wait { conversation.actionError != nil }
        try await wait { conversation.photos.isReady }
        conversation.photos.remove(conversation.photos.items[0])
        XCTAssertEqual(conversation.photos.room, 1)
        conversation.actionError = nil
        conversation.attach([{ Data("not a picture".utf8) }])
        try await wait { conversation.actionError != nil }
        XCTAssertEqual(conversation.photos.items.count, 9, "one that can't be opened goes")
    }

    func testAnEditSetsThePhotosAside() async throws {
        let app = makeApp()
        let conversation = await opened(app)
        try await attach([picture()], to: conversation)
        let mine = try JSONDecoder().decode(DirectMessage.self, from: Data(#"{"id":2,"from_me":true,"text":"old","sent":1764147600,"editable_until":4102444800}"#.utf8))
        conversation.startEditing(mine)
        XCTAssertFalse(conversation.isSendingPhotos)
        conversation.draft = ""
        XCTAssertFalse(conversation.canSend)
        conversation.stopEditing()
        XCTAssertTrue(conversation.isSendingPhotos)
        XCTAssertTrue(conversation.canSend)
        conversation.draft = String(repeating: "x", count: 999)
        XCTAssertFalse(conversation.canSend, "the camera before the words counts too")
        XCTAssertEqual(conversation.charactersLeft, -1)
    }

    func testAWaitingPhotoGoesAfterTheAppIsOpenedAgain() async throws {
        let app = makeApp()
        var conversation: ConversationModel? = await opened(app)
        try await attach([picture()], to: try XCTUnwrap(conversation))
        PhotoSite.isOffline = true
        conversation?.send(app: app)
        try await wait { conversation?.pending.first?.waiting != nil }
        conversation = nil
        UnsentPhotos.reread()
        MessageKeptFile.reread()
        PhotoSite.isOffline = false

        await UnsentMessages.sendWaiting(app: makeApp())
        XCTAssertEqual(PhotoSite.posts("send").count, 1)
        XCTAssertTrue(UnsentMessages.load(player).isEmpty)
    }

    func testAPhotoWhoseFileIsGoneSaysSo() async throws {
        let app = makeApp()
        let photo = try MessagePhoto.seal(picture()).photo
        UnsentMessages.keep(PendingMessage(nonce: "nonce-lost1234", text: "\u{1F4F7} Photo", at: Date(), photo: photo), for: player)
        await UnsentMessages.sendWaiting(app: app)
        XCTAssertEqual(UnsentMessages.load(player).first?.refused, "photo_lost")
        XCTAssertTrue(PhotoSite.posts("send").isEmpty)
    }

    func testAPhotoCalledOffWhileItGoesUpIsNotSent() async throws {
        let app = makeApp()
        let conversation = await opened(app)
        try await attach([picture()], to: conversation)
        PhotoSite.held = "photo"
        conversation.send(app: app)
        try await wait { PhotoSite.isHolding }
        conversation.discard(try XCTUnwrap(conversation.pending.first))
        PhotoSite.release()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(PhotoSite.posts("send").isEmpty)
        XCTAssertTrue(conversation.pending.isEmpty)
        XCTAssertNil(conversation.actionError)
    }

    func testSigningOutTakesUnsentPhotosWithIt() async throws {
        let app = makeApp()
        let conversation = await opened(app)
        try await attach([picture(), picture()], to: conversation)
        PhotoSite.held = "photo"
        conversation.send(app: app)
        try await wait { PhotoSite.isHolding }
        let nonce = try XCTUnwrap(conversation.pending.first?.nonce)
        OfflineStore.clear()
        MessageStore.forget()
        PhotoSite.release()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(PhotoSite.posts("send").isEmpty)
        let kept = await UnsentPhotos.data(nonce)
        XCTAssertNil(kept)
        XCTAssertTrue(PhotoDraft.of(player).items.isEmpty)
    }

    func testWithNoDeviceOfTheirsItSaysPhotosAreAlwaysEncrypted() async throws {
        let app = makeApp()
        PhotoSite.theyHaveKeys = false
        let conversation = await opened(app)
        let small = picture()
        conversation.attach([{ small }])
        XCTAssertTrue(conversation.photos.items.isEmpty)
        try await wait { conversation.actionError != nil }
        XCTAssertEqual(conversation.actionError, MessageRefusal.text("no_photo_keys", name: "Jeff"))

        // Theirs went meanwhile.
        PhotoSite.theyHaveKeys = true
        let again = await opened(app)
        try await attach([picture()], to: again)
        PhotoSite.refusals = ["photo": ["no_keys"]]
        again.send(app: app)
        try await wait { again.pending.first?.failed != nil }
        XCTAssertEqual(again.pending.first?.failed, MessageRefusal.text("no_photo_keys", name: "Jeff"))
        XCTAssertNil(again.pending.first?.refused, "it can go once they have one")
    }

    func testPhotosAreOfferedOnlyWhereTheSiteTakesThem() async throws {
        let app = makeApp()
        PhotoSite.photos = nil
        let before = await opened(app)
        XCTAssertFalse(before.takesPhotos, "a site from before photos")
        PhotoSite.photos = "null"
        let off = await opened(app)
        XCTAssertFalse(off.takesPhotos)
        PhotoSite.photos = #"{"max_bytes":1884188}"#
        await off.poll(app: app)
        XCTAssertTrue(off.takesPhotos)
        PhotoSite.photos = nil
        await off.poll(app: app)
        XCTAssertTrue(off.takesPhotos, "an answer that doesn't say changes nothing")
    }

    // MARK: - Shown

    func testTheirsIsFetchedOnceAndThenKept() async throws {
        let app = makeApp()
        let jpeg = picture(640, 480)
        try PhotoSite.receive(jpeg, "for you")
        let conversation = await opened(app)
        let message = try XCTUnwrap(conversation.messages.first)
        let photo = try XCTUnwrap(message.photo)
        XCTAssertFalse(message.untraced)
        XCTAssertFalse(MessagePhotos.shared.isKept(photo, in: message.id))
        async let one = MessagePhotos.shared.image(photo, in: message.id, theirs: true, account: app.account)
        async let two = MessagePhotos.shared.image(photo, in: message.id, theirs: true, account: app.account)
        let images = try await [one, two]
        XCTAssertEqual(images.map(\.still.size), [CGSize(width: 640, height: 480), CGSize(width: 640, height: 480)])
        XCTAssertEqual(PhotoSite.fetches, 1)
        try await wait { self.isOnDisk(1) }
        PhotoSite.isOffline = true
        _ = try await MessagePhotos.shared.whole(message, account: app.account)
        XCTAssertEqual(PhotoSite.fetches, 1, "from this device")
    }

    /// The website's engine gave these for the same pixels.
    func testTheCheckScoresAsTheWebsiteDoes() async throws {
        func look(_ color: (Int, Int) -> (Int, Int, Int)) throws -> CGImage {
            let side = PhotoCheck.side
            var bytes: [UInt8] = []
            for y in 0..<side {
                for x in 0..<side {
                    let (red, green, blue) = color(x, y)
                    bytes += [UInt8(red), UInt8(green), UInt8(blue), 255]
                }
            }
            let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
            return try XCTUnwrap(CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        }
        let ramp = try look { x, y in (x, y, (x + y) >> 1) }
        let tiles = try look { x, y in
            let light = ((x >> 4) + (y >> 4)) & 1 == 1
            return light ? (230, 170, 140) : (60, 30, 20)
        }
        let weave = try look { x, y in ((x ^ y) & 255, (x * 3) & 255, (y * 5) & 255) }
        let right: [[Float]] = [[0.8874, 0.0202, 0.0874, 0.004, 0.0009], [0.0113, 0.0013, 0.9865, 0.0008, 0.0001], [0.0451, 0.0001, 0.9548, 0, 0]]
        for (look, expected) in zip([ramp, tiles, weave], right) {
            nonisolated(unsafe) let image = look
            let scores = try await PhotoCheck.shared.scores(image)
            XCTAssertEqual(scores.count, expected.count)
            for (score, right) in zip(scores, expected) { XCTAssertEqual(score, right, accuracy: 0.05, "\(scores)") }
        }
        XCTAssertTrue(PhotoCheck.isSensitive([0, 0.3, 0.4, 0.3, 0]))
        XCTAssertTrue(PhotoCheck.isSensitive([0, 0, 0.1, 0.1, 0.8]))
        XCTAssertFalse(PhotoCheck.isSensitive([0, 0, 0.2, 0, 0.8]))
    }

    func testOnlyWhatTheCheckFindsIsBlurredUntilAskedFor() async throws {
        let app = makeApp()
        try PhotoSite.receive(picture(300, 200, .systemRed), "")
        try PhotoSite.receive(picture(200, 300), "")
        MessagePhotos.shared.check = { MessagePhoto.size(of: $0)?.width == 300 }
        let messages = await opened(app).messages
        for message in messages { _ = try await MessagePhotos.shared.image(try XCTUnwrap(message.photo), in: message.id, theirs: true, account: app.account) }
        XCTAssertEqual(messages.map { PhotoBubble.Source.message($0).isVeiled }, [true, false])
        MessagePhotos.shared.reveal(try XCTUnwrap(messages[0].photo))
        _ = try await MessagePhotos.shared.whole(messages[0], account: app.account)
        XCTAssertFalse(PhotoBubble.Source.message(messages[0]).isVeiled, "asked for once")
    }

    func testOnesOwnPhotoIsNeverChecked() async throws {
        let app = makeApp()
        let conversation = await opened(app)
        MessagePhotos.shared.check = { _ in true }
        try await attach([picture()], to: conversation)
        conversation.send(app: app)
        try await wait { conversation.pending.isEmpty }
        let message = try XCTUnwrap(conversation.messages.last)
        _ = try await MessagePhotos.shared.whole(message, account: app.account)
        XCTAssertTrue(MessagePhotos.shared.veiled.isEmpty)
    }

    func testAPhotoThatIsGoneOrNotTheSendersSaysSo() async throws {
        let app = makeApp()
        try PhotoSite.receive(picture(), "")
        try PhotoSite.receive(picture(), "")
        try PhotoSite.receive(picture(), "swapped")
        PhotoSite.stored[1] = nil
        PhotoSite.stored[2]?[200] ^= 1
        PhotoSite.swapEnvelopePhoto(of: 3, with: 2)
        let conversation = await opened(app)
        XCTAssertEqual(conversation.messages.map(\.shownText), [String(localized: "\u{1F4F7} Photo"), String(localized: "\u{1F4F7} Photo"), "\u{1F4F7} swapped"])
        for (message, trouble) in zip(conversation.messages, [MessagePhotos.Trouble.gone, .broken, .broken]) {
            do {
                _ = try await MessagePhotos.shared.whole(message, account: app.account)
                XCTFail("\(message.id) was shown")
            } catch {
                XCTAssertEqual(error as? MessagePhotos.Trouble, trouble, "\(message.id)")
            }
        }
        XCTAssertTrue(conversation.messages[2].hasPhoto)
        XCTAssertNil(conversation.messages[2].photo)
        XCTAssertEqual(conversation.messages[2].caption, "swapped")
        PhotoSite.isOffline = true
        do {
            _ = try await MessagePhotos.shared.whole(conversation.messages[0], account: app.account)
            XCTFail("shown with no connection")
        } catch {
            XCTAssertEqual(error as? MessagePhotos.Trouble, .unreachable)
        }
    }

    func testKeptConversationsKeepWhatOpensTheirPhotos() async throws {
        let app = makeApp()
        try PhotoSite.receive(picture(), "one")
        let first = await opened(app)
        let photo = try XCTUnwrap(first.messages.first?.photo)
        try await wait { MessageCache.thread(self.player)?.photos?[1] == photo }
        let copy = try XCTUnwrap(MessageCache.thread(player))
        let back = try JSONDecoder().decode(MessageCache.ThreadCopy.self, from: JSONEncoder().encode(copy))
        XCTAssertEqual(back.restored(), first.messages)
        XCTAssertEqual(back.photoBytes, 1_884_188)
        XCTAssertEqual(back.photosWebP, true)

        var older = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(copy)) as? [String: Any])
        for key in ["photos", "brokenPhotos", "photoBytes", "photosWebP"] { older[key] = nil }
        let restored = try JSONDecoder().decode(MessageCache.ThreadCopy.self, from: JSONSerialization.data(withJSONObject: older)).restored()
        XCTAssertEqual(restored.map(\.text), ["\u{1F4F7} one"], "one kept before photos")
        XCTAssertNil(restored.first?.photo)
    }

    func testADeletedPhotoLeavesThisDevice() async throws {
        let app = makeApp()
        try PhotoSite.receive(picture(), "")
        let conversation = await opened(app)
        let message = try XCTUnwrap(conversation.messages.first), photo = try XCTUnwrap(message.photo)
        _ = try await MessagePhotos.shared.image(photo, in: 1, theirs: true, account: app.account)
        try await wait { self.isOnDisk(1) }
        PhotoSite.delete(1)
        await conversation.poll(app: app)
        XCTAssertEqual(conversation.messages.map(\.deleted), [true])
        XCTAssertNil(MessagePhotos.shared.cached(photo))
        try await wait { !self.isOnDisk(1) }
    }

    /// Even for a message kept from an earlier launch, which this one hasn't opened yet.
    func testAReportCarriesWhatProvesThePhoto() async throws {
        try PhotoSite.receive(picture(), "rude")
        let first = await opened(makeApp())
        let photo = try XCTUnwrap(first.messages.first?.photo)
        try await wait { MessageCache.thread(self.player)?.photos?[1] == photo }

        let app = makeApp()
        _ = try await app.account.conversations()
        let kept = ConversationModel(playerID: player, name: "Jeff")
        let filed = await kept.report(try XCTUnwrap(kept.messages.first), reason: .harassment, note: "", app: app)
        XCTAssertTrue(filed)
        let form = try XCTUnwrap(PhotoSite.posts("report").first)
        XCTAssertEqual(form["text"], "\u{1F4F7} rude")
        XCTAssertEqual(form["photo_info"], photo.info)
        XCTAssertEqual(form["photo_seed"], photo.seed)
        XCTAssertFalse(photo.seed.isEmpty)
        XCTAssertFalse(form["franking"]?.isEmpty ?? true)
    }
}

/// One conversation the way the site keeps it: sealed envelopes and sealed photos, which it can't read.
private final class PhotoSite: URLProtocol {
    static let me = "0123456789abcdef0123456789abcdef"
    static let them = "ab12cd34000011112222333344445555"
    static let theirs = MessageCrypto.DeviceKey(privateKey: P256.KeyAgreement.PrivateKey())

    private struct Kept {
        let id: Int
        let fromMe: Bool
        var body: [String: Any]
    }

    nonisolated(unsafe) static var isOffline = false
    nonisolated(unsafe) static var theyHaveKeys = true
    nonisolated(unsafe) static var photos: String?
    nonisolated(unsafe) static var encrypted = false
    /// A second device of theirs.
    nonisolated(unsafe) static var another: MessageCrypto.DeviceKey?
    /// Reasons to refuse the next ones with, by action.
    nonisolated(unsafe) static var refusals: [String: [String]] = [:]
    /// Actions whose next answer is lost.
    nonisolated(unsafe) static var drops: Set<String> = []
    nonisolated(unsafe) static var held: String?
    nonisolated(unsafe) static var uploads: [(id: String, sealed: Data)] = []
    nonisolated(unsafe) static var stored: [Int: Data] = [:]
    nonisolated(unsafe) static var fetches = 0
    nonisolated(unsafe) private static var posted: [[String: String]] = []
    nonisolated(unsafe) private static var messages: [Kept] = []
    nonisolated(unsafe) private static var changed: [Int] = []
    nonisolated(unsafe) private static var myDevice: (device: String, key: String)?
    nonisolated(unsafe) private static var waiting: [() -> Void] = []

    static var isHolding: Bool { !waiting.isEmpty }

    static func reset() {
        isOffline = false
        theyHaveKeys = true
        photos = #"{"max_bytes":1884188,"webp":true}"#
        encrypted = false
        another = nil
        refusals = [:]
        drops = []
        held = nil
        uploads = []
        stored = [:]
        fetches = 0
        posted = []
        messages = []
        changed = []
        myDevice = nil
        waiting = []
    }

    static func release() {
        held = nil
        let answers = waiting
        waiting = []
        answers.forEach { $0() }
    }

    static func posts(_ action: String) -> [[String: String]] { posted.filter { $0["action"] == action } }

    static func receive(_ text: String) {
        let id = messages.count + 1
        messages.append(Kept(id: id, fromMe: false, body: ["id": id, "from_me": false, "text": text, "sent": 1_764_147_600]))
    }

    /// Sealed for this device, whose key this makes for account 4545.
    @MainActor
    static func receive(_ jpeg: Data, _ caption: String) throws {
        let id = messages.count + 1, nonce = "nonce-theirs-\(id)"
        let made = try MessagePhoto.seal(jpeg)
        let mine = try XCTUnwrap(MessageKeychain.key(for: 4545))
        let devices = [mine, theirs].map { MessageKeys.Device(device: $0.device, key: $0.publicKey) }
        let cipher = try MessageCrypto.seal(MessageText.photoWords(caption), for: devices, from: theirs,
                                            context: MessageCrypto.Context(sender: them, recipient: me, nonce: nonce), photo: made.photo)
        messages.append(Kept(id: id, fromMe: false, body: ["id": id, "from_me": false, "cipher": cipher, "nonce": nonce, "sent": 1_764_147_600]))
        stored[id] = made.sealed
    }

    static func swapEnvelopePhoto(of id: Int, with other: Int) {
        func envelope(_ id: Int) -> [String: Any] {
            (try? JSONSerialization.jsonObject(with: Data((messages[id - 1].body["cipher"] as? String ?? "").utf8))) as? [String: Any] ?? [:]
        }
        var changed = envelope(id)
        changed["p"] = envelope(other)["p"]
        messages[id - 1].body["cipher"] = (try? JSONSerialization.data(withJSONObject: changed)).map { String(decoding: $0, as: UTF8.self) }
    }

    static func delete(_ id: Int) {
        messages[id - 1].body = ["id": id, "from_me": messages[id - 1].fromMe, "deleted": true, "sent": 1_764_147_600]
        stored[id] = nil
        changed.append(id)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        guard !Self.isOffline else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        var kind = "", status = 200
        var body = Data(#"{"ok":true,"api":1}"#.utf8)
        if url.path().hasSuffix("/account.php") {
            body = Data(#"{"ok":true,"api":1,"account":{"id":4545,"username":"me"},"settings":{"publicaccount":1,"starsign":1,"allownf":1,"analytics":1,"theme":0,"promoemails":0,"otheremails":0,"recapemails":0,"newsignins":1},"csrf":"token"}"#.utf8)
        } else if request.httpMethod == "POST" {
            let (form, file) = Self.form(request)
            kind = form["action"] ?? ""
            Self.posted.append(form)
            if let reason = Self.refusals[kind]?.first {
                Self.refusals[kind]?.removeFirst()
                status = 409
                body = Data(#"{"ok":false,"api":1,"reason":"\#(reason)"}"#.utf8)
            } else if kind == "register_key", let key = form["public_key"] {
                let device = MessageCrypto.data(base64URL: key).map { SHA256.hash(data: $0).prefix(16).map { String(format: "%02x", $0) }.joined() } ?? ""
                Self.myDevice = (device, key)
            } else if kind == "photo", let file {
                let id = String(format: "%032x", Self.uploads.count + 1)
                Self.uploads.append((id, file))
                body = Self.json(["photo": id])
            } else if kind == "send" {
                let known = Self.messages.first { $0.body["nonce"] as? String == form["nonce"] }
                let message = known ?? Kept(id: Self.messages.count + 1, fromMe: true, body: [
                    "id": Self.messages.count + 1, "from_me": true, "cipher": form["cipher"] ?? "", "nonce": form["nonce"] ?? "", "sent": 1_764_147_600])
                if known == nil {
                    Self.messages.append(message)
                    Self.stored[message.id] = Self.uploads.last { $0.id == form["photo"] }?.sealed
                }
                body = Self.json(["message": message.body, "duplicate": known != nil])
            }
            if Self.drops.remove(kind) != nil {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
        } else if let id = SiteURLs.queryValue("photo", in: url).flatMap({ Int($0) }) {
            Self.fetches += 1
            if let photo = Self.stored[id] {
                body = photo
            } else {
                status = 404
                body = Data(#"{"ok":false,"api":1,"reason":"not_found"}"#.utf8)
            }
        } else if SiteURLs.queryValue("with", in: url) != nil {
            let after = SiteURLs.queryValue("after", in: url).flatMap { Int($0) } ?? 0
            let theirs = Self.theyHaveKeys ? [Self.theirs, Self.another].compactMap { $0.map { ["device": $0.device, "key": $0.publicKey] } } : []
            var reply: [String: Any] = [
                "with": ["id": Self.them, "username": "Jeff", "relation": "friends"], "can_message": true, "me": Self.me, "csrf": "token", "now": 1_764_147_700,
                "messages": Self.messages.filter { $0.id > after }.map(\.body), "has_more": false,
                "changed": Self.messages.filter { Self.changed.contains($0.id) }.map(\.body), "e2ee": ["on": Self.encrypted],
                "keys": ["mine": Self.myDevice.map { [["device": $0.device, "key": $0.key]] } ?? [], "theirs": theirs]]
            if let photos = Self.photos {
                reply["photos"] = (try? JSONSerialization.jsonObject(with: Data(photos.utf8), options: .fragmentsAllowed)) ?? NSNull()
            }
            body = Self.json(reply)
        } else {
            body = Self.json(["conversations": [] as [Any], "unread": 0, "blocked": [] as [Any], "me": Self.me, "csrf": "token"])
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        nonisolated(unsafe) let me = self
        let sent = body
        let answer = {
            me.client?.urlProtocol(me, didReceive: response, cacheStoragePolicy: .notAllowed)
            me.client?.urlProtocol(me, didLoad: sent)
            me.client?.urlProtocolDidFinishLoading(me)
        }
        if !kind.isEmpty, kind == Self.held { Self.waiting.append(answer) } else { answer() }
    }

    private static func json(_ more: [String: Any]) -> Data {
        let reply = (["ok": true, "api": 1] as [String: Any]).merging(more) { $1 }
        return (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
    }

    /// Either way it is posted: a form, or parts with a file.
    private static func form(_ request: URLRequest) -> (fields: [String: String], file: Data?) {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
        }
        guard let type = request.value(forHTTPHeaderField: "Content-Type"), let at = type.range(of: "boundary=") else {
            var components = URLComponents()
            components.percentEncodedQuery = String(decoding: data, as: UTF8.self)
            return (Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }, nil)
        }
        let mark = Data(("--" + type[at.upperBound...]).utf8), gap = Data("\r\n\r\n".utf8)
        var fields: [String: String] = [:], file: Data?
        var from = data.startIndex
        while let start = data.range(of: mark, in: from..<data.endIndex), let end = data.range(of: mark, in: start.upperBound..<data.endIndex) {
            from = end.lowerBound
            guard let head = data.range(of: gap, in: start.upperBound..<end.lowerBound) else { continue }
            let about = String(decoding: data[start.upperBound..<head.lowerBound], as: UTF8.self)
            let value = Data(data[head.upperBound..<end.lowerBound].dropLast(2))
            guard let name = about.components(separatedBy: "name=\"").dropFirst().first?.prefix(while: { $0 != "\"" }) else { continue }
            if about.contains("filename=") { file = value } else { fields[String(name)] = String(decoding: value, as: UTF8.self) }
        }
        return (fields, file)
    }
}
