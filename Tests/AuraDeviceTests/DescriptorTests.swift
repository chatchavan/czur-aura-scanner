import Foundation
import Testing
@testable import AuraDevice

struct DescriptorTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    /// The real Aura's configuration descriptor, read with `aura descriptors --save` (also `Sample/aura-configuration.bin`).
    @Test func parsesAura() throws {
        let bytes = [UInt8](try Data(contentsOf: Self.fixtures.appendingPathComponent("aura-configuration.bin")))
        let c = try UVCConfiguration.parse(bytes)
        #expect(c.uvcVersion == 0x0100)
        #expect(c.totalLength == bytes.count)
        #expect(c.videoControlInterface == 0)
        #expect(c.statusEndpoint?.address == 0x81)
        #expect(c.extensionUnits.map(\.unitID).sorted() == [1, 2])
        let xu1 = try #require(c.extensionUnits.first { $0.unitID == 1 })
        #expect(xu1.guid == "63610682-5070-49ab-b8cc-b3855e8d221d")
        #expect(xu1.selectors.contains(0x10))   // the pedal
        #expect(c.streaming.count == 1)
        let mjpeg = try #require(c.streaming[0].formats.first { $0.kind == "MJPEG" })
        #expect(mjpeg.frames.count == 10)
        #expect(mjpeg.frames.contains { $0.size == .init(width: 4320, height: 3240) })
        #expect(c.streaming[0].stillCaptureMethod == 2)
    }

    /// A minimal Aura-like configuration: VideoControl with one extension unit offering selectors 1-31 and a
    /// status endpoint; VideoStreaming with method-2 stills, one MJPEG format with a preview and a still frame size.
    static func syntheticAura() -> [UInt8] {
        var d: [UInt8] = []
        d += [9, 0x02, 0, 0, 2, 1, 0, 0x80, 250]                                  // configuration (length patched below)
        d += [9, 0x04, 0, 0, 1, 0x0E, 0x01, 0x00, 0]                              // VC interface
        d += [13, 0x24, 0x01, 0x00, 0x01, 0, 0, 0, 0, 0, 0, 1, 1]                 // VC header, UVC 1.00
        d += [18, 0x24, 0x02, 1, 0x01, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0] // camera terminal id 1
        // Extension unit id 1, GUID bytes 00..0f, 31 controls, 1 input pin (source 1), 4 bytes bitmap = selectors 1-31
        d += [29, 0x24, 0x06, 1] + Array(0...15) + [31, 1, 1, 4, 0xff, 0xff, 0xff, 0x7f, 0]
        d += [9, 0x24, 0x03, 2, 0x01, 0x01, 0, 1, 0]                              // output terminal id 2
        d += [7, 0x05, 0x83, 0x03, 16, 0, 8]                                      // status interrupt endpoint
        d += [9, 0x04, 1, 0, 1, 0x0E, 0x02, 0x00, 0]                              // VS interface
        d += [14, 0x24, 0x01, 1, 0, 0, 0x81, 0, 2, 2, 1, 0, 1, 0]                 // input header: still method 2
        d += [11, 0x24, 0x06, 1, 2, 0, 1, 0, 0, 0, 0]                             // MJPEG format, 2 frames
        func frame(_ idx: UInt8, _ w: Int, _ h: Int) -> [UInt8] {
            var f: [UInt8] = [30, 0x24, 0x07, idx, 0, UInt8(w & 0xff), UInt8(w >> 8), UInt8(h & 0xff), UInt8(h >> 8)]
            f += [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]                             // bit rates, max buffer
            f += [0x15, 0x16, 0x05, 0x00]                                         // default interval 333333 (30 fps)
            f += [1, 0x15, 0x16, 0x05, 0x00]                                      // 1 discrete interval
            return f
        }
        d += frame(1, 1536, 1152) + frame(2, 4320, 3240)
        d += [10, 0x24, 0x03, 0, 1, 0xE0, 0x10, 0xA8, 0x0C, 0]                    // still frame 4320x3240
        d += [7, 0x05, 0x81, 0x02, 0x00, 0x02, 0]                                 // bulk video endpoint
        d[2] = UInt8(d.count & 0xff); d[3] = UInt8(d.count >> 8)
        return d
    }

    @Test func parsesSyntheticAura() throws {
        let c = try UVCConfiguration.parse(Self.syntheticAura())
        #expect(c.extensionUnits.count == 1)
        let xu = try #require(AuraExtensionUnit.pickUnit(in: c))
        #expect(xu.unitID == 1)
        #expect(xu.selectors == Array(1...31))
        #expect(xu.guid == "03020100-0504-0706-0809-0a0b0c0d0e0f")
        #expect(c.statusEndpoint?.address == 0x83)
        let s = try #require(c.streaming.first)
        #expect(s.stillCaptureMethod == 2)
        #expect(s.stillSizes == [.init(width: 4320, height: 3240)])
        #expect(s.formats.first?.frames.map(\.size) == [.init(width: 1536, height: 1152), .init(width: 4320, height: 3240)])
        #expect(s.formats.first?.frames.first?.fps.first.map { Int($0.rounded()) } == 30)
        #expect(c.report().contains("still capture method 2"))
    }

    @Test func rejectsGarbage() {
        #expect(throws: (any Error).self) { try UVCConfiguration.parse([1, 2, 3]) }
    }

    @Test func truncatedDescriptorDoesNotCrash() throws {
        let full = Self.syntheticAura()
        for cut in stride(from: 9, to: full.count, by: 7) {
            _ = try UVCConfiguration.parse(Array(full.prefix(cut)))
        }
    }
}
