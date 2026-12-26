import CryptoKit
import ImageIO
import UIKit

/// Players' pictures for the widgets, kept in the App Group: each is fetched once, and there without a connection. The site names one by what's in it, so it is never out of date.
enum WidgetPictures {
    /// 44 points, three pixels each.
    private static let side = 132
    private static let most = 60

    private static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: GamesSnapshot.appGroup)?
            .appending(path: "Library/Caches/Widget Pictures", directoryHint: .isDirectory)
    }

    static func load(_ urls: [URL], over session: URLSession = .widget) async -> [URL: UIImage] {
        let wanted = Set(urls)
        tidy(keeping: wanted)
        return await withTaskGroup(of: (URL, UIImage?).self) { group in
            for url in wanted { group.addTask { (url, await load(url, over: session)) } }
            var found: [URL: UIImage] = [:]
            for await (url, picture) in group { found[url] = picture }
            return found
        }
    }

    static func clear() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private static func load(_ url: URL, over session: URLSession) async -> UIImage? {
        let file = folder?.appending(path: name(url))
        if let file, let kept = try? Data(contentsOf: file), let picture = small(kept) { return picture }
        var request = URLRequest(url: url)
        if let agent = WidgetKey.load()?.agent { request.setValue(agent, forHTTPHeaderField: "User-Agent") }
        guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              data.count < 1_000_000, let picture = small(data) else { return nil }
        if let folder, let file {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return picture
    }

    private static func name(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func small(_ data: Data) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side]
        return CGImageSourceCreateWithData(data as CFData, nil)
            .flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
            .map { UIImage(cgImage: $0) }
    }

    /// The boards' players come and go.
    private static func tidy(keeping wanted: Set<URL>) {
        guard let folder, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)), names.count > most else { return }
        for name in Set(names).subtracting(wanted.map(name)) { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
    }
}
