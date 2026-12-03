import CoreGraphics
import Foundation
import Testing
@testable import AuraCore

struct LaserLineTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    /// Real laser frame (T3/T4 in a book, 2026-12-03), downscaled to 960x540.
    @Test func findsThreeLinesInRealFrame() throws {
        let bmp = try Bitmap.load(Self.fixtures.appendingPathComponent("laser-t3t4-960.jpg"))
        let scan = try #require(LaserLines.detect(bmp))
        #expect(scan.lines.count == 3)
        // baselines on the mat: near-horizontal and in order
        #expect(scan.baselines.allSatisfy { abs($0.slope) < 0.01 })
        let ys = scan.baselines.map { $0.intercept }
        #expect(ys == ys.sorted())
        // the pages rise up to ~62 px (124 px in the 1920 frame); the mat stays at 0
        let dmax = (0..<3).map { scan.displacement($0).max() ?? 0 }
        #expect(dmax.allSatisfy { $0 > 35 && $0 < 80 })
        #expect(scan.displacement(1)[10] < 2)
        #expect(LaserLines.redPixelCount(bmp) > 300)
    }

    /// Synthetic: white page on black, three red lines with a bump of 30 px over the page.
    static func synthetic(width w: Int = 800, height h: Int = 600, bump: Double = 30) -> Bitmap {
        var px = [UInt8](repeating: 20, count: w * h * 4)
        for y in 60..<540 { for x in 150..<650 { let i = (y * w + x) * 4; px[i] = 235; px[i + 1] = 235; px[i + 2] = 235 } }
        for base in [150.0, 300.0, 450.0] {
            for x in 0..<w {
                var y = base
                if x >= 150 && x < 650 { y -= bump * sin(Double.pi * Double(x - 150) / 500) }
                for dy in -1...1 {
                    let i = (Int(y.rounded()) + dy) * w * 4 + x * 4
                    px[i] = 255; px[i + 1] = 30; px[i + 2] = 40
                }
            }
        }
        return Bitmap(width: w, height: h, pixels: px)
    }

    /// The synthetic frame is 4:3 but its lines are not the Aura's: find the mat lines in it.
    static let detected: AuraGeometry = { var g = AuraGeometry(); g.matBaselines = nil; return g }()

    @Test func calibratedMatLinesScaleAndTurn() throws {
        let g = AuraGeometry()
        let b = try #require(g.baselines(width: 768, height: 576))
        #expect(abs(b[0].intercept - 429.7 / 2) < 0.01 && abs(b[0].slope - 0.00402) < 1e-6)
        #expect(g.baselines(width: 1920, height: 1080) == nil)
        // turned 2°: a point on the mat line, turned like the frame, lies on the turned line
        let t = try #require(g.baselines(width: 1536, height: 1152, rotatedBy: 2))
        let a = 2 * Double.pi / 180, (x, y) = (300.0, 0.00402 * 300 + 429.7), (sx, sy) = (x - 768, y - 576)
        let (tx, ty) = (sx * cos(a) + sy * sin(a) + 768, -sx * sin(a) + sy * cos(a) + 576)
        #expect(abs(t[0].slope * tx + t[0].intercept - ty) < 0.01)
    }

    @Test func syntheticBumpIsMeasured() throws {
        let scan = try #require(LaserLines.detect(Self.synthetic()))
        #expect(scan.lines.count == 3)
        for i in 0..<3 {
            let d = scan.displacement(i)
            #expect(abs(d[400] - 30) < 2)
            #expect(d[50] < 1)
        }
    }

    @Test func flatteningUnrollsTheBump() throws {
        let frame = Self.synthetic(bump: 40)
        let f = try #require(BookFlattener.flatten(still: frame, laserFrame: frame, geometry: Self.detected))
        // the unrolled page is wider than the projected one
        #expect(f.image.width > frame.width)
        #expect(f.maxHeightMM > 5)
    }
}

