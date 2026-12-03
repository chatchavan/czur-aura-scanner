import CoreGraphics
import Foundation

/// From one capture to finished pages: book (laser flattening, page split, finger removal, deskew) or flat
/// (find the sheet, perspective correction, finger removal, deskew).
public enum ScanProcessor {
    public enum Mode: String, Sendable, CaseIterable { case book, flat }

    public struct Options: Sendable {
        public var removeFingers = true
        public var deskew = true
        public var dpi = 226
        public var geometry = AuraGeometry()
        public init() {}
    }

    public struct Output: Sendable {
        public var pages: [Bitmap]
        /// What was done, for the status line and the log.
        public var notes: [String]
    }

    /// `secondStill`: the same page with the fingers moved (two-shot finger removal); its pixels replace the
    /// fingers of `still` before anything else.
    public static func process(still: CGImage, secondStill: CGImage? = nil, laserFrame: CGImage?, cleanFrame: CGImage? = nil,
                               mode: Mode, options o: Options = Options()) throws -> Output {
        var bmp = try Bitmap(cgImage: still)
        var still = still
        var notes: [String] = []
        if let s2 = secondStill {
            if let m = FingerMerge.merge(primary: bmp, secondary: try Bitmap(cgImage: s2)) {
                bmp = m.image
                if let img = bmp.cgImage() { still = img }
                notes.append(m.remaining > 0 ? "fingers filled from the second shot (some covered in both)"
                                             : "fingers filled from the second shot")
            } else {
                notes.append("second shot could not be aligned: not used")
            }
        }
        var pages: [Bitmap]
        switch mode {
        case .book:
            var spread: Bitmap
            var gutter: Int?
            if let lf = laserFrame, let flat = BookFlattener.flatten(
                still: bmp, laserFrame: try Bitmap(cgImage: lf), cleanFrame: try cleanFrame.map(Bitmap.init(cgImage:)),
                geometry: o.geometry) {
                spread = flat.image; gutter = flat.gutterX
                notes.append(String(format: "flattened (page up to %.0f mm high)", flat.maxHeightMM))
            } else {
                spread = bmp
                notes.append(laserFrame == nil ? "no laser frame: not flattened" : "laser lines not found: not flattened")
            }
            if let b = PageProcessing.paperBounds(spread) {
                if let g = gutter { gutter = g - b.x }
                spread = spread.cropped(to: b)
            }
            pages = PageProcessing.splitSpread(spread, gutterX: gutter)
            notes.append("\(pages.count) page\(pages.count == 1 ? "" : "s")")
        case .flat:
            if let c = PageProcessing.sheetCorners(bmp), let img = PageProcessing.straightenSheet(still, corners: c) {
                pages = [try Bitmap(cgImage: img)]
                notes.append("sheet found")
            } else {
                pages = [bmp]
                notes.append("no sheet found: kept the whole picture")
            }
        }
        if o.removeFingers {
            var n = 0
            for i in pages.indices { n += PageProcessing.removeFingers(&pages[i]) }
            if n > 0 { notes.append("fingers removed") }
        }
        if o.deskew {
            for i in pages.indices {
                if let e = Deskew.estimate(pages[i], dpi: o.dpi) {
                    pages[i] = pages[i].rotated(counterClockwiseDegrees: e.degrees, fill: pages[i].borderColor())
                    notes.append(String(format: "page %d straightened %.1f°", i + 1, e.degrees))
                }
            }
        }
        return Output(pages: pages, notes: notes)
    }
}
