import Foundation

/// The Aura projects three horizontal red laser lines while the pedal is down (verified 2026-12-03). On the flat mat
/// the lines are straight; where a page is raised they move up in the picture, by an amount proportional to the height.
/// This finds the lines in a preview frame.
public struct LaserScan: Sendable {
    /// Frame size the lines were found in.
    public let width: Int
    public let height: Int
    /// One entry per line, top to bottom: the line's y in every column (NaN where no laser was seen).
    public var lines: [[Double]]
    /// Straight line where each laser meets the flat mat: y = slope * x + intercept.
    public var baselines: [(slope: Double, intercept: Double)]
    /// Per line and column: true where the laser was seen (false: interpolated).
    public var measured: [[Bool]] = []

    public func baseline(_ i: Int, _ x: Double) -> Double { baselines[i].slope * x + baselines[i].intercept }

    /// Displacement above the mat in pixels (0 where the line is on the mat or unseen).
    public func displacement(_ i: Int) -> [Double] {
        (0..<width).map { x in
            let y = lines[i][x]
            return y.isNaN ? 0 : max(0, baseline(i, Double(x)) - y)
        }
    }
}

public enum LaserLines {
    /// Relative redness 0-255: works on white paper and on the black mat alike.
    @inline(__always)
    static func redness(_ r: Int, _ g: Int, _ b: Int) -> Float {
        let rf = Float(r), m = Float(max(g, b))
        let rel = (rf - m) / (rf + 8)
        return max(0, min(255, rel * 255 * min(1, rf / 60)))
    }

    /// Number of clearly red pixels: picks the frame of a burst that shows the laser.
    public static func redPixelCount(_ bmp: Bitmap, step: Int = 2) -> Int {
        var n = 0
        bmp.pixels.withUnsafeBufferPointer { p in
            for y in stride(from: 0, to: bmp.height, by: step) {
                for x in stride(from: 0, to: bmp.width, by: step) {
                    let i = (y * bmp.width + x) * 4
                    if redness(Int(p[i]), Int(p[i + 1]), Int(p[i + 2])) > 90 { n += 1 }
                }
            }
        }
        return n
    }

    /// The laser frame with only the red the laser added: pixels whose redness is not clearly above what the
    /// laser-off frame (`clean`, same scene, taken just before) predicts become neutral grey. Red and orange print
    /// then no longer looks like the laser (magazine artwork, 2026-12-07), and the laser stays visible where it
    /// crosses that print. The two frames are shot with different camera settings (the laser frame is darker and
    /// more saturated: orange 166,76,26 -> 166,36,2), so the expected redness is learnt per colour: the median
    /// redness in the laser frame of all pixels with the same clean colour (16 levels per channel; the laser covers
    /// too few pixels to move a median). The highest expectation within `slack` pixels allows for small movement.
    public static func laserAdded(laser: Bitmap, clean: Bitmap, minGain: Float = 40, slack: Int = 2) -> Bitmap {
        precondition(laser.width == clean.width && laser.height == clean.height)
        let w = laser.width, h = laser.height, n = w * h
        var bin = [Int32](repeating: 0, count: n)
        var lr = [UInt8](repeating: 0, count: n)
        var hist = [Int32](repeating: 0, count: 4096 * 64)   // per clean colour: redness of the laser frame / 4
        clean.pixels.withUnsafeBufferPointer { c in
            laser.pixels.withUnsafeBufferPointer { l in
                for k in 0..<n {
                    let b = Int32(((Int(c[k * 4]) >> 4) << 8) | ((Int(c[k * 4 + 1]) >> 4) << 4) | (Int(c[k * 4 + 2]) >> 4))
                    let r = UInt8(redness(Int(l[k * 4]), Int(l[k * 4 + 1]), Int(l[k * 4 + 2])))
                    bin[k] = b; lr[k] = r
                    hist[Int(b) * 64 + (Int(r) >> 2)] += 1
                }
            }
        }
        var median = [Float](repeating: 255, count: 4096)    // unseen colours: expect anything (left out)
        for b in 0..<4096 {
            var total: Int32 = 0
            for v in 0..<64 { total += hist[b * 64 + v] }
            guard total > 0 else { continue }
            var acc: Int32 = 0
            for v in 0..<64 { acc += hist[b * 64 + v]; if acc * 2 >= total { median[b] = Float(v * 4 + 2); break } }
        }
        var exp = [Float](repeating: 0, count: n)
        for k in 0..<n { exp[k] = median[Int(bin[k])] }
        // max filter, separable
        var tmp = exp
        for y in 0..<h { for x in 0..<w {
            var m: Float = 0
            for xx in max(0, x - slack)...min(w - 1, x + slack) { m = max(m, exp[y * w + xx]) }
            tmp[y * w + x] = m
        } }
        for y in 0..<h { for x in 0..<w {
            var m: Float = 0
            for yy in max(0, y - slack)...min(h - 1, y + slack) { m = max(m, tmp[yy * w + x]) }
            exp[y * w + x] = m
        } }
        var out = laser
        out.pixels.withUnsafeMutableBufferPointer { p in
            for k in 0..<n where Float(lr[k]) - exp[k] < minGain { p[k * 4] = 128; p[k * 4 + 1] = 128; p[k * 4 + 2] = 128 }
        }
        return out
    }

