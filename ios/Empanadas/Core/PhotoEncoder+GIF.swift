import CWebP
import ImageIO
import UniformTypeIdentifiers

/// A GIF that moves, as a WebP that does: each frame no more than changed, over those before it. The website's is the same (dm_photo.js).
extension PhotoEncoder {
    /// The most frames, the smallest its longer side gets before frames go instead, and how often it is tried.
    private static let mostFrames = 300
    private static let least = 240.0
    private static let tries = 8

    private enum Filmed {
        case made([MessagePhoto.Frame])
        /// How many times too large it would be, told as soon as it shows.
        case over(Double)
    }

    /// Nil for one that doesn't move. What doesn't fit is tried at a lower quality, then smaller, then with fewer frames.
    static func animated(_ source: CGImageSource, room: Int, progress: Progress) throws -> Data? {
        let count = CGImageSourceGetCount(source)
        guard count > 1, (CGImageSourceGetType(source) as String?) == UTType.gif.identifier, let first = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let full = fit(first.width, first.height), longest = Double(max(full.width, full.height))
        let delays = (0..<count).map { delay(source, $0) }
        var scale = 1.0, quality = steps[0].quality, every = (count + mostFrames - 1) / mostFrames, done = 0.1
        for _ in 0..<tries {
            let size = MessagePhoto.Size(width: max(1, Int((Double(full.width) * scale).rounded())), height: max(1, Int((Double(full.height) * scale).rounded())))
            let from = done
            let filmed = try film(source, delays: delays, size: size, quality: quality, every: every, room: room) { share in
                done = from + (0.95 - from) * share
                progress(done)
            }
            switch filmed {
            case .made(let frames):
                return frames.count > 1 ? MessagePhoto.joined(MessagePhoto.Film(size: size, plays: plays(source), frames: frames)) : nil
            case .over(var over):
                if quality > steps[1].quality {
                    quality = steps[1].quality
                    over *= 0.8
                }
                if over <= 1 { continue }
                var smaller = scale * min(0.95, 0.95 / over.squareRoot())
                while smaller * longest < min(least, longest * 0.95), every < count / 2 {
                    every *= 2
                    over /= 2
                    smaller = scale * min(1, 0.95 / over.squareRoot())
                }
                scale = smaller
            }
        }
        throw Trouble.tooLarge
    }

    private static func film(_ source: CGImageSource, delays: [Int], size: MessagePhoto.Size, quality: Double, every: Int, room: Int,
                             step: (Double) -> Void) throws -> Filmed {
        guard var now = canvas(size), var before = canvas(size) else { throw Trouble.unreadable }
        let total = (delays.count + every - 1) / every
        var frames: [MessagePhoto.Frame] = [], length = 44, first = 0
        for index in delays.indices {
            if index % every != 0 {
                frames[frames.count - 1].delay += delays[index]
                continue
            }
            try Task.checkCancellation()
            let frame: MessagePhoto.Frame? = try autoreleasepool {
                guard let image = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                    // Damaged from here on: it stays as it was.
                    if frames.isEmpty { throw Trouble.unreadable }
                    return nil
                }
                draw(image, on: now)
                let area = frames.isEmpty ? cwebp_area(x: 0, y: 0, width: Int32(size.width), height: Int32(size.height)) : changed(before, now)
                if area.width == 0 { return nil }
                guard let webp = Self.webp(now, area: area, quality: quality) else { throw Trouble.unreadable }
                return MessagePhoto.Frame(x: Int(area.x), y: Int(area.y), size: MessagePhoto.Size(width: Int(area.width), height: Int(area.height)),
                                          delay: delays[index], webp: webp)
            }
            guard let frame else {
                frames[frames.count - 1].delay += delays[index]
                continue
            }
            swap(&now, &before)
            frames.append(frame)
            length += 12 + frame.webp.count
            if first == 0 { first = length }
            let made = index / every + 1
            let likely = made > 1 ? Double(first) + Double(length - first) / Double(made - 1) * Double(total - 1) : Double(length)
            if length > room || (made >= 8 && likely > Double(room) * 1.5) { return .over(max(Double(length), likely) / Double(max(1, room))) }
            step(Double(made) / Double(total))
        }
        return .made(frames)
    }

    private static func changed(_ before: CGContext, _ now: CGContext) -> cwebp_area {
        guard let old = before.data, let new = now.data else { return cwebp_area(x: 0, y: 0, width: Int32(now.width), height: Int32(now.height)) }
        return cwebp_changed(old.assumingMemoryBound(to: UInt8.self), new.assumingMemoryBound(to: UInt8.self), Int32(now.width), Int32(now.height), Int32(now.bytesPerRow))
    }

    /// As browsers do, one with next to no time gets a tenth of a second.
    private static func delay(_ source: CGImageSource, _ index: Int) -> Int {
        let about = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let seconds = about?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? about?[kCGImagePropertyGIFDelayTime] as? Double ?? 0
        return seconds > 0.0101 ? Int((seconds * 1000).rounded()) : 100
    }

    /// 0 for ever. It says how many times again.
    private static func plays(_ source: CGImageSource) -> Int {
        let about = (CGImageSourceCopyProperties(source, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        guard let again = about?[kCGImagePropertyGIFLoopCount] as? Int else { return 1 }
        return again == 0 ? 0 : min(0xFFFF, again + 1)
    }
}
