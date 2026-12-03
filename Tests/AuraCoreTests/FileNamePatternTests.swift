import Foundation
import PDFKit
import Testing
@testable import AuraCore

@Suite struct FileNamePatternTests {
    // 2026-10-13 09:05:07 local time
    static let date: Date = {
        var c = DateComponents(); c.year = 2026; c.month = 10; c.day = 13; c.hour = 9; c.minute = 5; c.second = 7
        return Calendar.current.date(from: c)!
    }()

    @Test func defaultPattern() {
        #expect(FileNamePattern().render(date: Self.date, number: 1) == "261013 01.pdf")
        #expect(FileNamePattern().render(date: Self.date, number: 12) == "261013 12.pdf")
    }

    @Test func allTokens() {
        let p = FileNamePattern("yyyy-mm-dd HH.nn.ss 000x")
        #expect(p.render(date: Self.date, number: 3) == "2026-10-13 09.05.07 0003.pdf")
    }

    @Test func quotedLiteralAndExtension() {
        #expect(FileNamePattern("'scan' yymmdd 0x").render(date: Self.date, number: 2) == "scan 261013 02.pdf")
        #expect(FileNamePattern("yymmdd 0x.PDF").render(date: Self.date, number: 2) == "261013 02.PDF")
        #expect(FileNamePattern("a''b").render(date: Self.date, number: 1) == "a'b.pdf")
    }

    @Test func unsafeCharactersReplaced() {
        #expect(FileNamePattern("yy/mm/dd").render(date: Self.date, number: 1) == "26-10-13.pdf")
    }

    @Test func emptyFallsBackToDefault() {
        #expect(FileNamePattern("  ").text == FileNamePattern.defaultPattern)
    }

    @Test func runningNumberSkipsExistingFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fnp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = FileNamePattern()
        #expect(p.nextAvailable(in: dir, date: Self.date).lastPathComponent == "261013 01.pdf")
        for n in ["261013 01.pdf", "261013 02.pdf"] { FileManager.default.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data()) }
        #expect(p.nextAvailable(in: dir, date: Self.date).lastPathComponent == "261013 03.pdf")
    }

    @Test func withoutNumberClashGetsSuffix() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fnp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = FileNamePattern("yymmdd")
        FileManager.default.createFile(atPath: dir.appendingPathComponent("261013.pdf").path, contents: Data())
        #expect(p.nextAvailable(in: dir, date: Self.date).lastPathComponent == "261013 2.pdf")
    }

    @Test func interruptedNameKeepsItsRunningNumber() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fnp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = FileNamePattern()
        let first = p.nextAvailable(in: dir, date: Self.date, interrupted: true)
        #expect(first.lastPathComponent == "261013 01 (interrupted).pdf")
        FileManager.default.createFile(atPath: first.path, contents: Data())
        // Neither a normal nor another interrupted scan may reuse number 01.
        #expect(p.nextAvailable(in: dir, date: Self.date).lastPathComponent == "261013 02.pdf")
        #expect(p.nextAvailable(in: dir, date: Self.date, interrupted: true).lastPathComponent == "261013 02 (interrupted).pdf")
    }

    @Test func interruptedNameWithoutRunningNumber() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fnp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = FileNamePattern("yymmdd")
        let first = p.nextAvailable(in: dir, date: Self.date, interrupted: true)
        #expect(first.lastPathComponent == "261013 (interrupted).pdf")
        FileManager.default.createFile(atPath: first.path, contents: Data())
        #expect(p.nextAvailable(in: dir, date: Self.date).lastPathComponent == "261013 2.pdf")
    }
}

@Suite struct AppendAndSensorTests {
    @Test func appendAddsPages() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("app-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func onePage(_ name: String) throws -> URL {
            let b = Bitmap(width: 300, height: 400, grey: 255)
            let jpeg = try PDFWriter.encodeJPEG(b.cgImage()!, quality: 0.8)
            let page = ProcessedPage(index: 1, widthPx: 300, heightPx: 400, dpi: 100, imageData: jpeg, textLines: [], isBlank: false, inkPercent: 5, cropRect: PixelRect(x: 0, y: 0, width: 300, height: 400), rotatedQuarterTurns: 0)
            let url = dir.appendingPathComponent(name)
            try PDFWriter.write(pages: [page], to: url)
            return url
        }
        let a = try onePage("a.pdf"), b = try onePage("b.pdf")
        try PDFWriter.append(b, to: a)
        #expect(PDFDocument(url: a)?.pageCount == 2)
    }
}
