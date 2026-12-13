import Foundation
import Testing
@testable import Rune

@Suite("Android media callback lifetime")
struct AndroidMediaCallbackTests {
    private final class Stream: ByteStream, @unchecked Sendable {
        let mime = "video/mp4", ext = "mp4"
        var length: UInt64 = .max
        var readBlock: (UInt64, UnsafeMutableRawBufferPointer) throws -> Int = { _, _ in 0 }
        func read(at offset: UInt64, into destination: UnsafeMutableRawBufferPointer) throws -> Int {
            try readBlock(offset, destination)
        }
    }

    @Test func registrySnapshotsSurviveReentrantCloseAndStaleCallbacksAreIgnored() {
        let registry = AndroidMediaCallbacks()
        let provider = Stream()
        let stream = registry.retain(.stream(MediaStream(provider)))
        #expect(registry.retain(.uri("content://library/asset")) == 0)
        #expect(registry.length(stream) == Int64.max)
        let callback = registry.retain {
            registry.remove(stream: stream)
        }
        provider.readBlock = { offset, destination in
            registry.signal(callback)
            #expect(offset == 34)
            #expect(destination.count == 1 << 20)
            destination[0] = 39
            return 1
        }
        var bytes = [UInt8](repeating: 0, count: 2 << 20)
        bytes.withUnsafeMutableBytes { buffer in
            #expect(registry.read(stream, position: 34, bytes: buffer) == 1)
            #expect(registry.read(stream, position: 34, bytes: buffer) == -1)
        }
        #expect(bytes[0] == 39)
        #expect(registry.length(stream) == -1)
        registry.remove(wake: callback)
        registry.signal(callback)
        let next = registry.retain(.stream(MediaStream(provider)))
        #expect(next != stream && next != callback)
        registry.remove(stream: stream, wake: callback)
        #expect(registry.length(next) == Int64.max)
    }

    @Test func streamDistinguishesEOFInvalidReadsAndProviderFailure() {
        let registry = AndroidMediaCallbacks()
        let provider = Stream()
        provider.length = 6
        let id = registry.retain(.stream(MediaStream(provider)))
        var bytes = [UInt8](repeating: 0, count: 10)
        bytes.withUnsafeMutableBytes { buffer in
            #expect(registry.read(id, position: 1, bytes: buffer) == -1)
            #expect(registry.read(id, position: -1, bytes: buffer) == -2)
            provider.readBlock = { _, dst in dst.count + 1 }
            #expect(registry.read(id, position: 0, bytes: buffer) == -2)
            provider.readBlock = { _, _ in throw AndroidMediaError("read failed") }
            #expect(registry.read(id, position: 3, bytes: buffer) == -2)
            #expect(registry.read(id, position: 6, bytes: buffer) == -1)
            provider.readBlock = { _, dst in dst.count }
            #expect(registry.read(id, position: 3, bytes: buffer) == 3)
        }
    }

    @Test func hostPauseRespectsVisibleSiblingAndConfigurationChange() {
        var pauses = 0, releases = 0
        let first = AndroidMediaHost(pause: { pauses += 1 }, release: { releases += 1 })
        let other = AndroidMediaHost(pause: { pauses += 1 }, release: { releases += 1 })
        first.visible(false)
        #expect(pauses == 0)
        other.visible(false)
        other.visible(false)
        #expect(pauses == 1 && releases == 0)
        first.visible(true)
        other.shutdown()
        #expect(pauses == 1 && releases == 0)
        first.visible(false)
        #expect(pauses == 2)
        first.visible(true)
        first.shutdown()
        first.shutdown()
        #expect(releases == 1)
    }
}