    /// Skin in a frame of the scene (hands holding the pages), not warm print: skin colours below `maxSaturation`
    /// (hands about 0.4, orange print 0.6-0.8, magazine 2026-12-07), grown by `grow` pixels.
    public static func skinMask(reference ref: Bitmap, maxSaturation: Double = 0.6, grow: Int = 4) -> [UInt8] {
        let w = ref.width, h = ref.height
        var m = [UInt8](repeating: 0, count: w * h)
        ref.pixels.withUnsafeBufferPointer { p in
            for k in 0..<(w * h) {
                let r = Int(p[k * 4]), g = Int(p[k * 4 + 1]), b = Int(p[k * 4 + 2])
                guard PageProcessing.isSkin(r, g, b) else { continue }
                let mx = max(r, g, b)
                if Double(mx - min(r, g, b)) / Double(mx) < maxSaturation { m[k] = 1 }
            }
        }
        return Morphology.dilate(Morphology.close(m, w, h, radius: 2), w, h, radius: grow)
    }

    /// Red printing (and skin) in a frame of the scene without the laser: everything the line detector could take for
    /// the laser. Lower threshold than the detector (antialiased print edges), grown by `grow` pixels.
    public static func printMask(reference ref: Bitmap, threshold: Float = 45, grow: Int = 2) -> [UInt8] {
        var m = [UInt8](repeating: 0, count: ref.width * ref.height)
        ref.pixels.withUnsafeBufferPointer { p in
            for k in 0..<(ref.width * ref.height) where redness(Int(p[k * 4]), Int(p[k * 4 + 1]), Int(p[k * 4 + 2])) > threshold { m[k] = 1 }
        }
        return Morphology.dilate(m, ref.width, ref.height, radius: grow)
    }

    /// Laser-like red that is not part of a hand: 1 where red printing is. Red and skin-coloured pixels are grouped
    /// into blobs; a blob over 1 % of the frame with less than 20 % deep red is a hand (measured: hands 13 % of the
    /// frame, red-print blobs under 0.3 %). Laser-like red: green/red below 0.55 (skin is about 0.6-0.75).
    public static func redPrint(reference clean: Bitmap, threshold: Float = 70) -> [UInt8] {
        let w = clean.width, h = clean.height
        // 2 = laser-like red, 1 = skin or other warm colour
        var cls = [UInt8](repeating: 0, count: w * h)
        clean.pixels.withUnsafeBufferPointer { p in
            for k in 0..<(w * h) {
                let r = Int(p[k * 4]), g = Int(p[k * 4 + 1]), b = Int(p[k * 4 + 2])
                if g * 100 < r * 55 && redness(r, g, b) > threshold { cls[k] = 2 }
                else if PageProcessing.isFinger(r, g, b) { cls[k] = 1 }
            }
        }
        var mask = cls.map { $0 > 0 ? UInt8(1) : 0 }
        mask = Morphology.close(mask, w, h, radius: 2)
        var isPrint = [UInt8](repeating: 0, count: w * h)
        var seen = [UInt8](repeating: 0, count: w * h)
        var stack: [Int] = []
        for s in 0..<(w * h) where mask[s] == 1 && seen[s] == 0 {
            var pts: [Int] = [], red = 0
            seen[s] = 1; stack.append(s)
            while let p = stack.popLast() {
                pts.append(p)
                if cls[p] == 2 { red += 1 }
                let x = p % w
                for q in [x > 0 ? p - 1 : -1, x < w - 1 ? p + 1 : -1, p - w, p + w] where q >= 0 && q < w * h {
                    if mask[q] == 1 && seen[q] == 0 { seen[q] = 1; stack.append(q) }
                }
            }
            let hand = pts.count > (w * h) / 100 && red * 5 < pts.count
            if !hand { for p in pts where cls[p] == 2 { isPrint[p] = 1 } }
        }
        return isPrint
    }

