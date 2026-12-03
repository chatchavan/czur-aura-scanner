import Foundation

/// A parsed USB configuration descriptor with the UVC (USB Video Class 1.0/1.1/1.5) class-specific parts.
/// Pure parsing, no I/O: feed it the bytes of GET_DESCRIPTOR(CONFIGURATION).
public struct UVCConfiguration: Sendable, Equatable {
    public struct Endpoint: Sendable, Equatable {
        public var address: UInt8
        public var attributes: UInt8
        public var maxPacketSize: UInt16
        public var interval: UInt8
        public var isIn: Bool { address & 0x80 != 0 }
        public var transferType: String { ["control", "isochronous", "bulk", "interrupt"][Int(attributes & 3)] }
    }

    public struct Interface: Sendable, Equatable {
        public var number: UInt8
        public var alternate: UInt8
        public var interfaceClass: UInt8
        public var subclass: UInt8
        public var interfaceProtocol: UInt8
        public var endpoints: [Endpoint] = []
        public var isVideoControl: Bool { interfaceClass == 0x0E && subclass == 0x01 }
        public var isVideoStreaming: Bool { interfaceClass == 0x0E && subclass == 0x02 }
    }

    public struct ExtensionUnit: Sendable, Equatable {
        public var unitID: UInt8
        /// GUID in the usual text form (the first three fields are stored little-endian in the descriptor).
        public var guid: String
        public var numControls: UInt8
        public var sourceIDs: [UInt8]
        /// Bitmap of supported controls: bit n set = selector n+1 exists.
        public var controlsBitmap: [UInt8]
        public var selectors: [Int] {
            var out: [Int] = []
            for (i, byte) in controlsBitmap.enumerated() {
                for b in 0..<8 where byte & (1 << b) != 0 { out.append(i * 8 + b + 1) }
            }
            return out
        }
    }

    public struct Unit: Sendable, Equatable {
        /// "input terminal", "camera terminal", "output terminal", "processing unit", "selector unit", ...
        public var kind: String
        public var id: UInt8
        public var detail: String
    }

    public struct FrameSize: Sendable, Equatable, CustomStringConvertible {
        public var width: Int
        public var height: Int
        public var description: String { "\(width)x\(height)" }
    }

    public struct Frame: Sendable, Equatable {
        public var index: UInt8
        public var size: FrameSize
        /// Frame intervals in 100 ns units (333333 = 30 fps).
        public var intervals: [UInt32]
        public var defaultInterval: UInt32
        public var fps: [Double] { intervals.filter { $0 > 0 }.map { 1e7 / Double($0) } }
    }

    public struct Format: Sendable, Equatable {
        public var index: UInt8
        /// "MJPEG", "uncompressed <fourcc>", "frame-based <fourcc>"
        public var kind: String
        public var frames: [Frame] = []
    }

    public struct StreamingInterface: Sendable, Equatable {
        public var interfaceNumber: UInt8
        public var endpointAddress: UInt8
        /// 0 = no still capture, 1 = method 1 (from the video stream), 2 = method 2 (same endpoint, still trigger),
        /// 3 = method 3 (dedicated bulk endpoint).
        public var stillCaptureMethod: UInt8
        public var triggerSupport: UInt8
        public var triggerUsage: UInt8
        public var formats: [Format] = []
        /// Still image frame descriptors (VS_STILL_IMAGE_FRAME): sizes offered for method 2/3 stills.
        public var stillSizes: [FrameSize] = []
        public var stillEndpoint: UInt8 = 0
    }

    public var totalLength: Int = 0
    public var interfaces: [Interface] = []
    public var uvcVersion: UInt16 = 0
    public var units: [Unit] = []
    public var extensionUnits: [ExtensionUnit] = []
    public var streaming: [StreamingInterface] = []
    /// The VideoControl interrupt endpoint (status: button presses, control changes), if any.
    public var statusEndpoint: Endpoint?
    /// Descriptors the parser did not understand: (type, subtype, length).
    public var skipped: [String] = []

    public var videoControlInterface: UInt8? { interfaces.first(where: \.isVideoControl)?.number }

    public init() {}

    public static func parse(_ bytes: [UInt8]) throws -> UVCConfiguration {
        guard bytes.count >= 9, bytes[1] == 0x02 else { throw ScanErrorProxy.bad("not a configuration descriptor") }
        var p = Parser()
        p.c.totalLength = Int(le16(bytes, 2))
        var i = 0
        while i + 2 <= bytes.count {
            let len = Int(bytes[i])
            guard len >= 2, i + len <= bytes.count else { break }
            p.feed(Array(bytes[i..<i + len]))
            i += len
        }
        p.flushInterface()
        return p.c
    }

