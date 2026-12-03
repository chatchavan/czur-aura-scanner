import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// A page after cropping, whitening, JPEG encoding and OCR; ready for the PDF.
public struct ProcessedPage: Sendable {
    public let index: Int
    public let widthPx: Int
    public let heightPx: Int
    public let dpi: Int
    /// A JPEG, or (`isBilevel`) 1 bit per pixel with rows padded to whole bytes, 1 = white.
    public let imageData: Data
    public let textLines: [OCRLine]
    public let isBlank: Bool
    public let inkPercent: Double
    public let cropRect: PixelRect
    /// Clockwise quarter turns applied to make the text upright.
    public let rotatedQuarterTurns: Int
    public let isBilevel: Bool
    /// Counter-clockwise degrees the page was straightened by (0 = left as scanned).
    public let deskewDegrees: Double
    /// The largest correction of a bent page (`Unbend`), 0 = not bent.
    public let unbendDegrees: Double
    /// Exact page size in points when the sheet is known (A4 on the iX500), overriding pixels / dpi.
    public let pageSizePoints: CGSize?

    public init(
        index: Int, widthPx: Int, heightPx: Int, dpi: Int, imageData: Data, textLines: [OCRLine], isBlank: Bool,
        inkPercent: Double, cropRect: PixelRect, rotatedQuarterTurns: Int, isBilevel: Bool = false, deskewDegrees: Double = 0,
        unbendDegrees: Double = 0, pageSizePoints: CGSize? = nil
    ) {
        self.index = index; self.widthPx = widthPx; self.heightPx = heightPx; self.dpi = dpi
        self.imageData = imageData; self.textLines = textLines; self.isBlank = isBlank
        self.inkPercent = inkPercent; self.cropRect = cropRect; self.rotatedQuarterTurns = rotatedQuarterTurns
        self.isBilevel = isBilevel
        self.deskewDegrees = deskewDegrees
        self.unbendDegrees = unbendDegrees
        self.pageSizePoints = pageSizePoints
    }
}

public enum PDFWriter {
    public static func encodeJPEG(_ image: CGImage, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ScanError.scannerFailed("Cannot create JPEG encoder") }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ScanError.scannerFailed("JPEG encoding failed") }
        return data as Data
    }

    public static func write(pages: [ProcessedPage], to url: URL, title: String? = nil) throws {
        guard !pages.isEmpty else { throw ScanError.scannerFailed("No pages to write") }
        var info: [CFString: Any] = [kCGPDFContextCreator: "Aura Scanner"]
        if let title { info[kCGPDFContextTitle] = title }
        var firstBox = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard let ctx = CGContext(url as CFURL, mediaBox: &firstBox, info as CFDictionary)
        else { throw ScanError.scannerFailed("Cannot create PDF at \(url.path)") }

        for page in pages {
            let wPt = page.pageSizePoints.map { Double($0.width) } ?? Double(page.widthPx) * 72 / Double(page.dpi)
            let hPt = page.pageSizePoints.map { Double($0.height) } ?? Double(page.heightPx) * 72 / Double(page.dpi)
            var box = CGRect(x: 0, y: 0, width: wPt, height: hPt)
            ctx.beginPDFPage([kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            guard let provider = CGDataProvider(data: page.imageData as CFData) else { throw ScanError.scannerFailed("Page \(page.index): no image data") }
            let image: CGImage?
            if page.isBilevel {
                image = CGImage(
                    width: page.widthPx, height: page.heightPx, bitsPerComponent: 1, bitsPerPixel: 1,
                    bytesPerRow: (page.widthPx + 7) / 8, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                    decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            } else {
                image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
            guard let image else { throw ScanError.scannerFailed("Page \(page.index): invalid image") }
            ctx.draw(image, in: box)
            drawInvisibleText(page.textLines, in: box, ctx: ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    /// Appends every page of `part` to the PDF at `existing`, replacing it atomically.
    public static func append(_ part: URL, to existing: URL) throws {
        guard let base = PDFDocument(url: existing), let extra = PDFDocument(url: part)
        else { throw ScanError.scannerFailed("Cannot open PDF to append to") }
        for i in 0..<extra.pageCount {
            if let page = extra.page(at: i) { base.insert(page, at: base.pageCount) }
        }
        let tmp = existing.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).pdf")
        guard base.write(to: tmp) else { throw ScanError.scannerFailed("Cannot write merged PDF") }
        _ = try FileManager.default.replaceItemAt(existing, withItemAt: tmp)
    }

    /// Invisible text layer (PDF text render mode 3) so the PDF is searchable and selectable.
    static func drawInvisibleText(_ lines: [OCRLine], in box: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        for line in lines {
            let r = CGRect(
                x: line.box.minX * box.width, y: line.box.minY * box.height,
                width: line.box.width * box.width, height: line.box.height * box.height)
            guard r.width > 1, r.height > 1 else { continue }
            // Fit the line's width with the font size alone (no horizontal matrix scaling):
            // scaled text makes PDF viewers extract letter-spaced strings.
            let probe = CTFontCreateWithName("Helvetica" as CFString, 100, nil)
            let probeAttr = CFAttributedStringCreate(nil, line.text as CFString, [kCTFontAttributeName: probe] as CFDictionary)!
            let probeWidth = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(probeAttr), nil, nil, nil)
            guard probeWidth > 0 else { continue }
            let fontSize = max(1, 100 * r.width / probeWidth)
            let font = CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
            let attributed = CFAttributedStringCreate(nil, line.text as CFString, [kCTFontAttributeName: font] as CFDictionary)!
            let ctLine = CTLineCreateWithAttributedString(attributed)
            // Position through textPosition only: it is the translation part of the text matrix, so
            // setting it after a translated textMatrix would reset the line to the page origin.
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: r.minX, y: r.minY + r.height * 0.2)
            CTLineDraw(ctLine, ctx)
        }
        ctx.restoreGState()
    }
}
