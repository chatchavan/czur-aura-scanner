import Foundation
import simd

/// Geometry of the Aura, fitted on 2026-12-03 from T3/T4 in a book (docs-dev/flattening.md).
public struct AuraGeometry: Sendable, Equatable {
    /// Pixels per millimetre on the mat in the full-resolution still (4320x3240): 8.92 measured on flat A4 sheets.
    public var stillPxPerMM = 8.92
    /// Laser triangulation: height (mm) = displacement (mm on the mat) / laserGain.
    public var laserGain = 0.60
    /// Camera height above the mat (mm), for the perspective of raised pages. Fitted with `laserGain` on T2 (5 mm dot
    /// grid) on a book so that every dot step is 5 mm in 3-D (2026-12-04): 0.60 / 350 against 0.75 / 260 before, which
    /// was fitted on text-line straightness and made the page's dive into the gutter ~27 % too shallow (the dots there
    /// came out 3-14 % too close). Text pages score the same with both. 350 mm also matches a ~70° lens for the
    /// 484 mm wide field.
    public var cameraHeight = 350.0
    /// Where each laser line meets the flat mat in a 4:3 preview frame scaled to 1536x1152 (slope, intercept): a device
    /// constant, the same in all nine scans with both mat ends visible (2026-12-03, within 0.5 px). Detecting it per
    /// scan failed when the book covered the mat ends: the line on a page edge was taken for the mat (6 px too high)
    /// and the missing right end made the line level, so heights came out up to 11 px of laser displacement too low
    /// toward the right page's outer edge (wobbly right pages, 2026-12-03 run 124249Z). Nil: detect per scan.
    public var matBaselines: [SIMD2<Double>]? = [SIMD2(0.00402, 429.7), SIMD2(0.00173, 600.6), SIMD2(-0.00104, 752.25)]
    public init() {}

    /// `matBaselines` for a laser frame of this size, turned like `Bitmap.rotated(counterClockwiseDegrees:)`.
    /// Nil for frames that are not 4:3 (the 16:9 preview is a crop: detected per scan).
    public func baselines(width w: Int, height h: Int, rotatedBy deg: Double = 0) -> [(slope: Double, intercept: Double)]? {
        guard let mb = matBaselines, w * 3 == h * 4 else { return nil }
        let k = Double(w) / 1536, t = deg * .pi / 180, c = cos(t), sn = sin(t)
        let cx = Double(w) / 2, cy = Double(h) / 2
        func turn(_ x: Double, _ y: Double) -> (Double, Double) {
            let sx = x - cx, sy = y - cy
            return (sx * c + sy * sn + cx, -sx * sn + sy * c + cy)
        }
        return mb.map { b in
            let (x0, y0) = turn(0, b.y * k), (x1, y1) = turn(Double(w), (b.x * 1536 + b.y) * k)
            let s = (y1 - y0) / (x1 - x0)
            return (s, y0 - s * x0)
        }
    }
}

/// Maps preview-frame pixels to still pixels: still = preview * scale + offset. A 4:3 preview is the whole sensor;
/// a 16:9 preview (1920x1080) is a centre crop (measured: scale 2.249, offset 8.5/411 for 1920x1080 -> 4320x3240).
public struct FrameMapping: Sendable, Equatable {
    public var scale: Double
    public var dx: Double
    public var dy: Double
    public init(scale: Double, dx: Double, dy: Double) { self.scale = scale; self.dx = dx; self.dy = dy }
    public init(preview: (Int, Int), still: (Int, Int)) {
        let s = Double(still.0) / Double(preview.0)
        self.init(scale: s, dx: 0, dy: (Double(still.1) - Double(preview.1) * s) / 2)
    }
}

/// Book flattening from the laser lines: height field -> perspective removal -> unrolling along the lines.
public enum BookFlattener {
    public struct Result: Sendable {
        /// The flattened spread at still resolution.
        public var image: Bitmap
        /// Gutter column in `image` (nil when not found).
        public var gutterX: Int?
        /// The gutter in the photo (still pixels).
        public var fold: Fold?
        /// Highest point of the page above the mat (mm).
        public var maxHeightMM: Double
        /// The laser lines the height came from (laser frame coordinates).
        public var scan: LaserScan
        /// The pictures were turned by this much (counter-clockwise, degrees) to make the spine vertical.
        public var spineDegrees: Double = 0
        /// Longest interpolated stretch of a laser line, as a share of its length on the page, 0-1.
        public var gapShare: Double = 0
        /// Text lines used to straighten the pages (0: not straightened), and the largest shift in pixels.
        public var textLines = 0
        public var textShift = 0.0
        /// User cues (lines that should be straight) used.
        public var cues = 0
    }

    /// What the laser lines say about the page, before anything is unrolled.
    public struct Reading: Sendable {
        /// Highest point of the page along each laser line (mm).
        public var lineHeights: [Double]
        /// Longest interpolated stretch of a laser line, as a share of its length on the page, 0-1.
        public var gapShare: Double
        /// Height of the book: the median of the lines, so one line that strayed onto a finger or red print (booklet
        /// 2026-12-30: 12/10/22 mm) does not count.
        public var height: Double {
            let s = lineHeights.sorted()
            return s.isEmpty ? 0 : s[(s.count - 1) / 2]
        }
        /// The lines disagree more than the shape of a book explains.
        public var consistent: Bool { (lineHeights.max() ?? 0) - height <= max(6, 0.4 * height) }
    }

