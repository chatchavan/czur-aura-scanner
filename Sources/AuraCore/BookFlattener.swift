import Foundation

/// Geometry of the Aura, fitted on 2026-12-03 from T3/T4 in a book (docs-dev/flattening.md).
public struct AuraGeometry: Sendable, Equatable {
    /// Pixels per millimetre on the mat in the full-resolution still (4320x3240): 8.92 measured on flat A4 sheets.
    public var stillPxPerMM = 8.92
    /// Laser triangulation: height (mm) = displacement (mm on the mat) / laserGain.
    public var laserGain = 0.75
    /// Camera height above the mat (mm), for the perspective of raised pages. 260 fits best on T3/T4 with both the
    /// 16:9 and the 4:3 preview (text-line fan over the page height, 2026-12-03); a fitted value, not a measured one.
    public var cameraHeight = 260.0
    public init() {}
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
        /// Highest point of the page above the mat (mm).
        public var maxHeightMM: Double
        /// The laser lines the height came from (laser frame coordinates).
        public var scan: LaserScan
        /// Longest interpolated stretch of a laser line, as a share of its length on the page, 0-1.
        public var gapShare: Double = 0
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
                               geometry g: AuraGeometry = AuraGeometry()) -> Result? {
        let map = FrameMapping(preview: (laserFrame.width, laserFrame.height), still: (still.width, still.height))
        // red printing (seen in the still, which has no laser) is left out of the line search
        let ref = reference(still: refStill ?? still, width: laserFrame.width, height: laserFrame.height, mapping: map)
        let ignore = LaserLines.printMask(reference: ref)
        let plain = LaserLines.detect(laserFrame)
        var scan = LaserLines.detect(laserFrame, ignore: ignore)
        if (scan?.lines.count ?? 0) < (plain?.lines.count ?? 0) { scan = plain }
        guard let scan, !scan.lines.isEmpty else { return nil }
        let mask = pageMask(cleanFrame ?? ref)
        guard var r = flatten(still: still, scan: scan, pageMask: mask, mapping: map, geometry: g) else { return nil }
        r.gapShare = gapShare(scan: scan, pageMask: mask)
        return r
    }

    public static func flatten(still: Bitmap, scan: LaserScan, pageMask mask: [UInt8], mapping m: FrameMapping,
                               geometry g: AuraGeometry) -> Result? {
        let w = scan.width, h = scan.height
        let s0 = g.stillPxPerMM / m.scale              // px per mm in the preview frame
        let cx = (Double(still.width) / 2 - m.dx) / m.scale
        let cy = (Double(still.height) / 2 - m.dy) / m.scale
        // per line: height (mm) along x; zero off the page
        var z: [[Double]] = [], ly: [[Double]] = []
        for i in scan.lines.indices {
            let d = scan.displacement(i)
            var zi = [Double](repeating: 0, count: w)
            for x in 0..<w {
                let y = scan.lines[i][x]
                guard !y.isNaN else { continue }
                let yi = min(h - 1, max(0, Int(y.rounded())))
                if mask[yi * w + x] == 1 { zi[x] = d[x] / s0 / g.laserGain }
            }
            z.append(smooth(zi, radius: 4))
            ly.append(LaserLines.interpolateNaN(scan.lines[i]).map { $0.isNaN ? 0 : $0 })
        }
        let maxZ = z.flatMap { $0 }.max() ?? 0
        // height field: linear in y between the lines, constant outside
        var zf = [Float](repeating: 0, count: w * h)
        let order = ly.indices.sorted { (ly[$0].reduce(0, +)) < (ly[$1].reduce(0, +)) }
        for x in 0..<w {
            let ys = order.map { ly[$0][x] }, zs = order.map { z[$0][x] }
            var k = 0
            for y in 0..<h {
                let yy = Double(y)
                while k < ys.count - 1 && yy > ys[k + 1] { k += 1 }
                let v: Double
                let n = ys.count
                // beyond the outer lines: constant (continuing the trend made T3/T4 worse)
                if yy <= ys[0] { v = zs[0] }
                else if yy >= ys[n - 1] { v = zs[n - 1] }
                else {
                    let t = (yy - ys[k]) / max(ys[k + 1] - ys[k], 1e-6)
                    v = zs[k] + (zs[k + 1] - zs[k]) * t
                }
                zf[y * w + x] = Float(v)
            }
        }
        zf = boxBlur(zf, w, h, radius: 4)
        // forward map: preview pixel -> flattened (u, v) in preview pixels
        var U = [Float](repeating: 0, count: w * h), V = [Float](repeating: 0, count: w * h)
        let H = Float(g.cameraHeight), S0 = Float(s0), fcx = Float(cx), fcy = Float(cy)
        // each row is unrolled from the gutter: the page width is fixed at the spine, while the arc length across
        // the gutter's wall changes from row to row (anchoring at the frame centre sheared the far page edge)
        let prof = (0..<w).map { x in z.map { $0[x] }.reduce(0, +) / Double(z.count) }
        let gx = valley(prof)
        // one column for all rows: per-row anchors jump between columns and tear the page
        let mid = gx ?? w / 2
        for y in 0..<h {
            var acc: Float = 0
            var prevQx: Float = 0, prevZ: Float = 0
            var row = [Float](repeating: 0, count: w)
            for x in 0..<w {
                let zz = zf[y * w + x]
                let k = 1 - zz / H
                let qx = fcx + (Float(x) - fcx) * k
                V[y * w + x] = fcy + (Float(y) - fcy) * k
                if x > 0 {
                    let dq = qx - prevQx, dz = (zz - prevZ) * S0
                    acc += (dq * dq + dz * dz).squareRoot()
                }
                row[x] = acc
                prevQx = qx; prevZ = zz
            }
            let shift = fcx - row[mid]
            for x in 0..<w { U[y * w + x] = row[x] + shift }
        }
        // output grid in preview units
        var uMin = Float.infinity, uMax = -Float.infinity, vMin = Float.infinity, vMax = -Float.infinity
        for i in 0..<(w * h) { uMin = min(uMin, U[i]); uMax = max(uMax, U[i]); vMin = min(vMin, V[i]); vMax = max(vMax, V[i]) }
        let nu = Int(uMax - uMin), nv = Int(vMax - vMin)
        guard nu > 10, nv > 10 else { return nil }
        // invert rows: x(u) per source row
        var Xs = [Float](repeating: 0, count: h * nu), Vs = [Float](repeating: 0, count: h * nu)
        for y in 0..<h {
            var x = 0
            for j in 0..<nu {
                let u = uMin + Float(j)
                while x < w - 2 && U[y * w + x + 1] < u { x += 1 }
                let u0 = U[y * w + x], u1 = U[y * w + x + 1]
                let t = u1 > u0 ? min(1, max(0, (u - u0) / (u1 - u0))) : 0
                let xf = Float(x) + t
                Xs[y * nu + j] = xf
                let xi = min(w - 2, Int(xf)), tx = xf - Float(xi)
                Vs[y * nu + j] = V[y * w + xi] * (1 - tx) + V[y * w + xi + 1] * tx
            }
        }
        // invert columns: y(v) per output column
        var mapX = [Float](repeating: -1, count: nv * nu), mapY = [Float](repeating: -1, count: nv * nu)
        for j in 0..<nu {
            var y = 0
            for i in 0..<nv {
                let v = vMin + Float(i)
                while y < h - 2 && Vs[(y + 1) * nu + j] < v { y += 1 }
                let v0 = Vs[y * nu + j], v1 = Vs[(y + 1) * nu + j]
                if v < v0 - 0.5 || v > v1 + 0.5 && y >= h - 2 { continue }
                let t = v1 > v0 ? min(1, max(0, (v - v0) / (v1 - v0))) : 0
                let yf = Float(y) + t
                mapY[i * nu + j] = yf
                mapX[i * nu + j] = Xs[y * nu + j] * (1 - t) + Xs[(y + 1) * nu + j] * t
            }
        }
        // render at still resolution
        let sc = Float(m.scale)
        let ow = Int(Float(nu) * sc), oh = Int(Float(nv) * sc)
        var out = [UInt8](repeating: 0, count: ow * oh * 4)
        still.pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for oy in 0..<oh {
                    let fv = Float(oy) / sc
                    let i0 = min(nv - 2, Int(fv)), tv = fv - Float(i0)
                    for ox in 0..<ow {
                        let fu = Float(ox) / sc
                        let j0 = min(nu - 2, Int(fu)), tu = fu - Float(j0)
                        let a = i0 * nu + j0
                        if mapX[a] < 0 || mapX[a + 1] < 0 || mapX[a + nu] < 0 || mapX[a + nu + 1] < 0 { continue }
                        let px = bilerp(mapX, a, nu, tu, tv), py = bilerp(mapY, a, nu, tu, tv)
                        let sx = Double(px) * m.scale + m.dx, sy = Double(py) * m.scale + m.dy
                        sample(src, still.width, still.height, sx, sy, dst, (oy * ow + ox) * 4)
                    }
                }
            }
        }
        // gutter: the deepest valley of the height profile between the two page tops
        var gutter: Int?
        if let gx {
            let yMid = min(h - 1, max(0, Int(cy)))
            gutter = Int((U[yMid * w + gx] - uMin) * sc)
        }
        return Result(image: Bitmap(width: ow, height: oh, pixels: out), gutterX: gutter, maxHeightMM: maxZ, scan: scan)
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
