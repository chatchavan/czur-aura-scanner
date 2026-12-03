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

/// How one capture is turned into pages; can be changed after the scan (the raw photos are kept).
struct CaptureOptions: Equatable, Codable {
    var mode: ScanProcessor.Mode
    var flatten = true
    var split = true
    var straightenText = true
    /// Lines the user marked as straight on the original photo (book mode), points as fractions of the photo 0-1.
    var cues: [[CGPoint]] = []
    var removeFingers = true
    var useSecondShot = true
    var straighten = true
}

/// One capture: the raw photos on disk (never changed) and the options that make its pages.
struct Capture: Identifiable, Codable {
    var id = UUID()
    let number: Int
    let still: URL
    var second: URL?
    var laser: URL?
    var clean: URL?
    var options: CaptureOptions
    var notes: [String] = []
    var warnings: [String] = []
    /// Bumped on every processing request; only the latest result is used.
    var version = 0
}

/// captures.json in a run folder: the captures (raw files + options) and the page list (order, edits).
/// Older runs wrote only the array of captures.
struct RunManifest: Codable {
    struct Page: Codable {
        var file: String
        var captureID: UUID?
        var adjustments: PageAdjustments
        var dpi: Int
    }
    var captures: [Capture]
    var pages: [Page]
}

/// A run folder that can be opened again.
struct RunInfo: Identifiable {
    let url: URL
    let date: Date
    let scans: Int
    var id: URL { url }
    var title: String {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
        return "\(f.string(from: date)) (\(scans) scan\(scans == 1 ? "" : "s"))"
    }
}

/// One page: an image made from a capture (rewritten when the capture is processed again) plus its edits.
struct ScannedPage: Identifiable, Equatable {
    let id = UUID()
    let rawURL: URL
    var captureID: UUID?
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
    var captures: [Capture] = []
    /// Captures being processed (spinner in the processing panel).
    var processing: Set<UUID> = []
    /// Show the selected page's original photo instead of the page.
    var showOriginal = false { didSet { refreshSelectedPreview() } }
    /// The big preview currently shows the original photo.
    private(set) var previewIsOriginal = false
    /// Marking straight lines on the selected capture's original photo.
    private(set) var markingCues = false
    /// Points of the line being marked (fractions of the photo).
    var pendingCue: [CGPoint] = []
    private var markingCapture: Capture.ID?
    var status = "Looking for the scanner…"
    var busy = false
    var ocr = true
    /// Preview of the selected page with its adjustments (scaled down).
    var selectedPreview: CGImage?

    /// All runs: ~/Library/Application Support/AuraScanner/captures/<run>/
    static let runsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AuraScanner/captures", isDirectory: true)
    /// Raw captures of this run; the folder is made on the first scan (no empty folders per launch).
    private(set) var workDir: URL = AppModel.newRunDir()
    /// Earlier runs (newest first), for File > Open Recent Run.
    private(set) var recentRuns: [RunInfo] = []

    static func newRunDir() -> URL {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        return runsDir.appendingPathComponent(stamp, isDirectory: true)
    }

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
    private(set) var firstShot: (n: Int, still: URL, laser: URL?, clean: URL?)?
    var waitingForSecondShot: Bool { firstShot != nil }
    private var captureCount = 0
    /// Optional camera name to use instead of the Aura (testing with another webcam: --camera C922).
    let cameraOverride: String? = {
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--camera"), i + 1 < a.count { return a[i + 1] }
        return nil
    }()

    var selectedIndex: Int? { pages.firstIndex { $0.id == selection } }
    var selectedCapture: Capture? {
        guard let i = selectedIndex, let c = pages[i].captureID else { return nil }
        return captures.first { $0.id == c }
    }
    /// Crop of the selected page (normalised, top-left origin), for the preview overlay.
    var selectedCrop: CGRect {
        guard !previewIsOriginal, let i = selectedIndex else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return pages[i].adjustments.crop
    }

