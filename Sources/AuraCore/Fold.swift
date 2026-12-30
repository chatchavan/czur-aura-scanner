import CoreGraphics
import Foundation

/// The fold of an open book or booklet, seen in the photo: a straight line from the top to the bottom paper edge.
/// Used to cut a spread that is not flattened with the laser, and for the cut when the laser heights show no gutter.
public struct Fold: Sendable, Equatable {
    /// Where the fold meets the top and the bottom paper edge (pixels, y down).
    public var top: SIMD2<Double>
    public var bottom: SIMD2<Double>
    public init(top: SIMD2<Double>, bottom: SIMD2<Double>) {
        // the user can drag the ends past each other
        (self.top, self.bottom) = top.y <= bottom.y ? (top, bottom) : (bottom, top)
    }

    public func x(atY y: Double) -> Double {
        let dy = bottom.y - top.y
        return abs(dy) < 1 ? (top.x + bottom.x) / 2 : top.x + (bottom.x - top.x) * (y - top.y) / dy
    }
}

/// Paper area of a photo at 1/`factor` size (hands left out) and its corners.
struct PaperOutline {
    static let factor = 4
    let width: Int, height: Int
    let mask: [UInt8]
    /// Top-left, top-right, bottom-right, bottom-left in photo pixels.
    let corners: [CGPoint]

    init?(_ bmp: Bitmap) {
        let f = Self.factor, w = bmp.width / f, h = bmp.height / f
        guard w > 4, h > 4 else { return nil }
        var small = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let s = ((y * f) * bmp.width + x * f) * 4, d = (y * w + x) * 4
            let r = bmp.pixels[s], g = bmp.pixels[s + 1], b = bmp.pixels[s + 2]
            // hands holding the sheet are bright too: leave them out of the sheet
            let hand = PageProcessing.isFinger(Int(r), Int(g), Int(b))
            small[d] = hand ? 0 : r; small[d + 1] = hand ? 0 : g; small[d + 2] = hand ? 0 : b; small[d + 3] = 255
        } }
        let mask = BookFlattener.pageMask(Bitmap(width: w, height: h, pixels: small))
        var tl = (Int.max, CGPoint.zero), tr = (Int.min, CGPoint.zero), br = (Int.min, CGPoint.zero), bl = (Int.max, CGPoint.zero)
        var count = 0
        for y in 0..<h { for x in 0..<w where mask[y * w + x] == 1 {
            count += 1
            let p = CGPoint(x: x * f, y: y * f)
            if x + y < tl.0 { tl = (x + y, p) }
            if x + y > br.0 { br = (x + y, p) }
            if x - y > tr.0 { tr = (x - y, p) }
            if x - y < bl.0 { bl = (x - y, p) }
        } }
        guard count > w * h / 50 else { return nil }
        self.width = w; self.height = h; self.mask = mask
        corners = [tl.1, tr.1, br.1, bl.1]
    }

    /// `fold` with its ends moved along its line onto the paper edges. Nil when the line misses the paper.
    func onPaper(_ fold: Fold) -> Fold? {
        let f = Double(Self.factor)
        let rows = (0..<height).filter { y in
            let x = Int(fold.x(atY: Double(y) * f) / f)
            return x >= 0 && x < width && mask[y * width + x] == 1
        }
        guard let a = rows.first, let b = rows.last, b - a > height / 20 else { return nil }
        let ya = Double(a) * f, yb = Double(b) * f
        return Fold(top: SIMD2(fold.x(atY: ya), ya), bottom: SIMD2(fold.x(atY: yb), yb))
    }
}

public enum FoldFinder {
    /// The fold lies within this share of the paper width from the middle: both pages of a spread are equally wide,
    /// only the perspective and the curve of thick books move it.
    static let window = 0.08
    /// Share of the rows (0-1) that must show the crease: flat spreads 0.86-1.00, single sheets and covers up to 0.66
    /// (docs-dev/flattening.md, "Flat booklets").
    static let minScore = 0.78

