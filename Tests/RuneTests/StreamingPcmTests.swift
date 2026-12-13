import Foundation
import Testing
@testable import Rune

@Suite("Streaming PCM rings, direction-aware prefetch, and nonblocking reads")
struct StreamingPcmTests {
    @Test func ringRollsAndInterpolatesAcrossTheWrap() throws {
        var ring = try StreamingPcmRing(sampleRate: 48_000, channels: 2, capacityFrames: 8)
        #expect(ring.capacityBytes == 64)
        let first: [Float] = [0, 0, 1, -1, .nan, -2, 3, -3, 4, -4, 5, -5]
        let pushed = try ring.pushBackRolling(first)
        #expect(pushed == 6)
        var frame: [Float] = [8, 8]
        #expect(ring.readFrame(2, into: &frame))
        #expect(frame == [0, -2])
        try ring.pushBackRolling([6, -6, 7, -7, 8, -8, 9, -9, 10, -10])
        #expect(ring.bufferedRange == 3..<11)
        #expect(ring.readInterpolated(7.5, into: &frame))
        #expect(frame == [7.5, -7.5])
        var copy = [Float](repeating: .nan, count: 16)
        #expect(ring.copyRange(startFrame: 3, into: &copy) == 8)
        #expect(copy == (3...10).flatMap { [Float($0), -Float($0)] })
        try ring.pushFrontRolling([0, 0, 1, -1, 2, -2])
        #expect(ring.bufferedRange == 0..<8)
        #expect(ring.readFrame(7, into: &frame))
        #expect(frame == [7, -7])
        #expect(!ring.readInterpolated(.nan, into: &frame))
        #expect(!ring.readInterpolated(Double(UInt64.max), into: &frame))
        ring.consumeFront(3)
        ring.consumeBack(4)
        #expect(ring.bufferedRange == 3..<4)
        try ring.pushBackRolling((0..<10).flatMap { [Float($0), -Float($0)] })
        #expect(ring.bufferedRange == 6..<14)
        #expect(ring.readFrame(6, into: &frame))
        #expect(frame == [2, -2])
    }

    @Test func invalidAndBoundaryInputs() throws {
        for capacity in [-1, 0, 2_000_000, Int.max] {
            #expect(throws: ScrubError.self) {
                try StreamingPcmRing(sampleRate: 48_000, channels: 2, capacityFrames: capacity)
            }
        }
        var ring = try StreamingPcmRing(sampleRate: 48_000, channels: 2, capacityFrames: 4)
        #expect(throws: ScrubError.self) { try ring.pushFrontRolling([0]) }
        ring.clear(at: UInt64.max - 1)
        try ring.pushBackRolling([1, 2, .nan, .infinity])
        #expect(ring.bufferedRange == (UInt64.max - 1)..<UInt64.max)
        ring.consumeFront(10)
        #expect(ring.bufferedRange == UInt64.max..<UInt64.max)
    }

    @Test func boundedDirectionalPrefetch() throws {
        final class Count: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func add(_ n: Int) { lock.withLock { value += n } }
            var total: Int { lock.withLock { value } }
        }
        let count = Count()
        let total: UInt64 = 48_000 * 600
        let source = try CallbackPcmSource(sampleRate: 48_000, channels: 2, totalFrames: total) { start, dst in
            let n = min(dst.count / 2, 200) // exercise short reads on prepend as well as append
            count.add(n)
            for i in 0..<n {
                let value = Float((start + UInt64(i)) % 1000) / 1000
                dst[2 * i] = value
                dst[2 * i + 1] = -value
            }
            return n
        }
        let config = WindowStreamConfig(ringFrames: 4_096, chunkFrames: 512, prefetchBehindFrames: 512)
        let streamer = try PcmWindowStreamer(source: source, config: config)
        let target = total / 2
        let range = try streamer.fillSync(target)
        #expect(range == (target - 512)..<(target + 3584))
        #expect(count.total <= 8_192)
        var frame: [Float] = [1, 1]
        #expect(streamer.readFrame(target + 123, into: &frame))
        #expect(frame == [0.123, -0.123])
        #if DEBUG && !os(WASI)
        streamer.withSamplesLockedForTesting {
            #expect(!streamer.readFrame(target + 123, into: &frame))
            #expect(frame == [0, 0])
            var output: [Float] = [1, 1, 1, 1]
            #expect(streamer.readRange(startFrame: target, into: &output) == 0)
            #expect(output == [0, 0, 0, 0])
            streamer.setCursor(total, reverse: true)
        }
        #else
        streamer.setCursor(total, reverse: true)
        #endif
        #expect(streamer.waitUntilBuffered((total - 4096)..<total, timeout: 2))
        #expect(streamer.readFrame(total - 1, into: &frame))
        #expect(frame == [0.999, -0.999])
        _ = try streamer.fillSync(0)
        var output = [Float](repeating: .nan, count: 256)
        let shuttle = ShuttleTransport(config: .stereo48k(totalFrames: total))
        _ = shuttle.handleEvent(.pressL)
        try shuttle.renderFromStreamer(streamer, into: &output)
        #expect(output.allSatisfy { $0.isFinite })
        #expect(output.contains { $0 > 0 })
        #expect(streamer.windowsLoaded > 0)
    }

    @Test func failuresWakeWaitersAndNewSeekRecovers() throws {
        let source = try CallbackPcmSource(sampleRate: 24_000, channels: 1, totalFrames: 1_000) { start, dst in
            guard start != 0 else { return 0 }
            dst.update(repeating: 0.5)
            return dst.count
        }
        let streamer = try PcmWindowStreamer(source: source,
                                             config: .init(ringFrames: 128, chunkFrames: 32, prefetchBehindFrames: 16))
        #expect(!streamer.waitUntilBuffered(0..<16, timeout: 1))
        #expect(streamer.lastError != nil)
        let recovered = try streamer.fillSync(500, reverse: true)
        #expect(recovered == 388..<516)
        #expect(streamer.lastError == nil)
        #expect(!streamer.waitUntilBuffered(0..<129, timeout: 0))
    }
}
