import Foundation

/// "Make paper white": a local, per-channel white balance.
///
/// The scanner lights the sheet unevenly and with a colour cast (measured on the S1300i: a blue haze
/// along one edge, paper 215-230/255), and thin paper shows the printing on the other side through.
/// Tuned against ScanSnap Home's output of the same pages (docs-dev/WP7-whitening-tuning.md):
///   - The paper level is measured per channel in cells of about 11 mm (the 90th percentile of each
///     cell, so text does not pull it down), floored at 80 % of the page's median level and smoothed.
///   - Every pixel is scaled so that 92 % of its local paper level becomes 255. The 8 % headroom
///     is what removes show-through and scanner noise: with 94 % only 58 % of pixels reached
///     white, with 92 % 72 % did (ScanSnap Home: 72 %), with 90 % 79 %.
///   - A global mode-based white point (the previous method) left a 5/255 colour tint on the paper
///     and 26 % of pixels between 235 and 252; this leaves a tint of 1.5 (ScanSnap Home: 0.7).
public enum PaperWhitener {
    public static let cellMillimetres = 11.0
    public static let percentile = 90
    public static let whiteFraction = 0.92
    public static let floorFraction = 0.8
    /// Pages whose paper is darker than this (photos, heavy scans) are left alone.
    public static let minPaperLevel: Float = 100

    public static func apply(to bmp: inout Bitmap, dpi: Int, whiteFraction: Double = PaperWhitener.whiteFraction) {
        let w = bmp.width, h = bmp.height
        let cell = max(16, Int((cellMillimetres / 25.4 * Double(dpi)).rounded()))
        let gw = (w + cell - 1) / cell, gh = (h + cell - 1) / cell
        guard gw >= 2, gh >= 2 else { return }

        // 1. Paper level per cell and channel.
        var level = [[Float]](repeating: [Float](repeating: 0, count: gw * gh), count: 3)
        bmp.pixels.withUnsafeBufferPointer { px in
            var hist = [Int](repeating: 0, count: 256 * 3)
            for gy in 0..<gh {
                for gx in 0..<gw {
                    for i in 0..<hist.count { hist[i] = 0 }
                    let x0 = gx * cell, x1 = min(w, x0 + cell), y0 = gy * cell, y1 = min(h, y0 + cell)
                    var n = 0
                    var y = y0
                    while y < y1 {
                        var i = (y * w + x0) * 4
                        var x = x0
                        while x < x1 {
                            hist[Int(px[i])] += 1; hist[256 + Int(px[i + 1])] += 1; hist[512 + Int(px[i + 2])] += 1
                            n += 1
                            i += 8; x += 2
                        }
                        y += 2
                    }
                    let target = max(1, n * percentile / 100)
                    for c in 0..<3 {
                        var acc = 0, v = 255
                        for b in 0..<256 { acc += hist[c * 256 + b]; if acc >= target { v = b; break } }
                        level[c][gy * gw + gx] = Float(v)
                    }
                }
            }
        }

        // 2. Floor, smooth (three 3x3 box passes ~ gaussian of 1.5 cells).
        for c in 0..<3 {
            let median = level[c].sorted()[level[c].count / 2]
            if c == 1 && median < minPaperLevel { return }
            let floor = median * Float(floorFraction)
            for i in 0..<level[c].count { level[c][i] = max(level[c][i], floor) }
            for _ in 0..<3 { level[c] = boxBlur(level[c], gw, gh) }
        }

        // 3. Per pixel gain = 255 / (level * whiteFraction), bilinear between cell centres.
        let scale = Float(255 / whiteFraction)
        var gain = [[Float]](repeating: [Float](repeating: 0, count: gw * gh), count: 3)
        for c in 0..<3 { for i in 0..<gw * gh { gain[c][i] = scale / level[c][i] } }

        var xi0 = [Int](repeating: 0, count: w), xi1 = xi0, xt = [Float](repeating: 0, count: w)
        for x in 0..<w {
            let f = min(max((Float(x) + 0.5) / Float(cell) - 0.5, 0), Float(gw - 1))
            let i0 = min(Int(f), gw - 1)
            xi0[x] = i0; xi1[x] = min(i0 + 1, gw - 1); xt[x] = f - Float(i0)
        }
        bmp.pixels.withUnsafeMutableBufferPointer { px in
            var rowGain = [[Float]](repeating: [Float](repeating: 0, count: gw), count: 3)
            for y in 0..<h {
                let f = min(max((Float(y) + 0.5) / Float(cell) - 0.5, 0), Float(gh - 1))
                let j0 = min(Int(f), gh - 1), j1 = min(j0 + 1, gh - 1), t = f - Float(j0)
                for c in 0..<3 {
                    for gx in 0..<gw { rowGain[c][gx] = gain[c][j0 * gw + gx] * (1 - t) + gain[c][j1 * gw + gx] * t }
                }
                var i = y * w * 4
                for x in 0..<w {
                    let a = xi0[x], b = xi1[x], u = xt[x]
                    for c in 0..<3 {
                        let g = rowGain[c][a] * (1 - u) + rowGain[c][b] * u
                        let v = Float(px[i + c]) * g
                        px[i + c] = v >= 255 ? 255 : UInt8(v)
                    }
                    i += 4
                }
            }
        }
    }