struct PageProcessingTests {
    /// Black mat with a white quadrilateral.
    static func sheet(corners: [(Int, Int)], w: Int = 600, h: Int = 450) -> Bitmap {
        var px = [UInt8](repeating: 15, count: w * h * 4)
        func inside(_ x: Int, _ y: Int) -> Bool {
            var s = 0
            for k in 0..<4 {
                let (x0, y0) = corners[k], (x1, y1) = corners[(k + 1) % 4]
                let c = (x1 - x0) * (y - y0) - (y1 - y0) * (x - x0)
                s += c >= 0 ? 1 : -1
            }
            return abs(s) == 4
        }
        for y in 0..<h { for x in 0..<w where inside(x, y) { let i = (y * w + x) * 4; px[i] = 240; px[i + 1] = 240; px[i + 2] = 240 } }
        return Bitmap(width: w, height: h, pixels: px)
    }

    @Test func findsSheetCorners() throws {
        let c = [(100, 60), (500, 80), (480, 400), (120, 380)]
        let bmp = Self.sheet(corners: c)
        let found = try #require(PageProcessing.sheetCorners(bmp))
        for (p, q) in zip(found, c) {
            #expect(abs(Double(p.x) - Double(q.0)) < 10 && abs(Double(p.y) - Double(q.1)) < 10)
        }
        let img = try #require(PageProcessing.straightenSheet(bmp.cgImage()!, corners: found))
        // CoreImage sizes the output from the longer edges
        #expect(img.width > 360 && img.width < 420 && img.height > 300 && img.height < 360, "\(img.width)x\(img.height)")
    }

    @Test func removesFingerAtEdgeButKeepsPatch() throws {
        let w = 400, h = 500
        var px = [UInt8](repeating: 240, count: w * h * 4)
        // a skin-coloured finger (half ellipse) from the left edge
        for y in 200..<240 { for x in 0..<80 where Double(x * x) / 6400 + Double((y - 220) * (y - 220)) / 400 < 1 {
            let i = (y * w + x) * 4; px[i] = 210; px[i + 1] = 160; px[i + 2] = 130
        } }
        // a printed yellow rectangle near the right edge
        for y in 300..<360 { for x in 300..<380 { let i = (y * w + x) * 4; px[i] = 240; px[i + 1] = 230; px[i + 2] = 60 } }
        var bmp = Bitmap(width: w, height: h, pixels: px)
        let n = PageProcessing.removeFingers(&bmp)
        #expect(n > 1000)
        #expect(bmp.luma(at: (220 * w + 20) * 4) > 200)     // finger gone
        #expect(bmp.pixels[(330 * w + 340) * 4 + 2] < 100)   // patch kept (still yellow)
    }

    @Test func splitsSpreadAtGutter() throws {
        let w = 800, h = 500
        var px = [UInt8](repeating: 15, count: w * h * 4)
        for y in 50..<450 { for x in 100..<700 where abs(x - 400) > 3 {
            let i = (y * w + x) * 4; px[i] = 235; px[i + 1] = 235; px[i + 2] = 235
        } }
        let pages = PageProcessing.splitSpread(Bitmap(width: w, height: h, pixels: px), gutterX: 400)
        #expect(pages.count == 2)
        #expect(pages.allSatisfy { abs($0.width - 297) < 10 && abs($0.height - 400) < 10 })
    }
}