    /// Red printing on the page where the laser lines run, seen in a frame without the laser (`clean`, same scene).
    /// Returns the number of red-print pixels (`redPrint`) within `band` (fraction of the frame height) of each line,
    /// scaled to a 1920x1080 frame.
    public static func redPrintingNearLines(clean: Bitmap, scan: LaserScan, band: Double = 0.04) -> Int {
        let w = clean.width, h = clean.height
        var isPrint = redPrint(reference: clean)
        let sx = Double(w) / Double(scan.width), sy = Double(h) / Double(scan.height)
        let b = max(2, Int(band * Double(h)))
        var n = 0
        for x in 0..<w {
            let xs = min(scan.width - 1, Int(Double(x) / sx))
            for i in scan.lines.indices {
                let yl = scan.lines[i][xs]
                let yc = Int(((yl.isNaN ? scan.baseline(i, Double(xs)) : yl) * sy).rounded())
                for yy in max(0, yc - b)...min(h - 1, max(0, yc + b)) where isPrint[yy * w + x] == 1 {
                    isPrint[yy * w + x] = 0; n += 1
                }
            }
        }
        return Int((Double(n) * 1920 * 1080 / Double(w * h)).rounded())
    }

    public struct Segment: Sendable { public var xs: [Int]; public var ys: [Double] }