    func start() {
        ScanLog.shared.configure(enabled: true)
        ScanLog.shared.write("app", "start, captures in \(workDir.path)")
        refreshRecentRuns()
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
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            var laserURL: URL?, cleanURL: URL?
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
                    let u = workDir.appendingPathComponent(String(format: "laser-%03d.jpg", n))
                    if (try? PageEditor.write(frames[i], to: u)) != nil { laserURL = u }
                }
                if let c = frames.last, frames.count > 1 {
                    let u = workDir.appendingPathComponent(String(format: "clean-%03d.jpg", n))
                    if (try? PageEditor.write(c, to: u)) != nil { cleanURL = u }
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
                firstShot = (n, url, laserURL, cleanURL)
                status = "Shot 1 of 2 taken. Move your fingers to other places on the page, then scan again."
                return
            }
            firstShot = nil
            // two shots: the first one is the main picture (with the laser frame), the second fills in the fingers
            var opts = CaptureOptions(mode: mode == .book ? .book : .flat)
            opts.removeFingers = removeFingers
            let cap = Capture(number: n, still: second?.still ?? url, second: second == nil ? nil : url,
                              laser: second?.laser ?? laserURL, clean: second?.clean ?? cleanURL, options: opts)
            captures.append(cap)
            await process(cap.id, isNew: true)
        } catch {
            status = "Capture failed: \(error)"
            ScanLog.shared.write("scan", "failed: \(error)")
        }
    }

    /// Processes one capture with its current options and replaces its pages (edits are kept when the number of
    /// pages stays the same). Raw photos are only read.
    func process(_ id: Capture.ID, isNew: Bool = false) async {
        guard let ci = captures.firstIndex(where: { $0.id == id }) else { return }
        captures[ci].version += 1
        let cap = captures[ci], version = cap.version
        processing.insert(id)
        defer { if captures.first(where: { $0.id == id })?.version == version { processing.remove(id) } }
        status = "Processing scan \(cap.number)…"
        do {
            let o = cap.options
            let (out, dpi) = try await Task.detached { () throws -> (ScanProcessor.Output, Int) in
                let still = try PageEditor.loadImage(cap.still)
                let second = o.useSecondShot ? try cap.second.map(PageEditor.loadImage) : nil
                var opts = ScanProcessor.Options()
                opts.removeFingers = o.removeFingers; opts.deskew = o.straighten
                opts.flatten = o.flatten; opts.split = o.split; opts.straightenText = o.straightenText
                opts.cues = o.cues.map { $0.map { SIMD2(Double($0.x), Double($0.y)) } }
                opts.dpi = AuraModel.dpi(forImageWidth: still.width)
                let r = try ScanProcessor.process(still: still, secondStill: second, laserFrame: try cap.laser.map(PageEditor.loadImage),
                                                  cleanFrame: try cap.clean.map(PageEditor.loadImage), mode: o.mode, options: opts)
                return (r, opts.dpi)
            }.value
            guard let ci2 = captures.firstIndex(where: { $0.id == id }), captures[ci2].version == version else { return }
            let old = pages.filter { $0.captureID == id }
            var fresh: [ScannedPage] = []
            for (k, bmp) in out.pages.enumerated() {
                guard let img = bmp.cgImage() else { continue }
                let pu = workDir.appendingPathComponent(String(format: "page-%03d-%d-v%d.png", cap.number, k + 1, version))
                try PageEditor.write(img, to: pu)
                var page = ScannedPage(rawURL: pu, dpi: dpi)
                page.captureID = id
                if old.count == out.pages.count { page.adjustments = old[k].adjustments }
                page.thumbnail = PageEditor.render(img, page.adjustments, maxSide: 240)
                fresh.append(page)
            }
            let selectedK = old.firstIndex { $0.id == selection }
            let at = pages.firstIndex { $0.captureID == id } ?? pages.count
            pages.removeAll { $0.captureID == id }
            pages.insert(contentsOf: fresh, at: min(at, pages.count))
            // superseded processed pages (never the raw photos)
            for p in old where p.rawURL.lastPathComponent.hasPrefix("page-") { try? FileManager.default.removeItem(at: p.rawURL) }
            captures[ci2].notes = out.notes
            captures[ci2].warnings = out.warnings
            saveManifest()
            if isNew, let last = fresh.last { select(last.id) }
            else if let k = selectedK, !fresh.isEmpty { select(fresh[min(k, fresh.count - 1)].id) }
            status = "Scan \(cap.number): \(out.notes.joined(separator: ", "))."
            if isNew && !out.warnings.isEmpty {
                warning = "Scan \(cap.number): " + out.warnings.joined(separator: " ")
                NSSound(named: "Funk")?.play()
                ScanLog.shared.write("process", "scan \(cap.number) warning: \(out.warnings.joined(separator: " "))")
            }
            ScanLog.shared.write("process", "scan \(cap.number) v\(version) \(o): \(out.notes.joined(separator: "; ")); \(fresh.count) pages")
        } catch {
            status = "Processing failed: \(error)"
            ScanLog.shared.write("process", "scan \(cap.number) failed: \(error)")
        }
    }

    /// Changes the processing options of the selected page's capture and processes it again.
    func updateCaptureOptions(_ change: (inout CaptureOptions) -> Void) {
        guard let c = selectedCapture, let i = captures.firstIndex(where: { $0.id == c.id }) else { return }
        var o = captures[i].options
        change(&o)
        guard o != captures[i].options else { return }
        captures[i].options = o
        Task { await process(c.id) }
    }

    // MARK: Straight-line cues

    func startMarking() {
        guard let c = selectedCapture else { return }
        markingCapture = c.id
        pendingCue = []
        markingCues = true
        showOriginal = true
        status = "Click along a line that should be straight (several points), then Finish Line."
    }

    func stopMarking() {
        markingCues = false
        pendingCue = []
        markingCapture = nil
        showOriginal = false
    }

    func addCuePoint(_ p: CGPoint) {
        guard markingCues else { return }
        pendingCue.append(CGPoint(x: min(1, max(0, p.x)), y: min(1, max(0, p.y))))
    }

    /// Adds the line being marked to the capture and processes it again.
    func finishCue() {
        guard pendingCue.count >= 2 else { return }
        let cue = pendingCue
        pendingCue = []
        updateCaptureOptions { $0.cues.append(cue) }
    }

    func removeLastCue() {
        if !pendingCue.isEmpty { pendingCue.removeLast(); return }
        updateCaptureOptions { if !$0.cues.isEmpty { $0.cues.removeLast() } }
    }

    func clearCues() {
        pendingCue = []
        updateCaptureOptions { $0.cues.removeAll() }
    }

    /// captures.json in the run folder: the raw files of each capture, its options and the pages with their edits.
    private func saveManifest() {
        guard !captures.isEmpty, FileManager.default.fileExists(atPath: workDir.path) else { return }
        let m = RunManifest(captures: captures, pages: pages.map {
            RunManifest.Page(file: $0.rawURL.lastPathComponent, captureID: $0.captureID, adjustments: $0.adjustments, dpi: $0.dpi)
        })
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(m) { try? data.write(to: workDir.appendingPathComponent("captures.json"), options: .atomic) }
    }

    private var saveTask: Task<Void, Never>?
    /// Saves after edits settle (sliders change the adjustments many times a second).
    private func saveManifestSoon() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.saveManifest()
        }
    }

    // MARK: Runs

    func refreshRecentRuns() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: Self.runsDir, includingPropertiesForKeys: [.creationDateKey])) ?? []
        recentRuns = dirs.compactMap { d -> RunInfo? in
            guard d.standardizedFileURL != workDir.standardizedFileURL,
                  let m = Self.readManifest(d), !m.captures.isEmpty else { return nil }
            return RunInfo(url: d, date: Self.creationDate(d), scans: m.captures.count)
        }.sorted { $0.date > $1.date }
    }

    /// The manifest of a run folder, with file URLs pointing into that folder (the folder may have moved).
    static func readManifest(_ dir: URL) -> RunManifest? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("captures.json")) else { return nil }
        let dec = JSONDecoder()
        var m: RunManifest
        if let full = try? dec.decode(RunManifest.self, from: data) { m = full }
        else if let caps = try? dec.decode([Capture].self, from: data) { m = RunManifest(captures: caps, pages: []) }
        else { return nil }
        let here = { (u: URL) in dir.appendingPathComponent(u.lastPathComponent) }
        for i in m.captures.indices {
            var c = m.captures[i]
            c = Capture(id: c.id, number: c.number, still: here(c.still), second: c.second.map(here), laser: c.laser.map(here),
                        clean: c.clean.map(here), options: c.options, notes: c.notes, warnings: c.warnings, version: c.version)
            m.captures[i] = c
        }
        return m
    }

    /// Starts an empty run (a new folder on the first scan).
    func newRun() {
        saveManifest()
        resetRun(to: Self.newRunDir())
        status = session == nil ? status : "New run. Press the pedal to scan."
        refreshRecentRuns()
    }

    /// Opens an earlier run: its captures, pages and edits; captures without page files are processed again.
    func openRun(_ dir: URL) {
        guard let m = Self.readManifest(dir) else { status = "No scans found in \(dir.lastPathComponent)."; return }
        saveManifest()
        resetRun(to: dir)
        captures = m.captures
        captureCount = m.captures.map(\.number).max() ?? 0
        let fm = FileManager.default
        var list: [ScannedPage] = m.pages.compactMap { p in
            let u = dir.appendingPathComponent(p.file)
            guard fm.fileExists(atPath: u.path) else { return nil }
            var page = ScannedPage(rawURL: u, dpi: p.dpi)
            page.captureID = p.captureID; page.adjustments = p.adjustments
            return page
        }
        var missing: [Capture.ID] = []
        if m.pages.isEmpty {
            // older manifest: the newest page files of each capture
            let files = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            for c in m.captures {
                let mine = files.filter { $0.hasPrefix(String(format: "page-%03d-", c.number)) && $0.hasSuffix("-v\(c.version).png") }.sorted()
                if mine.isEmpty { missing.append(c.id); continue }
                for f in mine {
                    let u = dir.appendingPathComponent(f)
                    var page = ScannedPage(rawURL: u, dpi: 0)   // set with the thumbnail
                    page.captureID = c.id
                    list.append(page)
                }
            }
        } else {
            // page files gone (e.g. deleted in Finder): make them again; a capture without listed pages was removed
            let found = Set(list.compactMap(\.captureID)), listed = Set(m.pages.compactMap(\.captureID))
            missing = m.captures.map(\.id).filter { listed.contains($0) && !found.contains($0) }
        }
        pages = list
        status = "Opened the run of \(RunInfo(url: dir, date: Self.creationDate(dir), scans: captures.count).title)."
        refreshRecentRuns()
        loadThumbnails()
        if let first = pages.first { select(first.id) }
        for id in missing { Task { await process(id) } }
    }

    /// When the run started: from the folder name (2026-12-03T124249Z), else the folder's creation date.
    static func creationDate(_ u: URL) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HHmmss'Z'"
        return f.date(from: u.lastPathComponent)
            ?? (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
    }

    /// Asks for a run folder (File > Open Run…).
    func chooseRun() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = Self.runsDir
        panel.prompt = "Open Run"
        panel.message = "Choose a run folder (it contains captures.json)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openRun(url)
    }

    private func resetRun(to dir: URL) {
        if markingCues { stopMarking() }
        saveTask?.cancel()
        pages = []; captures = []; selection = nil; processing = []
        firstShot = nil; warning = nil; captureCount = 0; selectedPreview = nil
        workDir = dir
    }

    /// Thumbnails (and the dpi of pages from older manifests) in the background.
    private func loadThumbnails() {
        let items = pages.map { ($0.id, $0.rawURL, $0.adjustments) }
        Task {
            for (id, url, adj) in items {
                let r = await Task.detached { () -> (CGImage?, Int)? in
                    guard let img = try? PageEditor.loadImage(url) else { return nil }
                    return (PageEditor.render(img, adj, maxSide: 240), img.width)
                }.value
                guard let r, let i = pages.firstIndex(where: { $0.id == id }) else { continue }
                pages[i].thumbnail = r.0
                if pages[i].dpi == 0 {
                    let c = captures.first { $0.id == pages[i].captureID }
                    let w = c.flatMap { try? PageEditor.loadImage($0.still).width } ?? r.1
                    pages[i].dpi = AuraModel.dpi(forImageWidth: w)
                }
            }
        }
    }

    /// Opens the folder with this run's raw captures, laser frames and processed pages.
    func showCaptures() {
        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: workDir.path) ? workDir : Self.runsDir)
    }

    func select(_ id: ScannedPage.ID?) {
        selection = id
        if markingCues && selectedCapture?.id != markingCapture { stopMarking() }
        refreshSelectedPreview()
    }

    func deleteSelected() {
        guard let i = selectedIndex else { return }
        pages.remove(at: i)
        saveManifestSoon()
        select(pages.isEmpty ? nil : pages[min(i, pages.count - 1)].id)
    }

    func move(_ id: ScannedPage.ID, by delta: Int) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard pages.indices.contains(j) else { return }
        pages.swapAt(i, j)
        saveManifestSoon()
    }

    func updateAdjustments(_ change: (inout PageAdjustments) -> Void) {
        guard let i = selectedIndex else { return }
        change(&pages[i].adjustments)
        saveManifestSoon()
        refreshSelectedPreview()
    }

    private func refreshSelectedPreview() {
        if showOriginal, let c = selectedCapture, let photo = try? PageEditor.loadImage(c.still) {
            selectedPreview = PageEditor.render(photo, PageAdjustments(), maxSide: 1600)
            previewIsOriginal = true
            return
        }
        previewIsOriginal = false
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
