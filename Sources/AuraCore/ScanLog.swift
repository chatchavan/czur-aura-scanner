import Foundation

/// Troubleshooting log: plain text lines in `~/Library/Logs/AuraScanner/aura.log`, so a rare fault (a jam, a dropped
/// Wi-Fi connection) can be diagnosed afterwards. Off until `configure` is called (the app turns it on from its
/// setting; the command line never does). The folder is rotated by size. It never holds page images, OCR text or the
/// iX500 pairing key: callers log labels, sizes, timings and error texts only.
///
/// Line format: `2026-11-25 10:18:49.123 [a1b2c3] ix500  message` (scan ID or `-`, category).
public final class ScanLog: @unchecked Sendable {
    public static let shared = ScanLog()

    /// `~/Library/Logs/AuraScanner`, overridable with `AURA_LOG_DIR`.
    public static var defaultDirectory: URL {
        if let o = ProcessInfo.processInfo.environment["AURA_LOG_DIR"] { return URL(fileURLWithPath: o) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/AuraScanner")
    }

    public private(set) var directory: URL
    public var fileURL: URL { directory.appendingPathComponent("aura.log") }

    private let lock = NSLock()
    private var enabled = false
    private var scanID = "-"
    private var scanStart: Date?
    private var maxBytes = 2_000_000
    private var maxFiles = 5

    private let queue = DispatchQueue(label: "aura.log")   // all file access
    private var handle: FileHandle?
    private var written = 0
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    public init(directory: URL = ScanLog.defaultDirectory) { self.directory = directory }

    public var isEnabled: Bool { lock.lock(); defer { lock.unlock() }; return enabled }

    /// Switches logging on or off; `directory`, `maxBytes` (per file) and `maxFiles` (the current one plus rotated ones)
    /// replace the defaults when given.
    public func configure(enabled: Bool, directory: URL? = nil, maxBytes: Int? = nil, maxFiles: Int? = nil) {
        lock.lock()
        self.enabled = enabled
        if let maxBytes { self.maxBytes = maxBytes }
        if let maxFiles { self.maxFiles = max(1, maxFiles) }
        let newDirectory = directory
        lock.unlock()
        queue.sync {
            if let newDirectory, newDirectory != self.directory { self.closeHandle(); self.directory = newDirectory }
            if !enabled { self.closeHandle() }
        }
    }

    /// Starts a scan's lines: returns the short ID every line carries until `endScan`.
    @discardableResult
    public func beginScan() -> String {
        let id = String(UUID().uuidString.prefix(6)).lowercased()
        lock.lock(); scanID = id; scanStart = Date(); lock.unlock()
        return id
    }

    public func endScan() {
        lock.lock(); scanID = "-"; scanStart = nil; lock.unlock()
    }

    /// Seconds since `beginScan` (nil outside a scan).
    public var secondsIntoScan: Double? {
        lock.lock(); defer { lock.unlock() }
        return scanStart.map { Date().timeIntervalSince($0) }
    }

    /// Appends one line. The message is only built when logging is on.
    public func write(_ category: String, _ message: @autoclosure () -> String) {
        lock.lock()
        let on = enabled, id = scanID
        lock.unlock()
        guard on else { return }
        let text = message()
        let now = Date()
        queue.async { self.append(now: now, id: id, category: category, text: text) }
    }

    /// Waits until everything written so far is on disk.
    public func flush() { queue.sync {} }

    /// Deletes the log files.
    public func deleteAll() {
        queue.sync {
            closeHandle()
            for url in logFiles() { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// The log files, newest first (`aura.log`, `aura.1.log`, ...).
    public func logFiles() -> [URL] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0 == "aura.log" || ($0.hasPrefix("aura.") && $0.hasSuffix(".log")) }
            .sorted { Self.rank($0) < Self.rank($1) }
            .map { directory.appendingPathComponent($0) }
    }

    /// Total size of the log files in bytes.
    public var totalBytes: Int64 {
        logFiles().reduce(0) { $0 + (((try? FileManager.default.attributesOfItem(atPath: $1.path)[.size]) as? NSNumber)?.int64Value ?? 0) }
    }

    private static func rank(_ name: String) -> Int {
        if name == "aura.log" { return 0 }
        return Int(name.dropFirst("aura.".count).dropLast(".log".count)) ?? 999
    }

    // MARK: file access (on `queue`)

    private func closeHandle() {
        try? handle?.close()
        handle = nil
    }

    private func openHandle() -> FileHandle? {
        if let handle { return handle }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: fileURL.path) { fm.createFile(atPath: fileURL.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: fileURL) else { return nil }
        written = Int((try? h.seekToEnd()) ?? 0)
        handle = h
        return h
    }

    private func rotate() {
        closeHandle()
        let fm = FileManager.default
        lock.lock(); let keep = maxFiles; lock.unlock()
        // aura.log -> aura.1.log -> ...; the oldest one goes.
        try? fm.removeItem(at: directory.appendingPathComponent("aura.\(keep - 1).log"))
        if keep > 1 {
            for i in stride(from: keep - 2, through: 1, by: -1) {
                try? fm.moveItem(at: directory.appendingPathComponent("aura.\(i).log"),
                                 to: directory.appendingPathComponent("aura.\(i + 1).log"))
            }
            try? fm.moveItem(at: fileURL, to: directory.appendingPathComponent("aura.1.log"))
        } else {
            try? fm.removeItem(at: fileURL)
        }
    }

    private func append(now: Date, id: String, category: String, text: String) {
        lock.lock(); let limit = maxBytes, on = enabled; lock.unlock()
        guard on else { return }
        let line = "\(formatter.string(from: now)) [\(id)] \(category.padding(toLength: 7, withPad: " ", startingAt: 0)) \(text)\n"
        guard let data = line.data(using: .utf8) else { return }
        if written > 0, written + data.count > limit { rotate() }
        guard let h = openHandle() else { return }
        do { try h.write(contentsOf: data); written += data.count } catch { closeHandle() }
    }
}

public extension ScanLog {
    /// Hex of the first `limit` bytes, for short status replies.
    static func hex(_ bytes: [UInt8], limit: Int = 96) -> String {
        bytes.prefix(limit).map { String(format: "%02x", $0) }.joined() + (bytes.count > limit ? "…(\(bytes.count) bytes)" : "")
    }

    /// `1.23` for seconds, for log lines.
    static func seconds(_ s: Double) -> String { String(format: "%.2f", s) }
}
