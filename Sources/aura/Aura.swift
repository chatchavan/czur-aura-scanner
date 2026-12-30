import ArgumentParser
import AuraCore
import AuraDevice
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct Aura: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "aura",
        abstract: "Probe and drive a CZUR Aura book scanner (USB 04fc:1101).",
        subcommands: [Devices.self, Descriptors.self, Formats.self, Probe.self, Get.self, Command.self, Watch.self, Status.self, Release.self, Grab.self, Process.self, FoldCommand.self, Laser.self])
}

func printErr(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

func parseNumber(_ s: String) throws -> Int {
    let t = s.lowercased()
    if t.hasPrefix("0x"), let v = Int(t.dropFirst(2), radix: 16) { return v }
    if let v = Int(t) { return v }
    throw ValidationError("Not a number: \(s)")
}

/// Which USB device to talk to (default: the Aura).
struct DeviceOptions: ParsableArguments {
    @Option(help: "USB vendor id (default 0x04fc).") var vid = "0x04fc"
    @Option(help: "USB product id (default 0x1101).") var pid = "0x1101"

    func open() throws -> USBDevice {
        try USBDevice(vendorID: UInt16(parseNumber(vid)), productID: UInt16(parseNumber(pid)))
    }
}

struct Devices: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List USB devices and cameras; mark the Aura.")
    @Flag(help: "List every USB device, not only cameras and the Aura.") var all = false

    func run() async throws {
        let usb = USBDevice.list()
        let aura = usb.filter { $0.vendorID == AuraIDs.vendorID && $0.productID == AuraIDs.productID }
        print(aura.isEmpty ? "Aura (04fc:1101): not connected" : "Aura (04fc:1101): connected")
        print("\nUSB devices:")
        for d in usb where all || d.vendorID == AuraIDs.vendorID || !d.name.isEmpty {
            print(String(format: "  %@  location 0x%08x  bcd %04x  %@ %@", d.idString, d.locationID, d.bcdDevice, d.name,
                         d.serial.isEmpty ? "" : "serial \(d.serial)"))
        }
        print("\nCameras (AVFoundation):")
        for c in Camera.list() { print("  \(c.name)  [\(c.modelID)]\(c.isAura ? "  <- Aura" : "")") }
    }
}

struct Descriptors: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Read and decode the USB configuration descriptor (read-only).")
    @OptionGroup var device: DeviceOptions
    @Option(help: "Also save the raw bytes to this file.") var save: String?
    @Option(help: "Decode a saved .bin file instead of reading the device.") var file: String?

    func run() async throws {
        let bytes: [UInt8]
        if let file {
            bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: file)))
        } else {
            bytes = try device.open().configurationDescriptor()
        }
        if let save { try Data(bytes).write(to: URL(fileURLWithPath: save)); print("Saved \(bytes.count) bytes to \(save)") }
        print(try UVCConfiguration.parse(bytes).report())
    }
}

struct Formats: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List the formats AVFoundation offers for a camera.")
    @Option(help: "Camera name or unique id (default: the Aura).") var camera: String?

    func run() async throws {
        guard let dev = Camera.find(camera) else { throw ValidationError("Camera not found. Cameras: \(Camera.list().map(\.name))") }
        print("\(dev.localizedName) [\(dev.modelID)]")
        for f in Camera.formats(of: dev) { print("  \(f)") }
    }
}

struct Get: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "A read-only UVC class request (GET_CUR/LEN/INFO/MIN/MAX/DEF) to one unit and selector.")
    @OptionGroup var device: DeviceOptions
    @Option(help: "Unit id (default: the CZUR extension unit from the descriptor, else 1).") var unit: String?
    @Option(help: "Control selector, e.g. 0x0a.") var selector: String
    @Option(help: "Bytes to read (default: GET_LEN, else 4).") var length: String?
    @Option(help: "cur, len, info, min, max, def, res.") var request = "cur"

    func run() async throws {
        let dev = try device.open()
        let config = try UVCConfiguration.parse(try dev.configurationDescriptor())
        let vc = config.videoControlInterface ?? 0
        let u = try unit.map { UInt8(try parseNumber($0)) } ?? AuraExtensionUnit.pickUnit(in: config)?.unitID ?? 1
        let xu = AuraExtensionUnit(transport: dev, unit: u, interface: vc)
        let sel = UInt8(try parseNumber(selector))
        let req: UVCRequest = switch request {
        case "len": .getLen
        case "info": .getInfo
        case "min": .getMin
        case "max": .getMax
        case "def": .getDef
        case "res": .getRes
        default: .getCur
        }
        let n = try length.map(parseNumber) ?? ((try? xu.length(of: sel)) ?? 4)
        let b = try xu.read(selector: sel, length: n, request: req)
        print(String(format: "unit %d selector 0x%02x %@ (%d bytes): ", u, sel, request, b.count) + hexDump(b))
    }
}

