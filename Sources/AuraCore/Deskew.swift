import Foundation

/// Straightens a crooked page.
///
/// The angle comes from the projection profile of the dark pixels on a ~75 dpi mask: for the right rotation the text
/// lines line up and the row sums become sharply peaked (sum of squares is maximal). Measured on the iX500 with a sheet
/// fed 2.75 degrees off: 2.7 and 2.8 on the two sides, 0.0 on a straight scan.
///
/// Safeguards (UmairB's notes found ImageMagick's deskew misreading sparse pages): only pages with real ink are
/// considered, the sharpness gain over "no rotation" must be clear, and angles below `minDegrees` are left alone. Thin full-width
/// rules (the iX500's dark band at the trailing edge, table borders) are removed from the mask: they are straight in
/// the image whatever the page does and would pull the estimate towards 0.
public enum Deskew {
    /// Only clearly crooked sheets are straightened. Measured against the geometric tilt of the same text lines (left vs right
    /// side of the page): crooked iX500 sheet 2.66 true / 2.7 estimated, shifted 1.03 / 1.0, but ordinary S1300i feeding
    /// (0.2-0.6 true) came out as 0 or as 0.95-1.1: below ~1.5 degrees the estimate is not trustworthy (it overshot by up to
    /// 0.5 degrees), and such a tilt is hardly visible, so those pages are left as scanned.
    public static let minDegrees = 1.5
    public static let maxDegrees = 8.0
    public static let minGain = 1.15
    /// Pages with less ink than this (percent of the mask) are not straightened: nothing to measure.
    public static let minInkPercent = 1.0
    /// The upper and lower half of the ink must agree within this many degrees. The S1300i's rollers straighten a crooked
    /// sheet while it feeds: the top half came out 3.4 degrees off and the bottom straight (calibration scan 2026-10-14);
    /// one rotation cannot fix such a bent page and turned the straight half crooked, so it is left to `Unbend`.
    public static let maxHalfDisagreement = 1.0

    public struct Estimate: Sendable, Equatable {
        /// Counter-clockwise rotation (as seen on screen) that makes the text lines horizontal.
        public let degrees: Double
        /// Sharpness of the best rotation divided by the sharpness without rotation.
        public let gain: Double
    }

    /// Dark pixels of a page at ~75 dpi, relative to the mask's centre, collected row by row (top first).
    struct Ink {
        /// Mask size and the downscale factor from the page.
        let w: Int, h: Int, f: Int
        let xs: [Float], ys: [Float]
    }

    /// The ink mask: dark pixels (below 60 % of the paper level), ignoring a 3 % border (backing, shadows) and thin
    /// full-width rules. nil when the page is too small, too dark, or has less than `minInkPercent` of ink.
    static func ink(_ bmp: Bitmap, dpi: Int) -> Ink? {
        let f = max(2, Int((Double(dpi) / 75).rounded()))
        let w = bmp.width / f, h = bmp.height / f
        guard w > 40, h > 40 else { return nil }
        // Luminance at ~75 dpi (box average).
        var lum = [UInt8](repeating: 255, count: w * h)
        bmp.pixels.withUnsafeBufferPointer { px in
            for y in 0..<h {
                for x in 0..<w {
                    var sum = 0
                    for yy in 0..<f {
                        var i = (((y * f + yy) * bmp.width) + x * f) * 4
                        for _ in 0..<f { sum += (Int(px[i]) * 77 + Int(px[i + 1]) * 151 + Int(px[i + 2]) * 28) >> 8; i += 4 }
                    }
                    lum[y * w + x] = UInt8(sum / (f * f))
                }
            }
        }
        var sorted = lum
        sorted.sort()
        let paper = Int(sorted[sorted.count * 90 / 100])
        guard paper >= 120 else { return nil }
        let threshold = paper * 60 / 100

        // Dark pixels, ignoring a 3 % border (backing, shadows) and thin full-width rules.
        let mx = w * 3 / 100, my = h * 3 / 100
        var rowDark = [Int](repeating: 0, count: h)
        for y in my..<(h - my) { for x in mx..<(w - mx) where Int(lum[y * w + x]) < threshold { rowDark[y] += 1 } }
        var ruleRow = [Bool](repeating: false, count: h)
        var y0 = my
        while y0 < h - my {
            if rowDark[y0] * 100 > (w - 2 * mx) * 30 {
                var e = y0
                while e < h - my, rowDark[e] * 100 > (w - 2 * mx) * 30 { e += 1 }
                if e - y0 <= 4 { for r in y0..<e { ruleRow[r] = true } }
                y0 = e
            } else { y0 += 1 }
        }
        var xs: [Float] = [], ys: [Float] = []
        let cx = Float(w) / 2, cy = Float(h) / 2
        for y in my..<(h - my) where !ruleRow[y] {
            for x in mx..<(w - mx) where Int(lum[y * w + x]) < threshold { xs.append(Float(x) - cx); ys.append(Float(y) - cy) }
        }
        guard Double(xs.count) * 100 / Double(w * h) >= minInkPercent else { return nil }
        return Ink(w: w, h: h, f: f, xs: xs, ys: ys)
    }

