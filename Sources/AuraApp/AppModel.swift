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
    /// Book mode: flatten with the laser, only square up the paper, or decide per scan.
    var shape = ScanProcessor.PageShape.automatic
    var split = true
    /// Where the user placed the fold on the original photo (two points, fractions 0-1); nil: found automatically.
    var fold: [CGPoint]?
    var straightenText = true
    /// Lines the user marked as straight on the original photo (book mode), points as fractions of the photo 0-1.
    var cues: [[CGPoint]] = []
    /// Use the marked lines when straightening (off keeps them but ignores them).
    var useCues = true
    var removeFingers = true
    var useSecondShot = true
    var straighten = true
}

extension CaptureOptions {
    private enum OldKeys: String, CodingKey { case flatten }

    /// Older runs lack keys added later (straightenText, cues): missing keys take the defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decode(ScanProcessor.Mode.self, forKey: .mode)
        // until 2026-12-30 a checkbox "Flatten curved pages"
        let old = try decoder.container(keyedBy: OldKeys.self)
        let flatten = try old.decodeIfPresent(Bool.self, forKey: .flatten) ?? true
        shape = try c.decodeIfPresent(ScanProcessor.PageShape.self, forKey: .shape) ?? (flatten ? .automatic : .flat)
        fold = try c.decodeIfPresent([CGPoint].self, forKey: .fold)
        split = try c.decodeIfPresent(Bool.self, forKey: .split) ?? true
        straightenText = try c.decodeIfPresent(Bool.self, forKey: .straightenText) ?? true
        cues = try c.decodeIfPresent([[CGPoint]].self, forKey: .cues) ?? []
        useCues = try c.decodeIfPresent(Bool.self, forKey: .useCues) ?? true
        removeFingers = try c.decodeIfPresent(Bool.self, forKey: .removeFingers) ?? true
        useSecondShot = try c.decodeIfPresent(Bool.self, forKey: .useSecondShot) ?? true
        straighten = try c.decodeIfPresent(Bool.self, forKey: .straighten) ?? true
    }
}

/// One capture: the raw photos on disk (never changed) and the options that make its pages.
struct Capture: Identifiable, Codable {
    var id = UUID()
    /// Unique in the run: names the files (capture-NNN.png, page-NNN-k-vV.png).
    let number: Int
    var still: URL
    var second: URL?
    var laser: URL?
    var clean: URL?
    var options: CaptureOptions
    var notes: [String] = []
    var warnings: [String] = []
    /// Book mode: how the current pages were made (flat or curved) and why. Nil in runs from before 2026-12-30.
    var shape: ScanProcessor.ShapeResult?
    /// The fold found in the photo (two points, fractions 0-1), kept when the user places another one.
    var foundFold: [CGPoint]?
    /// Bumped on every processing request; only the latest result is used.
    var version = 0
    /// Pages of a split spread (1-based part numbers) the user removed or did not duplicate: splitting again leaves
    /// them out. They don't apply when processing gives a single page (it has part number 1 too).
    var removedParts: [Int]?
    /// A duplicate: the number of the scan it was made from, and which copy of it this is (1, 2, …).
    var copyOf: Int?
    var copyIndex: Int?

    var title: String {
        guard let copyOf else { return "Scan \(number)" }
        return (copyIndex ?? 1) > 1 ? "Scan \(copyOf) copy \(copyIndex!)" : "Scan \(copyOf) copy"
    }
}

/// captures.json in a run folder: the captures (raw files + options) and the page list (order, edits).
/// Older runs wrote only the array of captures.
struct RunManifest: Codable {
    struct Page: Codable {
        var file: String
        var captureID: UUID?
        var adjustments: PageAdjustments
        var dpi: Int
        var excluded: Bool?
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
    /// Kept in the strip but left out of exports.
    var excluded = false
    let capturedAt = Date()

    /// Part number within its capture, from the file name page-NNN-k-vV.png (1 or 2 for a split spread).
    var part: Int? {
        let f = rawURL.deletingPathExtension().lastPathComponent.split(separator: "-")
        return f.count == 4 && f[0] == "page" ? Int(f[2]) : nil
    }

    /// The thumbnail counts too (by identity): SwiftUI skips redrawing a Thumbnail whose page compares equal, so a
    /// thumbnail that arrived later stayed blank in the strip (2026-12-07, page 2 of a new scan).
    static func == (a: ScannedPage, b: ScannedPage) -> Bool {
        a.id == b.id && a.adjustments == b.adjustments && a.excluded == b.excluded && a.thumbnail === b.thumbnail
    }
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
    /// CZUR Scanner or its helper is running and may hold the scanner.
    var czur = CZURCheck.State()
    /// The live stream gives no picture (no frames, or black) after restarting it: shown in the live area.
    var liveProblem: CameraSession.Health?
    private var liveRestarts = 0
    /// Snapshot mode only: a still shown where the live picture goes (README screenshots without a camera).
    var liveStandIn: CGImage?
    var canScan: Bool { (session != nil || liveStandIn != nil) && !busy }
    /// Moves a file to the Trash (tests record instead).
    var trash: (URL) -> Bool = { (try? FileManager.default.trashItem(at: $0, resultingItemURL: nil)) != nil }
    /// Process a capture again when its options change (tests turn this off).
    var autoProcess = true

