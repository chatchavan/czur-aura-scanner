import CoreGraphics
import Foundation

/// From one capture to finished pages: book (laser flattening, page split, finger removal, deskew) or flat
/// (find the sheet, perspective correction, finger removal, deskew).
public enum ScanProcessor {
    /// book: flatten with the laser, split at the gutter; flat: find the sheet and straighten its perspective;
    /// raw: the photo as taken (no processing at all).
    public enum Mode: String, Sendable, CaseIterable, Codable { case book, flat, raw }

    /// Book mode. automatic: curved when the laser shows a clearly curved book, else flat; flat: square up the paper
    /// corners of each page (booklets); curved: always flatten with the laser lines.
    public enum PageShape: String, Sendable, CaseIterable, Codable { case automatic, flat, curved }

    /// Which way a book scan was processed, and why.
    public struct ShapeResult: Sendable, Equatable, Codable {
        public var curved: Bool
        public var reason: String
        public init(curved: Bool, reason: String) { self.curved = curved; self.reason = reason }
    }

    public struct Options: Sendable {
        public var removeFingers = true
        public var deskew = true
        /// Book mode: flatten with the laser lines, or only square up the paper.
        public var shape = PageShape.automatic
        /// Book mode: the fold the user placed (fractions 0-1 of the first shot); nil finds it.
        public var fold: Fold?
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
        /// Book mode only.
        public var shape: ShapeResult?
        /// The fold found or placed (fractions 0-1 of the first shot).
        public var fold: Fold?
    }

    /// Book height (mm, `BookFlattener.Reading.height`) from which automatic flattens. Booklet 2026-12-30: 10-12 mm,
    /// fine without; books and magazines 19-50 mm.
    public static let curvedMM = 15.0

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
        var shape: ShapeResult?, foldUsed: Fold?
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
            // the fold: placed by the user, or the crease seen in the photo
            let size = SIMD2(Double(bmp.width), Double(bmp.height))
            let userFold = o.fold.map { Fold(top: $0.top * size, bottom: $0.bottom * size) }
            let fold = userFold ?? FoldFinder.find(bmp)
            foldUsed = fold.map { Fold(top: $0.top / size, bottom: $0.bottom / size) }

            var flat: BookFlattener.Result?
            var reading: BookFlattener.Reading?
            if o.shape != .flat, let lf = laserFrame {
                flat = BookFlattener.flatten(
                    still: bmp, laserFrame: try Bitmap(cgImage: lf), cleanFrame: try cleanFrame.map(Bitmap.init(cgImage:)),
                    reference: secondStill == nil ? nil : firstShot, geometry: o.geometry, straightenText: o.straightenText,
                    cues: o.cues.map { $0.map { $0 * size } }, fold: fold, trustFold: userFold != nil,
                    accept: { r in
                        reading = r
                        // marked lines only work on flattened pages, so marking some asks for them
                        return o.shape == .curved || (r.consistent && (r.height >= curvedMM || !o.cues.isEmpty))
                    })
            }
            // a single sheet lying flat (T1 in book mode, 2026-12-03: 3 mm, no gutter) is not split
            if let f = flat, f.gutterX == nil, f.maxHeightMM < flatSheetMM { flat = nil }

            if let flat {
                if userFold == nil { foldUsed = flat.fold.map { Fold(top: $0.top / size, bottom: $0.bottom / size) } }
                shape = ShapeResult(curved: true, reason: String(format: "pages %.0f mm high", reading?.height ?? flat.maxHeightMM))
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
                var spread = flat.image
                var gutter = flat.gutterX
                if let b = PageProcessing.paperBounds(spread) {
                    if let g = gutter { gutter = g - b.x }
                    spread = spread.cropped(to: b)
                }
                pages = o.split ? PageProcessing.splitSpread(spread, gutterX: gutter) : [spread]
            } else {
                // Flat: square up the paper corners. For booklets, and when the laser can't be used.
                let height = reading.map { String(format: "pages %.0f mm high", $0.height) }
                let reason: String
                if o.shape == .flat { reason = "chosen" }
                else if laserFrame == nil { reason = "no laser frame for this scan" }
                else if let r = reading, let height, r.height < curvedMM { reason = height }
                else {
                    reason = "laser reading unreliable"
                    warnings.append("The laser lines could not be read (hands on the page, or red or orange print can hide them), so this curved spread is not flattened. Move the book a little and scan again.")
                }
                shape = ShapeResult(curved: false, reason: reason)
                notes.append("not flattened (\(reason))")
                if o.split, let fold, let halves = PageProcessing.splitAtFold(bmp, still, fold: fold) {
                    pages = try halves.map { try Bitmap(cgImage: $0) }
                    notes.append(userFold == nil ? "cut at the fold" : "cut at the fold you placed")
                } else {
                    pages = try sheet()
                    if o.split { notes.append(fold == nil ? "no fold found: one page" : "the fold is not on the paper: one page") }
                }
            }
            notes.append("\(pages.count) page\(pages.count == 1 ? "" : "s")")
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
        return Output(pages: pages, notes: notes, warnings: warnings, shape: shape, fold: foldUsed)
    }
}