    /// nil = leave the page alone.
    public static func estimate(_ bmp: Bitmap, dpi: Int) -> Estimate? {
        guard let ink = ink(bmp, dpi: dpi) else { return nil }
        return estimate(ink)
    }

    static func estimate(_ ink: Ink) -> Estimate? {
        let h = ink.h, xs = ink.xs, ys = ink.ys
        var prof = [Int](repeating: 0, count: 2 * h + 8)
        func score(_ deg: Double, _ range: Range<Int>? = nil) -> Double {
            let t = Float(deg * .pi / 180), s = sin(t), c = cos(t)
            for i in 0..<prof.count { prof[i] = 0 }
            let off = Float(h) + 4
            for i in range ?? 0..<xs.count {
                // CCW rotation on screen (y down): y' = -x sin + y cos
                let r = Int(-xs[i] * s + ys[i] * c + off)
                if r >= 0 && r < prof.count { prof[r] += 1 }
            }
            var sum = 0.0
            for v in prof { sum += Double(v) * Double(v) }
            return sum
        }
        let base = score(0)
        guard base > 0 else { return nil }
        var best = 0.0, bestScore = base
        var d = -maxDegrees
        while d <= maxDegrees + 1e-9 { let sc = score(d); if sc > bestScore { bestScore = sc; best = d }; d += 0.25 }
        // a peak at the edge of the range is a monotonic trend, not a skew
        var fine = best - 0.25
        while fine <= best + 0.25 + 1e-9 { let sc = score(fine); if sc > bestScore { bestScore = sc; best = fine }; fine += 0.05 }
        let gain = bestScore / base
        guard abs(best) >= minDegrees, gain >= minGain else { return nil }
        // A bent page (see `maxHalfDisagreement`): the ink is collected row by row, so the first half of the points is the
        // upper half of the ink.
        func bestAngle(_ range: Range<Int>) -> Double {
            var b = 0.0, bs = score(0, range)
            var d = -maxDegrees
            while d <= maxDegrees + 1e-9 { let sc = score(d, range); if sc > bs { bs = sc; b = d }; d += 0.25 }
            return b
        }
        let mid = xs.count / 2
        if abs(bestAngle(0..<mid) - bestAngle(mid..<xs.count)) > maxHalfDisagreement { return nil }
        return Estimate(degrees: best, gain: gain)
    }
}

extension Bitmap {
    /// The colour of the frame border (median per channel over the outermost 4 px): the scanner's backing, used to fill
    /// the corners that appear when a page is rotated.
    public func borderColor() -> (UInt8, UInt8, UInt8) {
        var r: [UInt8] = [], g: [UInt8] = [], b: [UInt8] = []
        func add(_ x: Int, _ y: Int) { let i = (y * width + x) * 4; r.append(pixels[i]); g.append(pixels[i + 1]); b.append(pixels[i + 2]) }
        let step = max(1, width / 200)
        for x in stride(from: 0, to: width, by: step) { for y in [0, 1, 2, 3, height - 4, height - 3, height - 2, height - 1] where y >= 0 && y < height { add(x, y) } }
        for y in stride(from: 0, to: height, by: max(1, height / 200)) { for x in [0, 1, 2, 3, width - 4, width - 3, width - 2, width - 1] where x >= 0 && x < width { add(x, y) } }
        func med(_ v: [UInt8]) -> UInt8 { v.sorted()[v.count / 2] }
        return (med(r), med(g), med(b))
    }

    /// Rotated counter-clockwise (on screen) by `degrees` about the centre, same size, bilinear; corners take `fill`.
    public func rotated(counterClockwiseDegrees degrees: Double, fill: (UInt8, UInt8, UInt8)) -> Bitmap {
        let t = degrees * .pi / 180
        let s = Float(sin(t)), c = Float(cos(t))
        let w = width, h = height
        let cx = Float(w) / 2, cy = Float(h) / 2
        var out = [UInt8](repeating: 255, count: w * h * 4)
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h {
                    let dy = Float(y) + 0.5 - cy
                    for x in 0..<w {
                        let dx = Float(x) + 0.5 - cx
                        // inverse of the CCW rotation: source = clockwise rotation of the output position
                        let sx = dx * c - dy * s + cx - 0.5
                        let sy = dx * s + dy * c + cy - 0.5
                        let o = (y * w + x) * 4
                        if sx < 0 || sy < 0 || sx > Float(w - 1) || sy > Float(h - 1) {
                            dst[o] = fill.0; dst[o + 1] = fill.1; dst[o + 2] = fill.2
                        } else {
                            let x0 = Int(sx), y0 = Int(sy), x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
                            let fx = sx - Float(x0), fy = sy - Float(y0)
                            let i00 = (y0 * w + x0) * 4, i10 = (y0 * w + x1) * 4, i01 = (y1 * w + x0) * 4, i11 = (y1 * w + x1) * 4
                            for k in 0..<3 {
                                let top = Float(src[i00 + k]) * (1 - fx) + Float(src[i10 + k]) * fx
                                let bot = Float(src[i01 + k]) * (1 - fx) + Float(src[i11 + k]) * fx
                                dst[o + k] = UInt8(top * (1 - fy) + bot * fy + 0.5)
                            }
                        }
                        dst[o + 3] = 255
                    }
                }
            }
        }
        return Bitmap(width: w, height: h, pixels: out)
    }
}
