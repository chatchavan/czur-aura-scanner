import AppKit
import AuraCore
import AuraDevice
import AVFoundation
import Foundation
import Observation

enum ScanMode: String, CaseIterable, Identifiable {
    case book = "Book"
    case flat = "Flat"
    var id: String { rawValue }
}

/// One captured page: the raw capture on disk (never changed) plus its edits.
struct ScannedPage: Identifiable, Equatable {
    let id = UUID()
    let rawURL: URL
    var adjustments = PageAdjustments()
    var thumbnail: CGImage?
    var dpi: Int
    let capturedAt = Date()

    static func == (a: ScannedPage, b: ScannedPage) -> Bool { a.id == b.id && a.adjustments == b.adjustments }
}

@MainActor
@Observable
final class AppModel {
    // Device
    var usbConnected = false
    var cameraName: String?
    var formatText = ""
    var permissionDenied = false
    var session: CameraSession?

    // Work
    var mode: ScanMode = .book
    var pages: [ScannedPage] = []
    var selection: ScannedPage.ID?
    var status = "Looking for the scanner…"
    var busy = false
    var ocr = true
    /// Preview of the selected page with its adjustments (scaled down).
    var selectedPreview: CGImage?

    /// Raw captures of this run: ~/Library/Application Support/AuraScanner/captures/<run>/
    let workDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AuraScanner/captures", isDirectory: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let dir = base.appendingPathComponent(stamp, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var pollTimer: Timer?
    private var pedalTimer: Timer?
    private var pedalUnit: AuraExtensionUnit?
    private var pedalWasDown = false
    var pedalPresses = 0
    /// Optional camera name to use instead of the Aura (testing with another webcam: --camera C922).
    let cameraOverride: String? = {
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--camera"), i + 1 < a.count { return a[i + 1] }
        return nil
    }()

    var selectedIndex: Int? { pages.firstIndex { $0.id == selection } }