func hexDump(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }

struct Probe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Read-only survey of the scanner: descriptors, camera formats, every extension-unit selector's INFO/LEN and the "
            + "current value of the known CZUR read selectors. Writes a folder for docs-dev.")
    @OptionGroup var device: DeviceOptions
    @Option(help: "Output folder (default Sample/probe-<date>).") var out: String?
    @Option(help: "Camera name for the AVFoundation part (default: the Aura).") var camera: String?
    @Flag(help: "Also test whether the device could be opened exclusively (opens and closes it at once).") var tryExclusive = false

    func run() async throws {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let dir = URL(fileURLWithPath: out ?? "Sample/probe-\(stamp)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var report = "aura probe \(stamp)\n\n"
        func say(_ s: String) { print(s); report += s + "\n" }

        let dev = try device.open()
        say("USB \(dev.info.idString) \"\(dev.info.name)\" location \(String(format: "0x%08x", dev.info.locationID)) bcd \(String(format: "%04x", dev.info.bcdDevice))")
        if tryExclusive {
            let exclusive = dev.tryOpenExclusive()
            say("exclusive open: \(exclusive == 0 ? "possible" : USBError(code: exclusive, context: "refused").description)")
        }
        let bytes = try dev.configurationDescriptor()
        try Data(bytes).write(to: dir.appendingPathComponent("configuration.bin"))
        let config = try UVCConfiguration.parse(bytes)
        say("\n" + config.report())

        let vc = config.videoControlInterface ?? 0
        let czurUnit = dev.info.vendorID == AuraIDs.vendorID ? AuraExtensionUnit.pickUnit(in: config)?.unitID : nil
        for x in config.extensionUnits {
            say("extension unit \(x.unitID) \(x.guid):")
            let xu = AuraExtensionUnit(transport: dev, unit: x.unitID, interface: vc)
            for sel in x.selectors.map({ UInt8($0) }) {
                if CZURSelector.isFirmware(sel) { say(String(format: "  0x%02x: firmware selector, skipped", sel)); continue }
                var line = String(format: "  0x%02x:", sel)
                if let info = try? xu.read(selector: sel, length: 1, request: .getInfo) { line += " info " + hexDump(info) }
                else { line += " info -" }
                let len = try? xu.length(of: sel)
                line += " len \(len.map(String.init) ?? "-")"
                // GET_CUR only for selectors CZUR itself reads, with CZUR's lengths; never the laser chunk pipe.
                let czurReads: [UInt8: Int] = [0x0a: 4, 0x0b: 256, 0x0e: 21, 0x0f: 256, 0x12: 5, 0x17: 256, 0x1a: 255, 0x1b: 1, 0x1d: 64, 0x1f: 256]
                if x.unitID == czurUnit, let n = czurReads[sel] {
                    do { line += " cur " + hexDump(try xu.read(selector: sel, length: len ?? n)) }
                    catch { line += " cur error: \(error)" }
                }
                say(line)
            }
        }

        say("\nAVFoundation:")
        if let cam = Camera.find(camera) {
            say("\(cam.localizedName) [\(cam.modelID)]")
            for f in Camera.formats(of: cam) { say("  \(f)") }
        } else {
            say("  camera not found; cameras: \(Camera.list().map(\.name))")
        }
        try report.write(to: dir.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        print("\nWrote \(dir.path)")
    }
}

struct Command: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Send a known CZUR command (\(CZURCommand.allCases.map(\.rawValue).joined(separator: ", "))). Active commands need --yes.")
    @OptionGroup var device: DeviceOptions
    @Argument(help: "Command name.") var name: String
    @Flag(help: "Confirm a command that makes the scanner act (laser, capture).") var yes = false

    func run() async throws {
        guard let cmd = CZURCommand(rawValue: name) else { throw ValidationError("Unknown command \(name)") }
        if cmd.isActive && !yes { throw ValidationError("\(name) makes the scanner act: add --yes") }
        let dev = try device.open()
        let config = try UVCConfiguration.parse(try dev.configurationDescriptor())
        let xu = AuraExtensionUnit(transport: dev, unit: AuraExtensionUnit.pickUnit(in: config)?.unitID ?? 1,
                                   interface: config.videoControlInterface ?? 0)
        try xu.send(cmd)
        print("Sent \(name): selector \(String(format: "0x%02x", cmd.selector.rawValue)) \(cmd.frame)")
    }
}