    /// The still resampled to the laser frame's pixel grid (box average): the scene without the laser.
    public static func reference(still: Bitmap, width w: Int, height h: Int, mapping m: FrameMapping) -> Bitmap {
        var px = [UInt8](repeating: 255, count: w * h * 4)
        let k = max(1, Int(m.scale.rounded(.down)))
        still.pixels.withUnsafeBufferPointer { src in
            for y in 0..<h { for x in 0..<w {
                let sx0 = Int(Double(x) * m.scale + m.dx), sy0 = Int(Double(y) * m.scale + m.dy)
                var r = 0, g = 0, b = 0, n = 0
                for dy in 0..<k { for dx in 0..<k {
                    let sx = sx0 + dx, sy = sy0 + dy
                    guard sx >= 0, sy >= 0, sx < still.width, sy < still.height else { continue }
                    let i = (sy * still.width + sx) * 4
                    r += Int(src[i]); g += Int(src[i + 1]); b += Int(src[i + 2]); n += 1
                } }
                let o = (y * w + x) * 4
                if n > 0 { px[o] = UInt8(r / n); px[o + 1] = UInt8(g / n); px[o + 2] = UInt8(b / n) }
                else { px[o] = 0; px[o + 1] = 0; px[o + 2] = 0 }
            } }
        }
        return Bitmap(width: w, height: h, pixels: px)
    }

    /// Bright page area of a frame (Otsu threshold, largest connected component, filled per column).
    public static func pageMask(_ bmp: Bitmap) -> [UInt8] {
        let w = bmp.width, h = bmp.height
        var luma = [UInt8](repeating: 0, count: w * h)
        var hist = [Int](repeating: 0, count: 256)
        for i in 0..<(w * h) {
            let v = UInt8(bmp.luma(at: i * 4)); luma[i] = v; hist[Int(v)] += 1
        }
        let t = otsu(hist)
        var mask = luma.map { $0 > t ? UInt8(1) : 0 }
        mask = Morphology.close(mask, w, h, radius: 3)
        // largest component
        var label = [Int32](repeating: 0, count: w * h)
        var best: Int32 = 0, bestSize = 0, next: Int32 = 0
        var stack: [Int] = []
        for s in 0..<(w * h) where mask[s] == 1 && label[s] == 0 {
            next += 1; label[s] = next; stack.append(s); var size = 0
            while let p = stack.popLast() {
                size += 1
                let x = p % w, y = p / w
                if x > 0, mask[p - 1] == 1, label[p - 1] == 0 { label[p - 1] = next; stack.append(p - 1) }
                if x < w - 1, mask[p + 1] == 1, label[p + 1] == 0 { label[p + 1] = next; stack.append(p + 1) }
                if y > 0, mask[p - w] == 1, label[p - w] == 0 { label[p - w] = next; stack.append(p - w) }
                if y < h - 1, mask[p + w] == 1, label[p + w] == 0 { label[p + w] = next; stack.append(p + w) }
            }
            if size > bestSize { bestSize = size; best = next }
        }
        var out = [UInt8](repeating: 0, count: w * h)
        for x in 0..<w {
            var top = -1, bottom = -1
            for y in 0..<h where label[y * w + x] == best { if top < 0 { top = y }; bottom = y }
            if top >= 0 { for y in top...bottom { out[y * w + x] = 1 } }
        }
        return out
    }

    static func otsu(_ hist: [Int]) -> UInt8 {
        let total = hist.reduce(0, +)
        var sum = 0.0
        for i in 0..<256 { sum += Double(i * hist[i]) }
        var sumB = 0.0, wB = 0, best = 0.0, t = 0
        for i in 0..<256 {
            wB += hist[i]; if wB == 0 { continue }
            let wF = total - wB; if wF == 0 { break }
            sumB += Double(i * hist[i])
            let mB = sumB / Double(wB), mF = (sum - sumB) / Double(wF)
            let between = Double(wB) * Double(wF) * (mB - mF) * (mB - mF)
            if between > best { best = between; t = i }
        }
        return UInt8(t)
    }