struct FingerMergeTests {
    /// Page with dark text-like blocks on a black mat, shifted by (dx, dy), with a skin-coloured finger at `fingerY`.
    static func shot(dx: Int, dy: Int, fingerY: Int?, w: Int = 900, h: Int = 700) -> Bitmap {
        var px = [UInt8](repeating: 15, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let u = x - dx, v = y - dy   // page coordinates
            guard u >= 150, u < 750, v >= 60, v < 640 else { continue }
            // deterministic "text": blocks on a grid
            let ink = (v % 24 < 9) && ((u / 7 * 31 + v / 24 * 17) % 5 != 0) && u > 190 && u < 710
            let i = (y * w + x) * 4
            let c: UInt8 = ink ? 40 : 235
            px[i] = c; px[i + 1] = c; px[i + 2] = c
        } }
        if let fy = fingerY {
            for y in (fy - 30)..<(fy + 30) { for x in 0..<260 where Double((x - 60) * (x - 60)) / 40000 + Double((y - fy) * (y - fy)) / 900 < 1 {
                let i = (y * w + x) * 4; px[i] = 205; px[i + 1] = 150; px[i + 2] = 120
            } }
        }
        return Bitmap(width: w, height: h, pixels: px)
    }

    @Test func secondShotFillsTheFinger() throws {
        let a = Self.shot(dx: 0, dy: 0, fingerY: 250)
        let b = Self.shot(dx: 5, dy: 3, fingerY: 480)
        let clean = Self.shot(dx: 0, dy: 0, fingerY: nil)
        let r = try #require(FingerMerge.merge(primary: a, secondary: b))
        #expect(r.replaced > 3000)
        // under the finger the result matches the clean page
        var diff = 0, n = 0
        for y in 230..<270 { for x in 160..<240 {
            diff += abs(r.image.luma(at: (y * 900 + x) * 4) - clean.luma(at: (y * 900 + x) * 4)); n += 1
        } }
        #expect(Double(diff) / Double(n) < 20, "mean diff \(Double(diff) / Double(n))")
        // the second shot's finger did not come in
        #expect(r.image.luma(at: (480 * 900 + 200) * 4) == a.luma(at: (480 * 900 + 200) * 4))
    }
}

struct RedPrintingTests {
    /// The synthetic page without the laser, with optional red print on the middle line and a hand-sized skin blob.
    static func clean(redPrint: Bool, hand: Bool) -> Bitmap {
        let w = 800, h = 600
        var px = [UInt8](repeating: 20, count: w * h * 4)
        for y in 60..<540 { for x in 150..<650 { let i = (y * w + x) * 4; px[i] = 235; px[i + 1] = 235; px[i + 2] = 235 } }
        if redPrint {   // red words just above the middle line
            for y in 265..<275 { for x in 300..<500 where (x / 12) % 2 == 0 { let i = (y * w + x) * 4; px[i] = 200; px[i + 1] = 30; px[i + 2] = 40 } }
        }
        if hand {       // shadowed skin with some deep-red pixels, across the bottom line
            for y in 380..<520 { for x in 0..<240 {
                let i = (y * w + x) * 4
                let deep = (x + y) % 9 == 0
                px[i] = deep ? 170 : 200; px[i + 1] = deep ? 80 : 140; px[i + 2] = deep ? 70 : 110
            } }
        }
        return Bitmap(width: w, height: h, pixels: px)
    }

    @Test func warnsOnRedPrintButNotOnHands() throws {
        let scan = try #require(LaserLines.detect(LaserLineTests.synthetic()))
        let limit = ScanProcessor.redPrintingLimit
        #expect(LaserLines.redPrintingNearLines(clean: Self.clean(redPrint: false, hand: false), scan: scan) == 0)
        #expect(LaserLines.redPrintingNearLines(clean: Self.clean(redPrint: true, hand: false), scan: scan) >= limit)
        #expect(LaserLines.redPrintingNearLines(clean: Self.clean(redPrint: false, hand: true), scan: scan) < limit)
    }
}