    func start() {
        ScanLog.shared.configure(enabled: true)
        ScanLog.shared.write("app", "start, captures in \(workDir.path)")
        refreshDevice()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshDevice() }
        }
    }

    func refreshDevice() {
        usbConnected = !USBDevice.list(vendorID: AuraIDs.vendorID, productID: AuraIDs.productID).isEmpty
        let cam = Camera.find(cameraOverride)
        if cam == nil, session != nil {
            session?.stop(); session = nil; cameraName = nil; formatText = ""
        }
        if let cam, session == nil {
            Task { await openCamera(cam) }
        }
        if !usbConnected { pedalUnit = nil }
        if session == nil {
            status = usbConnected ? "Scanner found on USB, waiting for its camera…"
                : "Connect the Aura by USB and switch it to scanner mode (short press on the knob)."
        }
    }

    private func openCamera(_ cam: AVCaptureDevice) async {
        guard await Camera.authorize() else {
            permissionDenied = true
            status = "Camera access is off: System Settings › Privacy & Security › Camera."
            return
        }
        do {
            // Preview at CZUR's preview size when offered, else the camera's largest format.
            let p = AuraModel.previewSize
            let hasPreview = Camera.formats(of: cam).contains { $0.width == p.width && $0.height == p.height }
            let s = try CameraSession(device: cam, preferred: hasPreview ? p : nil)
            s.start()
            session = s
            cameraName = cam.localizedName
            formatText = s.activeFormat?.description ?? ""
            status = "Ready. Press the foot pedal or Space to scan."
            startPedal()
        } catch {
            status = "Cannot open the camera: \(error)"
        }
    }

    /// Polls the pedal (XU selector 0x10) 10 times a second; a press starts a scan.
    private func startPedal() {
        guard pedalTimer == nil else { return }
        pedalTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollPedal() }
        }
    }

    private func pollPedal() {
        guard usbConnected, session != nil else { return }
        if pedalUnit == nil, let dev = try? USBDevice() {
            let unit = (try? UVCConfiguration.parse(dev.configurationDescriptor())).flatMap(AuraExtensionUnit.pickUnit(in:))
            pedalUnit = AuraExtensionUnit(transport: dev, unit: unit?.unitID ?? 1)
        }
        guard let down = try? pedalUnit?.pedalDown() else { pedalUnit = nil; return }
        if down && !pedalWasDown {
            pedalPresses += 1
            ScanLog.shared.write("pedal", "press \(pedalPresses)")
            if !busy { Task { await scan() } }
        }
        pedalWasDown = down
    }

    /// Captures a page. Until the CZUR still protocol is verified on the device this takes the largest
    /// AVFoundation format (docs-dev/WP0-research.md, section 6).
    func scan() async {
        guard let s = session, !busy else { return }
        busy = true
        defer { busy = false }
        status = "Capturing…"
        do {
            let previewSize = s.activeFormat.map { ($0.width, $0.height) }
            try s.select(preferred: nil)
            for _ in 0..<3 { _ = try await s.grab() }   // let exposure settle after the switch
            let image = try await s.grab()
            if let p = previewSize { try? s.select(preferred: (p.0, p.1)) }
            let url = workDir.appendingPathComponent(String(format: "page-%03d.png", pages.count + 1))
            try PageEditor.write(image, to: url)
            var page = ScannedPage(rawURL: url, dpi: AuraModel.dpi(forImageWidth: image.width))
            page.thumbnail = PageEditor.render(image, page.adjustments, maxSide: 240)
            pages.append(page)
            select(page.id)
            status = "Page \(pages.count) captured (\(image.width)x\(image.height))."
            ScanLog.shared.write("scan", "\(url.path) \(image.width)x\(image.height)")
        } catch {
            status = "Capture failed: \(error)"
            ScanLog.shared.write("scan", "failed: \(error)")
        }
    }

    func select(_ id: ScannedPage.ID?) {
        selection = id
        refreshSelectedPreview()
    }

    func deleteSelected() {
        guard let i = selectedIndex else { return }
        pages.remove(at: i)
        select(pages.isEmpty ? nil : pages[min(i, pages.count - 1)].id)
    }

    func move(_ id: ScannedPage.ID, by delta: Int) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard pages.indices.contains(j) else { return }
        pages.swapAt(i, j)
    }

    func updateAdjustments(_ change: (inout PageAdjustments) -> Void) {
        guard let i = selectedIndex else { return }
        change(&pages[i].adjustments)
        refreshSelectedPreview()
    }

    private func refreshSelectedPreview() {
        guard let i = selectedIndex, let raw = try? PageEditor.loadImage(pages[i].rawURL) else {
            selectedPreview = nil; return
        }
        selectedPreview = PageEditor.render(raw, pages[i].adjustments, maxSide: 1600)
        pages[i].thumbnail = PageEditor.render(raw, pages[i].adjustments, maxSide: 240)
    }

    private func renderedPages() throws -> [PageExporter.Page] {
        try pages.map { p in
            let raw = try PageEditor.loadImage(p.rawURL)
            guard let img = PageEditor.render(raw, p.adjustments) else { throw ScanError.scannerFailed("Cannot render a page") }
            return PageExporter.Page(image: img, dpi: p.dpi)
        }
    }

    func exportPDF() {
        guard !pages.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let suggested = FileNamePattern().nextAvailable(in: docs)
        panel.directoryURL = docs
        panel.nameFieldStringValue = suggested.lastPathComponent
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        status = ocr ? "Recognizing text and writing the PDF…" : "Writing the PDF…"
        let ocr = self.ocr
        Task {
            do {
                let rendered = try renderedPages()
                try await Task.detached { try PageExporter.writePDF(rendered, to: url, ocr: ocr) }.value
                status = "Saved \(url.lastPathComponent) (\(rendered.count) pages)."
            } catch {
                status = "Export failed: \(error)"
            }
            busy = false
        }
    }

    func exportPNGs() {
        guard !pages.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            let files = try PageExporter.writePNGs(try renderedPages(), folder: folder, base: "Page")
            status = "Saved \(files.count) PNG files in \(folder.lastPathComponent)."
        } catch {
            status = "Export failed: \(error)"
        }
    }
}
