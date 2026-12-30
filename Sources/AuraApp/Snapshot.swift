import AppKit
import AuraCore
import AuraDevice
import SwiftUI

/// Renders the window to PNG without a camera (layout checks from the command line).
@MainActor
enum Snapshot {
    static func run(to dir: URL, sample: URL?) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // light by default so README images don't change with the Mac's appearance; AURA_SNAPSHOT_DARK=1 for dark
        NSApplication.shared.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["AURA_SNAPSHOT_DARK"] == nil ? .aqua : .darkAqua)
        let model = AppModel()
        model.status = "Connect the Aura by USB and switch it to scanner mode (short press on the knob)."
        render(ContentView(model: model), to: dir.appendingPathComponent("1-empty.png"))
        model.czur = .init(appRunning: true)
        model.status = "CZUR Scanner is running: quit it so Aura Scanner can use the scanner."
        render(ContentView(model: model), to: dir.appendingPathComponent("2-czur.png"))
        model.czur = .init()

        guard let sample else { return }
        // a run folder (captures.json): open it as File > Open Run does
        if FileManager.default.fileExists(atPath: sample.appendingPathComponent("captures.json").path) {
            model.openRun(sample)
            RunLoop.main.run(until: Date().addingTimeInterval(4))   // thumbnails load in the background
            render(ContentView(model: model), to: dir.appendingPathComponent("4-run.png"))
            print("opened: \(model.captures.count) captures, \(model.pages.count) pages, " +
                  "\(model.pages.filter { $0.thumbnail != nil }.count) thumbnails, dpi \(Set(model.pages.map(\.dpi)))")
            // scanning: a raw capture stands in for the live picture (README screenshot)
            if let c = model.captures.first, let still = try? PageEditor.loadImage(c.still) {
                model.liveStandIn = still
                model.usbConnected = true
                model.select(nil)
                model.status = "Ready. Press the foot pedal or Space to scan."
                render(ContentView(model: model), to: dir.appendingPathComponent("0-scanning.png"))
                model.liveStandIn = nil
                if let first = model.pages.first { model.select(first.id) }
            }
            // several pages selected, one excluded from export (changes the run folder: render a copy)
            if model.pages.count >= 3 {
                model.click(model.pages[2].id, modifiers: .shift)
                model.setExcluded([model.pages[1].id], true)
                render(ContentView(model: model), to: dir.appendingPathComponent("5-multi.png"))
                model.setExcluded([model.pages[1].id], false)
            }
            // marking straight lines on a book scan with a laser frame
            if let p = model.pages.first(where: { pg in model.captures.first { $0.id == pg.captureID }.map { $0.laser != nil && $0.options.mode == .book } ?? false }) {
                model.select(p.id)
                model.startMarking()
                model.selectedCue = model.selectedCapture?.options.cues.isEmpty == false ? 0 : nil
                render(ContentView(model: model), to: dir.appendingPathComponent("6-marking.png"))
                model.stopMarking()
            }
            if let p = model.pages.first(where: { pg in model.captures.first { $0.id == pg.captureID }.map { $0.options.mode == .book } ?? false }) {
                model.select(p.id)
                model.startAdjustingFold()
                RunLoop.main.run(until: Date().addingTimeInterval(2))   // the fold is looked for in the background
                render(ContentView(model: model), to: dir.appendingPathComponent("8-fold.png"))
                model.stopAdjustingFold()
            }
            render(SettingsView(), to: dir.appendingPathComponent("7-settings.png"), size: CGSize(width: 560, height: 430))
            return
        }
        let files = ((try? FileManager.default.contentsOfDirectory(at: sample, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["png", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for f in files {
            guard let img = try? PageEditor.loadImage(f) else { continue }
            var p = ScannedPage(rawURL: f, dpi: AuraModel.dpi(forImageWidth: img.width))
            p.thumbnail = PageEditor.render(img, p.adjustments, maxSide: 240)
            model.pages.append(p)
        }
        model.usbConnected = true
        model.status = "Page \(model.pages.count) captured."
        if let first = model.pages.first {
            model.select(first.id)
            model.updateAdjustments { $0.straightenDegrees = 2; $0.contrast = 1.2 }
        }
        render(ContentView(model: model), to: dir.appendingPathComponent("2-pages.png"))

        // a capture folder (capture-001.png, laser-001.jpg): the processing panel while marking straight lines
        let still = sample.appendingPathComponent("capture-001.png"), laser = sample.appendingPathComponent("laser-001.jpg")
        if FileManager.default.fileExists(atPath: still.path), FileManager.default.fileExists(atPath: laser.path), !model.pages.isEmpty {
            var cap = Capture(number: 1, still: still, laser: laser, options: CaptureOptions(mode: .book))
            cap.options.cues = [[CGPoint(x: 0.1, y: 0.25), CGPoint(x: 0.25, y: 0.24), CGPoint(x: 0.42, y: 0.235)]]
            cap.notes = ["flattened (page up to 38 mm high)", "straightened along 1 marked line (up to 8 px)"]
            model.captures = [cap]
            model.pages[0].captureID = cap.id
            model.select(model.pages[0].id)
            model.startMarking()
            model.selectedCue = 0
            render(ContentView(model: model), to: dir.appendingPathComponent("3-marking.png"))
        }
    }

    static func render<V: View>(_ view: V, to url: URL, size: CGSize = CGSize(width: 1200, height: 800)) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("Wrote \(url.path)")
    }
}
