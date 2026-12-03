import Foundation

/// Text lines on a flattened page, and the correction that makes them straight and level with an upright left
/// margin. The laser only measures the page height along three lines; between and beyond them the height is a guess.
/// Printed text lines show what is left: on T3/T4 (2026-12-03) the right page came out turned by 1.3° with the top
/// lines bowed by up to 22 px, the left page fanned by 1° with the margin leaning 1.1°. See docs-dev/flattening.md.
public enum TextLines {
    public struct Line: Sendable {
        /// Points near the baseline in page pixels, ascending x.
        public var points: [SIMD2<Double>]
        /// Left and right end of the line (page pixels).
        public var x0: Double, x1: Double
        public var meanY: Double { points.reduce(0) { $0 + $1.y } / Double(max(1, points.count)) }
    }

    /// Finds text lines: dark ink against the local background, letters joined along rows, components that are wide
    /// (over a quarter of the page), of text-line height and with paper above and below (not a page edge).
    public static func detect(_ b: Bitmap, factor f: Int = 2) -> [Line] {
        let w = b.width / f, h = b.height / f
        guard w > 100, h > 100 else { return [] }
        var g = [Float](repeating: 0, count: w * h)
        b.pixels.withUnsafeBufferPointer { p in
            for y in 0..<h { for x in 0..<w {
                var s = 0
                for dy in 0..<f { for dx in 0..<f {
                    let i = ((y * f + dy) * b.width + x * f + dx) * 4
                    s += (299 * Int(p[i]) + 587 * Int(p[i + 1]) + 114 * Int(p[i + 2])) / 1000
                } }
                g[y * w + x] = Float(s) / Float(f * f)
            } }
        }
        let bg = BookFlattener.boxBlur(g, w, h, radius: 20)
        var ink = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) where g[i] < bg[i] * 0.65 { ink[i] = 1 }
        // join the letters of a line: fill gaps along rows
        let gap = max(4, w / 60)
        var sm = ink
        for y in 0..<h {
            var last = -1
            for x in 0..<w where ink[y * w + x] == 1 {
                if last >= 0, x - last > 1, x - last <= gap { for xx in (last + 1)..<x { sm[y * w + xx] = 1 } }
                last = x
            }
        }
        struct Comp { var x0: Int, x1: Int, y0: Int, y1: Int }
        var label = [Int32](repeating: 0, count: w * h)
        var comps: [Comp] = []
        var stack: [Int] = []
        for s in 0..<(w * h) where sm[s] == 1 && label[s] == 0 {
            let id = Int32(comps.count + 1)
            var c = Comp(x0: s % w, x1: s % w, y0: s / w, y1: s / w)
            label[s] = id; stack.append(s)
            while let p = stack.popLast() {
                let x = p % w, y = p / w
                c.x0 = min(c.x0, x); c.x1 = max(c.x1, x); c.y0 = min(c.y0, y); c.y1 = max(c.y1, y)
                if x > 0, sm[p - 1] == 1, label[p - 1] == 0 { label[p - 1] = id; stack.append(p - 1) }
                if x < w - 1, sm[p + 1] == 1, label[p + 1] == 0 { label[p + 1] = id; stack.append(p + 1) }
                if y > 0, sm[p - w] == 1, label[p - w] == 0 { label[p - w] = id; stack.append(p - w) }
                if y < h - 1, sm[p + w] == 1, label[p + w] == 0 { label[p + w] = id; stack.append(p + w) }
            }
            comps.append(c)
        }
        let heights = comps.filter { $0.x1 - $0.x0 + 1 > w / 7 }.map { $0.y1 - $0.y0 + 1 }.sorted()
        guard !heights.isEmpty else { return [] }
        let mh = Double(heights[heights.count / 2])
        let paper = g.sorted()[Int(Double(g.count) * 0.9)]
        let step = max(8, w / 60)
        var lines: [Line] = []
        for (k, c) in comps.enumerated() {
            let cw = c.x1 - c.x0 + 1, ch = c.y1 - c.y0 + 1
            guard cw > w / 7, Double(ch) <= 2.5 * mh, Double(ch) >= 0.4 * mh,
                  c.x0 > 0, c.x1 < w - 1, c.y0 > 1, c.y1 < h - 2 else { continue }
            // paper above and below (a page edge has the dark mat on one side)
            let off = Int(mh)
            func side(_ y: Int) -> Float {
                guard y >= 0, y < h else { return 0 }
                var v = stride(from: c.x0, through: c.x1, by: max(1, cw / 9)).map { bg[y * w + $0] }
                v.sort(); return v[v.count / 2]
            }
            guard side(c.y0 - off) > paper * 0.6, side(c.y1 + off) > paper * 0.6 else { continue }
            let id = Int32(k + 1)
            // ends of the line: leave out small pieces apart from the text by more than a word gap (bullets, dots)
            var colInk = [Int](repeating: 0, count: cw)
            for y in c.y0...c.y1 { for x in c.x0...c.x1 where label[y * w + x] == id && ink[y * w + x] == 1 { colInk[x - c.x0] += 1 } }
            let total = colInk.reduce(0, +), wordGap = max(3, Int(0.5 * mh))
            var pieces: [(a: Int, b: Int, ink: Int)] = []
            for (i, v) in colInk.enumerated() {
                if v > 0 {
                    if let l = pieces.last, i - l.b - 1 <= wordGap { pieces[pieces.count - 1].b = i; pieces[pieces.count - 1].ink += v }
                    else { pieces.append((i, i, v)) }
                }
            }
            let big = pieces.filter { $0.ink * 50 >= total }
            guard let first = big.first, let last = big.last else { continue }
            let lx0 = c.x0 + first.a, lx1 = c.x0 + last.b
            guard lx1 - lx0 + 1 > w / 7 else { continue }
            var pts: [SIMD2<Double>] = []
            for xs in stride(from: lx0, to: lx1 - step / 2, by: step) {
                var ys: [Int] = []
                for y in c.y0...c.y1 { for x in xs..<min(xs + step, lx1 + 1) where label[y * w + x] == id && ink[y * w + x] == 1 {
                    ys.append(y)
                } }
                guard ys.count >= 5 else { continue }
                ys.sort()
                let q = 0.85 * Double(ys.count - 1), i = Int(q), t = q - Double(i)
                let yq = Double(ys[i]) * (1 - t) + Double(ys[min(ys.count - 1, i + 1)]) * t
                pts.append(SIMD2((Double(xs) + Double(step) / 2) * Double(f), yq * Double(f)))
            }
            guard pts.count >= 6 else { continue }
            lines.append(Line(points: pts, x0: Double(lx0 * f), x1: Double((lx1 + 1) * f)))
        }
        return lines
    }

    /// Where to read the uncorrected page for each corrected pixel: `x + du(x, y)`, `y + dv(x, y)`, both on a coarse
    /// grid.
    public struct Correction: Sendable {
        let dv: [Float], du: [Float]
        let gw: Int, gh: Int, step: Int
        /// Text lines used.
        public let lineCount: Int
        /// User cues used.
        public let cueCount: Int
        /// Largest offset in pixels.
        public let maxShift: Double

        public func apply(_ x: Float, _ y: Float) -> (Float, Float) {
            let fx = min(Float(gw - 1) - 0.001, max(0, x / Float(step)))
            let fy = min(Float(gh - 1) - 0.001, max(0, y / Float(step)))
            let i = Int(fy) * gw + Int(fx), tu = fx - Float(Int(fx)), tv = fy - Float(Int(fy))
            return (x + BookFlattener.bilerp(du, i, gw, tu, tv), y + BookFlattener.bilerp(dv, i, gw, tu, tv))
        }
    }

    /// A curve that should be straight, as offsets from its mean position. `along` is x for a horizontal curve
    /// (offsets in y), y for a vertical one (offsets in x).
    struct Curve {
        var pos: Float
        var off: [Float]
        var a0: Double, a1: Double
    }

    /// Curve through `pts` (along, across), sorted by along: a cubic (text lines) or a polynomial through the clicked
    /// points (user cues, exact), continued with the end slope beyond its ends.
    static func curve(_ pts: [SIMD2<Double>], length L: Int, smooth: Bool) -> Curve {
        let px = pts.map(\.x), py = pts.map(\.y)
        let c = polyfit(px, py, degree: px.count >= 12 ? 3 : px.count >= 3 ? 2 : 1)
        let r = zip(px, py).map { $1 - c($0) }
        // text lines: the cubic alone (a local residual followed the descenders word by word); cues: exact
        let rm = smooth ? r.map { _ in 0 } : r
        let a = px[0], b = px[px.count - 1]
        let sa = (c(a + 1) - c(a - 1)) / 2, sb = (c(b + 1) - c(b - 1)) / 2
        let mean = py.reduce(0, +) / Double(py.count)
        var off = [Float](repeating: 0, count: L)
        var j = 0
        for x in 0..<L {
            let xf = Double(x)
            var y: Double
            if xf <= a { y = c(a) + rm[0] + (xf - a) * sa }
            else if xf >= b { y = c(b) + rm[rm.count - 1] + (xf - b) * sb }
            else {
                while j < px.count - 2 && px[j + 1] < xf { j += 1 }
                let t = (xf - px[j]) / max(1e-6, px[j + 1] - px[j])
                y = c(xf) + rm[j] * (1 - t) + rm[min(rm.count - 1, j + 1)] * t
            }
            off[x] = Float(y - mean)
        }
        return Curve(pos: Float(mean), off: off, a0: a, a1: b)
    }

    /// Offsets on a grid [across][along]: at each along position, interpolated across between the curves that cover
    /// it (5 % beyond their ends), the nearest curve's offset outside them; positions no curve covers take the nearest
    /// covered ones. Side-by-side text columns do not mix (magazine 2026-12-03 tore where they did).
    static func field(_ curves: [Curve], along L: Int, across A: Int, step: Int) -> [Float] {
        let gl = L / step + 2, ga = A / step + 2
        var grid = [Float](repeating: 0, count: gl * ga)
        guard !curves.isEmpty else { return grid }
        let cs = curves.sorted { $0.pos < $1.pos }
        let ext = 0.05 * Double(L)
        var covered = [Bool](repeating: false, count: gl)
        for gi in 0..<gl {
            let x = min(L - 1, gi * step)
            let idx = cs.indices.filter { Double(x) >= cs[$0].a0 - ext && Double(x) <= cs[$0].a1 + ext }
            guard !idx.isEmpty else { continue }
            covered[gi] = true
            var k = 0
            for gj in 0..<ga {
                let y = Float(gj * step)
                while k < idx.count - 1 && cs[idx[k + 1]].pos <= y { k += 1 }
                let v: Float
                if y <= cs[idx[0]].pos { v = cs[idx[0]].off[x] }
                else if y >= cs[idx[idx.count - 1]].pos { v = cs[idx[idx.count - 1]].off[x] }
                else {
                    let lo = cs[idx[k]], hi = cs[idx[k + 1]]
                    let t = (y - lo.pos) / max(1e-3, hi.pos - lo.pos)
                    v = lo.off[x] * (1 - t) + hi.off[x] * t
                }
                grid[gj * gl + gi] = v
            }
        }
        let cov = (0..<gl).filter { covered[$0] }
        for gi in 0..<gl where !covered[gi] {
            let l = cov.last { $0 < gi }, r = cov.first { $0 > gi }
            for gj in 0..<ga {
                switch (l, r) {
                case let (l?, r?):
                    let t = Float(gi - l) / Float(r - l)
                    grid[gj * gl + gi] = grid[gj * gl + l] * (1 - t) + grid[gj * gl + r] * t
                case let (l?, nil): grid[gj * gl + gi] = grid[gj * gl + l]
                case let (nil, r?): grid[gj * gl + gi] = grid[gj * gl + r]
                default: break
                }
            }
        }
        return BookFlattener.boxBlur(grid, gl, ga, radius: 2)
    }

    /// Fits the correction for a page of `width` x `height` from text lines and user cues (polylines in page pixels
    /// that should be straight; mostly horizontal ones become level, mostly vertical ones upright). Each text line
    /// and horizontal cue becomes level at its mean row; the left text margin (robust straight line through the line
    /// starts: indents and headings drop out) and vertical cues become vertical at their mean column. Text lines
    /// count only when there are at least 6. Nil when nothing is left or an offset is implausible (over 5 % of the
    /// page).
    public static func fit(_ found: [Line], cues: [[SIMD2<Double>]] = [], width W: Int, height H: Int) -> Correction? {
        let debug = ProcessInfo.processInfo.environment["AURA_DEBUG_TEXT"] != nil
        if debug {
            print("text lines \(W)x\(H): \(found.count) found, \(cues.count) cues")
            for c in cues { print("  cue " + c.map { String(format: "%.0f,%.0f", $0.x, $0.y) }.joined(separator: " ")) }
        }
        // user cues
        var hCues: [[SIMD2<Double>]] = [], vCues: [[SIMD2<Double>]] = []
        for c in cues where c.count >= 2 {
            let xs = c.map(\.x), ys = c.map(\.y)
            if xs.max()! - xs.min()! >= ys.max()! - ys.min()! { hCues.append(c.sorted { $0.x < $1.x }) }
            else { vCues.append(c.map { SIMD2($0.y, $0.x) }.sorted { $0.x < $1.x }) }
        }
        // text lines
        var lines: [Line] = []
        let spans = found.map { $0.x1 - $0.x0 }.sorted()
        if spans.count >= 6 {
            let med = spans[spans.count / 2]
            let sorted = found.filter { $0.x1 - $0.x0 > 0.5 * med }.sorted { $0.meanY < $1.meanY }
            // side-by-side columns: lines on the same row that do not overlap become one line
            let gaps = zip(sorted.dropFirst(), sorted).map { $0.meanY - $1.meanY }.sorted()
            let spacing = gaps.isEmpty ? 0 : gaps[gaps.count / 2]
            for l in sorted {
                if var p = lines.last, abs(p.meanY - l.meanY) < 0.3 * spacing {
                    if l.x0 >= p.x1 || l.x1 <= p.x0 {
                        p.points = (p.points + l.points).sorted { $0.x < $1.x }
                        p.x0 = min(p.x0, l.x0); p.x1 = max(p.x1, l.x1)
                        lines[lines.count - 1] = p
                    } else if l.x1 - l.x0 > p.x1 - p.x0 { lines[lines.count - 1] = l }
                    continue
                }
                lines.append(l)
            }
            // a cue overrides a text line on the same row
            lines.removeAll { l in hCues.contains { c in
                let my = c.map(\.y).reduce(0, +) / Double(c.count)
                return abs(my - l.meanY) < max(10, 0.5 * spacing) && c.last!.x > l.x0 && c.first!.x < l.x1
            } }
            if lines.count < 6 { lines = [] }
        }
        var hCurves = lines.map { curve($0.points, length: W, smooth: true) }
        hCurves += hCues.map { curve($0, length: W, smooth: false) }
        var vCurves = vCues.map { curve($0, length: H, smooth: false) }
        // left text margin: robust straight line x0(y)
        if lines.count >= 6 {
            let Y = lines.map(\.meanY), S = lines.map(\.x0)
            var keep = [Bool](repeating: true, count: Y.count)
            var m = 0.0, q = 0.0
            for _ in 0..<4 {
                let yk = Y.indices.filter { keep[$0] }
                guard yk.count >= 5 else { break }
                let f = polyfit(yk.map { Y[$0] }, yk.map { S[$0] }, degree: 1)
                q = f(0); m = f(1) - q
                let res = Y.indices.map { abs(S[$0] - (m * Y[$0] + q)) }
                let mad = yk.map { res[$0] }.sorted()[yk.count / 2] * 1.48
                keep = res.map { $0 < max(6, 3 * mad) }
            }
            let inl = Y.indices.filter { keep[$0] }
            if inl.count >= 5, inl.count * 2 >= Y.count {
                let y0 = inl.map { Y[$0] }.min()!, y1 = inl.map { Y[$0] }.max()!
                let pts = stride(from: y0, through: y1, by: max(1, (y1 - y0) / 20)).map { SIMD2($0, m * $0 + q) }
                // a vertical cue near the margin wins
                if !vCurves.contains(where: { abs(Double($0.pos) - (m * (y0 + y1) / 2 + q)) < 0.03 * Double(W) }) {
                    vCurves.append(curve(pts, length: H, smooth: false))
                }
            }
            if debug {
                print("  margin x = \(m) * y + \(q)")
                for i in Y.indices { print(String(format: "  y %6.0f  x %5.0f-%5.0f  %@", Y[i], S[i], lines[i].x1, keep[i] ? "in " : "out")) }
            }
        }
        guard !hCurves.isEmpty || !vCurves.isEmpty else { return nil }
        let step = 8, gw = W / step + 2, gh = H / step + 2
        let dv = field(hCurves, along: W, across: H, step: step)
        // vertical curves: along y, across x; transpose to [y][x]
        let t = field(vCurves, along: H, across: W, step: step)
        var du = [Float](repeating: 0, count: gw * gh)
        for gy in 0..<gh { for gx in 0..<gw { du[gy * gw + gx] = t[gx * gh + gy] } }
        let maxShift = Double(max(dv.map(abs).max() ?? 0, du.map(abs).max() ?? 0))
        if debug {
            print(String(format: "  max shift dv %.0f du %.0f px (limit %.0f)", dv.map(abs).max() ?? 0, du.map(abs).max() ?? 0, 0.05 * Double(max(W, H))))
            for c in hCurves where c.off.map(abs).max()! > 40 { print(String(format: "  h curve at %.0f, x %.0f-%.0f: offsets %.0f..%.0f", c.pos, c.a0, c.a1, c.off.min()!, c.off.max()!)) }
            for c in vCurves { print(String(format: "  v curve at %.0f, y %.0f-%.0f: offsets %.0f..%.0f", c.pos, c.a0, c.a1, c.off.min()!, c.off.max()!)) }
        }
        guard maxShift < 0.05 * Double(max(W, H)) else { return nil }
        return Correction(dv: dv, du: du, gw: gw, gh: gh, step: step, lineCount: lines.count,
                          cueCount: hCues.count + vCues.count, maxShift: maxShift)
    }

    /// Least-squares polynomial (x normalised for conditioning); returns the fitted function.
    static func polyfit(_ x: [Double], _ y: [Double], degree d: Int) -> (Double) -> Double {
        let n = d + 1
        let mx = x.reduce(0, +) / Double(x.count)
        let sx = max(1e-9, x.map { abs($0 - mx) }.max() ?? 1)
        var A = [[Double]](repeating: [Double](repeating: 0, count: n + 1), count: n)
        for (xi, yi) in zip(x, y) {
            let t = (xi - mx) / sx
            var pw = [Double](repeating: 1, count: 2 * n)
            for k in 1..<(2 * n) { pw[k] = pw[k - 1] * t }
            for r in 0..<n { for c in 0..<n { A[r][c] += pw[r + c] }; A[r][n] += pw[r] * yi }
        }
        // Gaussian elimination with partial pivoting
        for col in 0..<n {
            let piv = (col..<n).max { abs(A[$0][col]) < abs(A[$1][col]) }!
            A.swapAt(col, piv)
            guard abs(A[col][col]) > 1e-12 else { continue }
            for r in 0..<n where r != col {
                let f = A[r][col] / A[col][col]
                for c in col...n { A[r][c] -= f * A[col][c] }
            }
        }
        let coef = (0..<n).map { abs(A[$0][$0]) > 1e-12 ? A[$0][n] / A[$0][$0] : 0 }
        return { xv in
            let t = (xv - mx) / sx
            var acc = 0.0, p = 1.0
            for c in coef { acc += c * p; p *= t }
            return acc
        }
    }
}