struct Watch: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Poll extension-unit selectors and print every change with a time stamp (press the pedal and the knob).")
    @OptionGroup var device: DeviceOptions
    @Option(help: "Selectors to poll, comma separated (with length: 0x0a:4).") var selectors = "0x0a:4,0x0e:21,0x1b:1"
    @Option(help: "Seconds between polls.") var interval = 0.1
    @Option(help: "Stop after this many seconds (0 = until Ctrl-C).") var seconds = 0.0

    func run() async throws {
        let dev = try device.open()
        let config = try UVCConfiguration.parse(try dev.configurationDescriptor())
        let xu = AuraExtensionUnit(transport: dev, unit: AuraExtensionUnit.pickUnit(in: config)?.unitID ?? 1,
                                   interface: config.videoControlInterface ?? 0)
        let list: [(UInt8, Int)] = try selectors.split(separator: ",").map { item in
            let p = item.split(separator: ":")
            return (UInt8(try parseNumber(String(p[0]))), p.count > 1 ? try parseNumber(String(p[1])) : 4)
        }
        var last: [UInt8: String] = [:]
        let start = Date()
        let fmt = DateFormatter(); fmt.dateFormat = "HH:mm:ss.SSS"
        print("Polling \(list.map { String(format: "0x%02x", $0.0) }) every \(interval) s. Ctrl-C to stop.")
        while seconds == 0 || Date().timeIntervalSince(start) < seconds {
            for (sel, n) in list {
                let v: String
                do { v = hexDump(try xu.read(selector: sel, length: n)) } catch { v = "error \(error)" }
                if last[sel] != v {
                    print("\(fmt.string(from: Date()))  \(String(format: "0x%02x", sel)): \(v)")
                    last[sel] = v
                }
            }
            try await Task.sleep(nanoseconds: UInt64(interval * 1e9))
        }
    }
}

struct Status: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Read the UVC status interrupt endpoint and print every event (pedal, knob, still trigger).",
        discussion: """
        macOS's camera driver (UVCAssistant) owns the endpoint. --capture detaches the scanner from it (needs sudo; \
        the camera is gone from AVFoundation until the command ends and gives it back). If the command is killed hard, \
        run `sudo aura release` or replug the scanner.
        """)
    @OptionGroup var device: DeviceOptions
    @Flag(help: "Detach the scanner from macOS's drivers first (root).") var capture = false
    @Option(help: "Stop after this many seconds (0 = until Ctrl-C).") var seconds = 0.0
    @Option(help: "Also append events to this file.") var log: String?

    func run() throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        var dev = try device.open()
        let config = try UVCConfiguration.parse(try dev.configurationDescriptor())
        let ifc = UInt8(config.videoControlInterface ?? 0)
        let ep = UInt8(config.statusEndpoint?.address ?? 0x81)
        if capture {
            try dev.reenumerate(capture: true)
            print("Captured; waiting for the scanner to re-enumerate…")
            dev = try reopen(device)
            try dev.openAndConfigure()
        }
        let captured = dev
        let release: @Sendable () -> Void = {
            if capture { try? captured.reenumerate(capture: false); print("Released the scanner to macOS.") }
        }
        for sig in [SIGINT, SIGTERM, SIGALRM] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            src.setEventHandler { release(); Foundation.exit(0) }
            src.resume()
            keepAlive.append(src)
        }
        if seconds > 0 { alarm(UInt32(seconds)) }
        let intf: USBInterfaceHandle
        do { intf = try dev.openInterface(ifc) } catch { release(); throw error }
        let logURL = log.map { URL(fileURLWithPath: $0) }
        print(String(format: "Listening on interface %d endpoint 0x%02x. Ctrl-C to stop.", ifc, ep))
        let fmt = DateFormatter(); fmt.dateFormat = "HH:mm:ss.SSS"
        while true {
            do {
                let b = try intf.read(endpoint: ep, maxLength: 128)
                let line = "\(fmt.string(from: Date()))  \(hexDump(b))  \(describeStatus(b))"
                print(line)
                if let u = logURL { appendLine(line, to: u) }
            } catch {
                print("Read failed: \(error)")
                release()
                throw ExitCode(1)
            }
        }
    }
}

