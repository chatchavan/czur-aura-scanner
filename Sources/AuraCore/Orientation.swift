import Foundation

extension Bitmap {
    /// Rotated clockwise by `turns` * 90 degrees.
    public func rotated(clockwiseQuarterTurns turns: Int) -> Bitmap {
        let k = ((turns % 4) + 4) % 4
        if k == 0 { return self }
        let w = width, h = height
        let (nw, nh) = k == 2 ? (w, h) : (h, w)
        var out = [UInt8](repeating: 0, count: nw * nh * 4)
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h {
                    for x in 0..<w {
                        let (nx, ny): (Int, Int)
                        switch k {
                        case 1: (nx, ny) = (h - 1 - y, x)
                        case 2: (nx, ny) = (w - 1 - x, h - 1 - y)
                        default: (nx, ny) = (y, w - 1 - x)
                        }
                        let s = (y * w + x) * 4, d = (ny * nw + nx) * 4
                        dst[d] = src[s]; dst[d + 1] = src[s + 1]; dst[d + 2] = src[s + 2]; dst[d + 3] = src[s + 3]
                    }
                }
            }
        }
        return Bitmap(width: nw, height: nh, pixels: out)
    }

    /// Box-averaged copy reduced by an integer factor.
    public func downscaled(by f: Int) -> Bitmap {
        guard f > 1 else { return self }
        let nw = width / f, nh = height / f
        var out = [UInt8](repeating: 255, count: nw * nh * 4)
        pixels.withUnsafeBufferPointer { src in
            for y in 0..<nh {
                for x in 0..<nw {
                    var r = 0, g = 0, b = 0
                    for yy in 0..<f {
                        var i = (((y * f + yy) * width) + x * f) * 4
                        for _ in 0..<f { r += Int(src[i]); g += Int(src[i + 1]); b += Int(src[i + 2]); i += 4 }
                    }
                    let d = (y * nw + x) * 4, n = f * f
                    out[d] = UInt8(r / n); out[d + 1] = UInt8(g / n); out[d + 2] = UInt8(b / n)
                }
            }
        }
        return Bitmap(width: nw, height: nh, pixels: out)
    }
}

/// Finds how many clockwise quarter turns make the text upright.
///
/// Vision reads text in any orientation with the same confidence, but it also returns each line's corner points, and
/// the bottom edge (bottom-left to bottom-right) points the way the text runs. Every line votes for the turn that makes
/// it run left to right, weighted by its number of characters; the majority wins (a landscape table on a portrait page
/// follows its main text). A page is left alone when the evidence is weak: fewer than `minCharacters` characters in
/// lines of at least `minLineCharacters`, or a winner with less than `minShare` of the votes. A wrong turn is worse
/// than none. (The first version followed Vision's reading order and turned short title blocks upside down; see
/// Sample/orientation/README.md.)
public enum OrientationDetector {
    public static let minLineCharacters = 3
    public static let minCharacters = 12
    public static let minShare = 0.6

    public struct Verdict: Sendable, Equatable {
        /// Clockwise quarter turns that make the text upright (0 when unsure).
        public let turns: Int
        /// Characters voting for each turn 0...3.
        public let votes: [Int]
        public let isSure: Bool
    }

    /// The turn a line asks for: text running at `degrees` needs that many clockwise quarter turns.
    static func turns(forBaseline degrees: Double) -> Int {
        let a = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        switch a {
        case ..<45, 315...: return 0
        case 45..<135: return 1      // reads bottom to top: one clockwise turn
        case 135..<225: return 2
        default: return 3            // reads top to bottom
        }
    }

    public static func verdict(for lines: [OCRLine]) -> Verdict {
        var votes = [0, 0, 0, 0]
        for l in lines {
            let n = l.text.filter { $0.isLetter || $0.isNumber }.count
            guard n >= minLineCharacters else { continue }
            votes[turns(forBaseline: l.baselineDegrees)] += n
        }
        let total = votes.reduce(0, +)
        guard total >= minCharacters, let best = votes.indices.max(by: { votes[$0] < votes[$1] }),
              Double(votes[best]) >= minShare * Double(total)
        else { return Verdict(turns: 0, votes: votes, isSure: false) }
        return Verdict(turns: best, votes: votes, isSure: true)
    }

    public static func verdict(
        for bmp: Bitmap, languages: [String] = TextRecognizer.defaultLanguages, longSide: Int = 1600
    ) -> Verdict {
        let f = max(1, (max(bmp.width, bmp.height) + longSide - 1) / longSide)
        guard let image = bmp.downscaled(by: f).cgImage(gray: true),
              let lines = try? TextRecognizer.recognize(image, languages: languages)
        else { return Verdict(turns: 0, votes: [0, 0, 0, 0], isSure: false) }
        return verdict(for: lines)
    }

    public static func bestQuarterTurns(
        for bmp: Bitmap, languages: [String] = TextRecognizer.defaultLanguages, longSide: Int = 1600
    ) -> Int {
        verdict(for: bmp, languages: languages, longSide: longSide).turns
    }
}
