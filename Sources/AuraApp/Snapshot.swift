import AppKit
import AuraCore
import AuraDevice
import SwiftUI

/// Renders the window to PNG without a camera (layout checks from the command line).
@MainActor
enum Snapshot {
    static func run(to dir: URL, sample: URL?) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let model = AppModel()
        model.status = "Connect the Aura by USB and switch it to scanner mode (short press on the knob)."
        render(ContentView(model: model), to: dir.appendingPathComponent("1-empty.png"))

        guard let sample else { return }
        // a run folder (captures.json): open it as File > Open Run does
        if FileManager.default.fileExists(atPath: sample.appendingPathComponent("captures.json").path) {
            model.openRun(sample)
            RunLoop.main.run(until: Date().addingTimeInterval(4))   // thumbnails load in the background
            render(ContentView(model: model), to: dir.appendingPathComponent("4-run.png"))
            print("opened: \(model.captures.count) captures, \(model.pages.count) pages, " +
                  "\(model.pages.filter { $0.thumbnail != nil }.count) thumbnails, dpi \(Set(model.pages.map(\.dpi)))")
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
            cap.notes = ["flattened (page up to 38 mm high)", "straightened along 1 marked lines (up to 8 px)"]
            model.captures = [cap]
            model.pages[0].captureID = cap.id
            model.select(model.pages[0].id)
            model.startMarking()
            model.pendingCue = [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.25, y: 0.5), CGPoint(x: 0.4, y: 0.505)]
            render(ContentView(model: model), to: dir.appendingPathComponent("3-marking.png"))
        }
    }

    static func render<V: View>(_ view: V, to url: URL) {
        let host = NSHostingView(rootView: view.frame(width: 1200, height: 800))
        host.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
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