    /// The fold in the photo, or nil (single sheet).
    public static func find(_ bmp: Bitmap) -> Fold? {
        guard let outline = PaperOutline(bmp) else { return nil }
        let r = search(bmp, outline)
        return r.score >= minScore ? r.fold.flatMap(outline.onPaper) : nil
    }

    /// The best candidate with its score, accepted or not (`aura fold`).
    public static func measure(_ bmp: Bitmap) -> (fold: Fold?, score: Double) {
        guard let o = PaperOutline(bmp) else { return (nil, 0) }
        let r = search(bmp, o)
        return (r.fold.flatMap(o.onPaper), r.score)
    }

    /// The best line near the middle of the paper and the share of rows that show a crease on it. A crease is a thin
    /// darker line or a brightness step (the two pages face the lamp at different angles). Each row counts at most
    /// once however strong it is: text and picture edges are far stronger than the crease but cover fewer rows.
    static func search(_ bmp: Bitmap, _ o: PaperOutline) -> (fold: Fold?, score: Double) {
        let c = o.corners.map { SIMD2(Double($0.x), Double($0.y)) }
        let topMid = (c[0] + c[1]) / 2, bottomMid = (c[3] + c[2]) / 2
        let paper = (c[1].x - c[0].x + c[2].x - c[3].x) / 2
        let reach = Int(paper * window / 4), rows = 240
        guard reach >= 4, bottomMid.y - topMid.y > 40 else { return (nil, 0) }
        // brightness at 1/4 width around the middle line, averaged over 4x4 photo pixels
        let margin = 8, n = 2 * (reach + margin) + 1
        // `fine`: which of several neighbouring lines that all show the crease runs along its middle
        var crease = [Float](repeating: 0, count: rows * n), fine = crease
        for i in 0..<rows {
            let t = (Double(i) + 0.5) / Double(rows)
            // leave out the outermost 3 %: the paper edge itself
            let m = topMid + (bottomMid - topMid) * (0.03 + 0.94 * t)
            var v = [Float](repeating: 0, count: n)
            for k in 0..<n {
                let x0 = Int(m.x) + (k - reach - margin) * 4, y0 = Int(m.y)
                var s = 0
                for dy in 0..<4 { for dx in 0..<4 {
                    let x = min(bmp.width - 1, max(0, x0 + dx)), y = min(bmp.height - 1, max(0, y0 + dy))
                    s += bmp.luma(at: (y * bmp.width + x) * 4)
                } }
                v[k] = Float(s) / 16
            }
            for k in margin..<(n - margin) {
                let l = (v[k - 5] + v[k - 4] + v[k - 3]) / 3, r = (v[k + 5] + v[k + 4] + v[k + 3]) / 3
                let mid = min(v[k - 1], v[k], v[k + 1])
                let level = max(30, max(l, r))
                let line = max(0, min(l, r) - mid) / level, step = abs(l - r) / level
                crease[i * n + k] = min(1, (line + 0.5 * step) / 0.05)
                fine[i * n + k] = min(1, (max(0, min(l, r) - v[k]) + abs(v[k + 1] - v[k - 1])) / level / 0.3)
            }
        }
        var best: (total: Float, s: Float, a: Int, b: Int) = (-1, 0, 0, 0)
        for a in -reach...reach { for b in -reach...reach {
            var s: Float = 0, extra: Float = 0
            for i in 0..<rows {
                let t = (Float(i) + 0.5) / Float(rows)
                let j = i * n + reach + margin + Int((Float(a) + Float(b - a) * t).rounded())
                s += crease[j]; extra += fine[j]
            }
            if s + 0.1 * extra > best.total { best = (s + 0.1 * extra, s, a, b) }
        } }
        let p0 = topMid + (bottomMid - topMid) * 0.03 + SIMD2(Double(best.a) * 4 + 2, 0)
        let p1 = topMid + (bottomMid - topMid) * 0.97 + SIMD2(Double(best.b) * 4 + 2, 0)
        return (Fold(top: p0, bottom: p1), Double(best.s) / Double(rows))
    }
}
