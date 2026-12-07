@preconcurrency import AuraCore
import AVFoundation
import CoreImage
import CoreMedia
import Foundation

/// One AVFoundation format of a camera, as offered to apps.
public struct CameraFormat: Sendable, Equatable, CustomStringConvertible {
    public var width: Int
    public var height: Int
    public var codec: String
    public var maxFPS: Double
    public var description: String { String(format: "%dx%d %@ up to %.1f fps", width, height, codec, maxFPS) }
}

public struct CameraInfo: Sendable, Equatable {
    public var uniqueID: String
    public var name: String
    public var modelID: String
    public var isAura: Bool { modelID == AuraIDs.avModelID }
}

public enum Camera {
    public static func devices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera], mediaType: .video, position: .unspecified
        ).devices
    }

    public static func list() -> [CameraInfo] {
        devices().map { CameraInfo(uniqueID: $0.uniqueID, name: $0.localizedName, modelID: $0.modelID) }
    }

    /// The Aura if connected, else the camera whose name or unique id contains `match`.
    public static func find(_ match: String? = nil) -> AVCaptureDevice? {
        let all = devices()
        if let match, !match.isEmpty {
            return all.first { $0.localizedName.localizedCaseInsensitiveContains(match) || $0.uniqueID == match }
        }
        return all.first { $0.modelID == AuraIDs.avModelID }
    }

    public static func formats(of device: AVCaptureDevice) -> [CameraFormat] {
        device.formats.map { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            return CameraFormat(width: Int(d.width), height: Int(d.height), codec: fourCC(sub),
                                maxFPS: f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)
        }
    }

    public static func fourCC(_ v: FourCharCode) -> String {
        let bytes = [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)]
        let s = String(bytes: bytes.map { $0 >= 32 && $0 < 127 ? $0 : 0x3F }, encoding: .ascii) ?? "?"
        return s.trimmingCharacters(in: .whitespaces)
    }

    public static func authorize() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }
}