struct LaserChainTests {
    /// The middle line is hidden over x 380-440 and a red outline sits 40 px above it there: the line must bridge
    /// the gap instead of following the outline (magazine illustration, 2026-12-03).
    @Test func lineIgnoresRedDetour() throws {
        var bmp = LaserLineTests.synthetic()
        let w = bmp.width
        func y(_ x: Int) -> Double { 300 - 30 * sin(Double.pi * Double(x - 150) / 500) }
        for x in 380..<440 {
            for yy in Int(y(x)) - 3...Int(y(x)) + 3 { let i = (yy * w + x) * 4; bmp.pixels[i] = 235; bmp.pixels[i + 1] = 235; bmp.pixels[i + 2] = 235 }
            for yy in Int(y(x)) - 41...Int(y(x)) - 39 { let i = (yy * w + x) * 4; bmp.pixels[i] = 255; bmp.pixels[i + 1] = 30; bmp.pixels[i + 2] = 40 }
        }
        let scan = try #require(LaserLines.detect(bmp))
        #expect(scan.lines.count == 3)
        #expect(abs(scan.lines[1][410] - y(410)) < 4, "line at \(scan.lines[1][410]), laser at \(y(410))")
        #expect(scan.measured[1][410] == false)
    }

    /// Red print that is also in the still (the scene without the laser) is left out of the search.
    @Test func printMaskLeavesOutRedPrint() throws {
        var frame = LaserLineTests.synthetic(), still = LaserLineTests.synthetic(bump: 0)
        let w = frame.width
        // remove the laser from the "still": plain page and mat
        for i in stride(from: 0, to: still.pixels.count, by: 4) where still.pixels[i] == 255 && still.pixels[i + 1] == 30 {
            let x = (i / 4) % w, inside = x >= 150 && x < 650
            still.pixels[i] = inside ? 235 : 20; still.pixels[i + 1] = inside ? 235 : 20; still.pixels[i + 2] = inside ? 235 : 20
        }
        // a red word on the page in both pictures, between the lines
        for yy in 215..<222 { for x in 300..<500 {
            for b in [0, 1] { let i = (yy * w + x) * 4; if b == 0 { frame.pixels[i] = 200; frame.pixels[i + 1] = 30; frame.pixels[i + 2] = 40 } else { still.pixels[i] = 200; still.pixels[i + 1] = 30; still.pixels[i + 2] = 40 } }
        } }
        let ignore = LaserLines.printMask(reference: still)
        let withPrint = LaserLines.segments(frame).count, without = LaserLines.segments(frame, ignore: ignore).count
        #expect(without < withPrint)
    }
}

struct BookModeSheetTests {
    /// A flat sheet in book mode (straight laser lines, no gutter) stays one page.
    @Test func flatSheetIsNotSplit() throws {
        let frame = LaserLineTests.synthetic(bump: 0)
        let img = try #require(frame.cgImage())
        var o = ScanProcessor.Options(); o.removeFingers = false; o.deskew = false
        let out = try ScanProcessor.process(still: img, laserFrame: img, mode: .book, options: o)
        #expect(out.pages.count == 1, "\(out.notes)")
        #expect(out.warnings.isEmpty)
    }

    /// Raw mode returns the photo unchanged, also with a second shot.
    @Test func rawModeKeepsThePhoto() throws {
        let frame = LaserLineTests.synthetic(bump: 0)
        let img = try #require(frame.cgImage())
        let out = try ScanProcessor.process(still: img, secondStill: img, laserFrame: img, mode: .raw, options: .init())
        #expect(out.pages.count == 1)
        #expect(out.pages[0].width == frame.width && out.pages[0].pixels == frame.pixels)
    }
}

