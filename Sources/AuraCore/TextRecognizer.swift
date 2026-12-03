import CoreGraphics
import Foundation
import Vision

public struct OCRLine: Sendable, Equatable {
    public let text: String
    /// Normalised box, origin bottom-left (Vision convention).
    public let box: CGRect
    public let confidence: Float
    /// Direction the text runs, in degrees counter-clockwise from the image's x axis (pixel space, so the image's
    /// aspect ratio does not skew it): 0 = upright, 180 = upside down, 90 = reads bottom to top, -90 = top to bottom.
    /// From the corner points Vision returns for the line (bottom-left to bottom-right).
    public var baselineDegrees: Double = 0

    public init(text: String, box: CGRect, confidence: Float, baselineDegrees: Double = 0) {
        self.text = text; self.box = box; self.confidence = confidence; self.baselineDegrees = baselineDegrees
    }
}

public enum TextRecognizer {
    public static let defaultLanguages = ["en-US", "de-DE"]

    public static func recognize(_ image: CGImage, languages: [String] = defaultLanguages) throws -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first, !top.string.isEmpty else { return nil }
            let dx = Double(obs.bottomRight.x - obs.bottomLeft.x) * Double(image.width)
            let dy = Double(obs.bottomRight.y - obs.bottomLeft.y) * Double(image.height)
            return OCRLine(
                text: top.string, box: obs.boundingBox, confidence: top.confidence,
                baselineDegrees: atan2(dy, dx) * 180 / .pi)
        }
    }
}
