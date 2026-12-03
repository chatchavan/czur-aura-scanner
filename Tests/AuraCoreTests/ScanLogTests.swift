import Foundation
import Testing
@testable import AuraCore

@Suite struct ScanLogTests {
    func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("scanlog-\(UUID().uuidString)")
    }

    @Test func offByDefaultWritesNothing() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ScanLog(directory: dir)
        log.write("app", "hello")
        log.flush()
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        #expect(!log.isEnabled)
    }

    @Test func writesLinesWithScanID() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ScanLog(directory: dir)
        log.configure(enabled: true)
        log.write("app", "outside a scan")
        let id = log.beginScan()
        log.write("vens", "inside \(1 + 1)")
        log.endScan()
        log.flush()
        let lines = try String(contentsOf: log.fileURL, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        #expect(lines[0].contains("[-] app     outside a scan"))
        #expect(lines[1].contains("[\(id)] vens    inside 2"))
        // 2026-11-25 10:18:49.123 ...
        #expect(lines[0].range(of: #"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3} "#, options: .regularExpression) != nil)
    }

    @Test func switchingOffStopsWriting() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ScanLog(directory: dir)
        log.configure(enabled: true)
        log.write("app", "one")
        log.flush()
        log.configure(enabled: false)
        log.write("app", "two")
        log.flush()
        let text = try String(contentsOf: log.fileURL, encoding: .utf8)
        #expect(text.contains("one") && !text.contains("two"))
    }

    @Test func messageIsNotBuiltWhenOff() {
        let log = ScanLog(directory: tempDir())
        nonisolated(unsafe) var built = false
        log.write("app", { built = true; return "x" }())
        #expect(!built)
    }

    @Test func rotatesBySizeAndKeepsFewFiles() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ScanLog(directory: dir)
        log.configure(enabled: true, maxBytes: 400, maxFiles: 3)
        for i in 0..<60 { log.write("app", "line number \(i) with some padding text") }
        log.flush()
        let names = log.logFiles().map(\.lastPathComponent)
        #expect(names == ["aura.log", "aura.1.log", "aura.2.log"])
        // The newest line is in the current file, the oldest ones are gone.
        let current = try String(contentsOf: log.fileURL, encoding: .utf8)
        #expect(current.contains("line number 59 "))
        let all = try names.map { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }.joined()
        #expect(!all.contains("line number 0 "))
        #expect(log.totalBytes <= 3 * 500)
    }

    @Test func deleteAllRemovesFilesAndLoggingContinues() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ScanLog(directory: dir)
        log.configure(enabled: true)
        log.write("app", "before")
        log.deleteAll()
        #expect(log.logFiles().isEmpty)
        log.write("app", "after")
        log.flush()
        let text = try String(contentsOf: log.fileURL, encoding: .utf8)
        #expect(text.contains("after") && !text.contains("before"))
    }

    @Test func hexIsTruncated() {
        #expect(ScanLog.hex([0, 255, 16]) == "00ff10")
        #expect(ScanLog.hex([UInt8](repeating: 1, count: 10), limit: 4) == "01010101…(10 bytes)")
    }
}
