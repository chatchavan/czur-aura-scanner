import Foundation

/// Errors from the image pipeline and the device layer.
public enum ScanError: Error, Equatable, CustomStringConvertible {
    case noScannerFound
    case scannerFailed(String)
    case unsupported(String)

    public var description: String {
        switch self {
        case .noScannerFound: "No CZUR Aura found. Is it switched to scanner mode and connected by USB?"
        case .scannerFailed(let s): s
        case .unsupported(let s): "Not supported: \(s)"
        }
    }
}