/// A running capture session: delivers frames for the live preview and grabs a frame on request.
/// The largest format is chosen unless `preferred` is given. Grabbing waits for the next frame after the call.
public final class CameraSession: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public let session = AVCaptureSession()
    public let device: AVCaptureDevice
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "aura.camera")
    private var waiters: [UUID: CheckedContinuation<CGImage, Error>] = [:]
    private let lock = NSLock()
    private let ciContext = CIContext()
    /// Called on the capture queue for every frame (preview, motion detection). Keep it cheap.
    public var onFrame: ((CVPixelBuffer) -> Void)?
    public private(set) var activeFormat: CameraFormat?
    private let preferred: (width: Int, height: Int)?
    /// Size of the format last selected, the time of that selection, and whether this session holds the device lock.
    /// On macOS the session re-applies its preset (1920x1080 on the Aura) whenever it reconfigures, e.g. when a
    /// preview layer attaches; holding the configuration lock while running keeps the chosen format.
    private var desired: (width: Int, height: Int)?
    private var lastSelect = Date.distantPast
    private var holdsLock = false
    private var loggedFirstFrame = false
    private let stateLock = NSLock()
    /// Size of the last frame delivered.
    public private(set) var frameSize: (width: Int, height: Int)?
    private var startedAt = Date()
    private var lastFrameAt: Date?
    private var lastLumaAt = Date.distantPast
    private var lastMaxLuma = 255

    /// Whether the stream delivers a picture: frames stopped (another app holds the camera, or the device went away
    /// without leaving the list) or all frames black (the Aura after a USB reconnect, 2026-12-07).
    public enum Health: Equatable { case starting, ok, noFrames, black }
    public func health(now: Date = Date(), grace: TimeInterval = 4) -> Health {
        stateLock.lock(); defer { stateLock.unlock() }
        guard let last = lastFrameAt else { return now.timeIntervalSince(startedAt) > grace ? .noFrames : .starting }
        if now.timeIntervalSince(last) > grace { return .noFrames }
        return lastMaxLuma < Self.blackLuma ? .black : .ok
    }
    /// A frame whose brightest sampled pixel is below this is black (an empty mat still shows the lit mat edges).
    static let blackLuma = 16

    /// Brightest of a 16 x 16 grid of pixels (BGRA), 0-255.
    static func maxLuma(_ pb: CVPixelBuffer) -> Int {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return 255 }
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return 255 }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), rb = CVPixelBufferGetBytesPerRow(pb)
        var best = 0
        for j in 0..<16 { for i in 0..<16 {
            let p = base + (h * (2 * j + 1) / 32) * rb + (w * (2 * i + 1) / 32) * 4
            best = max(best, (Int(p[0]) + 2 * Int(p[1]) + Int(p[2])) / 4)
        } }
        return best
    }

    public init(device: AVCaptureDevice, preferred: (width: Int, height: Int)? = nil) throws {
        self.device = device
        self.preferred = preferred
        super.init()
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        guard session.canAddInput(input) else { throw ScanErrorDevice("Cannot use camera \(device.localizedName)") }
        session.addInput(input)
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { throw ScanErrorDevice("Cannot add video output") }
        session.addOutput(output)
        session.commitConfiguration()
        try select(preferred: preferred)
    }

    /// Switches the camera to the format of the given size, or the largest one.
    public func select(preferred: (width: Int, height: Int)?) throws {
        let fmts = device.formats
        func area(_ f: AVCaptureDevice.Format) -> Int {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return Int(d.width) * Int(d.height)
        }
        let pick: AVCaptureDevice.Format?
        if let p = preferred {
            pick = fmts.first {
                let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                return Int(d.width) == p.width && Int(d.height) == p.height
            }
        } else {
            pick = fmts.max { area($0) < area($1) }
        }
        guard let f = pick else { throw ScanErrorDevice("No camera format \(preferred.map { "\($0.width)x\($0.height)" } ?? "")") }
        stateLock.lock(); defer { stateLock.unlock() }
        if !holdsLock { try device.lockForConfiguration(); holdsLock = true }   // kept until stop()
        device.activeFormat = f
        let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        desired = (Int(d.width), Int(d.height))
        lastSelect = Date()
        activeFormat = Camera.formats(of: device).first {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return $0.width == Int(d.width) && $0.height == Int(d.height)
        }
    }

    /// Starts the session. The format is set again once running: startRunning() applies the session preset,
    /// which replaced the 4:3 preview by 1920x1080 (seen on the Aura 2026-12-03).
    public func start() {
        stateLock.lock(); startedAt = Date(); lastFrameAt = nil; stateLock.unlock()
        queue.async {
            self.session.startRunning()
            try? self.select(preferred: self.preferred)
        }
    }
    public func stop() {
        queue.async {
            self.session.stopRunning()
            self.stateLock.lock()
            if self.holdsLock { self.device.unlockForConfiguration(); self.holdsLock = false }
            self.stateLock.unlock()
        }
    }

    /// Safety net: frames of another size than the selected format for more than 1.5 s mean the session changed the
    /// format behind our back; select it again.
    private func checkFrameSize(_ pb: CVPixelBuffer) {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        stateLock.lock()
        frameSize = (w, h)
        let want = desired, since = Date().timeIntervalSince(lastSelect), first = !loggedFirstFrame
        loggedFirstFrame = true
        stateLock.unlock()
        if first { ScanLog.shared.write("camera", "first frame \(w)x\(h), format \(want.map { "\($0.width)x\($0.height)" } ?? "?")") }
        guard let want, want.width != w || want.height != h, since > 1.5 else { return }
        ScanLog.shared.write("camera", "frames are \(w)x\(h), selected \(want.width)x\(want.height): selecting again")
        stateLock.lock(); lastSelect = Date(); stateLock.unlock()
        queue.async { try? self.select(preferred: want) }
    }

    /// The next frame as a CGImage (times out after `timeout` seconds).
    public func grab(timeout: TimeInterval = 10) async throws -> CGImage {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<CGImage, Error>) in
            let id = UUID()
            lock.lock(); waiters[id] = c; lock.unlock()
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let w = self.waiters.removeValue(forKey: id)   // nil when a frame already answered it
                self.lock.unlock()
                w?.resume(throwing: ScanErrorDevice("No frame from the camera within \(Int(timeout)) s"))
            }
        }
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        checkFrameSize(pb)
        let now = Date()
        stateLock.lock()
        lastFrameAt = now
        let measure = now.timeIntervalSince(lastLumaAt) > 0.5
        if measure { lastLumaAt = now }
        stateLock.unlock()
        if measure {
            let l = Self.maxLuma(pb)
            stateLock.lock(); lastMaxLuma = l; stateLock.unlock()
        }
        onFrame?(pb)
        lock.lock()
        let w = Array(waiters.values)
        waiters.removeAll()
        lock.unlock()
        guard !w.isEmpty else { return }
        let ci = CIImage(cvPixelBuffer: pb)
        if let cg = ciContext.createCGImage(ci, from: ci.extent) {
            w.forEach { $0.resume(returning: cg) }
        } else {
            w.forEach { $0.resume(throwing: ScanErrorDevice("Frame conversion failed")) }
        }
    }
}

public struct ScanErrorDevice: Error, CustomStringConvertible {
    public let description: String
    public init(_ s: String) { description = s }
}
