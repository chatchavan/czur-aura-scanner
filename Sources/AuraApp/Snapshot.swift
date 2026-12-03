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
