import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import AuraCore

struct PageEditorTests {
    /// 400x300 white image with a black square at top-left (x 0..99, y 0..99 in top-left coordinates).
    static func sample() -> CGImage {
        var px = [UInt8](repeating: 255, count: 400 * 300 * 4)
        for y in 0..<100 { for x in 0..<100 { let i = (y * 400 + x) * 4; px[i] = 0; px[i + 1] = 0; px[i + 2] = 0 } }
        return Bitmap(width: 400, height: 300, pixels: px).cgImage()!
    }

    static func luma(_ img: CGImage, _ x: Int, _ y: Int) throws -> Int {
        let b = try Bitmap(cgImage: img)
        return b.luma(at: (y * b.width + x) * 4)
    }

    @Test func identityKeepsSize() throws {
        let out = try #require(PageEditor.render(Self.sample(), PageAdjustments()))
        #expect(out.width == 400 && out.height == 300)
        #expect(try Self.luma(out, 10, 10) < 30)
        #expect(try Self.luma(out, 390, 290) > 230)
    }

    @Test func quarterTurnClockwise() throws {
        var a = PageAdjustments(); a.quarterTurns = 1
        let out = try #require(PageEditor.render(Self.sample(), a))
        #expect(out.width == 300 && out.height == 400)
        // Top-left square moves to the top-right after a clockwise turn.
        #expect(try Self.luma(out, 290, 10) < 30)
        #expect(try Self.luma(out, 10, 10) > 230)
    }

    @Test func cropTopLeftQuarter() throws {
        var a = PageAdjustments(); a.crop = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        let out = try #require(PageEditor.render(Self.sample(), a))
        #expect(out.width == 200 && out.height == 150)
        #expect(try Self.luma(out, 10, 10) < 30)
        #expect(try Self.luma(out, 150, 120) > 230)
    }

    @Test func brightnessRaisesBlack() throws {
        var a = PageAdjustments(); a.brightness = 0.3
        let out = try #require(PageEditor.render(Self.sample(), a))
        #expect(try Self.luma(out, 10, 10) > 50)
    }

    @Test func straightenFillsWhite() throws {
        var a = PageAdjustments(); a.straightenDegrees = 10
        let out = try #require(PageEditor.render(Self.sample(), a))
        #expect(out.width == 400 && out.height == 300)
        #expect(try Self.luma(out, 399, 0) > 230)
    }

    @Test func pdfAndPNGExport() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aura-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pages = [PageExporter.Page(image: Self.sample(), dpi: 100), PageExporter.Page(image: Self.sample(), dpi: 100)]
        let pdf = dir.appendingPathComponent("t.pdf")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try PageExporter.writePDF(pages, to: pdf, ocr: false)
        let doc = try #require(PDFDocument(url: pdf))
        #expect(doc.pageCount == 2)
        let box = try #require(doc.page(at: 0)?.bounds(for: .mediaBox))
        #expect(abs(box.width - 288) < 0.5)   // 400 px at 100 dpi = 4 in = 288 pt
        let pngs = try PageExporter.writePNGs(pages, folder: dir.appendingPathComponent("png"), base: "Page")
        #expect(pngs.map(\.lastPathComponent) == ["Page 001.png", "Page 002.png"])
    }
}
