import ImageIO
import UIKit
import UniformTypeIdentifiers

/// A photo to draw: its first frame, and the whole of it where it moves (FilmPlayer).
final class OpenedPhoto: Sendable {
    let still: UIImage
    let moving: Data?

    init(still: UIImage, moving: Data? = nil) {
        self.still = still
        self.moving = moving
    }

    /// No larger than `side` where it is still.
    convenience init?(_ picture: Data, side: Int) {
        let first = MessagePhoto.film(picture)?.frames.first
        guard let still = ImageStore.decode(first?.webp ?? picture, side: side) else { return nil }
        self.init(still: still, moving: first == nil ? nil : picture)
    }

    var cost: Int { (still.cgImage.map { $0.bytesPerRow * $0.height } ?? 0) + (moving?.count ?? 0) }

    /// For the share sheet: a GIF where it moves, as other apps take those.
    @MainActor
    func shareable() async -> Any {
        guard let moving, let gif = await Self.gif(moving) else { return still }
        return SharedGIF(gif)
    }

    static func gif(_ picture: Data) async -> Data? {
        guard let player = FilmPlayer(picture) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.gif.identifier as CFString, player.delays.count, nil) else { return nil }
        if player.plays != 1 {
            CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: max(0, player.plays - 1)]] as CFDictionary)
        }
        for index in player.delays.indices {
            guard let frame = await player.frame(index)?.cgImage else { return nil }
            CGImageDestinationAddImage(destination, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: Double(player.delays[index]) / 1000]] as CFDictionary)
        }
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }
}

private final class SharedGIF: NSObject, UIActivityItemSource {
    private let gif: Data

    init(_ gif: Data) { self.gif = gif }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { gif }

    func activityViewController(_ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? { gif }

    func activityViewController(_ controller: UIActivityViewController, dataTypeIdentifierForActivityType type: UIActivity.ActivityType?) -> String {
        UTType.gif.identifier
    }
}

/// A photo that moves, opened a frame at a time as each one's turn comes.
actor FilmPlayer {
    let plays: Int
    /// In milliseconds.
    let delays: [Int]
    private let frames: [MessagePhoto.Frame]
    private let canvas: CGContext

    init?(_ picture: Data) {
        guard let film = MessagePhoto.film(picture), !film.frames.isEmpty, let canvas = PhotoEncoder.canvas(film.size) else { return nil }
        plays = film.plays
        // As browsers do.
        delays = film.frames.map { $0.delay > 10 ? $0.delay : 100 }
        frames = film.frames
        self.canvas = canvas
    }

    /// In turn: each goes over those before it.
    func frame(_ index: Int) -> UIImage? {
        let frame = frames[index]
        guard let source = CGImageSourceCreateWithData(frame.webp as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        canvas.draw(image, in: CGRect(x: frame.x, y: canvas.height - frame.y - frame.size.height, width: frame.size.width, height: frame.size.height))
        return canvas.makeImage().map { UIImage(cgImage: $0) }
    }

    /// Shows each when it is due, as often as it plays, until the task is cancelled.
    @MainActor
    static func play(_ picture: Data, show: (UIImage) -> Void) async {
        guard let player = FilmPlayer(picture) else { return }
        let clock = ContinuousClock()
        var due = clock.now, played = 0
        while player.plays == 0 || played < player.plays {
            for index in player.delays.indices {
                let frame = await player.frame(index)
                do { try await clock.sleep(until: due) } catch { return }
                if let frame { show(frame) }
                due = max(due.advanced(by: .milliseconds(player.delays[index])), clock.now)
            }
            played += 1
        }
    }
}
