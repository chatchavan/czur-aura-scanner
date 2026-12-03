import CUSB
import Foundation

/// USB ids of the scanner. All Aura variants share them (CZUR's DeviceList.plist, a Debian log of an Aura Pro).
public enum AuraIDs {
    public static let vendorID: UInt16 = 0x04FC    // Sunplus / iCatch
    public static let productID: UInt16 = 0x1101
    /// AVCaptureDevice.modelID of a UVC camera is "UVC Camera VendorID_<dec> ProductID_<dec>".
    public static let avModelID = "UVC Camera VendorID_1276 ProductID_4353"
}

public struct USBDeviceInfo: Sendable, Equatable {
    public var vendorID: UInt16
    public var productID: UInt16
    public var locationID: UInt32
    public var bcdDevice: UInt16
    public var name: String
    public var serial: String
    public var idString: String { String(format: "%04x:%04x", vendorID, productID) }
}

public struct USBError: Error, CustomStringConvertible, Equatable {
    public let code: Int32
    public let context: String
    public init(code: Int32, context: String) { self.code = code; self.context = context }
    public var description: String { "\(context): \(String(cString: cusb_error_string(code))) (0x\(String(UInt32(bitPattern: code), radix: 16)))" }
}

/// Endpoint-0 control requests. `USBDevice` talks to real hardware; tests use a fake.
public protocol ControlTransport: AnyObject {
    /// Returns the bytes read (IN) or written (OUT).
    func control(requestType: UInt8, request: UInt8, value: UInt16, index: UInt16, data: inout [UInt8], timeoutMs: UInt32) throws -> Int
}

public final class USBDevice: ControlTransport, @unchecked Sendable {
    private let handle: OpaquePointer
    public let info: USBDeviceInfo

    public static func list(vendorID: UInt16 = 0, productID: UInt16 = 0) -> [USBDeviceInfo] {
        var buf = [cusb_info](repeating: cusb_info(), count: 64)
        let n = Int(cusb_list(vendorID, productID, &buf, Int32(buf.count)))
        guard n > 0 else { return [] }
        return buf.prefix(min(n, buf.count)).map { i in
            var c = i
            let name = withUnsafeBytes(of: &c.name) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            let serial = withUnsafeBytes(of: &c.serial) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            return USBDeviceInfo(vendorID: i.vendor_id, productID: i.product_id, locationID: i.location_id,
                                 bcdDevice: i.bcd_device, name: name, serial: serial)
        }
    }

    public init(vendorID: UInt16 = AuraIDs.vendorID, productID: UInt16 = AuraIDs.productID, locationID: UInt32 = 0) throws {
        guard let info = USBDevice.list(vendorID: vendorID, productID: productID)
            .first(where: { locationID == 0 || $0.locationID == locationID })
        else { throw USBError(code: Int32(bitPattern: 0xE00002F0), context: String(format: "USB device %04x:%04x", vendorID, productID)) }
        var err: Int32 = 0
        guard let h = cusb_open(vendorID, productID, info.locationID, &err) else {
            throw USBError(code: err, context: "Opening \(info.idString)")
        }
        self.handle = h
        self.info = info
    }

    deinit { cusb_close(handle) }

    public func control(requestType: UInt8, request: UInt8, value: UInt16, index: UInt16, data: inout [UInt8], timeoutMs: UInt32 = 2000) throws -> Int {
        var done: UInt32 = 0
        let rc = data.withUnsafeMutableBytes { raw in
            cusb_control(handle, requestType, request, value, index, raw.baseAddress, UInt16(raw.count), &done, timeoutMs)
        }
        if rc != 0 {
            throw USBError(code: rc, context: String(format: "Control request type 0x%02x req 0x%02x value 0x%04x index 0x%04x", requestType, request, value, index))
        }
        return Int(done)
    }

    /// Diagnostics: whether this process could open the device exclusively (it normally cannot while the
    /// camera driver owns it, and does not need to for control requests).
    public func tryOpenExclusive() -> Int32 { cusb_try_open_exclusive(handle) }

