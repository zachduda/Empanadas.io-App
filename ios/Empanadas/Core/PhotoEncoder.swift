import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Makes a picture ready to send: a JPEG small enough for the site, without what the original says of where and when it was taken, and sealed.
enum PhotoEncoder {
    struct Prepared: Sendable {
        let sealed: Data
        let photo: MessageCrypto.Photo
        let preview: UIImage
    }

    enum Trouble: Error {
        case unreadable
        case tooLarge
    }

    /// Smaller, then rougher, until it fits.
    private static let steps: [(side: Int, quality: Double)] = [(2048, 0.82), (2048, 0.7), (1600, 0.7), (1280, 0.6), (960, 0.5)]

    static func prepare(_ data: Data, maxBytes: Int?) throws -> Prepared {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw Trouble.unreadable }
        let room = MessagePhoto.room(maxBytes: maxBytes)
        var drawn: (side: Int, image: CGImage)?
        for step in steps {
            if drawn?.side != step.side { drawn = draw(source, side: step.side).map { (step.side, $0) } }
            guard let image = drawn?.image, let jpeg = jpeg(image, quality: step.quality) else { throw Trouble.unreadable }
            if jpeg.count > room { continue }
            guard let made = try? MessagePhoto.seal(jpeg), let preview = ImageStore.decode(jpeg, side: MessagePhotos.bubblePixels) else { throw Trouble.unreadable }
            return Prepared(sealed: made.sealed, photo: made.photo, preview: preview)
        }
        throw Trouble.tooLarge
    }

    /// The right way up, on white where it is see-through.
    private static func draw(_ source: CGImageSource, side: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(whole)
        context.draw(image, in: whole)
        return context.makeImage()
    }

    private static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }
}