struct TextLineTests {
    /// Twelve lines of block "letters" along a tilted, bowed curve: the correction maps each level output row back
    /// onto its curve.
    @Test func bowedLinesAreStraightened() throws {
        let W = 1200, H = 1600
        var px = [UInt8](repeating: 245, count: W * H * 4)
        func curve(_ i: Int, _ x: Double) -> Double { 200 + 100 * Double(i) + 0.02 * (x - 600) + 3e-5 * (x - 600) * (x - 600) }
        for i in 0..<12 {
            var x = 150
            var k = 0
            while x < 1050 {
                let base = Int(curve(i, Double(x + 6)).rounded())
                for xx in x..<(x + 12) { for y in (base - 16)...base { let o = (y * W + xx) * 4; px[o] = 20; px[o + 1] = 20; px[o + 2] = 20 } }
                k += 1
                x += k % 5 == 0 ? 30 : 16
            }
        }
        let b = Bitmap(width: W, height: H, pixels: px)
        let found = TextLines.detect(b)
        #expect(found.count == 12)
        let corr = try #require(TextLines.fit(found, width: W, height: H))
        // a level row through the middle of a line maps onto the curve (85th-percentile ink is ~3 px above the base)
        for (i, l) in found.sorted(by: { $0.meanY < $1.meanY }).enumerated() {
            for x in stride(from: 200.0, through: 1000, by: 100) {
                let (sx, sy) = corr.apply(Float(x), Float(l.meanY))
                #expect(abs(Double(sy) - (curve(i, Double(sx)) - 2.5)) < 2.5, "line \(i) x \(x): \(sy) vs \(curve(i, Double(sx)))")
                #expect(abs(Double(sx) - x) < 2)
            }
        }
    }
}

struct CueTests {
    /// Without text, a marked horizontal curve becomes level and a marked vertical curve upright.
    @Test func cuesStraightenRowsAndColumns() throws {
        let W = 1000, H = 1400
        let row = stride(from: 100.0, through: 900, by: 50).map { SIMD2($0, 600 + 0.03 * ($0 - 500) + 4e-5 * ($0 - 500) * ($0 - 500)) }
        let col = stride(from: 200.0, through: 1200, by: 50).map { SIMD2(300 + 0.02 * ($0 - 700), $0) }
        let corr = try #require(TextLines.fit([], cues: [row, col], width: W, height: H))
        #expect(corr.cueCount == 2 && corr.lineCount == 0)
        let meanY = row.map(\.y).reduce(0, +) / Double(row.count)
        for p in row where p.x > 150 && p.x < 850 {
            let (_, sy) = corr.apply(Float(p.x), Float(meanY))
            #expect(abs(Double(sy) - p.y) < 1.5, "row x \(p.x): \(sy) vs \(p.y)")
        }
        let meanX = col.map(\.x).reduce(0, +) / Double(col.count)
        for p in col where p.y > 250 && p.y < 1150 {
            let (sx, _) = corr.apply(Float(meanX), Float(p.y))
            #expect(abs(Double(sx) - p.x) < 1.5, "col y \(p.y): \(sx) vs \(p.x)")
        }
    }
}

struct PageEdgeTests {
    /// The laser is not seen over the last 60 columns of the page: the height continues its trend to the page edge
    /// instead of ramping down to the mat (that ramp stretched T4's text, 2026-12-03).
    @Test func unseenEdgeContinuesTheTrend() {
        let w = 400, h = 300, base = 250.0
        // page from x 50 to 349 (mask rows 0...299); height falls gently towards the right edge
        var mask = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 50..<350 { mask[y * w + x] = 1 } }
        let trueD = { (x: Int) in 60.0 - 0.05 * Double(x - 50) }
        var line = [Double](repeating: base, count: w), meas = [Bool](repeating: true, count: w)
        for x in 50..<350 { line[x] = base - trueD(x) }
        // unseen 290...349: the detector bridged the gap straight to the mat at 350
        for x in 290..<350 {
            meas[x] = false
            let t = Double(x - 289) / 61
            line[x] = (base - trueD(289)) * (1 - t) + base * t
        }
        var scan = LaserScan(width: w, height: h, lines: [line], baselines: [(0, base)])
        scan.measured = [meas]
        let (d, _) = BookFlattener.extendToPageEdges(scan: scan, line: 0, mask: mask)
        for x in stride(from: 290, to: 350, by: 10) { #expect(abs(d[x] - trueD(x)) < 1, "x \(x): \(d[x]) vs \(trueD(x))") }
        #expect(d[380] == 0)
    }
}