nonisolated(unsafe) var keepAlive: [DispatchSourceSignal] = []

func appendLine(_ line: String, to url: URL) {
    let data = Data((line + "\n").utf8)
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
    else { try? data.write(to: url) }
}

/// Finds the device again after a re-enumeration (up to 10 s).
func reopen(_ d: DeviceOptions) throws -> USBDevice {
    var last: Error = ValidationError("device did not come back")
    for _ in 0..<50 {
        Thread.sleep(forTimeInterval: 0.2)
        do { return try d.open() } catch { last = error }
    }
    throw last
}

struct Release: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Give a captured scanner back to macOS's drivers (sudo).")
    @OptionGroup var device: DeviceOptions
    func run() throws { try device.open().reenumerate(capture: false); print("Released.") }
}

/// UVC 1.1 section 2.4.2.2: status packet. Type 1 = VideoControl, 2 = VideoStreaming (event 0 = button press).
func describeStatus(_ b: [UInt8]) -> String {
    guard b.count >= 3 else { return "" }
    switch b[0] & 0x0f {
    case 1: return "VideoControl: entity \(b[1]) event \(b[2])" + (b.count > 3 ? " selector \(b[3])" : "")
    case 2: return "VideoStreaming: interface \(b[1]) event \(b[2])" + (b[2] == 0 && b.count > 3 ? (b[3] == 1 ? " BUTTON PRESSED" : " button released") : "")
    default: return "type \(b[0])"
    }
}

