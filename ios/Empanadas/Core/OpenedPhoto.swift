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
        let frames = MessagePhoto.film(picture)?.frames ?? []
        guard let still = ImageStore.decode(frames.first?.webp ?? picture, side: side) else { return nil }
        self.init(still: still, moving: frames.count > 1 ? picture : nil)
    }

    var cost: Int { (still.cgImage.map { $0.bytesPerRow * $0.height } ?? 0) + (moving?.count ?? 0) }

    /// For the share sheet: a GIF where it moves, as other apps take those.
    @MainActor
    func shareable() async -> Any {
        guard let moving, let gif = await Self.gif(moving) else { return still }
        return SharedGIF(gif)
    }

    static func gif(_ picture: Data) async -> Data? {
        guard let player = FilmPlayer(picture, keepsFrames: true) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.gif.identifier as CFString, player.delays.count, nil) else { return nil }
        for index in player.delays.indices {
            guard let frame = await player.frame(index)?.cgImage else { return nil }
            CGImageDestinationAddImage(destination, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: Double(player.delays[index]) / 1000]] as CFDictionary)
        }
        return CGImageDestinationFinalize(destination) ? PhotoEncoder.playing(out as Data, player.plays) : nil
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
    /// As long as the longer side of one is ever sent. One that says it is larger is drawn smaller, or a few of them would take all the memory there is.
    private static let side = 1920.0
    /// For every frame at once.
    private static let room = Double(256 << 20)

    let plays: Int
    /// In milliseconds.
    let delays: [Int]
    private let frames: [MessagePhoto.Frame]
    private let height: Int
    private let canvas: CGContext

    /// `keepsFrames`: they are all held on to (a GIF is made of them), so a long one is drawn smaller too.
    init?(_ picture: Data, keepsFrames: Bool = false) {
        guard let film = MessagePhoto.film(picture), !film.frames.isEmpty else { return nil }
        let width = Double(film.size.width), height = Double(film.size.height)
        var scale = min(1, Self.side / max(width, height))
        if keepsFrames { scale = min(scale, (Self.room / (width * height * 4 * Double(film.frames.count))).squareRoot()) }
        let size = MessagePhoto.Size(width: max(1, Int((width * scale).rounded())), height: max(1, Int((height * scale).rounded())))
        guard let canvas = PhotoEncoder.canvas(size) else { return nil }
        canvas.scaleBy(x: Double(size.width) / width, y: Double(size.height) / height)
        plays = film.plays
        // As browsers do.
        delays = film.frames.map { $0.delay > 10 ? $0.delay : 100 }
        frames = film.frames
        self.height = film.size.height
        self.canvas = canvas
    }

    /// In turn: each goes over those before it.
    func frame(_ index: Int) -> UIImage? {
        draw(index) ? canvas.makeImage().map { UIImage(cgImage: $0) } : nil
    }

    /// For one only passed on the way to another: a copy of each takes as long again.
    @discardableResult
    func draw(_ index: Int) -> Bool {
        let frame = frames[index]
        guard let source = CGImageSourceCreateWithData(frame.webp as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
        canvas.draw(image, in: CGRect(x: frame.x, y: height - frame.y - frame.size.height, width: frame.size.width, height: frame.size.height))
        return true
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
