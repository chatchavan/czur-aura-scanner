import AppKit
import AuraCore
import Foundation
import SwiftUI
import Testing
@testable import AuraApp

/// A run folder with two captures: scan 1 split into two pages, scan 2 one page. Tiny images, no camera.
@MainActor
enum RunFixture {
    static func image() -> CGImage {
        let ctx = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        return ctx.makeImage()!
    }

    /// `manifest` replaces the generated captures.json (for old formats).
    static func make(manifest: String? = nil) throws -> (dir: URL, model: AppModel, trashed: TrashLog) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aura-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let img = image()
        for f in ["capture-001.png", "capture-002.png", "page-001-1-v1.png", "page-001-2-v1.png", "page-002-1-v1.png"] {
            try PageEditor.write(img, to: dir.appendingPathComponent(f))
        }
        if let manifest {
            try manifest.write(to: dir.appendingPathComponent("captures.json"), atomically: true, encoding: .utf8)
        } else {
            let c1 = Capture(number: 1, still: dir.appendingPathComponent("capture-001.png"), options: CaptureOptions(mode: .book), version: 1)
            var c2 = Capture(number: 2, still: dir.appendingPathComponent("capture-002.png"), options: CaptureOptions(mode: .book), version: 1)
            c2.options.cues = [[CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.8, y: 0.2)]]
            let pages = [("page-001-1-v1.png", c1.id), ("page-001-2-v1.png", c1.id), ("page-002-1-v1.png", c2.id)].map {
                RunManifest.Page(file: $0.0, captureID: $0.1, adjustments: PageAdjustments(), dpi: 300)
            }
            try JSONEncoder().encode(RunManifest(captures: [c1, c2], pages: pages)).write(to: dir.appendingPathComponent("captures.json"))
        }
        let model = AppModel()
        model.autoProcess = false
        let log = TrashLog()
        model.trash = { log.names.append($0.lastPathComponent); return true }
        model.openRun(dir)
        return (dir, model, log)
    }
}

@MainActor
final class TrashLog { var names: [String] = [] }

@MainActor
struct AppModelTests {
    @Test func pagePartFromFileName() {
        #expect(ScannedPage(rawURL: URL(fileURLWithPath: "/r/page-003-2-v4.png"), dpi: 300).part == 2)
        #expect(ScannedPage(rawURL: URL(fileURLWithPath: "/r/capture-001.png"), dpi: 300).part == nil)
        #expect(ScannedPage(rawURL: URL(fileURLWithPath: "/r/scan-page-1.png"), dpi: 300).part == nil)
    }

    @Test func opensRunWithPagesAndCaptures() throws {
        let f = try RunFixture.make()
        #expect(f.model.captures.count == 2)
        #expect(f.model.pages.map(\.rawURL.lastPathComponent) == ["page-001-1-v1.png", "page-001-2-v1.png", "page-002-1-v1.png"])
        #expect(f.model.selection == f.model.pages[0].id)
    }

    /// A manifest written before straightenText, cues, useCues, removedParts and excluded existed.
    @Test func opensOldManifest() throws {
        let id = UUID()
        let json = """
        {"captures":[{"id":"\(id)","number":1,"still":"file:///old/place/capture-001.png","options":{"mode":"book","flatten":false},
          "notes":[],"warnings":[],"version":1}],
         "pages":[{"file":"page-001-1-v1.png","captureID":"\(id)","adjustments":{"quarterTurns":0,"straightenDegrees":0,
          "crop":[[0,0],[1,1]],"brightness":0,"contrast":1},"dpi":300}]}
        """
        let f = try RunFixture.make(manifest: json)
        let c = try #require(f.model.captures.first)
        #expect(c.options.shape == .flat && c.options.fold == nil)   // "Flatten curved pages" was off
        #expect(c.options.straightenText && c.options.useCues && c.options.removeFingers && c.options.straighten)
        #expect(c.options.cues.isEmpty)
        #expect(c.removedParts == nil)
        #expect(c.still == f.dir.appendingPathComponent("capture-001.png"))   // moved folder: files found next to the manifest
        #expect(f.model.pages.count == 1 && f.model.pages[0].excluded == false)
    }

