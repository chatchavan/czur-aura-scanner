import Testing
@testable import AuraDevice

/// Records control requests instead of sending them.
final class FakeTransport: ControlTransport {
    struct Call: Equatable { var type: UInt8, request: UInt8, value: UInt16, index: UInt16, data: [UInt8] }
    var calls: [Call] = []
    var reply: [UInt8] = [1, 2, 3, 4]

    func control(requestType: UInt8, request: UInt8, value: UInt16, index: UInt16, data: inout [UInt8], timeoutMs: UInt32) throws -> Int {
        if requestType & 0x80 != 0 {
            for i in 0..<min(data.count, reply.count) { data[i] = reply[i] }
            calls.append(Call(type: requestType, request: request, value: value, index: index, data: []))
            return min(data.count, reply.count)
        }
        calls.append(Call(type: requestType, request: request, value: value, index: index, data: data))
        return data.count
    }
}

struct CZURCommandTests {
    @Test func frames() {
        #expect(CZURCommand.takePhoto.frame.bytes == [0x7a, 0x10, 0xa9, 0x00, 0xa7])
        #expect(CZURCommand.validateOK.frame.bytes == [0x7a, 0x30, 0xa9, 0x20, 0xa7])
        #expect(CZURFrame(bytes: [0x7a, 0x30, 0xb9, 0xe8, 0xa7])?.command == 0xb9)
        #expect(CZURFrame(bytes: [0x00, 0x30, 0xb9, 0xe8, 0xa7]) == nil)
    }

    @Test func takePhotoIsSetCurOnTheUnit() throws {
        let t = FakeTransport()
        let xu = AuraExtensionUnit(transport: t, unit: 1, interface: 0)
        try xu.send(.takePhoto)
        #expect(t.calls == [.init(type: 0x21, request: 0x01, value: 0x0a00, index: 0x0100, data: [0x7a, 0x10, 0xa9, 0x00, 0xa7])])
    }

    @Test func statusIsGetCur() throws {
        let t = FakeTransport()
        let xu = AuraExtensionUnit(transport: t, unit: 4, interface: 0)
        #expect(try xu.status() == [1, 2, 3, 4])
        #expect(t.calls.first == .init(type: 0xA1, request: 0x81, value: 0x0a00, index: 0x0400, data: []))
    }

    @Test func firmwareSelectorsAreRefused() {
        let t = FakeTransport()
        let xu = AuraExtensionUnit(transport: t)
        for sel: UInt8 in [0x13, 0x14, 0x15] {
            #expect(throws: CZURError.self) { try xu.write(selector: sel, bytes: [0x7a, 0x10, 0x1f, 0xff, 0xa7], allowUnknown: true) }
            #expect(throws: CZURError.self) { _ = try xu.read(selector: sel, length: 6) }
        }
        #expect(t.calls.isEmpty)
    }

    @Test func unknownWritesNeedOptIn() throws {
        let t = FakeTransport()
        let xu = AuraExtensionUnit(transport: t)
        #expect(throws: CZURError.self) { try xu.write(selector: 0x0f, bytes: [0x7a, 0x30, 0xb9, 0xe8, 0xa7], allowUnknown: false) }
        try xu.write(selector: 0x0f, bytes: [0x7a, 0x30, 0xb9, 0xe8, 0xa7], allowUnknown: true)
        #expect(t.calls.count == 1)
    }

    @Test func modelTable() {
        #expect(AuraModel.matching(width: 4320, height: 3240)?.dpi == 234)
        #expect(AuraModel.dpi(forImageWidth: 4608) == 250)
        #expect(AuraModel.dpi(forImageWidth: 2160) == 117)
    }
}