struct Process: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Process a capture into pages: book (laser flattening, split, fingers) or flat (sheet, perspective).")
    @Option(help: "book, flat or raw (photo as taken).") var mode = "book"
    @Option(help: "Full-resolution still (PNG/JPEG).") var still: String
    @Option(help: "Same page with the fingers moved (two-shot finger removal).") var second: String?
    @Option(help: "Preview frame with the laser lines (book mode).") var laser: String?
    @Option(help: "Preview frame of the same scene without the laser (page area).") var clean: String?
    @Option(help: "Output folder.") var out = "."
    @Flag(help: "Keep fingers.") var keepFingers = false
    @Option(help: "Laser gain (height = displacement / gain), default from AuraGeometry.") var laserGain: Double?
    @Option(help: "Camera height above the mat in mm, default from AuraGeometry.") var cameraHeight: Double?
    @Flag(help: "Also write the flattened spread before splitting.") var spread = false
    @Option(help: "Book mode: automatic, flat (square up the paper only) or curved (always flatten with the laser lines).")
    var shape = "automatic"
    @Option(help: "Book mode: the fold, as still pixels \"x,y x,y\" (default: found in the photo).") var fold: String?
    @Flag(help: "Book mode: do not split the spread.") var noSplit = false
    @Flag(help: "Do not straighten the page.") var noDeskew = false
    @Flag(help: "Book mode: do not straighten along the text lines.") var noTextLines = false
    @Option(parsing: .singleValue, help: "Book mode: a line that should be straight, as still pixels \"x,y x,y ...\" (repeatable).")
    var cue: [String] = []

    func run() throws {
        guard let m = ScanProcessor.Mode(rawValue: mode) else { throw ValidationError("--mode book, flat or raw") }
        let load = { (p: String) throws -> CGImage in try PageEditor.loadImage(URL(fileURLWithPath: p)) }
        var o = ScanProcessor.Options()
        o.removeFingers = !keepFingers
        o.cues = []
        let stillImage = try load(still)
        let points = { (c: String) in
            c.split(separator: " ").compactMap { pair -> SIMD2<Double>? in
                let v = pair.split(separator: ",").compactMap { Double($0) }
                return v.count == 2 ? SIMD2(v[0] / Double(stillImage.width), v[1] / Double(stillImage.height)) : nil
            }
        }
        if let f = fold {
            let p = points(f)
            guard p.count == 2 else { throw ValidationError("--fold needs two x,y points") }
            o.fold = Fold(top: p[0], bottom: p[1])
        }
        for c in cue {
            let pts = points(c)
            guard pts.count >= 2 else { throw ValidationError("--cue needs at least two x,y points") }
            o.cues.append(pts)
        }
        guard let sh = ScanProcessor.PageShape(rawValue: shape) else { throw ValidationError("--shape automatic, flat or curved") }
        o.shape = sh; o.split = !noSplit; o.deskew = !noDeskew; o.straightenText = !noTextLines
        if let v = laserGain { o.geometry.laserGain = v }
        if let v = cameraHeight { o.geometry.cameraHeight = v }
        let t0 = Date()
        let r = try ScanProcessor.process(still: try load(still), secondStill: try second.map(load), laserFrame: try laser.map(load),
                                          cleanFrame: try clean.map(load), mode: m, options: o)
        let dir = URL(fileURLWithPath: out)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = URL(fileURLWithPath: still).deletingPathExtension().lastPathComponent
        for (i, p) in r.pages.enumerated() {
            guard let img = p.cgImage() else { continue }
            let url = dir.appendingPathComponent("\(base)-p\(i + 1).png")
            try PageEditor.write(img, to: url)
            print("Wrote \(url.path) (\(p.width)x\(p.height))")
        }
        if spread, m == .book, let lf = laser {
            let flat = BookFlattener.flatten(still: try Bitmap(cgImage: try load(still)), laserFrame: try Bitmap(cgImage: try load(lf)),
                                             cleanFrame: try clean.map { try Bitmap(cgImage: try load($0)) }, geometry: o.geometry,
                                             straightenText: o.straightenText,
                                             cues: o.cues.map { $0.map { SIMD2($0.x * Double(stillImage.width), $0.y * Double(stillImage.height)) } })
            if let f = flat, let img = f.image.cgImage() {
                try PageEditor.write(img, to: dir.appendingPathComponent("\(base)-spread.jpg"))
                print("Spread gutter x \(f.gutterX.map(String.init) ?? "none")")
            }
        }
        print(r.notes.joined(separator: "; "), String(format: "(%.1f s)", Date().timeIntervalSince(t0)))
        if let f = r.fold {
            print(String(format: "fold %.0f,%.0f %.0f,%.0f", f.top.x * Double(stillImage.width), f.top.y * Double(stillImage.height),
                         f.bottom.x * Double(stillImage.width), f.bottom.y * Double(stillImage.height)))
        }
        for w in r.warnings { print("WARNING: \(w)") }
    }
}

struct FoldCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "fold", abstract: "Find the fold of a spread in stills and print it with its score.")
    @Argument(help: "Stills.") var stills: [String]
    func run() throws {
        for s in stills {
            let r = FoldFinder.measure(try Bitmap(cgImage: try PageEditor.loadImage(URL(fileURLWithPath: s))))
            let f = r.fold.map { String(format: "%.0f,%.0f %.0f,%.0f", $0.top.x, $0.top.y, $0.bottom.x, $0.bottom.y) } ?? "none"
            print(String(format: "%.2f", r.score), f, s)
        }
    }
}