    /// Walks the descriptors in order; an interface's class-specific descriptors follow its interface descriptor.
    private struct Parser {
        var c = UVCConfiguration()
        var interface: Interface?
        var streaming: StreamingInterface?
        var format: Format?

        mutating func flushFormat() {
            if let f = format { streaming?.formats.append(f) }
            format = nil
        }

        mutating func flushInterface() {
            flushFormat()
            if let s = streaming { c.streaming.append(s) }
            streaming = nil
            if let itf = interface { c.interfaces.append(itf) }
            interface = nil
        }

        mutating func feed(_ d: [UInt8]) {
            let len = d.count
            switch d[1] {
            case 0x02:
                break
            case 0x04 where len >= 9:
                flushInterface()
                interface = Interface(number: d[2], alternate: d[3], interfaceClass: d[5], subclass: d[6], interfaceProtocol: d[7])
                // Alternate settings of a streaming interface repeat only endpoints: keep the first one's formats.
                if d[5] == 0x0E, d[6] == 0x02, !c.streaming.contains(where: { $0.interfaceNumber == d[2] }) {
                    streaming = StreamingInterface(interfaceNumber: d[2], endpointAddress: 0, stillCaptureMethod: 0,
                                                   triggerSupport: 0, triggerUsage: 0)
                }
            case 0x05 where len >= 7:
                let ep = Endpoint(address: d[2], attributes: d[3], maxPacketSize: le16(d, 4), interval: d[6])
                interface?.endpoints.append(ep)
                if interface?.isVideoControl == true, ep.attributes & 3 == 3, ep.isIn { c.statusEndpoint = ep }
            case 0x24 where len >= 3:
                if interface?.isVideoControl == true {
                    UVCConfiguration.parseVC(d, into: &c)
                } else if interface?.isVideoStreaming == true {
                    if streaming != nil { parseVS(d) }
                } else {
                    c.skipped.append(String(format: "CS_INTERFACE subtype 0x%02x len %d (non-video)", d[2], len))
                }
            case 0x25, 0x0B:
                break   // class-specific endpoint (interrupt max transfer size), interface association
            default:
                c.skipped.append(String(format: "type 0x%02x len %d", d[1], len))
            }
        }

        mutating func parseVS(_ d: [UInt8]) {
            let len = d.count
            switch d[2] {
            case 0x01 where len >= 13:   // input header
                streaming?.endpointAddress = d[6]
                streaming?.stillCaptureMethod = d[9]
                streaming?.triggerSupport = d[10]
                streaming?.triggerUsage = d[11]
            case 0x03 where len >= 5:    // still image frame
                streaming?.stillEndpoint = d[3]
                let n = Int(d[4])
                for k in 0..<n where 5 + k * 4 + 3 < len {
                    streaming?.stillSizes.append(FrameSize(width: Int(le16(d, 5 + k * 4)), height: Int(le16(d, 7 + k * 4))))
                }
            case 0x06 where len >= 4:    // MJPEG format
                flushFormat()
                format = Format(index: d[3], kind: "MJPEG")
            case 0x04 where len >= 21, 0x10 where len >= 21:   // uncompressed / frame-based format
                flushFormat()
                let fourcc = String(bytes: d[5..<9].map { $0 >= 32 && $0 < 127 ? $0 : 0x3F }, encoding: .ascii) ?? "?"
                format = Format(index: d[3], kind: (d[2] == 0x04 ? "uncompressed " : "frame-based ") + fourcc)
            case 0x05 where len >= 26, 0x07 where len >= 26, 0x11 where len >= 26:   // frame descriptors
                let w = Int(le16(d, 5)), h = Int(le16(d, 7))
                let def = le32(d, 21)
                let type = Int(d[25])
                var intervals: [UInt32] = []
                if type == 0, len >= 38 {
                    intervals = [le32(d, 26), le32(d, 30)]   // continuous: min, max (step at 34)
                } else {
                    for k in 0..<type where 26 + k * 4 + 3 < len { intervals.append(le32(d, 26 + k * 4)) }
                }
                format?.frames.append(Frame(index: d[3], size: FrameSize(width: w, height: h),
                                            intervals: intervals, defaultInterval: def))
            default:
                break   // color matching (0x0D) and others
            }
        }
    }

