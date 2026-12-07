import Foundation
import Testing
@testable import AuraCore

/// Regressions from the 2026-12-07 scanner session: a magazine spread with orange and blue artwork, and two shots
/// with hands (docs-dev/flattening.md, "Colored print").
struct ColoredPrintTests {
    static func image(_ w: Int, _ h: Int, _ color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> Bitmap {
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let c = color(x, y), i = (y * w + x) * 4
            px[i] = c.0; px[i + 1] = c.1; px[i + 2] = c.2
        } }
        return Bitmap(width: w, height: h, pixels: px)
    }

    static func rgb(_ b: Bitmap, _ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * b.width + x) * 4
        return (Int(b.pixels[i]), Int(b.pixels[i + 1]), Int(b.pixels[i + 2]))
    }

    /// The laser frame is darker and more saturated than the laser-off frame (orange 166,76,26 -> 166,36,2):
    /// orange print must drop out, the laser on paper must stay.
    @Test func laserAddedKeepsOnlyTheLaser() {
        let w = 240, h = 160
        let orange = { (x: Int, y: Int) in x >= 120 && y >= 40 && y < 120 }
        let clean = Self.image(w, h) { x, y in orange(x, y) ? (166, 76, 26) : (180, 180, 180) }
        let laser = Self.image(w, h) { x, y in
            if y == 80 { return (250, 40, 40) }                       // the laser line, all across
            return orange(x, y) ? (166, 36, 2) : (140, 140, 140)      // other camera settings
        }
        let only = LaserLines.laserAdded(laser: laser, clean: clean)
        #expect(Self.rgb(only, 180, 60) == (128, 128, 128))            // orange print left out
        #expect(Self.rgb(only, 40, 60) == (128, 128, 128))             // paper left out
        #expect(Self.rgb(only, 40, 80) == (250, 40, 40))               // laser on paper kept
        // across saturated orange the laser adds little redness (17 here, below 40): it drops out and the line is
        // interpolated there, as in the real scan
        #expect(Self.rgb(only, 180, 80) == (128, 128, 128))
    }

    @Test func skinMaskTakesHandsNotOrangePrint() {
        let w = 120, h = 60
        let ref = Self.image(w, h) { x, _ in x < 40 ? (210, 160, 130) : x < 80 ? (240, 120, 30) : (230, 230, 230) }
        let m = LaserLines.skinMask(reference: ref, grow: 0)
        #expect(m[30 * w + 20] == 1)    // skin, saturation 0.38
        #expect(m[30 * w + 60] == 0)    // orange print, saturation 0.88
        #expect(m[30 * w + 100] == 0)   // paper
    }

    /// A saturated blue page on the black mat is paper too (luma said mat and cut it off).
    @Test func paperBoundsKeepABluePage() throws {
        let w = 400, h = 300
        let bmp = Self.image(w, h) { x, y in
            guard y >= 30, y < 270, x >= 40, x < 360 else { return (12, 12, 14) }   // mat
            return x < 200 ? (60, 40, 200) : (235, 235, 235)                       // blue page, white page
        }
        let b = try #require(PageProcessing.paperBounds(bmp))
        #expect(b.x <= 44 && b.x + b.width >= 356)
    }

    /// Orange artwork reaching the page edge (14-16 % of the page) is not a hand.
    @Test func largeWarmArtworkIsNotAFinger() {
        let w = 300, h = 400
        var bmp = Self.image(w, h) { x, y in
            // an orange area from the left edge, not a rectangle (a cut-out corner)
            if x < 150 && y >= 100 && y < 300 && !(x > 100 && y > 250) { return (240, 120, 30) }
            return (235, 235, 235)
        }
        PageProcessing.removeFingers(&bmp)
        #expect(Self.rgb(bmp, 20, 200) == (240, 120, 30))
    }

    /// A finger on a blue margin is filled with blue, not with the row's paper white.
    @Test func fingerOnColoredMarginFilledWithItsSurroundings() {
        let w = 400, h = 500
        var bmp = Self.image(w, h) { x, y in
            if x < 70 && Double(x * x) / 4900 + Double((y - 220) * (y - 220)) / 400 < 1 { return (210, 160, 130) }  // finger
            return x < 120 ? (60, 40, 200) : (240, 240, 240)   // blue margin, white page
        }
        let n = PageProcessing.removeFingers(&bmp)
        #expect(n > 500)
        let (r, g, b) = Self.rgb(bmp, 20, 220)
        #expect(b > 150 && r < 120 && g < 120)
    }

    /// Laser lines that make no sense (a 190 px lift: 140 mm) give no flattening instead of a gigantic image.
    @Test func implausibleHeightsAreRejected() {
        let w = 400, h = 300
        let bases: [Double] = [180, 230, 280]
        let lines = bases.map { base in (0..<w).map { x -> Double in
            base - 190 * sin(Double(x) / Double(w - 1) * .pi)
        } }
        let scan = LaserScan(width: w, height: h, lines: lines, baselines: bases.map { (0, $0) },
                             measured: bases.map { _ in [Bool](repeating: true, count: w) })
        let still = Bitmap(width: 1600, height: 1200, pixels: [UInt8](repeating: 230, count: 1600 * 1200 * 4))
        let r = BookFlattener.flatten(still: still, scan: scan, pageMask: [UInt8](repeating: 1, count: w * h),
                                      mapping: FrameMapping(preview: (w, h), still: (1600, 1200)), geometry: AuraGeometry())
        #expect(r == nil)
    }
}
