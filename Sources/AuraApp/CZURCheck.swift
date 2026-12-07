import AppKit
import Darwin

/// CZUR's own software, which can hold the scanner: CZUR Scanner.app and its root helper
/// (`/Library/PrivilegedHelperTools/com.czur.device.helper`, started on demand by launchd).
enum CZURCheck {
    struct State: Equatable {
        var appRunning = false
        var helperRunning = false
        var any: Bool { appRunning || helperRunning }
    }

    static let helperPath = "/Library/PrivilegedHelperTools/com.czur.device.helper"

    static func isCZURApp(bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased() else { return false }
        return id.hasPrefix("com.czur.") && id != "com.czur.device.helper"
    }

    static func state(bundleIDs: [String?], processPaths: [String]) -> State {
        State(appRunning: bundleIDs.contains(where: isCZURApp),
              helperRunning: processPaths.contains(helperPath))
    }

    static func current() -> State {
        state(bundleIDs: NSWorkspace.shared.runningApplications.map(\.bundleIdentifier),
              processPaths: processPaths())
    }

    /// Quits CZUR Scanner (as if chosen from its menu). The helper is root-owned and stops by itself.
    static func quitApp() {
        for app in NSWorkspace.shared.runningApplications where isCZURApp(bundleID: app.bundleIdentifier) {
            app.terminate()
        }
    }

    /// Executable paths of all processes (root ones included: libproc allows reading paths).
    private static func processPaths() -> [String] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(n) + 32)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(Int(count)).compactMap { pid in
            guard pid > 0, proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
            return String(cString: buf)
        }
    }
}