    /// Flattens `still` using the laser lines found in `laserFrame` (a preview frame taken while the laser was on)
    /// and the page area from `cleanFrame` (a preview frame of the same scene without the laser, or nil).
    /// `reference`: the photo taken with the laser frame, if `still` was changed since (two-shot finger removal
    /// replaces the hands, but the laser frame still shows them, so they must still be left out of the line search).
    public static func flatten(still: Bitmap, laserFrame: Bitmap, cleanFrame: Bitmap? = nil, reference refStill: Bitmap? = nil,
                               geometry g: AuraGeometry = AuraGeometry(), straightenText: Bool = true,
                               cues: [[SIMD2<Double>]] = [], fold: Fold? = nil, trustFold: Bool = false,
                               accept: (Reading) -> Bool = { _ in true }) -> Result? {
        // The model assumes a vertical spine (height filled in per column, pages unrolled along rows). A book lying
        // turned (7° on 2026-12-03) made the text wobble at the laser lines: turn all pictures upright first.
        // Much red or orange print along the lines (magazine artwork, 2026-12-07: over 22 000; text pages up to
        // about 500): search only the red the laser added over the laser-off frame. Not always: on plain pages it
        // changed the turn of two earlier scans (one to -59°).
        let base0 = g.baselines(width: laserFrame.width, height: laserFrame.height)
        var subtract = false
        if subtractClean, let c = cleanFrame, let raw = LaserLines.detect(laserFrame, calibrated: base0),
           c.width == laserFrame.width, c.height == laserFrame.height {
            subtract = LaserLines.redPrintingNearLines(clean: c, scan: raw) > redPrintForSubtraction
        }
        let search = subtract ? laserOnly(laserFrame, clean: cleanFrame, reference: refStill ?? still) ?? laserFrame : laserFrame
        let fill: (UInt8, UInt8, UInt8) = (0, 0, 0)
        func upright(_ deg: Double) -> Result? {
            let turn = { (b: Bitmap) in b.rotated(counterClockwiseDegrees: deg, fill: fill) }
            // the cue points and the fold turn with the still (inverse of the sampling in `rotated`)
            let t = deg * .pi / 180, c = cos(t), sn = sin(t)
            let cx = Double(still.width) / 2, cy = Double(still.height) / 2
            let turned = { (p: SIMD2<Double>) -> SIMD2<Double> in
                let sx = p.x + 0.5 - cx, sy = p.y + 0.5 - cy
                return SIMD2(sx * c + sy * sn + cx - 0.5, -sx * sn + sy * c + cy - 0.5)
            }
            guard var r = flattenUpright(still: turn(still), laserFrame: turn(laserFrame), cleanFrame: cleanFrame.map(turn),
                                         reference: refStill.map(turn), geometry: g, straightenText: straightenText,
                                         cues: cues.map { $0.map(turned) },
                                         fold: fold.map { Fold(top: turned($0.top), bottom: turned($0.bottom)) }, trustFold: trustFold,
                                         accept: accept, turned: deg, subtract: subtract) else { return nil }
            r.spineDegrees = deg
            r.fold = r.fold.map { f in   // back into the photo as taken
                let back = { (p: SIMD2<Double>) -> SIMD2<Double> in
                    let x = p.x - cx, y = p.y - cy
                    return SIMD2(x * c - y * sn + cx, x * sn + y * c + cy)
                }
                return Fold(top: back(f.top), bottom: back(f.bottom))
            }
            return r
        }
        if trustFold, let f = fold {
            // the user placed the fold: turn the pictures so that it is vertical, whatever the laser says
            let deg = -atan2(f.bottom.x - f.top.x, max(1, f.bottom.y - f.top.y)) * 180 / .pi
            if abs(deg) > 0.3, abs(deg) < maxSpineTilt { return upright(deg) }
        } else if let scan = LaserLines.detect(search, calibrated: g.baselines(width: laserFrame.width, height: laserFrame.height)), let tilt = spineTilt(scan), abs(tilt) > 1, abs(tilt) < maxSpineTilt {
            // rotated(counterClockwiseDegrees:) on y-down images; pick the direction that makes the spine vertical
            var best: (deg: Double, residual: Double) = (0, abs(tilt))
            for deg in [tilt, -tilt] {
                if let s2 = LaserLines.detect(search.rotated(counterClockwiseDegrees: deg, fill: fill),
                                              calibrated: g.baselines(width: laserFrame.width, height: laserFrame.height, rotatedBy: deg)),
                   let t2 = spineTilt(s2), abs(t2) < best.residual { best = (deg, abs(t2)) }
            }
            if best.deg != 0 { return upright(best.deg) }
        }
        return flattenUpright(still: still, laserFrame: laserFrame, cleanFrame: cleanFrame, reference: refStill, geometry: g,
                              straightenText: straightenText, cues: cues, fold: fold, trustFold: trustFold, accept: accept,
                              subtract: subtract)
    }

    /// Angle of the spine from vertical (degrees, x growing downwards is positive): a line through the gutter point
    /// (valley of the displacement) of each laser line. Nil without at least two clear valleys.
    static func spineTilt(_ scan: LaserScan) -> Double? {
        var pts: [(x: Double, y: Double)] = []
        for i in scan.lines.indices {
            guard let gx = valley(scan.displacement(i)), !scan.lines[i][gx].isNaN else { continue }
            pts.append((Double(gx), scan.lines[i][gx]))
        }
        guard pts.count >= 2 else { return nil }
        let my = pts.map(\.y).reduce(0, +) / Double(pts.count), mx = pts.map(\.x).reduce(0, +) / Double(pts.count)
        let syy = pts.map { ($0.y - my) * ($0.y - my) }.reduce(0, +)
        guard syy > 100 else { return nil }
        let b = pts.map { ($0.y - my) * ($0.x - mx) }.reduce(0, +) / syy
        return atan(b) * 180 / .pi
    }