    static func boxBlur(_ a: [Float], _ w: Int, _ h: Int) -> [Float] {
        var out = a
        for y in 0..<h {
            for x in 0..<w {
                var s: Float = 0
                var n: Float = 0
                for dy in -1...1 {
                    for dx in -1...1 {
                        let xx = min(max(x + dx, 0), w - 1), yy = min(max(y + dy, 0), h - 1)
                        s += a[yy * w + xx]; n += 1
                    }
                }
                out[y * w + x] = s / n
            }
        }
        return out
    }
}

/// Decides whether a page has colour worth keeping, and converts text pages to black and white.
public enum ColorDetector {
    /// A colour pixel on a 25 dpi grid: chroma (max - min channel) above this.
    public static let chromaThreshold = 25
    /// At least this many such pixels (about 3 mm^2 in total) make the page a colour page.
    /// Measured on 24 sheets: text-only pages give exactly 0 (scanner colour fringes on text edges
    /// cancel when averaged over 12 px), a small green circle gives 4, red annotations hundreds.
    public static let minColorPixels = 3
    /// The most grey a "black" pixel may be in the 1-bit page (after whitening).
    public static let blackBelow = 150

    public static func colorPixelCount(in bmp: Bitmap, dpi: Int, chromaThreshold: Int = ColorDetector.chromaThreshold) -> Int {
        let f = max(2, Int((Double(dpi) / 25).rounded()))
        let small = bmp.downscaled(by: f)
        var n = 0
        small.pixels.withUnsafeBufferPointer { px in
            var i = 0
            while i < px.count {
                let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                if max(r, g, b) - min(r, g, b) > chromaThreshold { n += 1 }
                i += 4
            }
        }
        return n
    }

    public static func hasColor(
        _ bmp: Bitmap, dpi: Int, chromaThreshold: Int = ColorDetector.chromaThreshold,
        minColorPixels: Int = ColorDetector.minColorPixels
    ) -> Bool {
        colorPixelCount(in: bmp, dpi: dpi, chromaThreshold: chromaThreshold) >= minColorPixels
    }

    /// Packs the page as 1 bit per pixel (1 = white, rows padded to whole bytes).
    public static func bilevel(_ bmp: Bitmap, blackBelow: Int = ColorDetector.blackBelow) -> Data {
        let rowBytes = (bmp.width + 7) / 8
        var out = [UInt8](repeating: 0, count: rowBytes * bmp.height)
        bmp.pixels.withUnsafeBufferPointer { px in
            for y in 0..<bmp.height {
                var i = y * bmp.width * 4
                for x in 0..<bmp.width {
                    let l = (Int(px[i]) * 77 + Int(px[i + 1]) * 151 + Int(px[i + 2]) * 28) >> 8
                    if l >= blackBelow { out[y * rowBytes + (x >> 3)] |= UInt8(0x80 >> (x & 7)) }
                    i += 4
                }
            }
        }
        return Data(out)
    }
}
