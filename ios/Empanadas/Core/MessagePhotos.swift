import Observation
import UIKit

/// The photos in messages as this device opened them: those drawn lately in memory, and their files, still sealed, beside the conversations' copies (MessageCache).
@MainActor
@Observable
final class MessagePhotos {
    static let shared = MessagePhotos()

    enum Trouble: Error {
        /// Deleted.
        case gone
        /// Not what its sender sealed, or no picture.
        case broken
        case unreachable

        var text: String {
            switch self {
            case .gone: String(localized: "This photo isn't here any more")
            case .broken: String(localized: "This photo can't be shown")
            case .unreachable: String(localized: "Couldn't load this photo")
            }
        }
    }

    /// The longer side of one in a bubble.
    nonisolated static let bubblePixels = 1200
    private nonisolated static let diskLimit = 150 << 20
    private nonisolated static let io = DispatchQueue(label: "MessagePhotos.io", qos: .utility)

    private let images: NSCache<NSString, OpenedPhoto> = {
        let cache = NSCache<NSString, OpenedPhoto>()
        cache.totalCostLimit = 96 << 20
        return cache
    }()
    @ObservationIgnored private var loading: [String: Task<OpenedPhoto, Error>] = [:]

    /// The other player's that may be nudity, until this player asks to see them. By sha256.
    private(set) var veiled: Set<String> = []
    @ObservationIgnored private var checked: Set<String> = []
    /// The tests put their own here.
    @ObservationIgnored var check: @Sendable (Data) async -> Bool = { await PhotoCheck.shared.isSensitive($0) }

    func reveal(_ photo: MessageCrypto.Photo) { veiled.remove(photo.sha256) }

    private func look(at picture: Data, _ photo: MessageCrypto.Photo) async {
        guard !checked.contains(photo.sha256) else { return }
        let found = await check(picture)
        if checked.insert(photo.sha256).inserted, found { veiled.insert(photo.sha256) }
    }

    func cached(_ photo: MessageCrypto.Photo) -> OpenedPhoto? {
        images.object(forKey: photo.sha256 as NSString)
    }

    func remember(_ image: OpenedPhoto, for photo: MessageCrypto.Photo) {
        images.setObject(image, forKey: photo.sha256 as NSString, cost: image.cost)
    }

    /// `theirs`: the other player sent it, so it is checked first.
    func image(_ photo: MessageCrypto.Photo, in messageID: Int, theirs: Bool, account: AccountAPI) async throws -> OpenedPhoto {
        try await image(photo) {
            let picture = try await self.jpeg(photo, in: messageID, account: account)
            if theirs { await self.look(at: picture, photo) }
            return picture
        }
    }

    func image(unsent message: PendingMessage) async throws -> OpenedPhoto {
        guard let photo = message.photo else { throw Trouble.gone }
        return try await image(photo) {
            guard let sealed = await UnsentPhotos.data(message.nonce) else { throw Trouble.gone }
            return try await Self.open(sealed, photo)
        }
    }

    /// Loads once however many ask, and goes on when the row that asked is scrolled away.
    private func image(_ photo: MessageCrypto.Photo, jpeg: @escaping @MainActor () async throws -> Data) async throws -> OpenedPhoto {
        if let known = cached(photo) { return known }
        if let load = loading[photo.sha256] { return try await load.value }
        let generation = OfflineStore.generation
        let load = Task<OpenedPhoto, Error> {
            let image = try await Self.decoded(jpeg(), side: Self.bubblePixels)
            if generation == OfflineStore.generation { remember(image, for: photo) }
            return image
        }
        loading[photo.sha256] = load
        defer { loading[photo.sha256] = nil }
        return try await load.value
    }

    /// For the whole screen, or to share.
    func whole(_ message: DirectMessage, account: AccountAPI) async throws -> OpenedPhoto {
        guard let photo = message.photo else { throw Trouble.broken }
        let picture = try await jpeg(photo, in: message.id, account: account)
        if !message.fromMe { await look(at: picture, photo) }
        return try await Self.decoded(picture, side: MessageCrypto.photoSide)
    }

    private nonisolated static func decoded(_ jpeg: Data, side: Int) async throws -> OpenedPhoto {
        guard let image = OpenedPhoto(jpeg, side: side) else { throw Trouble.broken }
        return image
    }

