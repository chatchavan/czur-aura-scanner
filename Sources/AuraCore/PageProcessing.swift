import CoreImage
import Foundation

/// Page-level steps after capture: find the sheet on the black mat, split a spread, remove fingers.
public enum PageProcessing {
    // MARK: Page area

    /// Bounding box of the bright page area inside `r` (columns/rows where more than `fraction` of pixels are
    /// brighter than the Otsu threshold between paper and mat).
    /// Paper is told from the black mat by its brightest channel, not luma: a saturated blue or orange page has a
    /// low luma and was cut away (magazine, 2026-12-07).
    public static func paperBounds(_ bmp: Bitmap, in r: PixelRect? = nil, fraction: Double = 0.35) -> PixelRect? {
        let r = r ?? PixelRect(x: 0, y: 0, width: bmp.width, height: bmp.height)
        guard r.width > 4, r.height > 4 else { return nil }
        var hist = [Int](repeating: 0, count: 256)
        let step = 4
        for y in stride(from: r.y, to: r.y + r.height, by: step) {
            for x in stride(from: r.x, to: r.x + r.width, by: step) { hist[bmp.value(at: (y * bmp.width + x) * 4)] += 1 }
        }
        let t = Int(BookFlattener.otsu(hist))
        // A dark picture on the page is paper too: everything between the first and last bright pixel of a column
        // counts (a wide photo cut the page off above it, 2026-12-30).
        var cols = [Int](repeating: 0, count: r.width), rows = [Int](repeating: 0, count: r.height)
        let nw = (r.width + 1) / 2, nh = (r.height + 1) / 2
        var bright = [Bool](repeating: false, count: nw * nh)
        for j in 0..<nh { for i in 0..<nw {
            if bmp.value(at: ((r.y + 2 * j) * bmp.width + r.x + 2 * i) * 4) > t { bright[j * nw + i] = true; cols[2 * i] += 1 }
        } }
        for i in 0..<nw where cols[2 * i] > Int(Double(r.height / 2) * fraction) {
            guard let a = (0..<nh).first(where: { bright[$0 * nw + i] }), let b = (0..<nh).last(where: { bright[$0 * nw + i] }) else { continue }
            for j in a...b { bright[j * nw + i] = true }
        }
        for j in 0..<nh { for i in 0..<nw where bright[j * nw + i] { rows[2 * j] += 1 } }
        let cNeed = Int(Double(r.height / 2) * fraction), rNeed = Int(Double(r.width / 2) * fraction)
        guard let (x0, x1) = longestRun(cols, need: cNeed, gap: r.width / 50),
              let (y0, y1) = longestRun(rows, need: rNeed, gap: r.height / 50) else { return nil }
        return PixelRect(x: r.x + x0, y: r.y + y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }

    /// Longest run of even indices whose count exceeds `need`, bridging gaps up to `gap`.
    static func longestRun(_ c: [Int], need: Int, gap: Int) -> (Int, Int)? {
        var best: (Int, Int)?, start: Int?, lastHit = -1
        for i in stride(from: 0, to: c.count, by: 2) {
            if c[i] > need {
                if start == nil || i - lastHit > gap { start = i }
                lastHit = i
                if best == nil || i - start! > best!.1 - best!.0 { best = (start!, i) }
            }
        }
        return best
    }

    /// Splits a flattened spread at the gutter into left and right page, each cropped to its paper.
    public static func splitSpread(_ bmp: Bitmap, gutterX: Int?) -> [Bitmap] {
        let g = gutterX ?? darkestColumn(bmp)
        let left = PixelRect(x: 0, y: 0, width: g, height: bmp.height)
        let right = PixelRect(x: g, y: 0, width: bmp.width - g, height: bmp.height)
        return [left, right].compactMap { r in
            guard r.width > bmp.width / 8, let b = paperBounds(bmp, in: r) else { return nil }
            return bmp.cropped(to: b)
        }
    }

    /// Fallback gutter: the darkest column in the middle third of the paper.
    static func darkestColumn(_ bmp: Bitmap) -> Int {
        let b = paperBounds(bmp) ?? PixelRect(x: 0, y: 0, width: bmp.width, height: bmp.height)
        let lo = b.x + b.width / 3, hi = b.x + 2 * b.width / 3
        var best = (lo + hi) / 2, bestV = Int.max
        for x in stride(from: lo, to: hi, by: 2) {
            var s = 0
            for y in stride(from: b.y + b.height / 10, to: b.y + 9 * b.height / 10, by: 4) { s += bmp.luma(at: (y * bmp.width + x) * 4) }
            if s < bestV { bestV = s; best = x }
        }
        return best
    }

    // MARK: Flat sheets

    /// Finds the sheet (largest bright region) and returns its four corners (top-left, top-right, bottom-right,
    /// bottom-left) in image pixels, y down.
    public static func sheetCorners(_ bmp: Bitmap) -> [CGPoint]? { PaperOutline(bmp)?.corners }

    /// Perspective-corrects the sheet to an upright rectangle (CoreImage).
    /// `edgeLengths`: size the result by the mean lengths of opposite edges. CoreImage guesses the proportions from the
    /// perspective, which came out 5 % too tall for a page whose fold leans 2° (2026-12-30).
    public static func straightenSheet(_ image: CGImage, corners c: [CGPoint], edgeLengths: Bool = false) -> CGImage? {
        let h = CGFloat(image.height)
        // CoreImage has y up
        func ci(_ p: CGPoint) -> CIVector { CIVector(x: p.x, y: h - p.y) }
        guard let f = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
        f.setValue(CIImage(cgImage: image), forKey: kCIInputImageKey)
        f.setValue(ci(c[0]), forKey: "inputTopLeft")
        f.setValue(ci(c[1]), forKey: "inputTopRight")
        f.setValue(ci(c[2]), forKey: "inputBottomRight")
        f.setValue(ci(c[3]), forKey: "inputBottomLeft")
        guard var out = f.outputImage else { return nil }
        if edgeLengths, out.extent.width > 0, out.extent.height > 0 {
            func d(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
            let w = ((d(c[0], c[1]) + d(c[3], c[2])) / 2).rounded(), h = ((d(c[0], c[3]) + d(c[1], c[2])) / 2).rounded()
            out = out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY)
                .concatenating(CGAffineTransform(scaleX: w / out.extent.width, y: h / out.extent.height)))
            return CIContext().createCGImage(out, from: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return CIContext().createCGImage(out, from: out.extent)
    }

    /// The pages of a flat booklet: each side of the fold is squared up on its own (paper corners on the outside, the
    /// ends of the fold on the inside). Nil when no paper is found or the fold misses it.
    public static func splitAtFold(_ bmp: Bitmap, _ image: CGImage, fold: Fold) -> [CGImage]? {
        guard let o = PaperOutline(bmp), let f = o.onPaper(fold) else { return nil }
        let c = o.corners, top = CGPoint(x: f.top.x, y: f.top.y), bottom = CGPoint(x: f.bottom.x, y: f.bottom.y)
        let least = Double(bmp.width) / 50
        guard min(top.x - c[0].x, bottom.x - c[3].x, c[1].x - top.x, c[2].x - bottom.x) > least,
              let left = straightenSheet(image, corners: [c[0], top, bottom, c[3]], edgeLengths: true),
              let right = straightenSheet(image, corners: [top, c[1], c[2], bottom], edgeLengths: true) else { return nil }
        return [left, right]
    }

    // MARK: Fingers

    /// Skin or a coloured finger cot: warm, saturated, not paper and not ink.
    @inline(__always)
    static func isFinger(_ r: Int, _ g: Int, _ b: Int) -> Bool { isSkin(r, g, b) || isCot(r, g, b) }

    @inline(__always)
    static func isSkin(_ r: Int, _ g: Int, _ b: Int) -> Bool {
        let mx = max(r, g, b), mn = min(r, g, b)
        guard mx > 90 else { return false }
        let sat = Double(mx - mn) / Double(mx)
        return r > g && g >= b - 5 && r - b > 25 && sat > 0.16
    }

    /// CZUR's yellow finger cots.
    @inline(__always)
    static func isCot(_ r: Int, _ g: Int, _ b: Int) -> Bool { r > 140 && g > 140 && Double(b) < 0.65 * Double(g) }

    /// Finger regions larger than this share of the page, or more saturated than this on average, are printed artwork.
    static let maxFingerArea = 0.06, maxSkinSaturation = 0.7

    /// Removes fingers that reach in from the left or right edge: finger-coloured regions touching an outer band
    /// of the page are filled with the paper colour of their rows. Returns the number of pixels changed.
    @discardableResult
    public static func removeFingers(_ bmp: inout Bitmap, band: Double = 0.03, cotBand: Double = 0.1) -> Int {
        let w = bmp.width, h = bmp.height
        var mask = [UInt8](repeating: 0, count: w * h)
        bmp.pixels.withUnsafeBufferPointer { p in
            for i in 0..<(w * h) where isFinger(Int(p[i * 4]), Int(p[i * 4 + 1]), Int(p[i * 4 + 2])) { mask[i] = 1 }
        }
        mask = Morphology.close(mask, w, h, radius: 3)
        // keep components that touch the side bands and are large enough to be a finger
        var label = [Int32](repeating: 0, count: w * h)
        var keep = [UInt8](repeating: 0, count: w * h)
        let bandW = Int(Double(w) * band), cotW = Int(Double(w) * cotBand), minArea = (w * h) / 2000
        var next: Int32 = 0
        var stack: [Int] = []
        for s in 0..<(w * h) where mask[s] == 1 && label[s] == 0 {
            next += 1; label[s] = next; stack.append(s)
            var pts: [Int] = [], touchesBand = false, cotPixels = 0, inCotBand = false
            while let p = stack.popLast() {
                pts.append(p)
                let x = p % w, y = p / w
                if x < bandW || x >= w - bandW { touchesBand = true }
                if x < cotW || x >= w - cotW { inCotBand = true }
                if isCot(Int(bmp.pixels[p * 4]), Int(bmp.pixels[p * 4 + 1]), Int(bmp.pixels[p * 4 + 2])) { cotPixels += 1 }
                if x > 0, mask[p - 1] == 1, label[p - 1] == 0 { label[p - 1] = next; stack.append(p - 1) }
                if x < w - 1, mask[p + 1] == 1, label[p + 1] == 0 { label[p + 1] = next; stack.append(p + 1) }
                if y > 0, mask[p - w] == 1, label[p - w] == 0 { label[p - w] = next; stack.append(p - w) }
                if y < h - 1, mask[p + w] == 1, label[p + w] == 0 { label[p + w] = next; stack.append(p + w) }
            }
            // printed colour patches are rectangles; fingers and cots are rounded
            var bx0 = w, bx1 = 0, by0 = h, by1 = 0
            for p in pts { bx0 = min(bx0, p % w); bx1 = max(bx1, p % w); by0 = min(by0, p / w); by1 = max(by1, p / w) }
            let fill = Double(pts.count) / Double((bx1 - bx0 + 1) * (by1 - by0 + 1))
            if fill > 0.88 { continue }
            let isCotComponent = cotPixels > pts.count / 3 && inCotBand
            if (touchesBand || isCotComponent) && pts.count > minArea {
                // Printed artwork in warm colours is not a hand: far larger than fingertips at the page edge, or more
                // saturated than skin (magazine, 2026-12-07: orange areas 14-16 % of the page, mean saturation
                // 0.6-0.8, smeared across the page; fingertips 0.3 %, 0.38).
                var sat = 0.0
                for p in pts {
                    let r = Int(bmp.pixels[p * 4]), g = Int(bmp.pixels[p * 4 + 1]), b = Int(bmp.pixels[p * 4 + 2])
                    let mx = max(r, g, b)
                    if mx > 0 { sat += Double(mx - min(r, g, b)) / Double(mx) }
                }
                if !isCotComponent && (Double(pts.count) > maxFingerArea * Double(w * h) || sat / Double(pts.count) > maxSkinSaturation) {
                    continue
                }
                // fill the component's row and column spans: also covers the printed pattern on finger cots
                var rowMin = [Int: Int](), rowMax = [Int: Int](), colMin = [Int: Int](), colMax = [Int: Int]()
                for p in pts {
                    let x = p % w, y = p / w
                    rowMin[y] = min(rowMin[y] ?? x, x); rowMax[y] = max(rowMax[y] ?? x, x)
                    colMin[x] = min(colMin[x] ?? y, y); colMax[x] = max(colMax[x] ?? y, y)
                }
                // fingers come in from the nearer side edge: fill each row from that edge
                let fromLeft = (rowMin.values.min() ?? 0) < w - 1 - (rowMax.values.max() ?? w - 1)
                for (y, a) in rowMin {
                    let lo = fromLeft ? 0 : a, hi = fromLeft ? rowMax[y]! : w - 1
                    for x in lo...hi { keep[y * w + x] = 1 }
                }
                for (x, a) in colMin { for y in a...colMax[x]! { keep[y * w + x] = 1 } }
            }
        }
        // generous: the fingertip's edge and shadow lie just outside the skin colour (a thin rim stayed at w / 300)
        keep = Morphology.dilate(keep, w, h, radius: max(3, w / 150))
        // Fill from the surroundings, per column: the colour just above and just below the finger (the bright end of
        // 15 unmasked pixels: paper, not ink), blended across it. A colour per whole row painted white over blue
        // margins (magazine, 2026-12-07).
        var changed = 0
        let win = 15
        func around(_ x: Int, _ ys: StrideTo<Int>) -> (Int, Int, Int)? {
            var px: [(Int, Int, Int)] = []
            for y in ys where keep[y * w + x] == 0 {
                let i = (y * w + x) * 4
                px.append((Int(bmp.pixels[i]), Int(bmp.pixels[i + 1]), Int(bmp.pixels[i + 2])))
                if px.count == win { break }
            }
            guard !px.isEmpty else { return nil }
            px.sort { $0.0 + $0.1 + $0.2 < $1.0 + $1.1 + $1.2 }
            return px[Int(Double(px.count - 1) * 0.85)]
        }
        for x in 0..<w {
            var y = 0
            while y < h {
                guard keep[y * w + x] == 1 else { y += 1; continue }
                let y0 = y
                while y < h && keep[y * w + x] == 1 { y += 1 }
                let above = around(x, stride(from: y0 - 1, to: max(-1, y0 - 1 - 4 * win), by: -1))
                let below = around(x, stride(from: y, to: min(h, y + 4 * win), by: 1))
                guard let a = above ?? below, let b = below ?? above else { continue }
                for yy in y0..<y {
                    let t = Double(yy - y0 + 1) / Double(y - y0 + 1)
                    let i = (yy * w + x) * 4
                    bmp.pixels[i] = UInt8(Double(a.0) * (1 - t) + Double(b.0) * t)
                    bmp.pixels[i + 1] = UInt8(Double(a.1) * (1 - t) + Double(b.1) * t)
                    bmp.pixels[i + 2] = UInt8(Double(a.2) * (1 - t) + Double(b.2) * t)
                    changed += 1
                }
            }
        }
        return changed
    }
}
