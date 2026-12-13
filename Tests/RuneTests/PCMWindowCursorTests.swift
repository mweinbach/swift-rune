import Foundation
import Testing
@testable import Rune
#if canImport(Dispatch) && !os(WASI)
import Dispatch
#endif

@Suite("PCM cursor publication")
struct PCMWindowCursorTests {
    private let config = WindowStreamConfig(ringFrames: 64, chunkFrames: 16, prefetchBehindFrames: 0)

    private func source(_ length: UInt64) throws -> CallbackPcmSource {
        try CallbackPcmSource(sampleRate: 48_000, channels: 1, totalFrames: length) { start, buffer in
            for i in buffer.indices { buffer[i] = Float((start + UInt64(i)) & 255) }
            return buffer.count
        }
    }

    @Test func packedCursorKeepsTheDirectionBitSeparate() throws {
        let streamer = try PcmWindowStreamer(source: source(.max), config: config)
        let top = UInt64(Int64.max)
        let forward = try streamer.fillSync(.max, reverse: false)
        #expect(forward == top..<(top + 64))
        let backward = try streamer.fillSync(.max, reverse: true)
        #expect(backward == (top - 64)..<top)
    }

    #if canImport(Dispatch) && !os(WASI)
    #if DEBUG
    @Test func publicationDoesNotWaitForTheConditionAndCoalescesEdits() throws {
        let streamer = try PcmWindowStreamer(source: source(4096), config: config)
        try #require(streamer.waitUntilBuffered(0..<64, timeout: 2))
        let published = DispatchSemaphore(value: 0)
        streamer.withWorkerLockedForTesting {
            DispatchQueue.global().async {
                for frame in 100...4096 { streamer.setCursor(UInt64(frame), reverse: frame.isMultiple(of: 2)) }
                published.signal()
            }
            #expect(published.wait(timeout: .now() + 2) == .success)
        }
        #expect(streamer.waitUntilBuffered(4032..<4096, timeout: 2))
        #expect(streamer.bufferedRange == 4032..<4096)
        #expect(streamer.windowsLoaded == 8)
    }
    #endif

    @Test func aSeekDuringDecodeDiscardsBothObsoleteDataAndErrors() throws {
        for fail in [false, true] {
            let began = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
            let source = try CallbackPcmSource(sampleRate: 48_000, channels: 1, totalFrames: 4096) { start, buffer in
                if start == 0 {
                    began.signal()
                    guard resume.wait(timeout: .now() + 5) == .success else { throw ScrubError.source("test timeout") }
                    if fail { throw ScrubError.source("obsolete") }
                }
                buffer.update(repeating: Float(start))
                return buffer.count
            }
            let streamer = try PcmWindowStreamer(source: source, config: config)
            defer { resume.signal() }
            try #require(began.wait(timeout: .now() + 2) == .success)
            streamer.setCursor(1024)
            resume.signal()
            #expect(streamer.waitUntilBuffered(1024..<1088, timeout: 2))
            #expect(streamer.lastError == nil)
            #expect(streamer.windowsLoaded == 4)
            var frame: [Float] = [0]
            #expect(streamer.readFrame(1024, into: &frame))
            #expect(frame == [1024])
        }
    }
    #endif
}
