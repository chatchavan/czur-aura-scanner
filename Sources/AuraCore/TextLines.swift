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

    /// Where to read the uncorrected page for each corrected pixel: `x + du(y)`, `y + dv(x, y)`; dv on a coarse grid.
    public struct Correction: Sendable {
        let grid: [Float]
        let gw: Int, gh: Int, step: Int
        /// Per row: column offset (margin lean).
        let du: [Float]
        public let lineCount: Int
        /// Largest offset in pixels.
        public let maxShift: Double

        public func apply(_ x: Float, _ y: Float) -> (Float, Float) {
            let fx = min(Float(gw - 1) - 0.001, max(0, x / Float(step)))
            let fy = min(Float(gh - 1) - 0.001, max(0, y / Float(step)))
            let i = Int(fy) * gw + Int(fx)
            let v = BookFlattener.bilerp(grid, i, gw, fx - Float(Int(fx)), fy - Float(Int(fy)))
            let yi = min(du.count - 1, max(0, Int(y)))
            return (x + du[yi], y + v)
        }
    }

    /// Fits the correction for a page of `width` x `height`. Each line becomes level at its mean row (cubic plus a
    /// local residual, the end slope continued beyond its ends); rows between lines are interpolated, rows outside
    /// keep the nearest line's offset. The left margin is fitted as a straight line (robust: indents and headings
    /// drop out) and made vertical. Nil with fewer than 6 lines or an implausible offset (over 5 % of the page).
    public static func fit(_ found: [Line], width W: Int, height H: Int) -> Correction? {
        let spans = found.map { $0.x1 - $0.x0 }.sorted()
        if ProcessInfo.processInfo.environment["AURA_DEBUG_TEXT"] != nil { print("text lines \(W)x\(H): \(found.count) found") }
        guard spans.count >= 6 else { return nil }
        let med = spans[spans.count / 2]
        var lines = found.filter { $0.x1 - $0.x0 > 0.5 * med }.sorted { $0.meanY < $1.meanY }
        // side-by-side columns: lines on the same row that do not overlap become one line
        let gaps = zip(lines.dropFirst(), lines).map { $0.meanY - $1.meanY }.sorted()
        let spacing = gaps.isEmpty ? 0 : gaps[gaps.count / 2]
        var merged: [Line] = []
        for l in lines {
            if var p = merged.last, abs(p.meanY - l.meanY) < 0.3 * spacing {
                if l.x0 >= p.x1 || l.x1 <= p.x0 {
                    p.points = (p.points + l.points).sorted { $0.x < $1.x }
                    p.x0 = min(p.x0, l.x0); p.x1 = max(p.x1, l.x1)
                    merged[merged.count - 1] = p
                } else if l.x1 - l.x0 > p.x1 - p.x0 { merged[merged.count - 1] = l }
                continue
            }
            merged.append(l)
        }
        lines = merged
        guard lines.count >= 6 else { return nil }

        var ys: [Float] = [], dv: [[Float]] = [], spansX: [(Double, Double)] = []
        for l in lines {
            let px = l.points.map(\.x), py = l.points.map(\.y)
            let c = polyfit(px, py, degree: px.count >= 12 ? 3 : 1)
            // local residual: median of 5, then mean of 3
            let r = zip(px, py).map { $1 - c($0) }
            let rm5 = r.indices.map { i -> Double in
                let s = r[max(0, i - 2)...min(r.count - 1, i + 2)].sorted(); return s[s.count / 2]
            }
            let rm = rm5.indices.map { i in (rm5[max(0, i - 1)] + rm5[i] + rm5[min(rm5.count - 1, i + 1)]) / 3 }
            let a = px[0], b = px[px.count - 1]
            let sa = (c(a + 1) - c(a - 1)) / 2, sb = (c(b + 1) - c(b - 1)) / 2
            let mean = l.meanY
            var row = [Float](repeating: 0, count: W)
            var j = 0
            for x in 0..<W {
                let xf = Double(x)
                var y: Double
                if xf <= a { y = c(a) + rm[0] + (xf - a) * sa }
                else if xf >= b { y = c(b) + rm[rm.count - 1] + (xf - b) * sb }
                else {
                    while j < px.count - 2 && px[j + 1] < xf { j += 1 }
                    let t = (xf - px[j]) / max(1e-6, px[j + 1] - px[j])
                    y = c(xf) + rm[j] * (1 - t) + rm[j + 1] * t
                }
                row[x] = Float(y - mean)
            }
            ys.append(Float(mean)); dv.append(row); spansX.append((l.x0, l.x1))
        }
        // left margin: robust straight line x0(y)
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
        var du = [Float](repeating: 0, count: H)
        if inl.count >= 5, inl.count * 2 >= Y.count {
            let y0 = inl.map { Y[$0] }.min()!, y1 = inl.map { Y[$0] }.max()!
            let fitted = Y.map { m * min(y1, max(y0, $0)) + q }.sorted()
            let ref = fitted[fitted.count / 2]
            for y in 0..<H { du[y] = Float(m * min(y1, max(y0, Double(y))) + q - ref) }
        }
        if ProcessInfo.processInfo.environment["AURA_DEBUG_TEXT"] != nil {
            print("text lines \(W)x\(H): margin x = \(m) * y + \(q)")
            for i in Y.indices { print(String(format: "  y %6.0f  x %5.0f-%5.0f  %@  dv %.1f..%.1f", Y[i], S[i], lines[i].x1, keep[i] ? "in " : "out",
                                                dv[i].min()!, dv[i].max()!)) }
        }
        // dv on a grid: each column uses only the lines over it (a little beyond their ends), so columns of text
        // with their own line positions do not mix (magazine 2026-12-03 tore where they did); empty columns take the
        // nearest covered ones, then a light blur across columns hides the seams.
        let step = 8, gw = W / step + 2, gh = H / step + 2
        let ext = 0.05 * Double(W)
        var grid = [Float](repeating: 0, count: gw * gh)
        var covered = [Bool](repeating: false, count: gw)
        for gx in 0..<gw {
            let x = min(W - 1, gx * step)
            let idx = ys.indices.filter { Double(x) >= spansX[$0].0 - ext && Double(x) <= spansX[$0].1 + ext }
            guard !idx.isEmpty else { continue }
            covered[gx] = true
            var k = 0
            for gy in 0..<gh {
                let y = Float(gy * step)
                while k < idx.count - 1 && ys[idx[k + 1]] <= y { k += 1 }
                let v: Float
                if y <= ys[idx[0]] { v = dv[idx[0]][x] }
                else if y >= ys[idx[idx.count - 1]] { v = dv[idx[idx.count - 1]][x] }
                else {
                    let lo = idx[k], hi = idx[k + 1]
                    let t = (y - ys[lo]) / max(1e-3, ys[hi] - ys[lo])
                    v = dv[lo][x] * (1 - t) + dv[hi][x] * t
                }
                grid[gy * gw + gx] = v
            }
        }
        let cov = (0..<gw).filter { covered[$0] }
        guard !cov.isEmpty else { return nil }
        for gx in 0..<gw where !covered[gx] {
            let l = cov.last { $0 < gx }, r = cov.first { $0 > gx }
            for gy in 0..<gh {
                switch (l, r) {
                case let (l?, r?):
                    let t = Float(gx - l) / Float(r - l)
                    grid[gy * gw + gx] = grid[gy * gw + l] * (1 - t) + grid[gy * gw + r] * t
                case let (l?, nil): grid[gy * gw + gx] = grid[gy * gw + l]
                case let (nil, r?): grid[gy * gw + gx] = grid[gy * gw + r]
                default: break
                }
            }
        }
        grid = BookFlattener.boxBlur(grid, gw, gh, radius: 2)
        let maxShift = Double(max(grid.map(abs).max() ?? 0, du.map(abs).max() ?? 0))
        guard maxShift < 0.05 * Double(H) else { return nil }
        return Correction(grid: grid, gw: gw, gh: gh, step: step, du: du, lineCount: lines.count, maxShift: maxShift)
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