    static func flattenUpright(still: Bitmap, laserFrame: Bitmap, cleanFrame: Bitmap?, reference refStill: Bitmap?,
                               geometry g: AuraGeometry, straightenText: Bool, cues: [[SIMD2<Double>]],
                               fold: Fold? = nil, trustFold: Bool = false, accept: (Reading) -> Bool = { _ in true },
                               turned deg: Double = 0, subtract: Bool = false) -> Result? {
        let base = g.baselines(width: laserFrame.width, height: laserFrame.height, rotatedBy: deg)
        let map = FrameMapping(preview: (laserFrame.width, laserFrame.height), still: (still.width, still.height))
        // red printing (seen in the still, which has no laser) is left out of the line search
        let ref = reference(still: refStill ?? still, width: laserFrame.width, height: laserFrame.height, mapping: map)
        let ignore = LaserLines.printMask(reference: ref)
        let plain = LaserLines.detect(laserFrame, calibrated: base)
        var scan = LaserLines.detect(laserFrame, ignore: ignore, calibrated: base)
        if (scan?.lines.count ?? 0) < (plain?.lines.count ?? 0) { scan = plain }
        // Only the red the laser added over the laser-off frame: red and orange print can't pass for the laser.
        if subtract, let only = laserOnly(laserFrame, clean: cleanFrame, reference: refStill ?? still),
           let added = LaserLines.detect(only, calibrated: base),
           added.lines.count >= (scan?.lines.count ?? 0) {
            scan = added
        }
        guard let scan, !scan.lines.isEmpty else { return nil }
        // Hands holding the book are not page: a finger's height counted as the page's (25 mm on a 12 mm booklet,
        // 2026-12-30).
        var paper = cleanFrame ?? ref
        let hands = LaserLines.skinMask(reference: paper, grow: 0)
        for k in hands.indices where hands[k] == 1 { paper.pixels[k * 4] = 0; paper.pixels[k * 4 + 1] = 0; paper.pixels[k * 4 + 2] = 0 }
        let mask = pageMask(paper)
        let gap = gapShare(scan: scan, pageMask: mask)
        guard var r = flatten(still: still, scan: scan, pageMask: mask, mapping: map, geometry: g,
                              straightenText: straightenText, cues: cues, fold: fold, trustFold: trustFold,
                              accept: { accept(Reading(lineHeights: $0, gapShare: gap)) }) else { return nil }
        r.gapShare = gap
        return r
    }

    /// Search the laser in the laser frame minus the laser-off frame when there is one (off for comparisons).
    nonisolated(unsafe) public static var subtractClean = ProcessInfo.processInfo.environment["AURA_NO_SUBTRACT"] == nil

    /// Spine tilts beyond this (degrees) are misreadings, not a turned book (7° the most seen; a two-shot magazine scan
    /// with hands read 59.5°, 2026-12-07).
    static let maxSpineTilt = 20.0

    /// Red-print count along the lines (`LaserLines.redPrintingNearLines`) above which the laser-off frame is subtracted.
    static let redPrintForSubtraction = 2000

    /// The laser frame with only the red the laser added (`LaserLines.laserAdded`), and the hands greyed out: they
    /// move between the laser-off frame and the laser frame, so subtraction keeps them (two shots, 2026-12-07). The
    /// hands are found in the photo taken with the laser frame (`reference`), where they are in the same place.
    static func laserOnly(_ laser: Bitmap, clean: Bitmap?, reference: Bitmap? = nil) -> Bitmap? {
        guard let c = clean, c.width == laser.width, c.height == laser.height else { return nil }
        var out = LaserLines.laserAdded(laser: laser, clean: c)
        if let still = reference {
            let map = FrameMapping(preview: (laser.width, laser.height), still: (still.width, still.height))
            let ref = Self.reference(still: still, width: laser.width, height: laser.height, mapping: map)
            let skin = LaserLines.skinMask(reference: ref)
            out.pixels.withUnsafeMutableBufferPointer { p in
                for k in skin.indices where skin[k] == 1 { p[k * 4] = 128; p[k * 4 + 1] = 128; p[k * 4 + 2] = 128 }
            }
        }
        return out
    }

    /// Highest page lift accepted (mm). Recorded books reach about 50 mm (T2 and magazines, 2026-12-03/05).
    static let maxPlausibleHeightMM = 120.0