struct Laser: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Find the laser lines in a preview frame and print them.")
    @Argument(help: "Frame image.") var frame: String
    @Option(help: "Frame of the same scene without the laser: count red printing along the lines.") var clean: String?
    @Option(help: "The still of the same scene: leave its red printing out of the search (as the app does).") var still: String?
    @Option(help: "Write the frame with the found lines (green), segments (blue) and left-out pixels (grey).") var overlay: String?
    @Flag(help: "Search only the red the laser added over --clean (as the app does when it has a laser-off frame).") var subtract = false
    func run() throws {
        var bmp = try Bitmap.load(URL(fileURLWithPath: frame))
        if subtract, let c = clean { bmp = LaserLines.laserAdded(laser: bmp, clean: try Bitmap.load(URL(fileURLWithPath: c))) }
        var ignore: [UInt8]?
        if let st = still {
            let sb = try Bitmap.load(URL(fileURLWithPath: st))
            let map = FrameMapping(preview: (bmp.width, bmp.height), still: (sb.width, sb.height))
            let ref = BookFlattener.reference(still: sb, width: bmp.width, height: bmp.height, mapping: map)
            ignore = LaserLines.printMask(reference: ref)
            print("left out: \(ignore!.reduce(0) { $0 + Int($1) }) px of red in the still")
        }
        let segs = LaserLines.segments(bmp, ignore: ignore)
        print("\(bmp.width)x\(bmp.height), red pixels \(LaserLines.redPixelCount(bmp)), \(segs.count) segments")
        for s in segs.sorted(by: { $0.xs[0] < $1.xs[0] }) {
            print(String(format: "  x %4d-%4d  y %6.1f -> %6.1f", s.xs.first!, s.xs.last!, s.ys.first!, s.ys.last!))
        }
        if let found = LaserLines.detect(bmp, ignore: ignore) {
            for (i, b) in found.baselines.enumerated() {
                print(String(format: "line %d: mat ends found at y = %.4f x + %.1f", i, b.slope, b.intercept))
            }
        }
        guard let scan = LaserLines.detect(bmp, ignore: ignore,
                                           calibrated: AuraGeometry().baselines(width: bmp.width, height: bmp.height))
        else { print("no lines"); return }
        if let o = overlay {
            let w = bmp.width
            func put(_ x: Int, _ y: Int, _ c: (UInt8, UInt8, UInt8)) {
                guard x >= 0, y >= 0, x < w, y < bmp.height else { return }
                let i = (y * w + x) * 4; bmp.pixels[i] = c.0; bmp.pixels[i + 1] = c.1; bmp.pixels[i + 2] = c.2
            }
            if let ig = ignore { for k in ig.indices where ig[k] == 1 { put(k % w, k / w, (128, 128, 128)) } }
            for sg in segs { for (x, y) in zip(sg.xs, sg.ys) { put(x, Int(y.rounded()) + 3, (0, 0, 255)) } }
            for l in scan.lines { for x in 0..<w where !l[x].isNaN { put(x, Int(l[x].rounded()), (0, 255, 0)) } }
            if let img = bmp.cgImage() { try PageEditor.write(img, to: URL(fileURLWithPath: o)) }
        }
        for i in scan.lines.indices {
            let d = scan.displacement(i)
            print(String(format: "line %d: baseline y = %.4f x + %.1f, max displacement %.1f px at x %d", i,
                         scan.baselines[i].slope, scan.baselines[i].intercept, d.max() ?? 0, d.firstIndex(of: d.max() ?? 0) ?? -1))
        }
        if let c = clean {
            let n = LaserLines.redPrintingNearLines(clean: try Bitmap.load(URL(fileURLWithPath: c)), scan: scan)
            print("red printing along the lines: \(n) px (warning from \(ScanProcessor.redPrintingLimit))")
        }
    }
}

struct Grab: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Save one frame from the camera (largest format unless --size).")
    @Option(help: "Camera name or unique id (default: the Aura).") var camera: String?
    @Option(help: "Format size, e.g. 4320x3240.") var size: String?
    @Option(help: "Output file (.png or .jpg).") var out = "grab.png"
    @Option(help: "Frames to skip first (auto exposure settles).") var skip = 10

    func run() async throws {
        guard await Camera.authorize() else { throw ValidationError("No camera permission (System Settings, Privacy & Security, Camera)") }
        guard let dev = Camera.find(camera) else { throw ValidationError("Camera not found. Cameras: \(Camera.list().map(\.name))") }
        let preferred: (width: Int, height: Int)? = try size.map {
            let p = $0.lowercased().split(separator: "x")
            guard p.count == 2, let w = Int(p[0]), let h = Int(p[1]) else { throw ValidationError("Size like 4320x3240") }
            return (w, h)
        }
        let s = try CameraSession(device: dev, preferred: preferred)
        s.start()
        defer { s.stop() }
        for _ in 0..<skip { _ = try await s.grab() }
        let t0 = Date()
        let img = try await s.grab()
        let url = URL(fileURLWithPath: out)
        let type = url.pathExtension.lowercased() == "png" ? UTType.png : UTType.jpeg
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw ValidationError("Cannot write \(out)")
        }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ValidationError("Cannot write \(out)") }
        print("\(dev.localizedName) \(s.activeFormat?.description ?? ""): \(img.width)x\(img.height) -> \(out) (\(String(format: "%.2f", Date().timeIntervalSince(t0))) s)")
    }
}