    /// Connected red segments with one sub-pixel y per column.
    /// `ignore`: pixels to leave out (1), e.g. red printing on the page (`printMask`).
    /// `threshold` 45 (was 70): the laser is faint on the outer part of a page far from the centre (redness 45-70
    /// between letters); at 70 a quarter of the line went unseen there and the outer strip was guessed (2026-12-03).
    public static func segments(_ bmp: Bitmap, threshold: Float = 45, minWidth: Int = 25, ignore: [UInt8]? = nil) -> [Segment] {
        let w = bmp.width, h = bmp.height
        var red = [Float](repeating: 0, count: w * h)
        bmp.pixels.withUnsafeBufferPointer { p in
            for i in 0..<(w * h) { red[i] = redness(Int(p[i * 4]), Int(p[i * 4 + 1]), Int(p[i * 4 + 2])) }
        }
        if let ig = ignore, ig.count == w * h { for i in 0..<(w * h) where ig[i] == 1 { red[i] = 0 } }
        // mask, closed with a 5x5 square (dilate then erode)
        var mask = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) where red[i] > threshold { mask[i] = 1 }
        mask = Morphology.close(mask, w, h, radius: 2)
        // label by flood fill
        var label = [Int32](repeating: 0, count: w * h)
        var segs: [Segment] = []
        var stack: [Int] = []
        var next: Int32 = 0
        for start in 0..<(w * h) where mask[start] == 1 && label[start] == 0 {
            next += 1
            label[start] = next
            stack.append(start)
            var minX = w, maxX = 0
            var pts: [Int] = []
            while let p = stack.popLast() {
                pts.append(p)
                let x = p % w, y = p / w
                minX = min(minX, x); maxX = max(maxX, x)
                for dy in -1...1 {
                    let yy = y + dy
                    if yy < 0 || yy >= h { continue }
                    for dx in -1...1 {
                        let xx = x + dx
                        if xx < 0 || xx >= w { continue }
                        let q = yy * w + xx
                        if mask[q] == 1 && label[q] == 0 { label[q] = next; stack.append(q) }
                    }
                }
            }
            if maxX - minX + 1 < minWidth { continue }
            var sw = [Double](repeating: 0, count: maxX - minX + 1), sy = sw
            for p in pts {
                let x = p % w - minX, y = p / w
                let v = Double(red[p])
                sw[x] += v; sy[x] += v * Double(y)
            }
            var seg = Segment(xs: [], ys: [])
            for i in 0..<sw.count where sw[i] > 0 { seg.xs.append(i + minX); seg.ys.append(sy[i] / sw[i]) }
            segs.append(seg)
        }
        return segs
    }

    /// Finds the laser lines. Baselines come from the flat mat at both image edges; every other segment belongs to
    /// the line whose baseline is the nearest one at or below it (a raised page only moves a line up).
    /// `calibrated`: the known mat lines (`AuraGeometry.baselines`) instead of the ones found at the image edges.
    public static func detect(_ bmp: Bitmap, edgeFraction: Double = 0.06, ignore: [UInt8]? = nil,
                              calibrated: [(slope: Double, intercept: Double)]? = nil) -> LaserScan? {
        let w = bmp.width
        let segs = segments(bmp, ignore: ignore)
        let edgeL = Int(edgeFraction * Double(w)), edgeR = w - edgeL
        func edgeY(_ s: Segment, left: Bool) -> (y: Double, x: Double)? {
            var ys: [Double] = [], xs: [Double] = []
            for (x, y) in zip(s.xs, s.ys) where left ? x < edgeL : x > edgeR { ys.append(y); xs.append(Double(x)) }
            guard !ys.isEmpty else { return nil }
            return (median(ys), median(xs))
        }
        let L = segs.compactMap { edgeY($0, left: true) }.sorted { $0.y < $1.y }
        let R = segs.compactMap { edgeY($0, left: false) }.sorted { $0.y < $1.y }
        // pair left and right mat ends by nearest y (a line may be missing on one side)
        let tol = Double(bmp.height) * 0.05
        var pairs: [(l: (y: Double, x: Double)?, r: (y: Double, x: Double)?)] = []
        var usedR = Set<Int>()
        for l in L {
            let j = R.indices.filter { !usedR.contains($0) }.min { abs(R[$0].y - l.y) < abs(R[$1].y - l.y) }
            if let j, abs(R[j].y - l.y) < tol { usedR.insert(j); pairs.append((l, R[j])) } else { pairs.append((l, nil)) }
        }
        for j in R.indices where !usedR.contains(j) { pairs.append((nil, R[j])) }
        let slopes = pairs.compactMap { p -> Double? in
            guard let l = p.l, let r = p.r else { return nil }
            return (r.y - l.y) / (r.x - l.x)
        }
        let typical = slopes.isEmpty ? 0 : median(slopes)
        var bases: [(slope: Double, intercept: Double)] = pairs.map { p in
            if let l = p.l, let r = p.r { let s = (r.y - l.y) / (r.x - l.x); return (s, l.y - s * l.x) }
            let e = (p.l ?? p.r)!
            return (typical, e.y - typical * e.x)
        }
        bases.sort { $0.intercept < $1.intercept }
        // drop baselines closer than tol to another (duplicates from broken segments)
        bases = bases.enumerated().filter { i, b in i == 0 || b.intercept - bases[i - 1].intercept > tol }.map { $0.1 }
        if let cal = calibrated, !cal.isEmpty { bases = cal.sorted { $0.intercept < $1.intercept } }
        let n = bases.count
        guard n >= 1 else { return nil }
        var assigned = [[Segment]](repeating: [], count: n)
        for s in segs {
            let probe = [s.xs.first!, s.xs[s.xs.count / 2], s.xs.last!].map(Double.init)
            let ym = s.ys.reduce(0, +) / Double(s.ys.count)
            var best = -1, bestD = Double.infinity
            for k in 0..<n {
                let b = probe.map { bases[k].slope * $0 + bases[k].intercept }.reduce(0, +) / 3
                let d = b - ym
                if d >= -8 && d < bestD { best = k; bestD = d }
            }
            guard best >= 0 else { continue }
            assigned[best].append(s)
        }
        var lines: [[Double]] = [], measured: [[Bool]] = []
        for k in 0..<n {
            let chain = bestChain(assigned[k])
            let (line, seen) = cleanLineMeasured(chain.flatMap { $0.xs }, chain.flatMap { $0.ys }, width: w)
            lines.append(line); measured.append(seen)
        }
        var scan = LaserScan(width: w, height: bmp.height, lines: lines, baselines: bases)
        scan.measured = measured
        return scan
    }

    /// One laser line is a left-to-right chain of segments. Choose the chain that covers the most columns, where
    /// every vertical jump between consecutive segments costs `jumpCost` columns per pixel: a real step (the book's
    /// edge, the gutter) is paid back by the long page behind it, a detour onto a red outline in an illustration
    /// (two jumps for a short piece) is not.
    /// `overlap`: columns two consecutive segments may share. At the bottom of the gutter the dive and the other page's
    /// rise meet in a V and overlap by a few columns once the frame is turned upright; with 5 the dive was dropped and
    /// bridged straight, which made the page's dive into the gutter too shallow (T2 on a book, 2026-12-04). Shared
    /// columns count once.
    static func bestChain(_ segs: [Segment], jumpCost: Double = 1, overlap: Int = 20) -> [Segment] {
        guard segs.count > 1 else { return segs }
        let s = segs.sorted { $0.xs.first! < $1.xs.first! }
        var score = [Double](repeating: 0, count: s.count), prev = [Int](repeating: -1, count: s.count)
        for i in s.indices {
            let width = Double(s[i].xs.count)
            score[i] = width
            for j in 0..<i where s[i].xs.first! > s[j].xs.last! - overlap {
                // y at the facing ends (median of a few columns: segment ends are noisy)
                let a = median(Array(s[j].ys.suffix(5))), b = median(Array(s[i].ys.prefix(5)))
                let gap = Double(max(0, s[i].xs.first! - s[j].xs.last!))
                // a gap may hide a slope: only the part of the jump steeper than 1:2 over the gap counts
                let jump = max(0, abs(b - a) - gap * 0.5)
                let shared = Double(max(0, s[j].xs.last! - s[i].xs.first! + 1))
                let v = score[j] + width - shared - jumpCost * jump
                if v > score[i] { score[i] = v; prev[i] = j }
            }
        }
        var i = score.indices.max { score[$0] < score[$1] }!
        var out: [Segment] = []
        while i >= 0 { out.append(s[i]); i = prev[i] }
        return out.reversed()
    }

    /// Median-filters the samples, drops points far from it, interpolates the rest over all columns
    /// (NaN outside the first/last sample).
    static func cleanLine(_ xs: [Int], _ ys: [Double], width w: Int, window: Int = 61, tolerance: Double = 6) -> [Double] {
        cleanLineMeasured(xs, ys, width: w, window: window, tolerance: tolerance).0
    }

    /// `cleanLine` plus, per column, whether a sample survived (false: interpolated).
    static func cleanLineMeasured(_ xs: [Int], _ ys: [Double], width w: Int, window: Int = 61,
                                  tolerance: Double = 6) -> ([Double], [Bool]) {
        var grid = [Double](repeating: .nan, count: w)
        var buckets = [[Double]](repeating: [], count: w)
        for (x, y) in zip(xs, ys) where x >= 0 && x < w { buckets[x].append(y) }
        for x in 0..<w where !buckets[x].isEmpty { grid[x] = median(buckets[x]) }
        let filled = interpolateNaN(grid)
        let med = medianFilter(filled, window: window)
        for x in 0..<w where !grid[x].isNaN && abs(grid[x] - med[x]) >= tolerance { grid[x] = .nan }
        return (interpolateNaN(grid, extend: false), grid.map { !$0.isNaN })
    }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        return s.isEmpty ? .nan : s[s.count / 2]
    }

    static func medianFilter(_ v: [Double], window: Int) -> [Double] {
        let r = window / 2
        return (0..<v.count).map { i in
            median(Array(v[max(0, i - r)...min(v.count - 1, i + r)]).filter { !$0.isNaN })
        }
    }

    /// Linear interpolation over NaN gaps; ends are held constant (extend) or left NaN.
    static func interpolateNaN(_ v: [Double], extend: Bool = true) -> [Double] {
        var out = v
        let known = v.indices.filter { !v[$0].isNaN }
        guard let first = known.first, let last = known.last else { return v }
        if extend {
            for i in 0..<first { out[i] = v[first] }
            for i in (last + 1)..<v.count { out[i] = v[last] }
        }
        for (a, b) in zip(known, known.dropFirst()) where b > a + 1 {
            for i in (a + 1)..<b { out[i] = v[a] + (v[b] - v[a]) * Double(i - a) / Double(b - a) }
        }
        return out
    }
}