    public static func flatten(still: Bitmap, scan: LaserScan, pageMask mask: [UInt8], mapping m: FrameMapping,
                               geometry g: AuraGeometry, straightenText: Bool = false,
                               cues: [[SIMD2<Double>]] = [], fold: Fold? = nil, trustFold: Bool = false,
                               accept: ([Double]) -> Bool = { _ in true }) -> Result? {
        let w = scan.width
        // cues in preview pixels: only the clicked points. The straight segment between two clicks in the photo is
        // not the feature (a rule or edge on a curved page curves away from it); making it straight sheared the
        // text near the cue (T4 header and ruler, 2026-12-03).
        let previewCues: [[SIMD2<Double>]] = cues.map { c in c.map { SIMD2(($0.x - m.dx) / m.scale, ($0.y - m.dy) / m.scale) } }, h = scan.height
        let s0 = g.stillPxPerMM / m.scale              // px per mm in the preview frame
        let cx = (Double(still.width) / 2 - m.dx) / m.scale
        let cy = (Double(still.height) / 2 - m.dy) / m.scale
        // per line: height (mm) along x; zero off the page
        var z: [[Double]] = [], ly: [[Double]] = []
        for i in scan.lines.indices {
            let (d, line) = extendToPageEdges(scan: scan, line: i, mask: mask)
            var zi = [Double](repeating: 0, count: w)
            var onPageCols = [Bool](repeating: false, count: w)
            for x in 0..<w {
                let y = line[x]
                guard !y.isNaN else { continue }
                let yi = min(h - 1, max(0, Int(y.rounded())))
                if mask[yi * w + x] == 1 { zi[x] = d[x] / s0 / g.laserGain; onPageCols[x] = true }
            }
            z.append(smoothOnPage(zi, onPage: onPageCols, radius: 20))
            ly.append(LaserLines.interpolateNaN(line).map { $0.isNaN ? 0 : $0 })
        }
        guard accept(z.map { $0.max() ?? 0 }) else { return nil }
        let maxZ = z.flatMap { $0 }.max() ?? 0
        // A laser line that strayed onto red or orange print (2026-12-07: orange artwork, 334 px "lift") gives
        // heights no open book has; unrolling them asked for hundreds of GB. Give up instead.
        guard maxZ.isFinite, maxZ < maxPlausibleHeightMM, maxZ < g.cameraHeight / 2 else { return nil }
        // height field: linear in y between the lines, constant outside
        var zf = [Float](repeating: 0, count: w * h)
        let order = ly.indices.sorted { (ly[$0].reduce(0, +)) < (ly[$1].reduce(0, +)) }
        for x in 0..<w {
            let ys = order.map { ly[$0][x] }, zs = order.map { z[$0][x] }
            let col = smoothHeights(ys: ys, zs: zs, height: h)
            for y in 0..<h { zf[y * w + x] = Float(col[y]) }
        }
        zf = boxBlur(zf, w, h, radius: 4)
        let H = Float(g.cameraHeight), S0 = Float(s0), fcx = Float(cx), fcy = Float(cy)
        // v: perspective removal along y, the same for both pages
        var V = [Float](repeating: 0, count: w * h)
        var vMin = Float.infinity, vMax = -Float.infinity
        for y in 0..<h { for x in 0..<w {
            let v = fcy + (Float(y) - fcy) * (1 - zf[y * w + x] / H)
            V[y * w + x] = v; vMin = min(vMin, v); vMax = max(vMax, v)
        } }
        let nv = Int(vMax - vMin)
        guard nv > 10, nv < 3 * h else { return nil }
        // Each page is unrolled from its own crest (highest column) and rendered on its own. Unrolling from one
        // column for the whole spread put the arc over the gutter wall into every row of one page; that arc is sharp
        // at the laser lines and blunted between them, which slanted the text like italics around the lines.
        let prof = (0..<w).map { x in z.map { $0[x] }.reduce(0, +) / Double(z.count) }
        let gx = gutter(prof, mask: mask, width: w, height: h, trust: trustFold,
                        fold: fold.map { (($0.top.x + $0.bottom.x) / 2 - m.dx) / m.scale })
        func crest(_ r: Range<Int>) -> Int { r.max { prof[$0] < prof[$1] } ?? r.lowerBound }
        let parts: [(Range<Int>, Int)]
        if let gx, gx > 10, gx < w - 10 {
            parts = [(0..<(gx + 1), crest(0..<gx)), (gx..<w, crest(gx..<w))]
        } else {
            parts = [(0..<w, crest(0..<w))]
        }
        let sc = Float(m.scale)
        var images: [(px: [UInt8], w: Int)] = []
        var textLines = 0, textShift = 0.0, cueCount = 0
        for (cols, anchor) in parts {
            let x0 = cols.lowerBound, cw = cols.count
            // u: arc length of (q_x, z) along each row, from the anchor column
            var U = [Float](repeating: 0, count: h * cw)
            for y in 0..<h {
                var acc: Float = 0, prevQx: Float = 0, prevZ: Float = 0
                var row = [Float](repeating: 0, count: cw)
                for j in 0..<cw {
                    let x = x0 + j, zz = zf[y * w + x]
                    let qx = fcx + (Float(x) - fcx) * (1 - zz / H)
                    if j > 0 { let dq = qx - prevQx, dz = (zz - prevZ) * S0; acc += (dq * dq + dz * dz).squareRoot() }
                    row[j] = acc; prevQx = qx; prevZ = zz
                }
                let shift = row[anchor - x0]
                for j in 0..<cw { U[y * cw + j] = row[j] - shift }
            }
            var uMin = Float.infinity, uMax = -Float.infinity
            for u in U { uMin = min(uMin, u); uMax = max(uMax, u) }
            let nu = Int(uMax - uMin)
            guard nu > 10 else { continue }
            guard nu < 3 * w else { return nil }   // implausible unrolled width: bad heights
            // invert rows: x(u) per source row
            var Xs = [Float](repeating: 0, count: h * nu), Vs = [Float](repeating: 0, count: h * nu)
            for y in 0..<h {
                var j = 0
                for k in 0..<nu {
                    let u = uMin + Float(k)
                    while j < cw - 2 && U[y * cw + j + 1] < u { j += 1 }
                    let u0 = U[y * cw + j], u1 = U[y * cw + j + 1]
                    let t = u1 > u0 ? min(1, max(0, (u - u0) / (u1 - u0))) : 0
                    let xf = Float(x0 + j) + t
                    Xs[y * nu + k] = xf
                    let xi = min(w - 2, Int(xf)), tx = xf - Float(xi)
                    Vs[y * nu + k] = V[y * w + xi] * (1 - tx) + V[y * w + xi + 1] * tx
                }
            }
            // invert columns: y(v) per output column
            var mapX = [Float](repeating: -1, count: nv * nu), mapY = [Float](repeating: -1, count: nv * nu)
            for k in 0..<nu {
                var y = 0
                for i in 0..<nv {
                    let v = vMin + Float(i)
                    while y < h - 2 && Vs[(y + 1) * nu + k] < v { y += 1 }
                    let v0 = Vs[y * nu + k], v1 = Vs[(y + 1) * nu + k]
                    if v < v0 - 0.5 || v > v1 + 0.5 && y >= h - 2 { continue }
                    let t = v1 > v0 ? min(1, max(0, (v - v0) / (v1 - v0))) : 0
                    mapY[i * nu + k] = Float(y) + t
                    mapX[i * nu + k] = Xs[y * nu + k] * (1 - t) + Xs[(y + 1) * nu + k] * t
                }
            }
            // render at still resolution; `corr` maps each output pixel to where the plain unrolling has it
            let ow = Int(Float(nu) * sc), oh = Int(Float(nv) * sc)
            func render(_ corr: TextLines.Correction?) -> [UInt8] {
                var out = [UInt8](repeating: 0, count: ow * oh * 4)
                still.pixels.withUnsafeBufferPointer { src in
                    out.withUnsafeMutableBufferPointer { dst in
                        for oy in 0..<oh {
                            for ox in 0..<ow {
                                var (cx, cy) = (Float(ox), Float(oy))
                                if let corr { (cx, cy) = corr.apply(cx, cy) }
                                let fu = cx / sc, fv = cy / sc
                                guard fu >= 0, fv >= 0 else { continue }
                                let i0 = Int(fv), j0 = Int(fu)
                                guard i0 <= nv - 2, j0 <= nu - 2 else { continue }
                                let tv = fv - Float(i0), tu = fu - Float(j0)
                                let a = i0 * nu + j0
                                if mapX[a] < 0 || mapX[a + 1] < 0 || mapX[a + nu] < 0 || mapX[a + nu + 1] < 0 { continue }
                                let px = bilerp(mapX, a, nu, tu, tv), py = bilerp(mapY, a, nu, tu, tv)
                                let sx = Double(px) * m.scale + m.dx, sy = Double(py) * m.scale + m.dy
                                sample(src, still.width, still.height, sx, sy, dst, (oy * ow + ox) * 4)
                            }
                        }
                    }
                }
                return out
            }
            // where a preview point lands on this page (output pixels): nearest map node, then one Newton step
            func locate(_ p: SIMD2<Double>) -> SIMD2<Double>? {
                let px = Float(p.x), py = Float(p.y)
                func d2(_ i: Int, _ j: Int) -> Float {
                    let a = i * nu + j
                    guard mapX[a] >= 0 else { return .infinity }
                    let dx = mapX[a] - px, dy = mapY[a] - py
                    return dx * dx + dy * dy
                }
                var best: (d: Float, i: Int, j: Int) = (.infinity, 0, 0)
                for i in stride(from: 0, to: nv, by: 4) { for j in stride(from: 0, to: nu, by: 4) {
                    let d = d2(i, j); if d < best.d { best = (d, i, j) }
                } }
                let (ci, cj) = (best.i, best.j)
                for i in max(0, ci - 6)...min(nv - 1, ci + 6) { for j in max(0, cj - 6)...min(nu - 1, cj + 6) {
                    let d = d2(i, j); if d < best.d { best = (d, i, j) }
                } }
                guard best.d < 4 else { return nil }
                let i = min(nv - 2, best.i), j = min(nu - 2, best.j), a = i * nu + j
                var u = Float(best.j), v = Float(best.i)
                if mapX[a] >= 0, mapX[a + 1] >= 0, mapX[a + nu] >= 0 {
                    let xu = mapX[a + 1] - mapX[a], yu = mapY[a + 1] - mapY[a]
                    let xv = mapX[a + nu] - mapX[a], yv = mapY[a + nu] - mapY[a]
                    let det = xu * yv - xv * yu
                    if abs(det) > 1e-6 {
                        let ex = px - mapX[a], ey = py - mapY[a]
                        u = Float(j) + (ex * yv - xv * ey) / det; v = Float(i) + (xu * ey - ex * yu) / det
                    }
                }
                return SIMD2(Double(u * sc), Double(v * sc))
            }
            let pageCues = previewCues.map { $0.compactMap(locate) }.filter { $0.count >= 2 }
            var out = render(nil)
            if straightenText || !pageCues.isEmpty {
                let found = straightenText ? TextLines.detect(Bitmap(width: ow, height: oh, pixels: out)) : []
                if let corr = TextLines.fit(found, cues: pageCues, width: ow, height: oh) {
                    out = render(corr)
                    textLines += corr.lineCount; textShift = max(textShift, corr.maxShift); cueCount += corr.cueCount
                }
            }
            images.append((out, ow))
        }
        guard !images.isEmpty else { return nil }
        // the spread: the pages side by side, the gutter between them
        let oh = Int(Float(nv) * sc), total = images.reduce(0) { $0 + $1.w }
        var spread = [UInt8](repeating: 0, count: total * oh * 4)
        var xo = 0
        for im in images {
            for y in 0..<oh {
                let d = (y * total + xo) * 4, sidx = y * im.w * 4
                spread.replaceSubrange(d..<(d + im.w * 4), with: im.px[sidx..<(sidx + im.w * 4)])
            }
            xo += im.w
        }
        let gutter: Int? = images.count == 2 ? images[0].w : nil
        var r = Result(image: Bitmap(width: total, height: oh, pixels: spread), gutterX: gutter, maxHeightMM: maxZ, scan: scan,
                       textLines: textLines, textShift: textShift, cues: cueCount)
        if gutter != nil, let gx, let y0 = (0..<h).first(where: { mask[$0 * w + gx] == 1 }), let y1 = (0..<h).last(where: { mask[$0 * w + gx] == 1 }) {
            let x = Double(gx) * m.scale + m.dx
            r.fold = Fold(top: SIMD2(x, Double(y0) * m.scale + m.dy), bottom: SIMD2(x, Double(y1) * m.scale + m.dy))
        }
        return r
    }

