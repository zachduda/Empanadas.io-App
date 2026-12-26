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

        let ready = try PhotoEncoder.prepare(data as Data, maxBytes: nil)
        XCTAssertEqual(ready.photo.height, 2048)
        XCTAssertEqual(ready.photo.width, 1365, accuracy: 1)
        let jpeg = try MessagePhoto.open(ready.sealed, ready.photo)
        XCTAssertNil(properties(jpeg)[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(properties(jpeg)[kCGImagePropertyOrientation] as? Int ?? 1, 1)
        XCTAssertGreaterThan(ready.preview.size.height, ready.preview.size.width)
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
        let ready = try PhotoEncoder.prepare(noise, maxBytes: 1_000_000)
        XCTAssertLessThanOrEqual(ready.sealed.count, 1_000_000)
        XCTAssertLessThan(ready.photo.width, 2048, "smaller until it fits")
        XCTAssertThrowsError(try PhotoEncoder.prepare(noise, maxBytes: 20_000)) { XCTAssertEqual($0 as? PhotoEncoder.Trouble, .tooLarge) }
        XCTAssertThrowsError(try PhotoEncoder.prepare(Data("not a picture".utf8), maxBytes: nil)) { XCTAssertEqual($0 as? PhotoEncoder.Trouble, .unreadable) }
    }

    func testWhatIsSeeThroughIsSentOnWhite() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let png = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format).pngData { _ in }
        let ready = try PhotoEncoder.prepare(png, maxBytes: nil)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(try XCTUnwrap(ready.preview.cgImage), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertGreaterThan(pixel[0], 250)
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

    func testAfterALostConnectionOnlyTheMessageGoesAgain() async throws {
        let app = makeApp()
        let conversation = await opened(app)
        try await attach([picture()], to: conversation)
        PhotoSite.drops = ["send"]
        conversation.send(app: app)
        try await wait { conversation.pending.first?.waiting == true }
        let nonce = try XCTUnwrap(conversation.pending.first?.nonce)
        XCTAssertNotNil(UnsentMessages.load(player).first?.uploaded)

        conversation.sendWaiting(app: app)
        try await wait { conversation.pending.isEmpty }
        XCTAssertEqual(PhotoSite.uploads.count, 1)
        XCTAssertEqual(PhotoSite.posts("send").map { $0["nonce"] }, [nonce, nonce])
        XCTAssertEqual(PhotoSite.posts("send").map { $0["photo"] }, [PhotoSite.uploads[0].id, PhotoSite.uploads[0].id])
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
        XCTAssertNotNil(conversation.actionError)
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
        try await wait { conversation?.pending.first?.waiting == true }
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
        async let one = MessagePhotos.shared.image(photo, in: message.id, account: app.account)
        async let two = MessagePhotos.shared.image(photo, in: message.id, account: app.account)
        let images = try await [one, two]
        XCTAssertEqual(images.map(\.size), [CGSize(width: 640, height: 480), CGSize(width: 640, height: 480)])
        XCTAssertEqual(PhotoSite.fetches, 1)
        try await wait { self.isOnDisk(1) }
        PhotoSite.isOffline = true
        _ = try await MessagePhotos.shared.whole(message, account: app.account)
        XCTAssertEqual(PhotoSite.fetches, 1, "from this device")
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

        var older = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(copy)) as? [String: Any])
        for key in ["photos", "brokenPhotos", "photoBytes"] { older[key] = nil }
        let restored = try JSONDecoder().decode(MessageCache.ThreadCopy.self, from: JSONSerialization.data(withJSONObject: older)).restored()
        XCTAssertEqual(restored.map(\.text), ["\u{1F4F7} one"], "one kept before photos")
        XCTAssertNil(restored.first?.photo)
    }

    func testADeletedPhotoLeavesThisDevice() async throws {
        let app = makeApp()
        try PhotoSite.receive(picture(), "")
        let conversation = await opened(app)
        let message = try XCTUnwrap(conversation.messages.first), photo = try XCTUnwrap(message.photo)
        _ = try await MessagePhotos.shared.image(photo, in: 1, account: app.account)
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
        photos = #"{"max_bytes":1884188}"#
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
            let theirs = Self.theyHaveKeys ? [["device": Self.theirs.device, "key": Self.theirs.publicKey]] : []
            var reply: [String: Any] = [
                "with": ["id": Self.them, "username": "Jeff", "relation": "friends"], "can_message": true, "me": Self.me, "csrf": "token", "now": 1_764_147_700,
                "messages": Self.messages.filter { $0.id > after }.map(\.body), "has_more": false,
                "changed": Self.messages.filter { Self.changed.contains($0.id) }.map(\.body),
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