    // Work
    var mode: ScanMode = .book { didSet { firstShot = nil } }
    var pages: [ScannedPage] = []
    /// The page shown in the big area and the inspector (the last one clicked); nil: the live picture.
    private(set) var selection: ScannedPage.ID?
    /// All selected pages (Shift/⌘-click, All); contains `selection`.
    private(set) var selectedIDs: Set<ScannedPage.ID> = []
    /// Where a Shift-click range starts.
    private var anchor: ScannedPage.ID?
    var captures: [Capture] = []
    /// Captures being processed (spinner in the processing panel).
    var processing: Set<UUID> = []
    /// ⌥ held down: briefly show the selected page's original photo.
    var optionHeld = false { didSet { if optionHeld != oldValue, selection != nil { refreshSelectedPreview() } } }
    private var showOriginal: Bool { markingCues || adjustingFold || optionHeld }
    /// The big preview currently shows the original photo.
    private(set) var previewIsOriginal = false
    /// Marking straight lines on the selected capture's original photo.
    private(set) var markingCues = false
    /// Placing the fold on the selected capture's original photo.
    private(set) var adjustingFold = false
    /// The marked line selected for deleting (index into the capture's cues).
    var selectedCue: Int?
    private var markingCapture: Capture.ID?
    var status = "Looking for the scanner…"
    var busy = false
    /// Copy Adjustments: the page edits and its scan's processing options (cues stay with their photo).
    private(set) var copied: (adjustments: PageAdjustments, options: CaptureOptions?)?
    /// Pages waiting for the user to confirm Remove…
    var pendingRemoval: [ScannedPage.ID]?
    /// Preview of the selected page with its adjustments (scaled down).
    var selectedPreview: CGImage?

