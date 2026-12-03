import CoreGraphics
import Foundation
import simd
import Vision

/// Two-shot finger removal: the same page is captured twice with the fingers at different places. The second shot is
/// aligned to the first (homography from Vision, with hands blacked out), and wherever the first shot shows a finger
/// and the second shows none, the second shot's pixels are used. Fingers that cover the same spot in both shots are
/// left for the single-shot fill (`PageProcessing.removeFingers`).
public enum FingerMerge {
    public struct Result: Sendable {
        public var image: Bitmap
        /// Pixels taken from the second shot.
        public var replaced: Int
        /// Finger pixels of the first shot that are covered in the second one too.
        public var remaining: Int
    }

    /// Maps a pixel of the first shot (x, y) to the second shot.
    public struct Homography: Sendable {
        public var m: simd_double3x3
        public func apply(_ x: Double, _ y: Double) -> (Double, Double) {
            let v = m * simd_double3(x, y, 1)
            return (v.x / v.z, v.y / v.z)
        }
    }

    // MARK: Registration

    /// Small copy (box average, integer factor) with finger colours set to black, so moving hands do not pull the fit.
    static func registrationCopy(_ b: Bitmap, factor f: Int) -> Bitmap {
        let w = b.width / f, h = b.height / f
        var px = [UInt8](repeating: 255, count: w * h * 4)
        b.pixels.withUnsafeBufferPointer { p in
            for y in 0..<h { for x in 0..<w {
                var r = 0, g = 0, bl = 0
                for dy in 0..<f { for dx in 0..<f {
                    let i = ((y * f + dy) * b.width + x * f + dx) * 4
                    r += Int(p[i]); g += Int(p[i + 1]); bl += Int(p[i + 2])
                } }
                let n = f * f
                r /= n; g /= n; bl /= n
                let d = (y * w + x) * 4
                if PageProcessing.isFinger(r, g, bl) { r = 0; g = 0; bl = 0 }
                px[d] = UInt8(r); px[d + 1] = UInt8(g); px[d + 2] = UInt8(bl)
            } }
        }
        return Bitmap(width: w, height: h, pixels: px)
    }

    /// Mean absolute grey difference between `a` and `b` mapped through `h` (non-black pixels of `a` only).
    static func alignmentError(_ a: Bitmap, _ b: Bitmap, _ h: Homography) -> Double {
        var sum = 0.0, n = 0
        for y in stride(from: 0, to: a.height, by: 3) { for x in stride(from: 0, to: a.width, by: 3) {
            let ia = (y * a.width + x) * 4
            let la = a.luma(at: ia)
            let (bx, by) = h.apply(Double(x), Double(y))
            let xi = Int(bx.rounded()), yi = Int(by.rounded())
            guard xi >= 0, yi >= 0, xi < b.width, yi < b.height else { continue }
            let lb = b.luma(at: (yi * b.width + xi) * 4)
            if la < 8 || lb < 8 { continue }   // hands (blacked out)
            sum += Double(abs(la - lb)); n += 1
        }}
        return n < (a.width * a.height) / 90 ? .infinity : sum / Double(n)
    }

    /// Homography from the first shot to the second, in full-resolution pixels. Vision's matrix convention is checked
    /// against the images (direction, y flip, row/column order): the candidate with the smallest difference wins.
    public static func register(_ a: Bitmap, _ b: Bitmap, maxSide: Int = 1200) -> Homography? {
        let f = max(1, max(a.width, a.height) / maxSide)
        let sa = registrationCopy(a, factor: f), sb = registrationCopy(b, factor: f)
        var candidates = [simd_double3x3(1)]
        if let ca = sa.cgImage(), let cb = sb.cgImage() {
            let req = VNHomographicImageRegistrationRequest(targetedCGImage: cb, options: [:])
            if (try? VNImageRequestHandler(cgImage: ca, options: [:]).perform([req])) != nil,
               let obs = req.results?.first as? VNImageHomographicAlignmentObservation {
                let wf = obs.warpTransform
                let m = simd_double3x3(columns: (simd_double3(wf.columns.0), simd_double3(wf.columns.1), simd_double3(wf.columns.2)))
                let flip = simd_double3x3(rows: [simd_double3(1, 0, 0), simd_double3(0, -1, Double(sa.height)), simd_double3(0, 0, 1)])
                for base in [m, m.transpose] where abs(base.determinant) > 1e-9 {
                    for h in [base, base.inverse] { candidates.append(h); candidates.append(flip * h * flip) }
                }
            }
        }
        let scored = candidates.map { ($0, alignmentError(sa, sb, Homography(m: $0))) }
        guard let best = scored.min(by: { $0.1 < $1.1 }), best.1.isFinite else { return nil }
        let s = simd_double3x3(diagonal: simd_double3(Double(f), Double(f), 1))
        return Homography(m: s * best.0 * s.inverse)
    }

    // MARK: Merge