    fileprivate static func parseVC(_ d: [UInt8], into c: inout UVCConfiguration) {
        let len = d.count
        switch d[2] {
        case 0x01 where len >= 5:
            c.uvcVersion = le16(d, 3)
        case 0x02 where len >= 8:
            let tt = le16(d, 4)
            if tt == 0x0201 {
                let n = len >= 15 ? Int(d[14]) : 0
                let bits = n > 0 && len >= 15 + n ? Array(d[15..<15 + n]) : []
                c.units.append(Unit(kind: "camera terminal", id: d[3], detail: "controls " + hex(bits)))
            } else {
                c.units.append(Unit(kind: "input terminal", id: d[3], detail: String(format: "type 0x%04x", tt)))
            }
        case 0x03 where len >= 8:
            c.units.append(Unit(kind: "output terminal", id: d[3],
                                detail: String(format: "type 0x%04x, source %d", le16(d, 4), d[7])))
        case 0x04 where len >= 5:
            c.units.append(Unit(kind: "selector unit", id: d[3], detail: "inputs \(d[4])"))
        case 0x05 where len >= 8:
            let n = Int(d[7])
            let bits = len >= 8 + n ? Array(d[8..<8 + n]) : []
            c.units.append(Unit(kind: "processing unit", id: d[3], detail: "source \(d[4]), controls " + hex(bits)))
        case 0x06 where len >= 24:
            let guid = guidString(Array(d[4..<20]))
            let pins = Int(d[21])
            let sizeAt = 22 + pins
            guard len > sizeAt else { return }
            let n = Int(d[sizeAt])
            let bits = len >= sizeAt + 1 + n ? Array(d[(sizeAt + 1)..<(sizeAt + 1 + n)]) : []
            c.extensionUnits.append(ExtensionUnit(
                unitID: d[3], guid: guid, numControls: d[20], sourceIDs: Array(d[22..<sizeAt]), controlsBitmap: bits))
            c.units.append(Unit(kind: "extension unit", id: d[3], detail: guid))
        default:
            c.skipped.append(String(format: "VC subtype 0x%02x len %d", d[2], len))
        }
    }

    // MARK: helpers

    static func le16(_ b: [UInt8], _ o: Int) -> UInt16 { UInt16(b[o]) | UInt16(b[o + 1]) << 8 }
    static func le32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
    }
    static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }

    /// UVC GUIDs: Data1 (4 bytes), Data2, Data3 little-endian, the remaining 8 bytes as stored.
    public static func guidString(_ g: [UInt8]) -> String {
        precondition(g.count == 16)
        let p1 = [g[3], g[2], g[1], g[0]], p2 = [g[5], g[4]], p3 = [g[7], g[6]]
        return [hex(p1), hex(p2), hex(p3), hex(Array(g[8..<10])), hex(Array(g[10..<16]))]
            .map { $0.replacingOccurrences(of: " ", with: "") }.joined(separator: "-")
    }

    /// Human-readable summary for the CLI.
    public func report() -> String {
        var s = String(format: "UVC %x.%02x, configuration %d bytes\n", uvcVersion >> 8, uvcVersion & 0xff, totalLength)
        for itf in interfaces {
            s += String(format: "interface %d alt %d class 0x%02x/0x%02x", itf.number, itf.alternate,
                        itf.interfaceClass, itf.subclass)
            s += itf.isVideoControl ? " (VideoControl)" : itf.isVideoStreaming ? " (VideoStreaming)" : ""
            s += "\n"
            for e in itf.endpoints {
                s += String(format: "  endpoint 0x%02x %@ %@, max packet %d, interval %d\n", e.address,
                            e.isIn ? "IN" : "OUT", e.transferType, e.maxPacketSize & 0x7ff, e.interval)
            }
        }
        for u in units { s += "unit \(u.id): \(u.kind), \(u.detail)\n" }
        for x in extensionUnits {
            s += "extension unit \(x.unitID): GUID \(x.guid), \(x.numControls) controls, selectors \(x.selectors), sources \(x.sourceIDs)\n"
        }
        if let e = statusEndpoint { s += String(format: "status interrupt endpoint 0x%02x\n", e.address) }
        for st in streaming {
            s += String(format: "streaming interface %d: endpoint 0x%02x, still capture method %d, trigger support %d usage %d\n",
                        st.interfaceNumber, st.endpointAddress, st.stillCaptureMethod, st.triggerSupport, st.triggerUsage)
            for f in st.formats {
                s += "  format \(f.index) \(f.kind): "
                s += f.frames.map { fr in
                    let fps = fr.fps.map { String(format: "%.0f", $0) }.joined(separator: "/")
                    return "\(fr.size)@\(fps)"
                }.joined(separator: ", ") + "\n"
            }
            if !st.stillSizes.isEmpty {
                s += String(format: "  still frames (endpoint 0x%02x): ", st.stillEndpoint)
                    + st.stillSizes.map(\.description).joined(separator: ", ") + "\n"
            }
        }
        if !skipped.isEmpty { s += "not parsed: " + skipped.joined(separator: "; ") + "\n" }
        return s
    }
}

enum ScanErrorProxy: Error, CustomStringConvertible {
    case bad(String)
    var description: String { switch self { case .bad(let s): "Descriptor: \(s)" } }
}