    @Test func clickSelection() throws {
        let m = try RunFixture.make().model
        let (p1, p2, p3) = (m.pages[0].id, m.pages[1].id, m.pages[2].id)
        m.click(p2, modifiers: [])
        #expect(m.selectedIDs == [p2] && m.selection == p2)
        m.click(p3, modifiers: .shift)
        #expect(m.selectedIDs == [p2, p3] && m.selection == p3)
        m.click(p1, modifiers: .command)
        #expect(m.selectedIDs == [p1, p2, p3] && m.selection == p1)
        m.click(p1, modifiers: .command)
        #expect(m.selectedIDs == [p2, p3] && m.selection == p3)
        m.click(p1, modifiers: .shift)   // range from the last ⌘-click (p1)
        #expect(m.selectedIDs == [p1])
        m.selectAll()
        #expect(m.selectedIDs.count == 3 && m.selection != nil)
        #expect(m.status == "3 pages selected")
        m.selectNone()
        #expect(m.selectedIDs.isEmpty && m.selection == nil)
    }

    @Test func menuTargets() throws {
        let m = try RunFixture.make().model
        let (p1, p2, p3) = (m.pages[0].id, m.pages[1].id, m.pages[2].id)
        m.click(p1, modifiers: []); m.click(p2, modifiers: .command)
        #expect(m.targets(for: p1) == [p1, p2])
        #expect(m.targets(for: p3) == [p3])   // right-click outside the selection acts on that page only
    }

    @Test func excludedPagesAreLeftOutOfExport() async throws {
        let f = try RunFixture.make()
        let m = f.model
        let (p1, p2, p3) = (m.pages[0].id, m.pages[1].id, m.pages[2].id)
        m.setExcluded([p2], true)
        m.selectNone()
        #expect(m.exportPages.map(\.id) == [p1, p3])   // nothing selected: all pages
        m.click(p2, modifiers: []); m.click(p3, modifiers: .command)
        #expect(m.exportPages.map(\.id) == [p3])       // selected pages only
        try await Task.sleep(for: .milliseconds(800))  // saved after edits settle
        let saved = try #require(AppModel.readManifest(f.dir))
        #expect(saved.pages.map { $0.excluded ?? false } == [false, true, false])
        m.setExcluded([p2], false)
        #expect(!m.pages[1].excluded)
    }

    @Test func removingOnePageOfASpreadKeepsThePhoto() throws {
        let f = try RunFixture.make()
        let m = f.model
        let c1 = m.captures[0].id
        m.removePages([m.pages[1].id])
        #expect(f.trashed.names == ["page-001-2-v1.png"])
        #expect(m.pages.count == 2)
        #expect(m.captures.first { $0.id == c1 }?.removedParts == [2])
        let saved = try #require(AppModel.readManifest(f.dir))
        #expect(saved.pages.count == 2)
        #expect(saved.captures.first { $0.id == c1 }?.removedParts == [2])
    }

    @Test func removingTheLastPageOfAScanTrashesItsPhoto() throws {
        let f = try RunFixture.make()
        let m = f.model
        m.removePages([m.pages[2].id])
        #expect(Set(f.trashed.names) == ["page-002-1-v1.png", "capture-002.png"])
        #expect(m.captures.count == 1)
        #expect(m.selection == m.pages.last?.id)
    }

