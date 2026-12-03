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
    var mode: ScanMode = .book { didSet { firstShot = nil } }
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
    var removeFingers = true
    /// Problem with the last scan the user should act on (e.g. rescan), nil when fine.
    var warning: String?
    /// Two shots per page with the fingers moved in between: the second fills in what fingers cover in the first.
    var twoShots = false { didSet { if !twoShots { firstShot = nil } } }
    /// First shot of a two-shot page, waiting for the second.
    private(set) var firstShot: (n: Int, image: CGImage, laser: CGImage?, clean: CGImage?)?
    var waitingForSecondShot: Bool { firstShot != nil }
    private var captureCount = 0
    /// Optional camera name to use instead of the Aura (testing with another webcam: --camera C922).
    let cameraOverride: String? = {
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--camera"), i + 1 < a.count { return a[i + 1] }
        return nil
    }()

    var selectedIndex: Int? { pages.firstIndex { $0.id == selection } }
    /// Crop of the selected page (normalised, top-left origin), for the preview overlay.
    var selectedCrop: CGRect { selectedIndex.map { pages[$0].adjustments.crop } ?? CGRect(x: 0, y: 0, width: 1, height: 1) }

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

    private func extensionUnit() -> AuraExtensionUnit? {
        if pedalUnit == nil, let dev = try? USBDevice() {
            let unit = (try? UVCConfiguration.parse(dev.configurationDescriptor())).flatMap(AuraExtensionUnit.pickUnit(in:))
            pedalUnit = AuraExtensionUnit(transport: dev, unit: unit?.unitID ?? 1)
        }
        return pedalUnit
    }

    private func pollPedal() {
        guard usbConnected, session != nil, let xu = extensionUnit() else { return }
        guard let down = try? xu.pedalDown() else { pedalUnit = nil; return }
        if down && !pedalWasDown {
            pedalPresses += 1
            ScanLog.shared.write("pedal", "press \(pedalPresses)")
            if !busy { Task { await scan(trigger: .pedal) } }
        }
        pedalWasDown = down
    }

    enum Trigger { case pedal, button }

    /// Captures and processes one scan. Book mode: the Aura projects its laser lines for a moment after the pedal
    /// (or the take-photo command); the preview frames of the next ~1.2 s are kept and the one with the most red is
    /// the laser frame. Then the camera switches to its largest format for the still (the CZUR still protocol is not
    /// used yet) and the capture is processed into pages.
    func scan(trigger: Trigger = .button) async {
        guard let s = session, !busy else { return }
        busy = true
        defer { busy = false }
        let second = twoShots ? firstShot : nil
        if second == nil { captureCount += 1 }
        let n = second?.n ?? captureCount
        let mode = self.mode
        warning = nil
        status = "Capturing…"
        do {
            var laserFrame: CGImage?, cleanFrame: CGImage?
            if mode == .book && second == nil {
                if trigger == .button, usbConnected { try? extensionUnit()?.send(.takePhoto) }   // lights the laser
                var frames: [CGImage] = []
                let t0 = Date()
                while Date().timeIntervalSince(t0) < 1.2, let img = try? await s.grab(timeout: 1.5) { frames.append(img) }
                let fr = frames
                let scored = await Task.detached { () -> [Int] in
                    fr.map { (try? Bitmap(cgImage: $0)).map { LaserLines.redPixelCount($0, step: 3) } ?? 0 }
                }.value
                if let i = scored.indices.max(by: { scored[$0] < scored[$1] }), scored[i] > 300 {
                    laserFrame = frames[i]
                    try? PageEditor.write(frames[i], to: workDir.appendingPathComponent(String(format: "laser-%03d.jpg", n)))
                }
                cleanFrame = frames.last
                if let c = cleanFrame, frames.count > 1 {
                    try? PageEditor.write(c, to: workDir.appendingPathComponent(String(format: "clean-%03d.jpg", n)))
                }
                ScanLog.shared.write("laser", "\(frames.count) frames, red \(scored.max() ?? 0)")
            }
            let previewSize = s.activeFormat.map { ($0.width, $0.height) }
            try s.select(preferred: nil)
            for _ in 0..<3 { _ = try await s.grab() }   // let exposure settle after the switch
            let image = try await s.grab()
            if let p = previewSize { try? s.select(preferred: (p.0, p.1)) }
            let url = workDir.appendingPathComponent(String(format: second == nil ? "capture-%03d.png" : "capture-%03d-b.png", n))
            try PageEditor.write(image, to: url)
            ScanLog.shared.write("scan", "\(url.path) \(image.width)x\(image.height)")
            if twoShots && second == nil {
                firstShot = (n, image, laserFrame, cleanFrame)
                status = "Shot 1 of 2 taken. Move your fingers to other places on the page, then scan again."
                return
            }
            firstShot = nil
            // two shots: the first one is the main picture (its laser frame), the second fills in the fingers
            let mainImage = second?.image ?? image, secondImage: CGImage? = second == nil ? nil : image
            if let f = second { laserFrame = f.laser; cleanFrame = f.clean }
            status = "Processing…"
            var opts = ScanProcessor.Options()
            opts.removeFingers = removeFingers
            opts.dpi = AuraModel.dpi(forImageWidth: mainImage.width)
            let pm: ScanProcessor.Mode = mode == .book ? .book : .flat
            let lf = laserFrame, cf = cleanFrame
            let out = try await Task.detached {
                try ScanProcessor.process(still: mainImage, secondStill: secondImage, laserFrame: lf, cleanFrame: cf,
                                          mode: pm, options: opts)
            }.value
            var added = 0
            for (k, bmp) in out.pages.enumerated() {
                guard let img = bmp.cgImage() else { continue }
                let pu = workDir.appendingPathComponent(String(format: "page-%03d-%d.png", n, k + 1))
                try PageEditor.write(img, to: pu)
                var page = ScannedPage(rawURL: pu, dpi: opts.dpi)
                page.thumbnail = PageEditor.render(img, page.adjustments, maxSide: 240)
                pages.append(page)
                added += 1
            }
            if let last = pages.last { select(last.id) }
            status = "Scan \(n): \(out.notes.joined(separator: ", "))."
            if !out.warnings.isEmpty {
                warning = "Scan \(n): " + out.warnings.joined(separator: " ")
                NSSound(named: "Funk")?.play()
                ScanLog.shared.write("process", "scan \(n) warning: \(out.warnings.joined(separator: " "))")
            }
            ScanLog.shared.write("process", "scan \(n): \(out.notes.joined(separator: "; ")); \(added) saved")
        } catch {
            status = "Capture failed: \(error)"
            ScanLog.shared.write("scan", "failed: \(error)")
        }
    }

    /// Opens the folder with this run's raw captures, laser frames and processed pages.
    func showCaptures() { NSWorkspace.shared.open(workDir) }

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
        // the big preview shows the whole page; the crop is drawn over it (cropping in the preview looked like zoom)
        var uncropped = pages[i].adjustments
        uncropped.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        selectedPreview = PageEditor.render(raw, uncropped, maxSide: 1600)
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