    /// Finger mask: finger colours, closed, components larger than `minArea`, dilated by `grow` (covers shadows).
    static func fingerMask(_ b: Bitmap, grow: Int) -> [UInt8] {
        let w = b.width, h = b.height
        var m = [UInt8](repeating: 0, count: w * h)
        b.pixels.withUnsafeBufferPointer { p in
            for i in 0..<(w * h) where PageProcessing.isFinger(Int(p[i * 4]), Int(p[i * 4 + 1]), Int(p[i * 4 + 2])) { m[i] = 1 }
        }
        m = Morphology.close(m, w, h, radius: 3)
        // drop specks (printed text in warm colours)
        let minArea = (w * h) / 5000
        var seen = [UInt8](repeating: 0, count: w * h)
        var stack: [Int] = []
        var spans: [[Int]] = []
        for s in 0..<(w * h) where m[s] == 1 && seen[s] == 0 {
            var pts: [Int] = []
            seen[s] = 1; stack.append(s)
            while let p = stack.popLast() {
                pts.append(p)
                let x = p % w
                for q in [x > 0 ? p - 1 : -1, x < w - 1 ? p + 1 : -1, p - w, p + w] where q >= 0 && q < w * h {
                    if m[q] == 1 && seen[q] == 0 { seen[q] = 1; stack.append(q) }
                }
            }
            if pts.count < minArea { for p in pts { m[p] = 0 }; continue }
            spans.append(pts)
        }
        // fill each finger's row and column spans: covers the black-and-white pattern on finger cots
        for pts in spans {
            var rowMin = [Int: Int](), rowMax = [Int: Int](), colMin = [Int: Int](), colMax = [Int: Int]()
            for p in pts {
                let x = p % w, y = p / w
                rowMin[y] = min(rowMin[y] ?? x, x); rowMax[y] = max(rowMax[y] ?? x, x)
                colMin[x] = min(colMin[x] ?? y, y); colMax[x] = max(colMax[x] ?? y, y)
            }
            for (y, a) in rowMin { for x in a...rowMax[y]! { m[y * w + x] = 1 } }
            for (x, a) in colMin { for y in a...colMax[x]! { m[y * w + x] = 1 } }
        }
        return Morphology.dilate(m, w, h, radius: grow)
    }

    /// Fills the first shot's fingers from the second shot. Returns nil when the shots cannot be aligned.
    public static func merge(primary a: Bitmap, secondary b: Bitmap) -> Result? {
        guard let hom = register(a, b) else { return nil }
        let w = a.width, h = a.height
        let grow = max(4, w / 150)
        let ma = fingerMask(a, grow: grow), mb = fingerMask(b, grow: grow)
        // brightness of the second shot relative to the first (lamp and exposure may differ slightly)
        var ra: [Int] = [], rb: [Int] = []
        for y in stride(from: 0, to: h, by: 16) { for x in stride(from: 0, to: w, by: 16) where ma[y * w + x] == 0 {
            let (bx, by) = hom.apply(Double(x), Double(y))
            let xi = Int(bx), yi = Int(by)
            guard xi >= 0, yi >= 0, xi < b.width, yi < b.height, mb[yi * b.width + xi] == 0 else { continue }
            let la = a.luma(at: (y * w + x) * 4), lb = b.luma(at: (yi * b.width + xi) * 4)
            if la > 100 && lb > 100 { ra.append(la); rb.append(lb) }
        }}
        ra.sort(); rb.sort()
        let gain: Float = ra.isEmpty ? 1 : max(0.8, min(1.25, Float(ra[ra.count / 2]) / Float(max(1, rb[rb.count / 2]))))

        // where to take the second shot: finger in a, no finger in b
        var take = [Float](repeating: 0, count: w * h)
        var remaining = 0
        for y in 0..<h { for x in 0..<w where ma[y * w + x] == 1 {
            let (bx, by) = hom.apply(Double(x), Double(y))
            let xi = Int(bx), yi = Int(by)
            if xi >= 0, yi >= 0, xi < b.width - 1, yi < b.height - 1, mb[yi * b.width + xi] == 0 { take[y * w + x] = 1 }
            else { remaining += 1 }
        }}
        // feathered edge: full replacement inside, blend over `grow / 2` at the border
        let soft = BookFlattener.boxBlur(take, w, h, radius: max(2, grow / 2))
        var out = a
        var replaced = 0
        b.pixels.withUnsafeBufferPointer { src in
            out.pixels.withUnsafeMutableBufferPointer { dst in
                var tmp = [UInt8](repeating: 0, count: 4)
                tmp.withUnsafeMutableBufferPointer { t in
                    for y in 0..<h { for x in 0..<w {
                        let i = y * w + x
                        let alpha = min(1, soft[i] * 2)
                        guard alpha > 0.01 else { continue }
                        let (bx, by) = hom.apply(Double(x), Double(y))
                        let xi = Int(bx), yi = Int(by)
                        guard xi >= 0, yi >= 0, xi < b.width - 1, yi < b.height - 1, mb[yi * b.width + xi] == 0 else { continue }
                        t[0] = 0; t[1] = 0; t[2] = 0
                        BookFlattener.sample(src, b.width, b.height, bx, by, t, 0)
                        let o = i * 4
                        for c in 0..<3 {
                            let v = min(255, Float(t[c]) * gain)
                            dst[o + c] = UInt8((Float(dst[o + c]) * (1 - alpha) + v * alpha).rounded())
                        }
                        if take[i] > 0 { replaced += 1 }
                    }}
                }
            }
        }
        return Result(image: out, replaced: replaced, remaining: remaining)
    }
}