    /// Displacement and line position of laser line `i`, with the stretches between the outermost measured point on
    /// the page and the page edge continued from the trend of the last 40 measured columns (never rising, never below
    /// the mat). Where the laser is not seen near a page edge, the line was bridged straight to the mat beyond the
    /// edge, so the height fell to zero on the page; that steep slope stretched the text by up to 4x near T4's outer
    /// edge (2026-12-03). Gaps between measured stretches stay interpolated.
    static func extendToPageEdges(scan: LaserScan, line i: Int, mask: [UInt8]) -> (d: [Double], line: [Double]) {
        let w = scan.width, h = scan.height
        var d = scan.displacement(i), line = scan.lines[i]
        guard i < scan.measured.count else { return (d, line) }
        let meas = scan.measured[i]
        func onPage(_ x: Int, _ y: Double) -> Bool {
            guard !y.isNaN else { return false }
            return mask[min(h - 1, max(0, Int(y.rounded()))) * w + x] == 1
        }
        let good = (0..<w).filter { meas[$0] && onPage($0, line[$0]) }
        guard let first = good.first, let last = good.last, last - first > 20 else { return (d, line) }
        for (start, dir) in [(last, 1), (first, -1)] {
            let near = (dir == 1 ? good.reversed() : good).prefix(40)
            let xs = near.map(Double.init), ds = near.map { d[$0] }
            let f = TextLines.polyfit(xs, ds, degree: 1)
            let d0 = f(Double(start)), slope = f(Double(start) + 1) - d0
            var x = start + dir
            while x >= 0 && x < w && !(meas[x] && onPage(x, line[x])) {
                let dp = min(max(0, d0 + slope * Double(x - start)), max(0, d0))
                let yp = scan.baseline(i, Double(x)) - dp
                guard onPage(x, yp) else { break }
                d[x] = dp; line[x] = yp
                x += dir
            }
        }
        return (d, line)
    }