    @Test func duplicatingOnePageOfASpread() throws {
        let f = try RunFixture.make()
        let m = f.model
        let c1 = m.captures[0]
        m.select(m.pages[1].id)
        m.updateAdjustments { $0.brightness = 0.2 }
        m.setExcluded([m.pages[1].id], true)
        m.duplicatePages([m.pages[1].id])
        #expect(m.pages.map(\.rawURL.lastPathComponent)
                == ["page-001-1-v1.png", "page-001-2-v1.png", "page-003-2-v1.png", "page-002-1-v1.png"])
        let copy = try #require(m.captures.last)
        #expect(copy.title == "Scan 1 copy" && copy.removedParts == [1] && copy.still.lastPathComponent == "capture-003.png")
        #expect(m.selection == m.pages[2].id && m.selectedIDs == [m.pages[2].id])
        #expect(m.pages[2].adjustments.brightness == 0.2 && !m.pages[2].excluded)
        // independent of the original
        m.updateAdjustments { $0.brightness = -0.1 }
        m.updateCaptureOptions { $0.mode = .flat }
        #expect(m.pages[1].adjustments.brightness == 0.2)
        #expect(m.captures.first { $0.id == c1.id }?.options.mode == .book)
        // a copy of the copy; duplicates don't count as scans
        m.duplicatePages([m.pages[2].id])
        #expect(m.captures.last?.title == "Scan 1 copy 2")
        #expect(AppModel.scanCount(m.captures) == 2)
        // removing the original trashes only its own files
        m.removePages(m.pages.filter { $0.captureID == c1.id }.map(\.id))
        #expect(Set(f.trashed.names) == ["page-001-1-v1.png", "page-001-2-v1.png", "capture-001.png"])
        let saved = try #require(AppModel.readManifest(f.dir))
        #expect(saved.captures.map(\.title) == ["Scan 2", "Scan 1 copy", "Scan 1 copy 2"])
        #expect(saved.captures[1].still.deletingLastPathComponent().lastPathComponent == f.dir.lastPathComponent)
    }

    @Test func duplicatingSeveralPages() throws {
        let f = try RunFixture.make()
        let m = f.model
        // left over from a failed scan: its number is not used again
        try PageEditor.write(RunFixture.image(), to: f.dir.appendingPathComponent("capture-003.png"))
        m.selectAll()
        m.duplicatePages(m.selectedPages.map(\.id))
        #expect(m.pages.map(\.rawURL.lastPathComponent) == ["page-001-1-v1.png", "page-001-2-v1.png", "page-004-1-v1.png",
                                                            "page-004-2-v1.png", "page-002-1-v1.png", "page-005-1-v1.png"])
        #expect(m.selectedPages.map(\.id) == [m.pages[2].id, m.pages[3].id, m.pages[5].id])
        #expect(m.captures[2].removedParts == nil)
        #expect(m.captures[3].options.cues.count == 1)   // same photo: the marked line comes along
    }

    @Test func revealsTheSelectedPageImages() throws {
        let f = try RunFixture.make()
        let m = f.model
        #expect(m.revealableFiles([m.pages[0].id, m.pages[2].id]).map(\.lastPathComponent) == ["page-001-1-v1.png", "page-002-1-v1.png"])
        #expect(m.revealableFiles([]).isEmpty)
        try FileManager.default.removeItem(at: m.pages[2].rawURL)
        #expect(m.revealableFiles([m.pages[2].id]).isEmpty)
        m.revealInFinder([m.pages[2].id])   // nothing to show: Finder is not opened
        #expect(m.status == "The page image is no longer in the run folder.")
    }

    @Test func failedDuplicateLeavesNothingBehind() throws {
        let f = try RunFixture.make()
        let m = f.model
        try FileManager.default.removeItem(at: m.pages[2].rawURL)
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: f.dir.path))
        m.duplicatePages([m.pages[2].id])
        #expect(m.captures.count == 2 && m.pages.count == 3 && m.status.hasPrefix("Duplicating failed"))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: f.dir.path)) == before)
    }

    /// The right page of a spread set to Original shows the whole photo (it vanished before 2026-12-30: the photo is
    /// part 1, like the removed left page); split again, only the right page comes back.
    @Test func removedPartsApplyOnlyToASplitSpread() async throws {
        let f = try RunFixture.make()
        let m = f.model
        // wide enough to be split
        let ctx = try #require(CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(gray: 0.95, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
        try PageEditor.write(try #require(ctx.makeImage()), to: f.dir.appendingPathComponent("capture-001.png"))
        m.duplicatePages([m.pages[1].id])
        let id = try #require(m.captures.last?.id)
        let mine = { m.pages.filter { $0.captureID == id } }
        m.updateCaptureOptions { $0.mode = .raw }
        await m.process(id)
        #expect(mine().map(\.part) == [1], "\(m.status)")
        #expect(m.selection == mine().first?.id)
        m.updateCaptureOptions { $0.mode = .book; $0.fold = [CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.5, y: 0.9)] }
        await m.process(id)
        #expect(mine().map(\.part) == [2], "\(m.status)")
    }

    @Test func pasteCopiesAdjustmentsAndOptionsButNotMarkedLines() throws {
        let m = try RunFixture.make().model
        let (p1, p3) = (m.pages[0].id, m.pages[2].id)
        m.select(p1)
        m.updateAdjustments { $0.brightness = 0.2; $0.quarterTurns = 1 }
        m.updateCaptureOptions { $0.useSecondShot = false; $0.split = false }
        m.copyAdjustments()
        m.select(p3)
        #expect(m.canPaste)
        m.pasteAdjustments(to: [p3])
        let page3 = try #require(m.pages.first { $0.id == p3 })
        #expect(page3.adjustments.brightness == 0.2 && page3.adjustments.quarterTurns == 1)
        let c2 = m.captures[1]
        #expect(c2.options.useSecondShot == false && c2.options.split == false)
        #expect(c2.options.cues.count == 1)   // its own marked line stays
    }

    @Test func editsCarryOverToTheSamePart() {
        func page(_ name: String, brightness: Double) -> ScannedPage {
            var p = ScannedPage(rawURL: URL(fileURLWithPath: "/r/\(name)"), dpi: 300)
            p.adjustments.brightness = brightness
            return p
        }
        let old = [page("page-001-1-v1.png", brightness: 0.1), page("page-001-2-v1.png", brightness: 0.2)]
        #expect(AppModel.carriedOver(from: old, part: 2, index: 0, newCount: 1)?.adjustments.brightness == 0.2)
        #expect(AppModel.carriedOver(from: [old[0]], part: 2, index: 0, newCount: 2) == nil)
        let unnamed = [page("a.png", brightness: 0.3), page("b.png", brightness: 0.4)]
        #expect(AppModel.carriedOver(from: unnamed, part: 2, index: 1, newCount: 2)?.adjustments.brightness == 0.4)
        #expect(AppModel.carriedOver(from: unnamed, part: 1, index: 0, newCount: 1) == nil)
    }

    @Test func markedLineEditing() throws {
        let m = try RunFixture.make().model
        m.select(m.pages[2].id)
        m.startMarking()
        #expect(m.markingCues && m.previewIsOriginal)
        m.setCues(m.selectedCapture!.options.cues + [[CGPoint(x: -0.2, y: 0.5), CGPoint(x: 1.3, y: 0.5)]])
        #expect(m.selectedCapture?.options.cues.last == [CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)])   // clamped
        m.selectedCue = 0
        m.deleteSelectedCue()
        #expect(m.selectedCapture?.options.cues.count == 1 && m.selectedCue == nil)
        m.select(m.pages[0].id)   // another scan ends marking
        #expect(!m.markingCues && !m.previewIsOriginal)
    }

    /// The strip follows the current page: a new page at the end comes into view (a scan selects its last page).
    @Test func stripScrollsToTheSelectedPage() async throws {
        let m = try RunFixture.make().model
        let img = RunFixture.image()
        func add() { var p = ScannedPage(rawURL: m.pages[0].rawURL, dpi: 300); p.thumbnail = img; m.pages.append(p) }
        for _ in 0..<20 { add() }
        let size = NSSize(width: 700, height: 120)
        let host = NSHostingView(rootView: PageStrip(model: m).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host   // never shown
        func scroller(_ v: NSView) -> NSScrollView? { (v as? NSScrollView) ?? v.subviews.lazy.compactMap(scroller).first }
        func settle() async throws { for _ in 0..<15 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(60)) } }
        try await settle()
        let view = try #require(scroller(host))
        let atEnd = { () -> Bool in view.documentVisibleRect.maxX >= (view.documentView?.frame.width ?? .infinity) - 10 }
        #expect(!atEnd() && view.documentVisibleRect.minX < 1)
        m.select(m.pages.last?.id)
        try await settle()
        #expect(atEnd(), "\(view.documentVisibleRect) of \(view.documentView?.frame.width ?? 0)")
        // as after a scan: the live picture is current, then two pages are added and the last one is selected
        m.select(nil)
        add(); add()
        m.select(m.pages.last?.id)
        try await settle()
        #expect(atEnd(), "\(view.documentVisibleRect) of \(view.documentView?.frame.width ?? 0)")
        let x = view.documentVisibleRect.minX
        m.select(m.pages[m.pages.count - 2].id)   // already visible: stays put
        try await settle()
        #expect(abs(view.documentVisibleRect.minX - x) < 1)
        m.select(m.pages[0].id)
        try await settle()
        #expect(view.documentVisibleRect.minX < 10)
    }

    @Test func neighborSelection() throws {
        let m = try RunFixture.make().model
        #expect(m.selection == m.pages[0].id && !m.selectNeighbor(-1))
        #expect(m.selectNeighbor(1) && m.selectNeighbor(1) && m.selection == m.pages[2].id)
        #expect(m.selectedIDs == [m.pages[2].id] && !m.selectNeighbor(1))
        m.select(nil)
        #expect(!m.selectNeighbor(1) && m.selection == nil)   // live picture
    }

    @Test func foldEditing() throws {
        let f = try RunFixture.make()
        let m = f.model
        m.select(m.pages[0].id)
        m.startMarking()
        m.startAdjustingFold()
        #expect(m.adjustingFold && !m.markingCues && m.previewIsOriginal)
        #expect(m.shownFold == [CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.5, y: 0.9)])   // nothing found: the middle
        m.captures[0].foundFold = [CGPoint(x: 0.4, y: 0.2), CGPoint(x: 0.42, y: 0.8)]
        #expect(m.shownFold[0].x == 0.4)
        m.setFold([CGPoint(x: 0.45, y: -1), CGPoint(x: 0.46, y: 0.8)])
        #expect(m.shownFold == [CGPoint(x: 0.45, y: 0), CGPoint(x: 0.46, y: 0.8)])   // clamped
        // options survive saving; the found fold comes back on reset
        let data = try JSONEncoder().encode(m.captures[0])
        #expect(try JSONDecoder().decode(Capture.self, from: data).options == m.captures[0].options)
        // a fold belongs to its photo: pasting options leaves it alone
        m.copyAdjustments()
        m.pasteAdjustments(to: [m.pages[2].id])
        #expect(m.captures[1].options.fold == nil)
        m.setFold(nil)
        #expect(m.shownFold[0].x == 0.4)
        m.select(m.pages[2].id)   // another scan ends it
        #expect(!m.adjustingFold && !m.previewIsOriginal)
    }

    @Test func foldGrabbingAndMoving() {
        let line = [CGPoint(x: 100, y: 10), CGPoint(x: 110, y: 210)]
        #expect(FoldEditor.grab(line, at: CGPoint(x: 105, y: 15)) == 0)
        #expect(FoldEditor.grab(line, at: CGPoint(x: 108, y: 205)) == 1)
        #expect(FoldEditor.grab(line, at: CGPoint(x: 107, y: 110)) == 2)
        #expect(FoldEditor.grab(line, at: CGPoint(x: 160, y: 110)) == nil)
        let f = [CGPoint(x: 0.5, y: 0.25), CGPoint(x: 0.5, y: 0.75)]
        #expect(FoldEditor.moved(f, 1, by: CGSize(width: 0.25, height: 1)) == [f[0], CGPoint(x: 0.75, y: 1)])
        #expect(FoldEditor.moved(f, 2, by: CGSize(width: 0.25, height: 0)).allSatisfy { $0.x == 0.75 })
    }

    private func near(_ a: CGRect, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Bool {
        abs(a.minX - x) < 1e-9 && abs(a.minY - y) < 1e-9 && abs(a.width - w) < 1e-9 && abs(a.height - h) < 1e-9
    }

    @Test func cropClamping() {
        let half = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        #expect(near(CropEditor.clamped(CGRect(x: 0.7, y: -0.1, width: 0.5, height: 0.5), from: half), 0.5, 0, 0.5, 0.5))
        // handles are not limited by the slider maximum, and stop 10 % before the side that did not move
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        let drag = { (h: CropEditor.Handle, dx: Double, dy: Double, s: CGRect) in
            CropEditor.clamped(h.apply(CGSize(width: dx, height: dy), to: s), from: s)
        }
        #expect(near(drag(.left, 0.8, 0, full), 0.8, 0, 0.2, 1))
        #expect(near(drag(.left, 1.5, 0, full), 0.9, 0, 0.1, 1))
        #expect(near(drag(.right, -0.9, 0, half), 0.2, 0.2, 0.1, 0.5))      // dragged past the left side
        #expect(near(drag(.topLeft, 0.9, -0.9, half), 0.6, 0, 0.1, 0.7))
        #expect(near(drag(.bottomRight, 0.9, 0.9, half), 0.2, 0.2, 0.8, 0.8))
    }

    @Test func cropSliders() {
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        let left = CropEditor.inset(full, edge: 0, to: 0.75)
        #expect(near(left, 0.75, 0, 0.25, 1))
        #expect(near(CropEditor.inset(left, edge: 2, to: 0.75), 0.75, 0, 0.1, 1))   // 10 % of the page stays
        #expect(near(CropEditor.inset(full, edge: 3, to: 0.5), 0, 0, 1, 0.5))
        #expect(AppModel.clampedCropMax(0) == 5 && AppModel.clampedCropMax(100) == 90)
        #expect(AppModel.cropSliderUpper(maximum: 20, value: 10) == 20)
        #expect(AppModel.cropSliderUpper(maximum: 20, value: 60) == 60)             // set with the handles
    }

    @Test func nearestSegmentOfALine() throws {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)]
        let s = try #require(CueEditor.nearestSegment(line, to: CGPoint(x: 103, y: 60)))
        #expect(s.index == 1 && abs(s.distance - 3) < 1e-9)
        #expect(CueEditor.nearestSegment([CGPoint(x: 1, y: 1)], to: .zero) == nil)
    }

    @Test func ocrLanguagesFromSettings() {
        let d = UserDefaults.standard, key = AppModel.ocrLanguagesKey
        let before = d.string(forKey: key)
        defer { if let before { d.set(before, forKey: key) } else { d.removeObject(forKey: key) } }
        d.removeObject(forKey: key)
        #expect(AppModel.ocrLanguages == ["en-US", "de-DE", "th-TH"])
        d.set("th-TH,xx-XX,en-US", forKey: key)
        #expect(AppModel.ocrLanguages == ["en-US", "th-TH"])   // shown order, unknown codes dropped
        d.set("", forKey: key)
        #expect(AppModel.ocrLanguages == ["en-US"])            // never empty
    }

    @Test func czurDetection() {
        #expect(CZURCheck.state(bundleIDs: ["com.apple.finder", nil], processPaths: ["/sbin/launchd"]) == .init())
        #expect(CZURCheck.state(bundleIDs: ["com.czur.scanner.arm64"], processPaths: []).appRunning)
        let helper = CZURCheck.state(bundleIDs: [], processPaths: [CZURCheck.helperPath])
        #expect(helper.helperRunning && !helper.appRunning && helper.any)
        #expect(!CZURCheck.isCZURApp(bundleID: "com.czur.device.helper"))
    }

    /// SwiftUI redraws a thumbnail only if its page compares unequal: a new thumbnail must count (blank page 2, 2026-12-07).
    @Test func newThumbnailMakesThePageUnequal() throws {
        var a = ScannedPage(rawURL: URL(fileURLWithPath: "/tmp/page-001-2-v1.png"), dpi: 300)
        let b = a
        a.thumbnail = try #require(Bitmap(width: 2, height: 2, pixels: [UInt8](repeating: 200, count: 16)).cgImage())
        #expect(a != b)
        var c = a
        c.thumbnail = a.thumbnail
        #expect(a == c)
    }

    /// A run copied into the captures folder while the app runs shows up after a refresh (bug found 2026-12-07).
    @Test func recentRunsPickUpACopiedRun() throws {
        let saved = AppModel.runsDir
        let runs = FileManager.default.temporaryDirectory.appendingPathComponent("aura-runs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        AppModel.runsDir = runs
        defer { AppModel.runsDir = saved; try? FileManager.default.removeItem(at: runs) }

        let model = AppModel()
        model.refreshRecentRuns()
        #expect(model.recentRuns.isEmpty)

        let f = try RunFixture.make()
        let copy = runs.appendingPathComponent("copied-run", isDirectory: true)
        try FileManager.default.copyItem(at: f.dir, to: copy)
        try FileManager.default.createDirectory(at: runs.appendingPathComponent("empty-run"), withIntermediateDirectories: true)
        model.refreshRecentRuns()
        #expect(model.recentRuns.map(\.url.lastPathComponent) == ["copied-run"])
        #expect(model.recentRuns.first?.scans == 2)
    }

    /// Processing many scans at once is limited (memory, see docs-dev/performance.md).
    @Test func processingRunsAtMostTheLimitAtOnce() async throws {
        let saved = AppModel.maxParallelJobs
        AppModel.maxParallelJobs = 1
        defer { AppModel.maxParallelJobs = saved }
        let f = try RunFixture.make()
        let ids = f.model.captures.map(\.id)
        await withTaskGroup(of: Void.self) { g in
            for id in ids { g.addTask { await f.model.process(id) } }
        }
        #expect(f.model.peakRunningJobs == 1)
        #expect(f.model.processing.isEmpty)
        #expect(f.model.captures.allSatisfy { !$0.notes.isEmpty }, "both scans processed: \(f.model.status)")
        #expect(f.model.captures.allSatisfy { $0.version == 2 })
    }
}
