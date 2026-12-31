import CoreML
import UIKit

/// Whether a photo may be nudity, as this device alone works out, and by the same measure as the website and the desktop app (Content/Safety/check_worker.js). The answer goes nowhere. The model is made by scripts/make-photo-check-model.py.
actor PhotoCheck {
    static let shared = PhotoCheck()

    static let side = 224
    /// Frames looked at, of one that moves.
    private static let looks = 8
    private var model: MLModel?

    /// False too for one that can't be checked.
    func isSensitive(_ picture: Data) async -> Bool {
        guard let player = FilmPlayer(picture) else {
            guard let image = ImageStore.decode(picture, side: MessagePhotos.bubblePixels)?.cgImage else { return false }
            return flags(image)
        }
        let last = player.delays.count - 1
        let chosen = Set((0..<Self.looks).map { ($0 * last + (Self.looks - 1) / 2) / (Self.looks - 1) })
        for index in player.delays.indices {
            // Each goes over those before it, so all are drawn.
            guard chosen.contains(index) else {
                await player.draw(index)
                continue
            }
            if let frame = await player.frame(index)?.cgImage, flags(frame) { return true }
        }
        return false
    }

    private func flags(_ image: CGImage) -> Bool {
        guard let scores = try? scores(image) else { return false }
        return Self.isSensitive(scores)
    }

    static func isSensitive(_ scores: [Float]) -> Bool {
        guard scores.count == 5 else { return false }
        let shown = scores[1] + scores[3]
        return shown > 0.5 || shown + scores[4] > 0.85
    }

    /// Drawing, hentai, neutral, porn, sexy.
    func scores(_ image: CGImage) throws -> [Float] {
        let model = try loaded()
        guard let canvas = CGContext(data: nil, width: Self.side, height: Self.side, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        guard let small = canvas.makeImage() else { return [] }
        let value = try MLFeatureValue(cgImage: small, pixelsWide: Self.side, pixelsHigh: Self.side, pixelFormatType: kCVPixelFormatType_32BGRA, options: nil)
        let answer = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": value]))
        guard let scores = answer.featureValue(for: "scores")?.multiArrayValue else { return [] }
        return (0..<scores.count).map { scores[$0].floatValue }
    }

    private func loaded() throws -> MLModel {
        if let model { return model }
        guard let url = Bundle.main.url(forResource: "PhotoCheck", withExtension: "mlmodelc") else { throw CocoaError(.fileNoSuchFile) }
        let configuration = MLModelConfiguration()
        // The GPU isn't an app's to use in the background, and the simulator's gets it wrong.
        configuration.computeUnits = .cpuAndNeuralEngine
        let made = try MLModel(contentsOf: url, configuration: configuration)
        model = made
        return made
    }
}