    /// Detach (capture=true) or return (false) the device from macOS's camera/audio drivers. Needs root.
    public func reenumerate(capture: Bool) throws {
        let rc = cusb_reenumerate_capture(handle, capture ? 1 : 0)
        if rc != 0 { throw USBError(code: rc, context: capture ? "capture device" : "release device") }
    }

    public func openAndConfigure() throws {
        let rc = cusb_open_device_configure(handle)
        if rc != 0 { throw USBError(code: rc, context: "open device") }
    }

    /// Opens one interface for pipe reads (e.g. the UVC status interrupt endpoint 0x81 on the VideoControl interface).
    public func openInterface(_ number: UInt8, seize: Bool = false) throws -> USBInterfaceHandle {
        var err: Int32 = 0
        guard let h = cusb_open_interface(handle, number, seize ? 1 : 0, &err) else {
            throw USBError(code: err, context: "open interface \(number)")
        }
        return USBInterfaceHandle(handle: h, device: self)
    }
}

// MARK: - Standard and UVC requests

public enum UVCRequest: UInt8, Sendable, CaseIterable {
    case setCur = 0x01, getCur = 0x81, getMin = 0x82, getMax = 0x83, getRes = 0x84, getLen = 0x85, getInfo = 0x86, getDef = 0x87
}

extension ControlTransport {
    /// GET_DESCRIPTOR(CONFIGURATION, 0): header first for the total length, then everything.
    public func configurationDescriptor() throws -> [UInt8] {
        var head = [UInt8](repeating: 0, count: 9)
        _ = try control(requestType: 0x80, request: 0x06, value: 0x0200, index: 0, data: &head, timeoutMs: 2000)
        let total = Int(head[2]) | Int(head[3]) << 8
        var all = [UInt8](repeating: 0, count: max(total, 9))
        let n = try control(requestType: 0x80, request: 0x06, value: 0x0200, index: 0, data: &all, timeoutMs: 2000)
        return Array(all.prefix(n))
    }

    /// A class-specific GET request to a unit on the VideoControl interface.
    public func uvcGet(_ req: UVCRequest, unit: UInt8, selector: UInt8, interface: UInt8, length: Int) throws -> [UInt8] {
        precondition(req != .setCur)
        var buf = [UInt8](repeating: 0, count: length)
        let n = try control(requestType: 0xA1, request: req.rawValue, value: UInt16(selector) << 8,
                            index: UInt16(unit) << 8 | UInt16(interface), data: &buf, timeoutMs: 2000)
        return Array(buf.prefix(n))
    }

    /// SET_CUR to a unit on the VideoControl interface.
    public func uvcSetCur(unit: UInt8, selector: UInt8, interface: UInt8, data: [UInt8]) throws {
        var buf = data
        _ = try control(requestType: 0x21, request: UVCRequest.setCur.rawValue, value: UInt16(selector) << 8,
                        index: UInt16(unit) << 8 | UInt16(interface), data: &buf, timeoutMs: 2000)
    }
}

/// An opened USB interface. Reads block until data arrives (interrupt pipes have no timeout).
public final class USBInterfaceHandle: @unchecked Sendable {
    private let handle: OpaquePointer
    private let device: USBDevice   // keeps the device plug-in alive

    init(handle: OpaquePointer, device: USBDevice) { self.handle = handle; self.device = device }
    deinit { cusb_close_interface(handle) }

    public func read(endpoint: UInt8, maxLength: Int = 64, timeoutMs: UInt32 = 0) throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: maxLength)
        var n = UInt32(maxLength)
        let rc = buf.withUnsafeMutableBytes { cusb_read_pipe(handle, endpoint, $0.baseAddress, &n, timeoutMs) }
        if rc != 0 { throw USBError(code: rc, context: String(format: "read endpoint 0x%02x", endpoint)) }
        return Array(buf.prefix(Int(n)))
    }
}