    /// Height along one column from the heights at the laser lines (`ys` ascending). Cubic Hermite between the lines
    /// (Catmull-Rom slopes), so the height has no corner at a line: a corner there changes the unrolling abruptly and
    /// shears the text into italics around the laser lines (T3/T4 2026-12-03). Beyond the outer lines the slope
    /// fades out over half a line spacing. `linear`: the earlier piecewise-linear fill, constant outside.
    static func smoothHeights(ys: [Double], zs: [Double], height h: Int, linear: Bool = false) -> [Double] {
        let n = ys.count
        var out = [Double](repeating: zs.first ?? 0, count: h)
        guard n >= 2 else { return out }
        // slopes at the lines
        var d = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let a = max(0, i - 1), b = min(n - 1, i + 1)
            d[i] = (zs[b] - zs[a]) / max(ys[b] - ys[a], 1e-6)
        }
        d[0] *= 0.5; d[n - 1] *= 0.5   // damped at the outer lines (continuing the trend fully made T3/T4 worse)
        var k = 0
        for y in 0..<h {
            let yy = Double(y)
            if yy <= ys[0] || yy >= ys[n - 1] {
                let e = yy <= ys[0] ? 0 : n - 1
                if linear { out[y] = zs[e]; continue }
                let L = max(1, (ys[n - 1] - ys[0]) / Double(n - 1) / 2)
                let dist = yy - ys[e]
                out[y] = max(0, zs[e] + d[e] * L * (dist >= 0 ? 1 - exp(-dist / L) : -(1 - exp(dist / L))))
                continue
            }
            while k < n - 2 && yy > ys[k + 1] { k += 1 }
            let hk = max(ys[k + 1] - ys[k], 1e-6), t = (yy - ys[k]) / hk
            if linear { out[y] = zs[k] + (zs[k + 1] - zs[k]) * t; continue }
            let t2 = t * t, t3 = t2 * t
            out[y] = max(0, (2 * t3 - 3 * t2 + 1) * zs[k] + (t3 - 2 * t2 + t) * hk * d[k]
                         + (-2 * t3 + 3 * t2) * zs[k + 1] + (t3 - t2) * hk * d[k + 1])
        }
        return out
    }

    /// Longest stretch of a line's on-page columns where the laser was not seen (left out as red printing, hidden by
    /// pictures or hands) and the line was interpolated, as a share of the line's on-page length. Text only causes
    /// short gaps; a picture or a hand causes a long one.
    static func gapShare(scan: LaserScan, pageMask: [UInt8]) -> Double {
        let w = scan.width, h = scan.height
        var worst = 0.0
        for i in scan.lines.indices where i < scan.measured.count {
            var on = 0, run = 0, longest = 0
            for x in 0..<w {
                let y = scan.lines[i][x]
                guard !y.isNaN else { continue }
                let yc = min(h - 1, max(0, Int(y.rounded())))
                guard pageMask[yc * w + x] == 1 else { continue }
                on += 1
                if !scan.measured[i][x] { run += 1; longest = max(longest, run) } else { run = 0 }
            }
            if on > 0 { worst = max(worst, Double(longest) / Double(on)) }
        }
        return worst
    }

    /// The gutter column: the valley of the height profile. The fold seen in the photo (`fold`, preview column) is used
    /// instead when there is no valley (booklet page lying as a ramp up to the fold, 2026-12-30), when the valley is
    /// far from the middle of the paper (between a finger and the page), or when the user placed it (`trust`).
    static func gutter(_ prof: [Double], mask: [UInt8], width w: Int, height h: Int, trust: Bool, fold: Double?) -> Int? {
        let v = valley(prof)
        guard let fold, fold > 10, fold < Double(w - 10) else { return v }
        if trust { return Int(fold) }
        guard let v else { return Int(fold) }
        let cols = (0..<w).filter { x in stride(from: 0, to: h, by: 4).contains { mask[$0 * w + x] == 1 } }
        guard let a = cols.first, let b = cols.last else { return v }
        return abs(Double(v) - fold) > Double(b - a) * 0.1 ? Int(fold) : v
    }

    /// Lowest point between the two highest humps of a height profile (the gutter of an open book).
    static func valley(_ p: [Double]) -> Int? {
        let n = p.count
        let sm = smooth(p, radius: 8)
        guard let peak = sm.max(), peak > 2 else { return nil }
        let lo = n / 5, hi = n - n / 5
        var best: Int?, bestScore = 0.0
        for x in lo..<hi {
            let leftMax = sm[max(0, x - n / 3)..<x].max() ?? 0
            let rightMax = sm[(x + 1)..<min(n, x + n / 3)].max() ?? 0
            let score = min(leftMax, rightMax) - sm[x]
            if score > bestScore { bestScore = score; best = x }
        }
        return bestScore > 1 ? best : nil
    }

    @inline(__always)
    static func bilerp(_ a: [Float], _ i: Int, _ stride: Int, _ tu: Float, _ tv: Float) -> Float {
        let top = a[i] * (1 - tu) + a[i + 1] * tu
        let bot = a[i + stride] * (1 - tu) + a[i + stride + 1] * tu
        return top * (1 - tv) + bot * tv
    }

    @inline(__always)
    static func sample(_ src: UnsafeBufferPointer<UInt8>, _ w: Int, _ h: Int, _ x: Double, _ y: Double,
                       _ dst: UnsafeMutableBufferPointer<UInt8>, _ o: Int) {
        guard x >= 0, y >= 0, x < Double(w - 1), y < Double(h - 1) else { return }
        let x0 = Int(x), y0 = Int(y)
        let tx = x - Double(x0), ty = y - Double(y0)
        let i = (y0 * w + x0) * 4
        for c in 0..<3 {
            let a = Double(src[i + c]) * (1 - tx) + Double(src[i + 4 + c]) * tx
            let b = Double(src[i + w * 4 + c]) * (1 - tx) + Double(src[i + w * 4 + 4 + c]) * tx
            dst[o + c] = UInt8(max(0, min(255, (a * (1 - ty) + b * ty).rounded())))
        }
        dst[o + 3] = 255
    }

    /// Height along a laser line smoothed over ±`radius` columns of the page only, each side of the gutter (the
    /// deepest valley) on its own, so neither the gutter nor the page edges are blunted. ±4 columns left the laser's
    /// pixel noise in the height; beyond the outer lines the perspective magnified it into word-sized jumps of the
    /// text lines (T4 bottom lines, 2026-12-03). ±20 preview columns is about 6 mm on the page.
    static func smoothOnPage(_ z: [Double], onPage: [Bool], radius r: Int) -> [Double] {
        let n = z.count
        var cut = n
        if let g = valley(z), g > r, g < n - r { cut = g }
        var out = [Double](repeating: 0, count: n)
        for (lo, hi) in [(0, cut), (cut, n)] where hi > lo {
            var pz = [Double](repeating: 0, count: hi - lo + 1), pc = [Double](repeating: 0, count: hi - lo + 1)
            for x in lo..<hi {
                pz[x - lo + 1] = pz[x - lo] + (onPage[x] ? z[x] : 0)
                pc[x - lo + 1] = pc[x - lo] + (onPage[x] ? 1 : 0)
            }
            for x in lo..<hi where onPage[x] {
                let a = max(lo, x - r) - lo, b = min(hi - 1, x + r) - lo + 1
                out[x] = (pz[b] - pz[a]) / max(1, pc[b] - pc[a])
            }
        }
        return out
    }

    static func smooth(_ v: [Double], radius r: Int) -> [Double] {
        guard r > 0, v.count > 1 else { return v }
        var pre = [Double](repeating: 0, count: v.count + 1)
        for i in v.indices { pre[i + 1] = pre[i] + v[i] }
        return v.indices.map { i in
            let a = max(0, i - r), b = min(v.count - 1, i + r)
            return (pre[b + 1] - pre[a]) / Double(b - a + 1)
        }
    }

    static func boxBlur(_ a: [Float], _ w: Int, _ h: Int, radius r: Int) -> [Float] {
        var tmp = a, out = a
        for y in 0..<h {
            var acc: Float = 0
            for x in -r...r { acc += a[y * w + min(w - 1, max(0, x))] }
            for x in 0..<w {
                tmp[y * w + x] = acc / Float(2 * r + 1)
                acc += a[y * w + min(w - 1, x + r + 1)] - a[y * w + max(0, x - r)]
            }
        }
        for x in 0..<w {
            var acc: Float = 0
            for y in -r...r { acc += tmp[min(h - 1, max(0, y)) * w + x] }
            for y in 0..<h {
                out[y * w + x] = acc / Float(2 * r + 1)
                acc += tmp[min(h - 1, y + r + 1) * w + x] - tmp[max(0, y - r) * w + x]
            }
        }
        return out
    }
}