    /// All runs: ~/Library/Application Support/AuraScanner/captures/<run>/ (tests point it at a temporary folder).
    static var runsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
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
    /// Problem with the last scan the user should act on (e.g. rescan), nil when fine.
    var warning: String?
    /// Two shots per page with the fingers moved in between: the second fills in what fingers cover in the first.
    var twoShots = false { didSet { if !twoShots { firstShot = nil } } }
    /// First shot of a two-shot page, waiting for the second.
    private(set) var firstShot: (n: Int, still: URL, laser: URL?, clean: URL?)?
    var waitingForSecondShot: Bool { firstShot != nil }
    private var captureCount = 0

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
        trashOldRuns()
        refreshRecentRuns()
        refreshDevice()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshDevice() }
        }
        // runs copied into the captures folder while the app runs show up in Open Recent Run
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshRecentRuns() }
        }
    }

    func refreshDevice() {
        czur = CZURCheck.current()
        usbConnected = !USBDevice.list(vendorID: AuraIDs.vendorID, productID: AuraIDs.productID).isEmpty
        let cam = Camera.find()
        if cam == nil {
            liveRestarts = 0; liveProblem = nil
            if session != nil { session?.stop(); session = nil; cameraName = nil; formatText = "" }
        }
        if let cam, session == nil {
            Task { await openCamera(cam) }
        }
        if !usbConnected { pedalUnit = nil }
        checkLiveHealth()
        if session == nil { showScannerStatus() }
    }

    /// Restarts a stream that gives no picture (it stays stuck after CZUR's helper let go of the camera, or after a
    /// USB reconnect, 2026-12-07). After two restarts without a picture, tells the user what to do.
    private func checkLiveHealth() {
        guard let s = session else { return }
        let h = s.health()
        switch h {
        case .starting: return
        case .ok:
            liveRestarts = 0; liveProblem = nil
        case .noFrames, .black:
            guard !busy else { return }
            if liveRestarts < 2 {
                liveRestarts += 1
                ScanLog.shared.write("camera", "\(h == .black ? "black frames" : "no frames"): restarting the stream (\(liveRestarts))")
                s.stop(); session = nil   // the next check (2 s) opens the camera again
            } else if liveProblem != h {
                liveProblem = h
                ScanLog.shared.write("camera", h == .black ? "still black after restarts" : "still no frames after restarts")
            }
        }
    }

    /// What the scanner is doing, for the status bar; nil when it is ready.
    private var scannerStatus: String? {
        if session != nil { return nil }
        if permissionDenied { return "Camera access is off: System Settings › Privacy & Security › Camera." }
        if czur.appRunning { return "CZUR Scanner is running: quit it so Aura Scanner can use the scanner." }
        return usbConnected ? "Scanner found on USB, waiting for its camera…"
            : "Connect the Aura by USB and switch it to scanner mode (short press on the knob)."
    }

    /// Scanner messages only while the live picture is shown, not while a page is being adjusted.
    private func showScannerStatus(_ text: String? = nil) {
        guard selection == nil, let t = text ?? scannerStatus else { return }
        status = t
    }

    private func openCamera(_ cam: AVCaptureDevice) async {
        guard await Camera.authorize() else {
            permissionDenied = true
            showScannerStatus()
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
            showScannerStatus("Ready. Press the foot pedal or Space to scan.")
            startPedal()
        } catch {
            showScannerStatus("Cannot open the camera: \(error)")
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
        stopMarking(); stopAdjustingFold()
        select(nil)   // show the live picture while capturing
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
            let cap = Capture(number: n, still: second?.still ?? url, second: second == nil ? nil : url,
                              laser: second?.laser ?? laserURL, clean: second?.clean ?? cleanURL, options: opts)
            captures.append(cap)
            await process(cap.id, isNew: true)
        } catch {
            status = "Capture failed: \(error)"
            ScanLog.shared.write("scan", "failed: \(error)")
        }
    }

    /// Throws away the first shot of a two-shot page (its files go to the Trash).
    func discardFirstShot() {
        guard let f = firstShot else { return }
        for u in [f.still, f.laser, f.clean].compactMap({ $0 }) { _ = trash(u) }
        firstShot = nil
        if captureCount == f.n { captureCount -= 1 }   // a duplicate made since then has the next number
        status = "Shot 1 discarded. Ready. Press the foot pedal or Space to scan."
    }

    /// Processes one capture with its current options and replaces its pages (edits are kept when the number of
    /// pages stays the same). Raw photos are only read.
    /// At most this many scans are processed at once (each needs up to about 350 MB; 48 at once peaked at 2.7 GB).
    static var maxParallelJobs = 4
    private var runningJobs = 0
    private var jobWaiters: [CheckedContinuation<Void, Never>] = []
    /// Most jobs that ran at once (for tests).
    private(set) var peakRunningJobs = 0

    private func acquireJob() async {
        if runningJobs < Self.maxParallelJobs {
            runningJobs += 1
            peakRunningJobs = max(peakRunningJobs, runningJobs)
            return
        }
        await withCheckedContinuation { jobWaiters.append($0) }   // releaseJob hands its slot over
    }

    private func releaseJob() {
        if jobWaiters.isEmpty { runningJobs -= 1 } else { jobWaiters.removeFirst().resume() }
    }

    func process(_ id: Capture.ID, isNew: Bool = false) async {
        guard let ci = captures.firstIndex(where: { $0.id == id }) else { return }
        captures[ci].version += 1
        let cap = captures[ci], version = cap.version
        processing.insert(id)
        defer { if captures.first(where: { $0.id == id })?.version == version { processing.remove(id) } }
        status = "Processing \(cap.title)…"
        await acquireJob()
        defer { releaseJob() }
        // a newer request for this scan came in while waiting: only that one runs
        guard captures.first(where: { $0.id == id })?.version == version else { return }
        do {
            let o = cap.options
            let (out, dpi) = try await Task.detached { () throws -> (ScanProcessor.Output, Int) in
                let still = try PageEditor.loadImage(cap.still)
                let second = o.useSecondShot ? try cap.second.map(PageEditor.loadImage) : nil
                var opts = ScanProcessor.Options()
                opts.removeFingers = o.removeFingers; opts.deskew = o.straighten
                opts.shape = o.shape; opts.split = o.split; opts.straightenText = o.straightenText
                opts.cues = o.useCues ? o.cues.map { $0.map { SIMD2(Double($0.x), Double($0.y)) } } : []
                if let f = o.fold, f.count == 2 {
                    opts.fold = Fold(top: SIMD2(Double(f[0].x), Double(f[0].y)), bottom: SIMD2(Double(f[1].x), Double(f[1].y)))
                }
                opts.dpi = AuraModel.dpi(forImageWidth: still.width)
                let r = try ScanProcessor.process(still: still, secondStill: second, laserFrame: try cap.laser.map(PageEditor.loadImage),
                                                  cleanFrame: try cap.clean.map(PageEditor.loadImage), mode: o.mode, options: opts)
                return (r, opts.dpi)
            }.value
            guard let ci2 = captures.firstIndex(where: { $0.id == id }), captures[ci2].version == version else { return }
            let old = pages.filter { $0.captureID == id }
            let removed = out.pages.count > 1 ? Set(captures[ci2].removedParts ?? []) : []
            var fresh: [ScannedPage] = []
            for (k, bmp) in out.pages.enumerated() where !removed.contains(k + 1) {
                guard let img = bmp.cgImage() else { continue }
                let pu = workDir.appendingPathComponent(String(format: "page-%03d-%d-v%d.png", cap.number, k + 1, version))
                try PageEditor.write(img, to: pu)
                var page = ScannedPage(rawURL: pu, dpi: dpi)
                page.captureID = id
                // edits and export choice carry over to the same part (e.g. the right page of a spread)
                if let o = Self.carriedOver(from: old, part: k + 1, index: fresh.count, newCount: out.pages.indices.filter { !removed.contains($0 + 1) }.count) {
                    page.adjustments = o.adjustments
                    page.excluded = o.excluded
                }
                page.thumbnail = PageEditor.render(img, page.adjustments, maxSide: 240)
                fresh.append(page)
            }
            let selectedK = old.firstIndex { $0.id == selection }
            let wasSelected = Set(old.indices.filter { selectedIDs.contains(old[$0].id) })
            let at = pages.firstIndex { $0.captureID == id } ?? pages.count
            pages.removeAll { $0.captureID == id }
            pages.insert(contentsOf: fresh, at: min(at, pages.count))
            // superseded processed pages (never the raw photos)
            for p in old where p.rawURL.lastPathComponent.hasPrefix("page-") { try? FileManager.default.removeItem(at: p.rawURL) }
            captures[ci2].notes = out.notes
            captures[ci2].warnings = out.warnings
            captures[ci2].shape = out.shape
            if o.mode == .book, o.fold == nil { captures[ci2].foundFold = out.fold.map(Self.points) }
            saveManifest()
            if isNew, let last = fresh.last { select(last.id) }
            else if !wasSelected.isEmpty || selectedK != nil {
                // keep the selection on the new pages of this capture
                selectedIDs.subtract(old.map(\.id))
                selectedIDs.formUnion(wasSelected.compactMap { fresh[safe: $0]?.id })
                if let k = selectedK, !fresh.isEmpty {
                    selection = fresh[min(k, fresh.count - 1)].id
                    selectedIDs.insert(selection!)
                    refreshSelectedPreview()
                } else if let sel = selection, !pages.contains(where: { $0.id == sel }) {
                    selection = nil
                }
            }
            status = "\(cap.title): \(out.notes.joined(separator: ", "))."
            if isNew && !out.warnings.isEmpty {
                warning = "\(cap.title): " + out.warnings.joined(separator: " ")
                NSSound(named: "Funk")?.play()
                ScanLog.shared.write("process", "scan \(cap.number) warning: \(out.warnings.joined(separator: " "))")
            }
            ScanLog.shared.write("process", "scan \(cap.number) v\(version) \(o): \(out.notes.joined(separator: "; ")); \(fresh.count) pages")
        } catch {
            status = "Processing failed: \(error)"
            ScanLog.shared.write("process", "scan \(cap.number) failed: \(error)")
        }
    }

    /// The old page whose edits a newly processed page keeps: the same part (left/right page of a spread), else the
    /// same position when the number of pages did not change (pages without part numbers).
    static func carriedOver(from old: [ScannedPage], part: Int, index: Int, newCount: Int) -> ScannedPage? {
        if let o = old.first(where: { $0.part == part }) { return o }
        return old.count == newCount ? old[safe: index] : nil
    }

    /// Changes the processing options of the selected page's capture and processes it again.
    func updateCaptureOptions(_ change: (inout CaptureOptions) -> Void) {
        guard let c = selectedCapture else { return }
        updateOptions(of: c.id, change)
    }

    private func updateOptions(of id: Capture.ID, _ change: (inout CaptureOptions) -> Void) {
        guard let i = captures.firstIndex(where: { $0.id == id }) else { return }
        var o = captures[i].options
        change(&o)
        guard o != captures[i].options else { return }
        captures[i].options = o
        if autoProcess { Task { await process(id) } }
    }

    // MARK: Fold

    static func points(_ f: Fold) -> [CGPoint] { [CGPoint(x: f.top.x, y: f.top.y), CGPoint(x: f.bottom.x, y: f.bottom.y)] }

    /// The line Adjust Fold shows: the placed fold, else the found one, else the middle of the photo.
    var shownFold: [CGPoint] {
        guard let c = selectedCapture else { return [] }
        return c.options.fold ?? c.foundFold ?? [CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.5, y: 0.9)]
    }

    /// Shows the original photo with the fold as a line whose ends can be dragged.
    func startAdjustingFold() {
        guard let c = selectedCapture else { return }
        stopMarking()
        markingCapture = c.id
        adjustingFold = true
        refreshSelectedPreview()
        status = "Drag the ends of the line onto the fold."
        findFoldIfNeeded(c)
    }

    func stopAdjustingFold() {
        guard adjustingFold else { return }
        adjustingFold = false
        markingCapture = nil
        refreshSelectedPreview()
    }

    /// Places the fold of the selected capture (nil: find it automatically again) and processes it again.
    func setFold(_ fold: [CGPoint]?) {
        updateCaptureOptions { $0.fold = fold?.map { CGPoint(x: min(1, max(0, $0.x)), y: min(1, max(0, $0.y))) } }
    }

    /// Scans processed before 2026-12-30 have no found fold yet.
    private func findFoldIfNeeded(_ c: Capture) {
        guard autoProcess, c.foundFold == nil else { return }
        Task {
            let found = await Task.detached { () -> Fold? in
                guard let bmp = try? Bitmap(cgImage: PageEditor.loadImage(c.still)), let f = FoldFinder.find(bmp) else { return nil }
                let size = SIMD2(Double(bmp.width), Double(bmp.height))
                return Fold(top: f.top / size, bottom: f.bottom / size)
            }.value
            guard let i = captures.firstIndex(where: { $0.id == c.id }), captures[i].foundFold == nil else { return }
            captures[i].foundFold = found.map(Self.points)
        }
    }

    // MARK: Straight-line cues

    func startMarking() {
        guard let c = selectedCapture else { return }
        stopAdjustingFold()
        markingCapture = c.id
        selectedCue = nil
        markingCues = true
        refreshSelectedPreview()
        status = "Drag along an edge or rule that should be straight. Click a line to select it, click it again to add a bend."
    }

    func stopMarking() {
        guard markingCues else { return }
        markingCues = false
        selectedCue = nil
        markingCapture = nil
        refreshSelectedPreview()
    }

    /// Replaces the marked lines of the selected capture (points as fractions of the photo) and processes it again.
    func setCues(_ cues: [[CGPoint]]) {
        let clamped = cues.map { $0.map { CGPoint(x: min(1, max(0, $0.x)), y: min(1, max(0, $0.y))) } }
        updateCaptureOptions { $0.cues = clamped }
    }

    func deleteSelectedCue() {
        guard let i = selectedCue, var cues = selectedCapture?.options.cues, cues.indices.contains(i) else { return }
        cues.remove(at: i)
        selectedCue = nil
        setCues(cues)
    }

    /// captures.json in the run folder: the raw files of each capture, its options and the pages with their edits.
    private func saveManifest() {
        guard !captures.isEmpty, FileManager.default.fileExists(atPath: workDir.path) else { return }
        let m = RunManifest(captures: captures, pages: pages.map {
            RunManifest.Page(file: $0.rawURL.lastPathComponent, captureID: $0.captureID, adjustments: $0.adjustments, dpi: $0.dpi,
                             excluded: $0.excluded ? true : nil)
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
            return RunInfo(url: d, date: Self.creationDate(d), scans: Self.scanCount(m.captures))
        }.sorted { $0.date > $1.date }
    }

    /// Scans in a run; duplicates don't count.
    static func scanCount(_ captures: [Capture]) -> Int { Set(captures.map { $0.copyOf ?? $0.number }).count }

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
            m.captures[i].still = here(m.captures[i].still)
            m.captures[i].second = m.captures[i].second.map(here)
            m.captures[i].laser = m.captures[i].laser.map(here)
            m.captures[i].clean = m.captures[i].clean.map(here)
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
            page.excluded = p.excluded ?? false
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
        status = "Opened the run of \(RunInfo(url: dir, date: Self.creationDate(dir), scans: Self.scanCount(captures)).title)."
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
        stopMarking(); stopAdjustingFold()
        saveTask?.cancel()
        pages = []; captures = []; selection = nil; selectedIDs = []; anchor = nil; processing = []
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
    func quitCZUR() {
        CZURCheck.quitApp()
        ScanLog.shared.write("app", "asked CZUR Scanner to quit")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refreshDevice() }
    }

    func showCaptures() {
        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: workDir.path) ? workDir : Self.runsDir)
    }

    /// The page images Reveal in Finder shows (as processed, without the page edits); files deleted in Finder are left out.
    func revealableFiles(_ ids: [ScannedPage.ID]) -> [URL] {
        pages.filter { ids.contains($0.id) }.map(\.rawURL).filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func revealInFinder(_ ids: [ScannedPage.ID]) {
        let files = revealableFiles(ids)
        guard !files.isEmpty else { status = "The page image is no longer in the run folder."; return }
        NSWorkspace.shared.activateFileViewerSelecting(files)
    }

    // MARK: Selection

    /// Selects one page (nil: the live picture).
    func select(_ id: ScannedPage.ID?) {
        selection = id
        selectedIDs = id.map { [$0] } ?? []
        anchor = id
        selectionChanged()
    }

    /// A click on a thumbnail: plain selects one, ⌘ adds or removes one, Shift selects the range from the last click.
    func click(_ id: ScannedPage.ID, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.shift), let a = anchor, let i = pages.firstIndex(where: { $0.id == a }),
           let j = pages.firstIndex(where: { $0.id == id }) {
            selectedIDs = Set(pages[min(i, j)...max(i, j)].map(\.id))
            selection = id
        } else if modifiers.contains(.command) {
            if selectedIDs.contains(id) {
                selectedIDs.remove(id)
                if selection == id { selection = pages.last { selectedIDs.contains($0.id) }?.id }
            } else {
                selectedIDs.insert(id)
                selection = id
            }
            anchor = id
        } else {
            select(id)
            return
        }
        selectionChanged()
    }

    func selectAll() {
        guard !pages.isEmpty else { return }
        selectedIDs = Set(pages.map(\.id))
        if selection == nil { selection = pages.first?.id; anchor = selection }
        selectionChanged()
    }

    func selectNone() { select(nil) }

    /// ← / → in the page strip: the page before (-1) or after (1) the current one. False when there is none.
    @discardableResult
    func selectNeighbor(_ delta: Int) -> Bool {
        guard let i = selectedIndex, let p = pages[safe: i + delta] else { return false }
        select(p.id)
        return true
    }

    /// Selected pages in strip order.
    var selectedPages: [ScannedPage] { pages.filter { selectedIDs.contains($0.id) } }

    private func selectionChanged() {
        if selectedCapture?.id != markingCapture { stopMarking(); stopAdjustingFold() }
        refreshSelectedPreview()
        if let i = selectedIndex {
            status = selectedIDs.count > 1 ? "\(selectedIDs.count) pages selected" : "Page \(i + 1) selected"
        } else if waitingForSecondShot {
            status = "Shot 1 of 2 taken. Move your fingers to other places on the page, then scan again."
        } else if !busy {
            showScannerStatus(scannerStatus ?? "Ready. Press the foot pedal or Space to scan.")
        }
    }

    /// The pages a menu command acts on: the selection if the clicked page is in it, else the clicked page.
    func targets(for id: ScannedPage.ID?) -> [ScannedPage.ID] {
        guard let id else { return selectedPages.map(\.id) }
        return selectedIDs.contains(id) ? selectedPages.map(\.id) : [id]
    }

    // MARK: Page commands

    func move(_ id: ScannedPage.ID, by delta: Int) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard pages.indices.contains(j) else { return }
        pages.swapAt(i, j)
        saveManifestSoon()
    }

    /// Exclude from Export (or include again): the pages stay in the strip.
    func setExcluded(_ ids: [ScannedPage.ID], _ excluded: Bool) {
        for i in pages.indices where ids.contains(pages[i].id) { pages[i].excluded = excluded }
        saveManifestSoon()
    }

    func canDuplicate(_ ids: [ScannedPage.ID]) -> Bool { pages.contains { ids.contains($0.id) && $0.captureID != nil } }

    /// Duplicate: the pages of each scan get a scan of their own with its own copy of the photos, edits, options and
    /// marked lines, so either can be changed or removed without the other. The copies are included in exports.
    func duplicatePages(_ ids: [ScannedPage.ID]) {
        let chosen = pages.filter { ids.contains($0.id) }
        var order: [Capture.ID] = []
        for p in chosen { if let c = p.captureID, !order.contains(c) { order.append(c) } }
        var made: [ScannedPage] = []
        var again: [Capture.ID] = []
        do {
            for cid in order {
                guard let src = captures.first(where: { $0.id == cid }) else { continue }
                let mine = chosen.filter { $0.captureID == cid }
                let (copy, copies) = try duplicate(src, pages: mine)
                captures.append(copy)
                let after = pages.lastIndex { $0.id == mine.last?.id } ?? pages.count - 1
                pages.insert(contentsOf: copies, at: after + 1)
                made += copies
                // the page images are about to be replaced: make the copy's with the same (new) options
                if processing.contains(cid) { again.append(copy.id) }
            }
        } catch {
            status = "Duplicating failed: \(error.localizedDescription)"
            ScanLog.shared.write("pages", "duplicating failed: \(error)")
        }
        guard let first = made.first else { return }
        saveManifest()
        select(first.id)
        if made.count > 1 {
            selectedIDs = Set(made.map(\.id))
            selectionChanged()
        }
        if again.isEmpty || !autoProcess {
            if made.count == chosen.count { status = "Duplicated \(made.count) page\(made.count == 1 ? "" : "s")." }
        }
        ScanLog.shared.write("pages", "duplicated \(made.count): \(made.map(\.rawURL.lastPathComponent).joined(separator: ", "))")
        if autoProcess { for id in again { Task { await process(id) } } }
    }

    /// Copies the files of `src` and of `list` (some of its pages) under a new number. Nothing is left behind on failure.
    private func duplicate(_ src: Capture, pages list: [ScannedPage]) throws -> (Capture, [ScannedPage]) {
        let fm = FileManager.default
        // files of a failed scan can have a number that no capture has
        let used = Set(((try? fm.contentsOfDirectory(atPath: workDir.path)) ?? []).compactMap { f -> Int? in
            let parts = f.split(whereSeparator: { "-.".contains($0) })
            return parts.count > 1 && ["capture", "laser", "clean", "page"].contains(parts[0]) ? Int(parts[1]) : nil
        })
        var n = captureCount + 1
        while used.contains(n) { n += 1 }
        var written: [URL] = []
        // copyItem clones on APFS: the copies take almost no space
        func copy(_ from: URL, _ name: String) throws -> URL {
            let to = workDir.appendingPathComponent(String(format: name, n))
            try fm.copyItem(at: from, to: to)
            written.append(to)
            return to
        }
        do {
            let root = src.copyOf ?? src.number
            var c = Capture(number: n, still: try copy(src.still, "capture-%03d.\(src.still.pathExtension)"), options: src.options)
            c.second = try src.second.map { try copy($0, "capture-%03d-b.\($0.pathExtension)") }
            c.laser = try src.laser.map { try copy($0, "laser-%03d.\($0.pathExtension)") }
            c.clean = try src.clean.map { try copy($0, "clean-%03d.\($0.pathExtension)") }
            c.notes = src.notes; c.warnings = src.warnings; c.shape = src.shape; c.foundFold = src.foundFold; c.version = src.version
            c.copyOf = root
            c.copyIndex = (captures.filter { $0.copyOf == root }.compactMap(\.copyIndex).max() ?? 0) + 1
            let chosen = Set(list.map(\.id))
            let left = pages.filter { $0.captureID == src.id && !chosen.contains($0.id) }.compactMap(\.part)
            let removed = Set(src.removedParts ?? []).union(left)
            c.removedParts = removed.isEmpty ? nil : removed.sorted()
            let copies = try list.enumerated().map { k, p in
                let u = try copy(p.rawURL, "page-%03d-\(p.part ?? k + 1)-v\(src.version).\(p.rawURL.pathExtension)")
                var page = ScannedPage(rawURL: u, dpi: p.dpi)
                page.captureID = c.id
                page.adjustments = p.adjustments
                page.thumbnail = p.thumbnail
                return page
            }
            captureCount = n
            return (c, copies)
        } catch {
            for u in written { try? fm.removeItem(at: u) }   // only the copies made just now
            throw error
        }
    }

    /// Removes pages for good: their images go to the Trash, and so do a capture's photos once none of its pages
    /// is left. Processing a capture again leaves the removed parts out.
    func removePages(_ ids: [ScannedPage.ID]) {
        let gone = pages.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return }
        let firstIndex = pages.firstIndex { ids.contains($0.id) } ?? 0
        stopMarking(); stopAdjustingFold()
        pages.removeAll { ids.contains($0.id) }
        let inRun = { (u: URL) in u.deletingLastPathComponent().standardizedFileURL == self.workDir.standardizedFileURL }
        for p in gone where inRun(p.rawURL) { _ = trash(p.rawURL) }
        for cid in Set(gone.compactMap(\.captureID)) {
            guard let ci = captures.firstIndex(where: { $0.id == cid }) else { continue }
            if pages.contains(where: { $0.captureID == cid }) {
                captures[ci].removedParts = Array(Set((captures[ci].removedParts ?? []) + gone.filter { $0.captureID == cid }.compactMap(\.part))).sorted()
            } else {
                let c = captures[ci]
                for u in [c.still, c.second, c.laser, c.clean].compactMap({ $0 }) where inRun(u) { _ = trash(u) }
                captures.remove(at: ci)
            }
        }
        ScanLog.shared.write("pages", "removed \(gone.count): \(gone.map(\.rawURL.lastPathComponent).joined(separator: ", "))")
        saveManifest()
        select(pages.isEmpty ? nil : pages[min(firstIndex, pages.count - 1)].id)
        status = "Removed \(gone.count) page\(gone.count == 1 ? "" : "s"); the images are in the Trash."
    }

    /// Copy Adjustments: the selected page's edits and its scan's processing options.
    func copyAdjustments() {
        guard let i = selectedIndex else { return }
        copied = (pages[i].adjustments, selectedCapture?.options)
        status = "Adjustments of page \(i + 1) copied. Select pages and paste them (⌘⇧V)."
    }

    /// Paste Adjustments: the copied edits on each page, and the copied processing options on their scans
    /// (marked lines and the placed fold stay with their own photo); changed scans are processed again.
    func pasteAdjustments(to ids: [ScannedPage.ID]) {
        guard let copied else { return }
        for i in pages.indices where ids.contains(pages[i].id) {
            pages[i].adjustments = copied.adjustments
            if let raw = try? PageEditor.loadImage(pages[i].rawURL) {
                pages[i].thumbnail = PageEditor.render(raw, copied.adjustments, maxSide: 240)
            }
        }
        if let o = copied.options {
            for cid in Set(pages.filter { ids.contains($0.id) }.compactMap(\.captureID)) {
                updateOptions(of: cid) { cur in
                    let (cues, fold) = (cur.cues, cur.fold)
                    cur = o
                    cur.cues = cues; cur.fold = fold
                }
            }
        }
        saveManifestSoon()
        refreshSelectedPreview()
        status = "Adjustments pasted to \(ids.count) page\(ids.count == 1 ? "" : "s")."
    }

    var canPaste: Bool { copied != nil && !selectedIDs.isEmpty }

    /// Crop dragged on the page: no new preview needed (the crop is drawn over it); the thumbnail follows at the end.
    func setCrop(_ crop: CGRect, final: Bool) {
        guard let i = selectedIndex else { return }
        pages[i].adjustments.crop = crop
        saveManifestSoon()
        if final, let raw = try? PageEditor.loadImage(pages[i].rawURL) {
            pages[i].thumbnail = PageEditor.render(raw, pages[i].adjustments, maxSide: 240)
        }
    }

    func updateAdjustments(_ change: (inout PageAdjustments) -> Void) {
        guard let i = selectedIndex else { return }
        change(&pages[i].adjustments)
        saveManifestSoon()
        refreshSelectedPreview()
    }

    /// The image last shown in the big view, scaled to preview size once: slider changes re-render this copy instead
    /// of decoding the page file each time (112 ms -> 9 ms a step for a 1771x2673 page).
    private var workingImage: (url: URL, image: CGImage)?

    private func working(_ url: URL) -> CGImage? {
        if let w = workingImage, w.url == url { return w.image }
        guard let raw = try? PageEditor.loadImage(url) else { return nil }
        let img = PageEditor.render(raw, PageAdjustments(), maxSide: 1600) ?? raw
        workingImage = (url, img)
        return img
    }

    private func refreshSelectedPreview() {
        if showOriginal, let c = selectedCapture, let photo = working(c.still) {
            selectedPreview = photo
            previewIsOriginal = true
            return
        }
        previewIsOriginal = false
        guard let i = selectedIndex, let img = working(pages[i].rawURL) else {
            selectedPreview = nil; return
        }
        // the big preview shows the whole page; the crop is drawn over it (cropping in the preview looked like zoom)
        var uncropped = pages[i].adjustments
        uncropped.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        selectedPreview = PageEditor.render(img, uncropped, maxSide: 1600)
        pages[i].thumbnail = PageEditor.render(img, pages[i].adjustments, maxSide: 240)
    }

    /// Pages an export writes: the selected ones (or all when none is selected), without excluded pages.
    var exportPages: [ScannedPage] { (selectedIDs.isEmpty ? pages : selectedPages).filter { !$0.excluded } }

    private func render(_ list: [ScannedPage]) throws -> [PageExporter.Page] {
        try list.map { p in
            let raw = try PageEditor.loadImage(p.rawURL)
            guard let img = PageEditor.render(raw, p.adjustments) else { throw ScanError.scannerFailed("Cannot render a page") }
            return PageExporter.Page(image: img, dpi: p.dpi)
        }
    }

    func exportPDF(ocr: Bool) {
        let list = exportPages
        guard !list.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let folder = Self.exportFolder
        panel.directoryURL = folder
        panel.nameFieldStringValue = FileNamePattern().nextAvailable(in: folder).lastPathComponent
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Self.exportFolder = url.deletingLastPathComponent()
        let languages = Self.ocrLanguages
        busy = true
        status = ocr ? "Recognizing text and writing the PDF…" : "Writing the PDF…"
        Task {
            do {
                let rendered = try render(list)
                try await Task.detached { try PageExporter.writePDF(rendered, to: url, ocr: ocr, languages: languages) }.value
                status = "Saved \(url.lastPathComponent) (\(rendered.count) pages)."
            } catch {
                status = "Export failed: \(error)"
            }
            busy = false
        }
    }

    func exportPNGs() {
        let list = exportPages
        guard !list.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.directoryURL = Self.exportFolder
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Self.exportFolder = folder
        do {
            let files = try PageExporter.writePNGs(try render(list), folder: folder, base: "Page")
            status = "Saved \(files.count) PNG files in \(folder.lastPathComponent)."
        } catch {
            status = "Export failed: \(error)"
        }
    }

    // MARK: Settings

    static let autoTrashKey = "autoTrashEnabled", autoTrashDaysKey = "autoTrashDays"
    static let ocrLanguagesKey = "ocrLanguages", exportFolderKey = "exportFolder"

    /// Settings > Maximum crop on each side, percent: the range of the crop sliders (the handles are not limited).
    static let cropMaxKey = "cropMaxPercent", defaultCropMax = 75
    static func clampedCropMax(_ v: Int) -> Int { min(90, max(5, v)) }
    /// Upper end of a crop slider: the maximum, or the current inset when that is larger.
    static func cropSliderUpper(maximum: Int, value: Double) -> Double { max(Double(clampedCropMax(maximum)), value) }

    /// Settings > Text recognition languages: Vision codes in the order shown.
    static let ocrChoices: [(code: String, name: String)] = [
        ("en-US", "English"), ("fr-FR", "French"), ("de-DE", "German"), ("es-ES", "Spanish"),
        ("th-TH", "Thai"), ("it-IT", "Italian"), ("ja-JP", "Japanese"), ("zh-Hans", "Chinese (Simplified)"),
    ]
    static let defaultOCRLanguages = "en-US,de-DE,th-TH"

    /// The checked languages for PDF with OCR (never empty).
    static var ocrLanguages: [String] {
        let saved = (UserDefaults.standard.string(forKey: ocrLanguagesKey) ?? defaultOCRLanguages).split(separator: ",").map(String.init)
        let list = ocrChoices.map(\.code).filter(saved.contains)
        return list.isEmpty ? ["en-US"] : list
    }

    /// Where the last export went (Documents at first); export dialogs open there.
    static var exportFolder: URL {
        get {
            if let p = UserDefaults.standard.string(forKey: exportFolderKey),
               FileManager.default.fileExists(atPath: p) { return URL(fileURLWithPath: p, isDirectory: true) }
            return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        }
        set { UserDefaults.standard.set(newValue.path, forKey: exportFolderKey) }
    }

    /// Settings > Automatically move past captures to the Trash: runs older than the set number of days go to the
    /// Trash when the app opens.
    func trashOldRuns() {
        let d = UserDefaults.standard
        guard d.bool(forKey: Self.autoTrashKey) else { return }
        let days = d.object(forKey: Self.autoTrashDaysKey) == nil ? 30 : max(1, d.integer(forKey: Self.autoTrashDaysKey))
        let limit = Date().addingTimeInterval(-Double(days) * 86_400)
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: Self.runsDir, includingPropertiesForKeys: nil)) ?? []
        var n = 0
        for dir in dirs where dir.hasDirectoryPath && dir.standardizedFileURL != workDir.standardizedFileURL
            && Self.creationDate(dir) < limit {
            if trash(dir) { n += 1 }
        }
        if n > 0 {
            ScanLog.shared.write("app", "moved \(n) runs older than \(days) days to the Trash")
            status = "Moved \(n) run\(n == 1 ? "" : "s") older than \(days) days to the Trash."
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