/// Small binary morphology on 0/1 masks (square structuring element).
enum Morphology {
    static func dilate(_ m: [UInt8], _ w: Int, _ h: Int, radius r: Int) -> [UInt8] {
        // separable max: rows then columns
        var tmp = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            var last = -r - 1
            for x in 0..<(w + r) {
                if x < w && m[y * w + x] == 1 { last = x }
                let ox = x - r
                if ox >= 0 && ox < w && x - last <= 2 * r && last >= 0 { tmp[y * w + ox] = 1 }
            }
        }
        var out = [UInt8](repeating: 0, count: w * h)
        for x in 0..<w {
            var last = -r - 1
            for y in 0..<(h + r) {
                if y < h && tmp[y * w + x] == 1 { last = y }
                let oy = y - r
                if oy >= 0 && oy < h && y - last <= 2 * r && last >= 0 { out[oy * w + x] = 1 }
            }
        }
        return out
    }

    static func erode(_ m: [UInt8], _ w: Int, _ h: Int, radius r: Int) -> [UInt8] {
        let inv = m.map { 1 - $0 }
        return dilate(inv, w, h, radius: r).map { 1 - $0 }
    }

    static func close(_ m: [UInt8], _ w: Int, _ h: Int, radius r: Int) -> [UInt8] {
        erode(dilate(m, w, h, radius: r), w, h, radius: r)
    }
}
