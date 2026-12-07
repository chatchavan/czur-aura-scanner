import CoreGraphics
import Foundation

/// From one capture to finished pages: book (laser flattening, page split, finger removal, deskew) or flat
/// (find the sheet, perspective correction, finger removal, deskew).
public enum ScanProcessor {
    /// book: flatten with the laser, split at the gutter; flat: find the sheet and straighten its perspective;
    /// raw: the photo as taken (no processing at all).
    public enum Mode: String, Sendable, CaseIterable, Codable { case book, flat, raw }

    public struct Options: Sendable {
        public var removeFingers = true
        public var deskew = true
        /// Book mode: flatten the curved pages with the laser lines (off: crop to the paper only).
        public var flatten = true
        /// Book mode: split the spread at the gutter into two pages.
        public var split = true
        /// Book mode: straighten the flattened pages along their printed text lines.
        public var straightenText = true
        /// Book mode: polylines that should be straight on the page, in the still (first shot) as fractions 0-1.
        public var cues: [[SIMD2<Double>]] = []
        public var dpi = 226
        public var geometry = AuraGeometry()
        public init() {}
    }

    public struct Output: Sendable {
        public var pages: [Bitmap]
        /// What was done, for the status line and the log.
        public var notes: [String]
        /// Problems the user should act on (shown prominently; the pages are still produced).
        public var warnings: [String] = []
    }

    /// Share of a laser line (on the page) that was not seen and had to be interpolated, from which a scan gets a
    /// warning: long interpolated stretches miss the page's real shape.
    /// Below this height (mm) and without a gutter, a book-mode capture is a flat sheet.
    public static let flatSheetMM = 8.0
    public static let gapLimit = 0.3   // measured: T3/T4 9-12 %, magazine with a picture 24 % (still fine)
    public static let gapWarning =
        "Parts of a laser line could not be seen (red or dark printing, or hands on the page), so the flattening may be off there. Move the book up or down a little and scan again."

    /// Red printing pixels along the laser lines (per 1920x1080 frame) that `aura laser --clean` flags. Red print is
    /// now left out of the line search (`LaserLines.printMask`), so scans no longer warn on this count.
    public static let redPrintingLimit = 60   // measured: hands <= 28, red print >= 107, B/W pages <= 5


    /// `secondStill`: the same page with the fingers moved (two-shot finger removal); its pixels replace the
    /// fingers of `still` before anything else.
    public static func process(still: CGImage, secondStill: CGImage? = nil, laserFrame: CGImage?, cleanFrame: CGImage? = nil,
                               mode: Mode, options o: Options = Options()) throws -> Output {
        var bmp = try Bitmap(cgImage: still)
        let firstShot = bmp   // as photographed with the laser frame (hands included)
        var still = still
        var notes: [String] = []
        var warnings: [String] = []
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
        func sheet() throws -> [Bitmap] {
            if let c = PageProcessing.sheetCorners(bmp), let img = PageProcessing.straightenSheet(still, corners: c) {
                notes.append("sheet found")
                return [try Bitmap(cgImage: img)]
            }
            notes.append("no sheet found: kept the whole picture")
            return [bmp]
        }
        switch mode {
        case .book:
            var spread: Bitmap
            var gutter: Int?
            var flatSheet = false
            if o.flatten, let lf = laserFrame, let flat = BookFlattener.flatten(
                still: bmp, laserFrame: try Bitmap(cgImage: lf), cleanFrame: try cleanFrame.map(Bitmap.init(cgImage:)),
                reference: secondStill == nil ? nil : firstShot, geometry: o.geometry, straightenText: o.straightenText,
                cues: o.cues.map { $0.map { SIMD2($0.x * Double(bmp.width), $0.y * Double(bmp.height)) } }) {
                spread = flat.image; gutter = flat.gutterX
                // a single sheet lying flat (T1 in book mode, 2026-12-03: 3 mm, no gutter) is not split
                flatSheet = flat.gutterX == nil && flat.maxHeightMM < flatSheetMM
                notes.append(String(format: "flattened (page up to %.0f mm high)", flat.maxHeightMM))
                if flat.textLines > 0 || flat.cues > 0 {
                    let what = [flat.textLines > 0 ? "\(flat.textLines) text line\(flat.textLines == 1 ? "" : "s")" : nil,
                                flat.cues > 0 ? "\(flat.cues) marked line\(flat.cues == 1 ? "" : "s")" : nil]
                        .compactMap { $0 }.joined(separator: " and ")
                    notes.append(String(format: "straightened along %@ (up to %.0f px)", what, flat.textShift))
                }
                if !o.cues.isEmpty && flat.cues < o.cues.count {
                    notes.append("\(o.cues.count - flat.cues) marked line\(o.cues.count - flat.cues == 1 ? "" : "s") not used (fewer than 2 points on one page, or the correction looked implausible)")
                }
                if flat.spineDegrees != 0 { notes.append(String(format: "book turned %.1f° upright", flat.spineDegrees)) }
                notes.append(String(format: "longest unseen laser stretch %.0f%% of a line", flat.gapShare * 100))
                if flat.gapShare >= gapLimit { warnings.append(gapWarning) }
                if flat.scan.lines.count < 3 {
                    warnings.append("Only \(flat.scan.lines.count) of the 3 laser lines were found. Move the book a little and scan again.")
                }
            } else {
                spread = bmp
                notes.append(!o.flatten ? "not flattened (off)"
                             : laserFrame == nil ? "no laser frame: not flattened" : "laser lines not found: not flattened")
                if o.flatten, laserFrame != nil {
                    warnings.append("The laser lines could not be read (red or orange print can hide them), so this spread is not flattened. Scan it again, or set Processing to Single sheet.")
                }
            }
            if flatSheet {
                notes.append("no book (flat, no gutter): one sheet")
                warnings.removeAll()   // the laser result is not used for a flat sheet
                pages = try sheet()
            } else {
                if let b = PageProcessing.paperBounds(spread) {
                    if let g = gutter { gutter = g - b.x }
                    spread = spread.cropped(to: b)
                }
                pages = o.split ? PageProcessing.splitSpread(spread, gutterX: gutter) : [spread]
                notes.append("\(pages.count) page\(pages.count == 1 ? "" : "s")")
            }
        case .flat:
            pages = try sheet()
        case .raw:
            return Output(pages: [firstShot], notes: ["photo as taken"], warnings: [])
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
        return Output(pages: pages, notes: notes, warnings: warnings)
    }
}
