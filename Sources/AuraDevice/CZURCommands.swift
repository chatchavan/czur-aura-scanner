import Foundation

/// CZUR's vendor commands, decoded from CZUR Scanner 5.5.1 (see docs-dev/WP0-research.md and
/// docs-dev/czur-5.5.1-xu-calls.txt). UVC extension unit, GET_CUR/SET_CUR. NOT yet verified on a device.
public enum CZURSelector: UInt8, Sendable, CaseIterable {
    case status = 0x0a            // GET 4: status word; SET 5: take photo
    case readAfterAck = 0x0b      // GET 256
    case validate = 0x0d          // SET 5: ack after a still arrived
    case serial = 0x0e            // SET 21 query 7a ff 00 10 a7 + 0f..., GET 21: 7a 30 00 10 a7 + 16-char serial
    case deviceType = 0x0f        // SET 5/6 + GET 256: device type, exposure switch
    case pedal = 0x10             // GET 4: 7a 10 01 a7 while the foot pedal is down (only while streaming)
    case imageQuality = 0x12      // GET/SET 5
    case firmware13 = 0x13        // firmware upgrade: never send
    case firmware14 = 0x14        // firmware upgrade: never send
    case firmware15 = 0x15        // firmware upgrade: never send
    case uid16 = 0x16             // SET 5
    case uid17 = 0x17             // GET/SET 256 (UID), GET/SET 8 (still resolution)
    case laserData = 0x18         // GET/SET 4096: laser data chunks
    case laserControl19 = 0x19
    case laserControl1b = 0x1b    // GET 1
    case deviceID = 0x1d          // GET/SET 30/64
    case laserControl1e = 0x1e
    case info1a = 0x1a            // GET 255
    case info1f = 0x1f            // GET 256

    /// Selectors CZUR uses only for firmware upgrades. We never write these, and do not read them either.
    public var isFirmware: Bool { self == .firmware13 || self == .firmware14 || self == .firmware15 }

    public static func isFirmware(_ raw: UInt8) -> Bool { CZURSelector(rawValue: raw)?.isFirmware ?? false }
}

/// A 5-byte command frame `7a <group> <command> <argument> a7`.
public struct CZURFrame: Sendable, Equatable, CustomStringConvertible {
    public var group: UInt8
    public var command: UInt8
    public var argument: UInt8
    public init(group: UInt8, command: UInt8, argument: UInt8) {
        self.group = group; self.command = command; self.argument = argument
    }
    public var bytes: [UInt8] { [0x7a, group, command, argument, 0xa7] }
    public var description: String { bytes.map { String(format: "%02x", $0) }.joined(separator: " ") }

    public init?(bytes b: [UInt8]) {
        guard b.count >= 5, b[0] == 0x7a, b[4] == 0xa7 else { return nil }
        self.init(group: b[1], command: b[2], argument: b[3])
    }
}

/// Commands with a known meaning, each with its selector.
public enum CZURCommand: String, Sendable, CaseIterable {
    case takePhoto = "take-photo"
    case validateOK = "validate-ok"
    case validateFailed = "validate-failed"

    public var selector: CZURSelector {
        switch self {
        case .takePhoto: .status
        case .validateOK, .validateFailed: .validate
        }
    }

    public var frame: CZURFrame {
        switch self {
        case .takePhoto: CZURFrame(group: 0x10, command: 0xa9, argument: 0x00)
        case .validateOK: CZURFrame(group: 0x30, command: 0xa9, argument: 0x20)
        case .validateFailed: CZURFrame(group: 0x30, command: 0xa9, argument: 0x00)
        }
    }

    /// Commands that make the device do something visible (laser, capture): ask the user first.
    public var isActive: Bool { self == .takePhoto }
}

public struct CZURError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public var description: String { message }
}

/// The scanner's vendor extension unit on top of a control transport.
public final class AuraExtensionUnit {
    public let transport: ControlTransport
    public let unit: UInt8
    public let interface: UInt8

    /// `unit` 1 is what CZUR's code passes; prefer `pickUnit(in:)` once the descriptor is known.
    public init(transport: ControlTransport, unit: UInt8 = 1, interface: UInt8 = 0) {
        self.transport = transport; self.unit = unit; self.interface = interface
    }

    /// The extension unit that offers CZUR's selectors (status 0x0a and laser 0x18), else the first one.
    public static func pickUnit(in config: UVCConfiguration) -> UVCConfiguration.ExtensionUnit? {
        config.extensionUnits.first { $0.selectors.contains(0x0a) && $0.selectors.contains(0x18) }
            ?? config.extensionUnits.first
    }

    public func read(selector: UInt8, length: Int, request: UVCRequest = .getCur) throws -> [UInt8] {
        guard !CZURSelector.isFirmware(selector) else {
            throw CZURError(message: String(format: "Selector 0x%02x is used for firmware upgrades: refused", selector))
        }
        return try transport.uvcGet(request, unit: unit, selector: selector, interface: interface, length: length)
    }

    /// GET_LEN: the control's size in bytes (UVC 1.1+; a UVC 1.0 device may stall).
    public func length(of selector: UInt8) throws -> Int {
        let b = try read(selector: selector, length: 2, request: .getLen)
        return b.count >= 2 ? Int(b[0]) | Int(b[1]) << 8 : Int(b.first ?? 0)
    }

    public func send(_ command: CZURCommand) throws {
        try write(selector: command.selector.rawValue, bytes: command.frame.bytes, allowUnknown: true)
    }

    /// Writes raw bytes. Firmware selectors are always refused; anything not in `CZURCommand` needs `allowUnknown`.
    public func write(selector: UInt8, bytes: [UInt8], allowUnknown: Bool) throws {
        guard !CZURSelector.isFirmware(selector) else {
            throw CZURError(message: String(format: "Selector 0x%02x is used for firmware upgrades: refused", selector))
        }
        let known = CZURCommand.allCases.contains { $0.selector.rawValue == selector && $0.frame.bytes == bytes }
        guard known || allowUnknown else {
            throw CZURError(message: "Unknown write refused (pass allowUnknown after checking docs-dev/WP0-research.md)")
        }
        try transport.uvcSetCur(unit: unit, selector: selector, interface: interface, data: bytes)
    }

    /// The 4-byte status word (selector 0x0a), or nil when the device stalls the request.
    /// True while the foot pedal is held down (verified on the Aura 2026-12-03; updates only while the camera streams).
    public func pedalDown() throws -> Bool {
        let b = try read(selector: CZURSelector.pedal.rawValue, length: 4)
        return b.count >= 3 && b[0] == 0x7a && b[2] != 0
    }

    public func status() throws -> [UInt8] { try read(selector: CZURSelector.status.rawValue, length: 4) }
}
