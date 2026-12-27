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
    static func animated(_ source: CGImageSource, plays: @autoclosure () -> Int, room: Int, progress: Progress) throws -> Data? {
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
                return frames.count > 1 ? MessagePhoto.joined(MessagePhoto.Film(size: size, plays: plays(), frames: frames)) : nil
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

    /// The GIF, playing that often: 0 for ever. In the file itself, as whether ImageIO's count has the first time in it depends on the system.
    static func playing(_ gif: Data, _ plays: Int) -> Data {
        guard gif.count >= 13 else { return gif }
        var out = Data(gif)
        let loop = Data([0x21, 0xFF, 11]) + Data("NETSCAPE2.0".utf8)
        if let old = out.range(of: loop), old.upperBound + 5 <= out.count { out.removeSubrange(old.lowerBound..<(old.upperBound + 5)) }
        guard plays != 1 else { return out }
        let again = UInt16(clamping: max(0, plays - 1)), flags = out[10]
        let at = 13 + (flags & 0x80 == 0 ? 0 : 3 * (2 << Int(flags & 7)))
        guard at <= out.count else { return gif }
        out.insert(contentsOf: loop + Data([3, 1, UInt8(again & 0xFF), UInt8(again >> 8), 0]), at: at)
        return out
    }

    /// 0 for ever. The file says how many times again.
    static func plays(_ gif: Data) -> Int {
        gif.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int in
            guard bytes.count >= 13, bytes[0..<4].elementsEqual("GIF8".utf8) else { return 1 }
            func colours(_ flags: UInt8) -> Int { flags & 0x80 == 0 ? 0 : 3 * (2 << Int(flags & 7)) }
            var at = 13 + colours(bytes[10]), plays = 1
            func blocks() -> [Range<Int>] {
                var found: [Range<Int>] = []
                while at < bytes.count, bytes[at] != 0 {
                    let block = (at + 1)..<(at + 1 + Int(bytes[at]))
                    at = block.upperBound
                    if at <= bytes.count { found.append(block) }
                }
                at += 1
                return found
            }
            while at + 1 < bytes.count {
                if bytes[at] == 0x21 {
                    let label = bytes[at + 1]
                    at += 2
                    let said = blocks()
                    guard label == 0xFF, said.count > 1, said[0].count >= 4, said[1].count >= 3, bytes[said[1].lowerBound] == 1,
                          ["NETS", "ANIM"].contains(where: { bytes[said[0].prefix(4)].elementsEqual($0.utf8) }) else { continue }
                    let again = Int(bytes[said[1].lowerBound + 1]) | Int(bytes[said[1].lowerBound + 2]) << 8
                    plays = again == 0 ? 0 : min(0xFFFF, again + 1)
                } else if bytes[at] == 0x2C, at + 10 < bytes.count {
                    at += 11 + colours(bytes[at + 9])
                    _ = blocks()
                } else {
                    break
                }
            }
            return plays
        }
    }
}
