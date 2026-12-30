import Foundation
import Testing
@testable import AuraCore

/// Booklet spreads that lie almost flat (2026-12-30, docs-dev/flattening.md, "Flat booklets").
struct FlatBookletTests {
    /// A white spread on the black mat, x 200-1000, y 150-750. The fold is a thin grey line from (590, 150) to (610, 750);
    /// a dark box right of it stands for a picture with much stronger edges.
    static func spread(fold: Bool = true, box: Bool = true) -> Bitmap {
        ColoredPrintTests.image(1200, 900) { x, y in
            guard x >= 200, x < 1000, y >= 150, y < 750 else { return (12, 12, 14) }
            if fold, abs(Double(x) - (590 + 20 * Double(y - 150) / 600)) < 4 { return (190, 190, 190) }
            if box, x >= 640, x < 760, y >= 250, y < 500 { return (30, 60, 160) }
            return (235, 235, 235)
        }
    }

    @Test func findsTheFoldNotThePicture() throws {
        let f = try #require(FoldFinder.find(Self.spread()))
        #expect(abs(f.top.x - 590) < 8 && abs(f.bottom.x - 610) < 8)
        #expect(abs(f.top.y - 150) < 8 && abs(f.bottom.y - 750) < 8)
    }

    @Test func aSingleSheetHasNoFold() {
        #expect(FoldFinder.find(Self.spread(fold: false)) == nil)
    }

    @Test func flatSpreadIsCutAtTheFold() throws {
        let img = try #require(Self.spread().cgImage())
        var o = ScanProcessor.Options()
        o.deskew = false   // the box is upright while the fold leans: nothing to level here
        let r = try ScanProcessor.process(still: img, laserFrame: nil, mode: .book, options: o)
        #expect(r.pages.count == 2 && r.shape?.curved == false)
        #expect(r.pages.allSatisfy { abs($0.width - 400) < 25 && abs($0.height - 600) < 15 }, "\(r.pages.map { [$0.width, $0.height] }) \(r.notes)")
        #expect(abs((r.fold?.top.x ?? 0) - 590.0 / 1200) < 0.01)
        // unsplit, and a sheet without a fold: one page
        o.split = false
        #expect(try ScanProcessor.process(still: img, laserFrame: nil, mode: .book, options: o).pages.count == 1)
        let single = try #require(Self.spread(fold: false).cgImage())
        #expect(try ScanProcessor.process(still: single, laserFrame: nil, mode: .book).pages.count == 1)
    }

    /// The placed fold wins, wherever along its line the two ends are.
    @Test func placedFoldIsUsed() throws {
        let img = try #require(Self.spread().cgImage())
        var o = ScanProcessor.Options()
        o.fold = Fold(top: SIMD2(500.0 / 1200, 0.4), bottom: SIMD2(500.0 / 1200, 0.6))
        let r = try ScanProcessor.process(still: img, laserFrame: nil, mode: .book, options: o)
        #expect(r.pages.count == 2)
        #expect(abs(r.pages[0].width - 300) < 12 && abs(r.pages[1].width - 500) < 12)
    }

    @Test func oneStrayLaserLineDoesNotMakeABook() {
        let stray = BookFlattener.Reading(lineHeights: [12, 10, 22], gapShare: 0.39)
        #expect(stray.height == 12 && !stray.consistent)
        let book = BookFlattener.Reading(lineHeights: [50, 46, 38], gapShare: 0.02)
        #expect(book.height == 46 && book.consistent)
    }

    /// Without a valley, or with one far from the fold (between a finger and the page), the fold in the photo counts.
    @Test func gutterFallsBackToTheFold() {
        let w = 1000, h = 40
        let mask = (0..<(w * h)).map { UInt8(($0 % w) >= 100 && ($0 % w) < 900 ? 1 : 0) }
        let ramp = (0..<w).map { $0 < 100 || $0 >= 900 ? 0 : $0 < 500 ? Double($0) / 100 : 9.0 }
        #expect(BookFlattener.gutter(ramp, mask: mask, width: w, height: h, trust: false, fold: 500) == 500)
        let book = (0..<w).map { 20 * abs(sin(Double($0 - 510) / 300)) }
        let v = BookFlattener.gutter(book, mask: mask, width: w, height: h, trust: false, fold: 500)
        #expect(abs((v ?? 0) - 510) < 10)
        #expect(BookFlattener.gutter(book, mask: mask, width: w, height: h, trust: false, fold: 700) == 700)
        #expect(BookFlattener.gutter(book, mask: mask, width: w, height: h, trust: true, fold: 540) == 540)
    }

    /// A wide dark photo is part of the page (scan 17: the page was cut off above it).
    @Test func paperBoundsKeepAWideDarkPhoto() throws {
        let bmp = ColoredPrintTests.image(400, 600) { x, y in
            guard x >= 20, x < 380, y >= 20, y < 580 else { return (12, 12, 14) }
            return x >= 60 && x < 340 && y >= 250 && y < 500 ? (40, 45, 40) : (235, 235, 235)
        }
        let b = try #require(PageProcessing.paperBounds(bmp))
        #expect(b.y <= 24 && b.y + b.height >= 576)
    }
}
