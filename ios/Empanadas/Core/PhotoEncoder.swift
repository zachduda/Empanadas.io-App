import CWebP
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Makes a picture ready to send: at most 1080p, a WebP small enough for the site, without what the original says of where and when it was taken, and sealed. A GIF that moves stays one that does (PhotoEncoder+GIF.swift).
enum PhotoEncoder {
    struct Prepared: Sendable {
        let sealed: Data
        let photo: MessageCrypto.Photo
        let preview: OpenedPhoto
    }

    enum Trouble: Error {
        case unreadable
        case tooLarge
    }

    /// 0 to 1, from whichever thread is at work.
    typealias Progress = @Sendable (Double) -> Void

    /// 1080p, either way round.
    private static let long = 1920.0
    private static let short = 1080.0
    /// How much of that and at what quality, until it fits. The website's are the same (dm_photo.js).
    static let steps: [(share: Double, quality: Double)] = [(1, 0.78), (1, 0.65), (2.0 / 3, 0.65), (0.5, 0.5)]

    /// A JPEG where the site doesn't take WebP yet.
    static func prepare(_ data: Data, maxBytes: Int?, webp: Bool, progress: @escaping Progress = { _ in }) throws -> Prepared {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw Trouble.unreadable }
        let room = MessagePhoto.room(maxBytes: maxBytes)
        if webp, let picture = try animated(source, plays: plays(data), room: room, progress: progress) { return try sealed(picture, progress) }
        var drawn: (share: Double, canvas: CGContext)?
        for step in steps {
            if drawn?.share != step.share { drawn = draw(source, share: step.share).map { (step.share, $0) } }
            guard let canvas = drawn?.canvas else { throw Trouble.unreadable }
            progress(0.35)
            let encoded = webp ? Self.webp(canvas, quality: step.quality) { progress(0.35 + 0.6 * $0) } : nil
            guard let picture = encoded ?? jpeg(canvas, quality: step.quality) else { throw Trouble.unreadable }
            if picture.count <= room { return try sealed(picture, progress) }
        }
        throw Trouble.tooLarge
    }

    private static func sealed(_ picture: Data, _ progress: Progress) throws -> Prepared {
        guard let made = try? MessagePhoto.seal(picture), let preview = OpenedPhoto(picture, side: MessagePhotos.bubblePixels) else { throw Trouble.unreadable }
        progress(1)
        return Prepared(sealed: made.sealed, photo: made.photo, preview: preview)
    }

    /// Never larger than it was.
    static func fit(_ width: Int, _ height: Int, share: Double = 1) -> MessagePhoto.Size {
        let w = Double(width), h = Double(height)
        let scale = min(1, long * share / max(w, h), short * share / min(w, h))
        return MessagePhoto.Size(width: max(1, Int((w * scale).rounded())), height: max(1, Int((h * scale).rounded())))
    }

    /// The right way up, on white where it is see-through.
    private static func draw(_ source: CGImageSource, share: Double) -> CGContext? {
        // A HEIC may hold several, the one it stands for not always first.
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let about = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = about[kCGImagePropertyPixelWidth] as? Int, let height = about[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        var size = fit(width, height, share: share)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { return nil }
        // Turned the right way up.
        if (image.width > image.height) != (size.width > size.height) { size = MessagePhoto.Size(width: size.height, height: size.width) }
        guard let context = canvas(size) else { return nil }
        draw(image, on: context)
        return context
    }

    static func canvas(_ size: MessagePhoto.Size) -> CGContext? {
        CGColorSpace(name: CGColorSpace.sRGB).flatMap {
            CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: size.width * 4, space: $0,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        }
    }

    static func draw(_ image: CGImage, on canvas: CGContext) {
        let whole = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        canvas.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        canvas.fill(whole)
        canvas.interpolationQuality = .high
        canvas.draw(image, in: whole)
    }

    /// `area`: only that much of it, from the top left.
    static func webp(_ canvas: CGContext, area: cwebp_area? = nil, quality: Double, progress: @escaping Progress = { _ in }) -> Data? {
        guard let data = canvas.data else { return nil }
        let area = area ?? cwebp_area(x: 0, y: 0, width: Int32(canvas.width), height: Int32(canvas.height))
        let pixels = data.assumingMemoryBound(to: UInt8.self) + Int(area.y) * canvas.bytesPerRow + Int(area.x) * 4
        var progress = progress, length = 0
        let made = withUnsafeMutablePointer(to: &progress) { progress in
            cwebp_encode(pixels, area.width, area.height, Int32(canvas.bytesPerRow), Float(quality * 100), { percent, progress in
                progress?.assumingMemoryBound(to: Progress.self).pointee(Double(percent) / 100)
            }, progress, &length)
        }
        guard let made else { return nil }
        defer { cwebp_free(made) }
        return Data(bytes: made, count: length)
    }

    private static func jpeg(_ canvas: CGContext, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let image = canvas.makeImage(),
              let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }
}