    private nonisolated static func open(_ sealed: Data, _ photo: MessageCrypto.Photo) async throws -> Data {
        guard let jpeg = try? MessagePhoto.open(sealed, photo) else { throw Trouble.broken }
        return jpeg
    }

    private nonisolated static func open(_ file: URL, _ photo: MessageCrypto.Photo) async -> Data? {
        try? MessagePhoto.open(Data(contentsOf: file), photo)
    }

    private func file(_ messageID: Int) -> URL? {
        MessageCache.photos?.appending(path: String(messageID), directoryHint: .notDirectory)
    }

    /// Nothing to fetch for it.
    func isKept(_ photo: MessageCrypto.Photo, in messageID: Int) -> Bool {
        cached(photo) != nil || file(messageID).map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false
    }

    /// As it was sent: from this device when it is kept here, else from the site.
    private func jpeg(_ photo: MessageCrypto.Photo, in messageID: Int, account: AccountAPI) async throws -> Data {
        if let file = file(messageID), let kept = await Self.open(file, photo) { return kept }
        let generation = OfflineStore.generation
        let sealed: Data
        do {
            sealed = try await account.photo(in: messageID)
        } catch let refusal as MessageRefusal where refusal.reason == "not_found" {
            throw Trouble.gone
        } catch {
            throw Trouble.unreachable
        }
        let jpeg = try await Self.open(sealed, photo)
        if generation == OfflineStore.generation { keep(sealed, in: messageID) }
        return jpeg
    }

    /// The player's own too, once it went, so it isn't fetched back.
    func keep(_ sealed: Data, in messageID: Int) {
        guard messageID > 0, let folder = MessageCache.photos else { return }
        Self.io.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? sealed.write(to: folder.appending(path: String(messageID), directoryHint: .notDirectory), options: [.atomic, .completeFileProtection])
            Self.trim(folder)
        }
    }

    /// The oldest messages' go first: by id, as file dates are a required-reason API (PrivacyInfo.xcprivacy).
    private nonisolated static func trim(_ folder: URL) {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            .compactMap { url in Int(url.lastPathComponent).map { (id: $0, url: url, bytes: (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) } }
            .sorted { $0.id < $1.id }
        var total = files.reduce(0) { $0 + $1.bytes }
        for file in files where total > diskLimit {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.bytes
        }
    }

    func forget(_ photo: MessageCrypto.Photo, in messageID: Int) {
        images.removeObject(forKey: photo.sha256 as NSString)
        guard let file = file(messageID) else { return }
        Self.io.async { try? FileManager.default.removeItem(at: file) }
    }

    /// Of a message deleted while its conversation wasn't open: what opens its photo goes when it is.
    func forget(messageID: Int) {
        guard messageID > 0, let file = file(messageID) else { return }
        Self.io.async { try? FileManager.default.removeItem(at: file) }
    }

    /// The files go with the account's folder (MessageCache.clear), once none is still being written.
    func clear() {
        images.removeAllObjects()
        veiled = []
        checked = []
        Self.io.sync {}
    }
}

/// The sealed photos of messages still to be sent, by nonce. What opens each is kept with its message (UnsentMessages).
@MainActor
enum UnsentPhotos {
    /// This session's, so one goes even when there was no room to write it.
    private static var memory: [String: Data] = [:]
    private nonisolated static let io = DispatchQueue(label: "UnsentPhotos.io", qos: .userInitiated)

    private static var folder: URL { OfflineStore.directory.appending(path: "unsent-photos", directoryHint: .isDirectory) }

    private static func file(_ nonce: String) -> URL { folder.appending(path: nonce, directoryHint: .notDirectory) }

    static func keep(_ sealed: Data, _ nonce: String) {
        memory[nonce] = sealed
        let folder = folder, file = file(nonce)
        io.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? sealed.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    static func data(_ nonce: String) async -> Data? {
        if let known = memory[nonce] { return known }
        return await read(file(nonce))
    }

    private nonisolated static func read(_ file: URL) async -> Data? {
        try? Data(contentsOf: file)
    }

    static func drop(_ nonce: String) {
        memory[nonce] = nil
        let file = file(nonce)
        io.async { try? FileManager.default.removeItem(at: file) }
    }

    /// From the disk the next time, as after a launch (the tests).
    static func reread() {
        io.sync {}
        memory = [:]
    }

    static func clear() {
        memory = [:]
        let folder = folder
        io.sync { try? FileManager.default.removeItem(at: folder) }
    }
}
