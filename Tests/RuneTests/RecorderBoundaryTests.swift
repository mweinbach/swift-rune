import Foundation
import Testing
@testable import Rune

@Suite("Recorder callback and PCM boundaries")
struct RecorderBoundaryTests {
    @Test func wavRateGuardAndSaturatingHeader() throws {
        func wav(_ rate: UInt32) -> Data {
            FakeMicrophone.wavHeader(rate: rate, dataBytes: 2) + Data([0, 0])
        }
        #expect(try FakeMicrophone.parseWAV(wav(768_000)).get().0 == 768_000)
        for rate: UInt32 in [768_001, 0xc000_0000, .max] {
            #expect(throws: WAVParseError.self) { try FakeMicrophone.parseWAV(wav(rate)).get() }
        }
        let header = FakeMicrophone.wavHeader(rate: .max, dataBytes: .max)
        #expect(header.prefix(4).elementsEqual("RIFF".utf8))
        #expect(header[4..<8].allSatisfy { $0 == 255 })
        #expect(header[28..<32].allSatisfy { $0 == 255 })
        let fake = FakeMicrophone.silence()
        #expect(fake.encodeWAV(durationSeconds: .infinity).isEmpty)
        #expect(fake.encodeWAV(durationSeconds: 1e20).isEmpty)
        #expect(FakeMicrophone.encodeWAVData(input: FakeInput(rate: 44_100, kind: .silence), frames: .max) == nil)
    }

    @Test func permissionDeliveryConsumesFirstReplyEvenWhenCallbackThrows() {
        final class Replies: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [MicPermission] = []
            func receive(_ p: MicPermission) { lock.withLock { values.append(p) } }
            var received: [MicPermission] { lock.withLock { values } }
        }
        let call = Replies()
        let reply = RecorderPermissionReply { permission in
            call.receive(permission)
            throw RecorderError("permission client failed")
        }
        reply.deliver(granted: true)
        reply.deliver(granted: false)
        #expect(call.received == [.granted])
        let denied = RecorderPermissionReply { call.receive($0) }
        denied.deliver(granted: false)
        denied.deliver(granted: true)
        #expect(call.received == [.granted, .denied])
    }
}
