import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Non-destructive edits of one scanned page. The raw capture is never changed; rendering applies these in order:
/// quarter turns, straighten, crop, brightness/contrast.
public struct PageAdjustments: Codable, Sendable, Equatable {
    /// Clockwise quarter turns.
    public var quarterTurns: Int = 0
    /// Counter-clockwise degrees (small corrections, -15...15).
    public var straightenDegrees: Double = 0
    /// Crop in normalised coordinates of the turned and straightened image, origin top-left.
    public var crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// -0.5...0.5 (CIColorControls brightness).
    public var brightness: Double = 0
    /// 0.5...2 (CIColorControls contrast).
    public var contrast: Double = 1

    public init() {}
    public var isIdentity: Bool { self == PageAdjustments() }
}

public enum PageEditor {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    public static func loadImage(_ url: URL) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { throw ScanError.scannerFailed("Cannot read image \(url.lastPathComponent)") }
        return img
    }

    /// Renders `image` with the adjustments. `maxSide` limits the output for previews (nil = full size).
    public static func render(_ image: CGImage, _ a: PageAdjustments, maxSide: Int? = nil) -> CGImage? {
        var ci = CIImage(cgImage: image)
        if let maxSide, max(image.width, image.height) > maxSide {
            let s = Double(maxSide) / Double(max(image.width, image.height))
            ci = ci.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        // Quarter turns (clockwise in screen terms = negative angle in CI's y-up space).
        let turns = ((a.quarterTurns % 4) + 4) % 4
        if turns != 0 {
            ci = ci.transformed(by: CGAffineTransform(rotationAngle: -Double(turns) * .pi / 2))
            ci = ci.transformed(by: CGAffineTransform(translationX: -ci.extent.minX, y: -ci.extent.minY))
        }
        if a.straightenDegrees != 0 {
            let ext = ci.extent
            let white = CIImage(color: .white).cropped(to: ext)
            ci = ci.transformed(by: CGAffineTransform(translationX: -ext.midX, y: -ext.midY)
                .concatenating(CGAffineTransform(rotationAngle: a.straightenDegrees * .pi / 180))
                .concatenating(CGAffineTransform(translationX: ext.midX, y: ext.midY)))
                .composited(over: white).cropped(to: ext)
        }
        let ext = ci.extent
        let c = a.crop.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        if !c.isNull, c != CGRect(x: 0, y: 0, width: 1, height: 1) {
            // Top-left normalised -> CI's bottom-left pixel space.
            let r = CGRect(x: ext.minX + c.minX * ext.width, y: ext.minY + (1 - c.maxY) * ext.height,
                           width: c.width * ext.width, height: c.height * ext.height).integral
            ci = ci.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        }
        if a.brightness != 0 || a.contrast != 1 {
            ci = ci.applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: a.brightness, kCIInputContrastKey: a.contrast, kCIInputSaturationKey: 1.0,
            ])
        }
        return context.createCGImage(ci, from: ci.extent.integral)
    }

    public static func write(_ image: CGImage, to url: URL, jpegQuality: Double = 0.9) throws {
        let type: UTType = url.pathExtension.lowercased() == "png" ? .png : .jpeg
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { throw ScanError.scannerFailed("Cannot write \(url.lastPathComponent)") }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ScanError.scannerFailed("Cannot write \(url.lastPathComponent)") }
    }
}

/// Writes rendered pages as a searchable PDF (OCR text layer) or as numbered PNG files.
public enum PageExporter {
    public struct Page: Sendable {
        public var image: CGImage
        public var dpi: Int
        public init(image: CGImage, dpi: Int) { self.image = image; self.dpi = dpi }
    }

    public static func writePDF(_ pages: [Page], to url: URL, ocr: Bool, languages: [String] = TextRecognizer.defaultLanguages,
                                jpegQuality: Double = 0.8, title: String? = nil) throws {
        var processed: [ProcessedPage] = []
        for (i, p) in pages.enumerated() {
            let lines = ocr ? (try? TextRecognizer.recognize(p.image, languages: languages)) ?? [] : []
            processed.append(ProcessedPage(
                index: i + 1, widthPx: p.image.width, heightPx: p.image.height, dpi: p.dpi,
                imageData: try PDFWriter.encodeJPEG(p.image, quality: jpegQuality), textLines: lines, isBlank: false,
                inkPercent: 0, cropRect: PixelRect(x: 0, y: 0, width: p.image.width, height: p.image.height),
                rotatedQuarterTurns: 0))
        }
        try PDFWriter.write(pages: processed, to: url, title: title)
    }

    /// `<folder>/<base> 001.png`, ... Returns the files written.
    @discardableResult
    public static func writePNGs(_ pages: [Page], folder: URL, base: String) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try pages.enumerated().map { i, p in
            let url = folder.appendingPathComponent(String(format: "%@ %03d.png", base, i + 1))
            try PageEditor.write(p.image, to: url)
            return url
        }
    }
}
