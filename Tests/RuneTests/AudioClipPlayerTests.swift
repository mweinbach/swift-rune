import Foundation
import Testing
@testable import Rune

@Suite("Clip playback, sample-accurate loops, and negotiation")
struct AudioClipPlayerTests {
    private var introAndLoop: [Float] {
        var expected: [Float] = [2, 3, 4, 5]
        for i in 0..<32 { expected.append(Float(6 + i % 7)) }
        return expected
    }

    private func ramp(_ n: Int) throws -> AudioClip {
        try .fromPcmF32(sampleRate: 48_000, channels: 1, samples: (0..<n).map(Float.init))
    }

    private func render(_ cursor: inout AudioPlaybackCursor, _ clip: AudioClip, _ start: UInt64,
                        _ frames: Int, rate: UInt32 = 48_000, channels: UInt16 = 1) -> ([Float], Bool) {
        let info = AudioRenderInfo(frameIndex: start, sampleRate: rate, channels: channels,
                                   latencyFrames: 0, lastAcceptedFrames: 0, discontinuity: false)
        var samples = [Float](repeating: .nan, count: frames * Int(channels))
        let result = samples.withUnsafeMutableBufferPointer { cursor.render(clip, into: $0, info: info) }
        return (Array(samples.prefix(result.frames * Int(channels))), result.eof)
    }

    @Test func directChannelAdaptationPreservesExactSampleBits() throws {
        let mono = try AudioClip.fromPcmF32(sampleRate: 24_000, channels: 1, samples: [-0.0, 1, -0.0])
        var cursor = AudioPlaybackCursor(clip: mono, outputRate: 24_000)
        let stereo = render(&cursor, mono, 0, 3, rate: 24_000, channels: 2).0
        let repeated: [Float] = [-0.0, -0.0, 1, 1, -0.0, -0.0]
        #expect(stereo.map(\.bitPattern) == repeated.map(\.bitPattern))

        let resampled = render(&cursor, mono, 0, 6).0
        let tail: [Float] = [-0.0, 0.5, 1, 0.5, -0.0, -0.0]
        #expect(resampled.map(\.bitPattern) == tail.map(\.bitPattern))

        let pair = try AudioClip.fromPcmF32(sampleRate: 48_000, channels: 2, samples: [-0.0, -0.0, 1, 3])
        var other = AudioPlaybackCursor(clip: pair, outputRate: 48_000)
        let downmix: [Float] = [-0.0, 2]
        let padded: [Float] = [-0.0, -0.0, 0, 1, 3, 0]
        #expect(render(&other, pair, 0, 2).0.map(\.bitPattern) == downmix.map(\.bitPattern))
        #expect(render(&other, pair, 0, 2, channels: 3).0.map(\.bitPattern) == padded.map(\.bitPattern))
    }

    @Test func channelAdaptationRunsAcrossSaturatingStreamIndex() throws {
        let clip = try ramp(5)
        var cursor = AudioPlaybackCursor(clip: clip, outputRate: 48_000)
        cursor.reset(to: 0, outputRate: 48_000, awaitingFlush: false, looping: true)
        // UInt64.max is divisible by five. Saturation applies at run boundaries.
        let copied = render(&cursor, clip, .max, 5, channels: 2).0
        #expect(copied == [0, 0, 1, 1, 2, 2, 3, 3, 4, 4])
    }

    @Test func rangeValidationIsAtomicAndClampsSeek() throws {
        let player = try AudioClipPlayer.openSilent(ramp(32))
        #expect(player.state == .paused)
        #expect(player.position.heardFrames == 0)
        try player.setBounds(.init(playableRange: 4..<28, loopRange: 6..<12))
        #expect(player.framePosition == 4)
        #expect(throws: AudioClipError.self) { try player.setLoopRange(0..<10) }
        #expect(throws: AudioClipError.self) { try player.setPlayableRange(10..<12) }
        #expect(throws: AudioClipError.self) { try player.setPlayableRange(0..<33) }
        #expect(throws: AudioClipError.self) { try player.setLoopRange(10..<10) }
        #expect(player.loopRange == 6..<12)
        #expect(player.playableRange == 4..<28)
        player.seekFrame(.max)
        #expect(player.framePosition == 27)
        player.setLooping(true)
        player.stop()
        #expect(player.framePosition == 4)
        #expect(player.isLooping)
        try player.setLoopRange(nil)
        #expect(player.loopRange == nil)
        #expect(player.effectiveLoopRange == 4..<28)
        player.setMuted(true)
        player.setVolume(0.25)
        #expect(player.muted)
        #expect(player.volume == 0.25)
    }

    @Test func tailPrecedesEOFAndStaleCallbacksDoNotEndASeek() throws {
        let clip = try ramp(11)
        var cursor = AudioPlaybackCursor(clip: clip, outputRate: clip.sampleRate)
        let (tail, firstEOF) = render(&cursor, clip, 8, 7)
        #expect(tail == [8, 9, 10])
        #expect(!firstEOF)
        #expect(render(&cursor, clip, 11, 7).1)
        cursor.reset(to: 3, outputRate: 48_000, awaitingFlush: true)
        #expect(cursor.position(at: 11).frame == 3)
        let stale = render(&cursor, clip, 11, 5)
        #expect(stale.0.isEmpty)
        #expect(!stale.1)
        #expect(render(&cursor, clip, 0, 5).0 == [3, 4, 5, 6, 7])
    }

    @Test func introSubrangeLoopAndOutro() throws {
        let clip = try ramp(32)
        var cursor = AudioPlaybackCursor(clip: clip, outputRate: 48_000)
        try cursor.setBounds(.init(playableRange: 2..<25, loopRange: 6..<13), at: .init())
        cursor.setLooping(true, at: .init())
        var all: [Float] = []
        for n in [7, 11, 13, 5] {
            all += render(&cursor, clip, UInt64(all.count), n).0
        }
        #expect(all == introAndLoop)
        #expect(cursor.position(at: 36).loops == 4)
        cursor.setLooping(false, at: .init(heardFrames: 29, acceptedFrames: 36))
        #expect(cursor.position(at: 32).frame == 6)
        #expect(render(&cursor, clip, 36, 24).0 == (10..<25).map(Float.init))
        #expect(render(&cursor, clip, 51, 3).1)
        cursor.setLooping(true, at: .init(heardFrames: 51))
        cursor.reset(to: 20, outputRate: 48_000, awaitingFlush: false)
        #expect(render(&cursor, clip, 0, 10).0 == [20, 21, 22, 23, 24])
    }

    @Test func tightAndTinyLoopsAtLargeOffsets() throws {
        let clip = try ramp(16)
        var cursor = AudioPlaybackCursor(clip: clip, outputRate: 48_000)
        cursor.setLooping(true, at: .init())
        try cursor.setBounds(.init(loopRange: 2..<5), at: .init(heardFrames: 3, acceptedFrames: 9))
        #expect(render(&cursor, clip, 6, 8).0 == [6, 7, 8, 2, 3, 4, 2, 3])
        try cursor.setBounds(.init(loopRange: 3..<4), at: .init(heardFrames: 15))
        let tiny = render(&cursor, clip, 15, 1_000).0
        #expect(tiny.count == 1_000)
        #expect(tiny.first == 2) // one remaining intro frame before the new loop starts
        #expect(tiny.dropFirst().allSatisfy { $0 == 3 })
        try cursor.setBounds(.init(playableRange: 0..<7), at: .init(heardFrames: 1024))
        cursor.reset(to: 0, outputRate: 48_000, awaitingFlush: false)
        let big: UInt64 = 10_000_000_003
        #expect(render(&cursor, clip, big, 2).0 == [Float(big % 7), Float((big + 1) % 7)])
    }

    @Test func rationalInterpolationAtLoopSeamAndOutputRateChange() throws {
        let clip = try AudioClip.fromPcmF32(sampleRate: 24_000, channels: 1, samples: [0, 10, 20, 30])
        var cursor = AudioPlaybackCursor(clip: clip, outputRate: 48_000)
        cursor.setLooping(true, at: .init())
        #expect(render(&cursor, clip, 0, 10).0 == [0, 5, 10, 15, 20, 25, 30, 15, 0, 5])
        #expect(render(&cursor, clip, 4, 4, rate: 24_000).0 == [20, 30, 0, 10])
        #expect(render(&cursor, clip, 8, 2, rate: 24_000, channels: 2).0 == [20, 20, 30, 30])
        let stereo = try AudioClip.fromPcmF32(sampleRate: 48_000, channels: 2, samples: [0, 2, 4, 6])
        var down = AudioPlaybackCursor(clip: stereo, outputRate: 48_000)
        #expect(render(&down, stereo, 0, 2).0 == [1, 5])
        #expect(render(&down, stereo, 0, 2, channels: 4).0 == [0, 2, 0, 0, 4, 6, 0, 0])
    }

    #if !os(WASI)
    private func eventually(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !condition() {
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.001)
        }
        return true
    }

    private func unpack(_ bytes: [UInt8]) -> [Float] {
        bytes.withUnsafeBytes { buffer in
            (0..<(bytes.count / 4)).map {
                let word = buffer.loadUnaligned(fromByteOffset: 4 * $0, as: UInt32.self)
                return Float(bitPattern: UInt32(littleEndian: word))
            }
        }
    }

    @Test func partialWritesAndUnderrunDoNotSkipLoopFrames() throws {
        let sink = AudioRenderTests.Sink(channels: 1)
        sink.permit(31, accepted: 7)
        sink.permit(10, failure: .underrun)
        sink.permit(25, accepted: 11)
        sink.permit(16, accepted: 13)
        sink.permit(9, accepted: 5)
        let player = try AudioClipPlayer(ramp(32), spec: nil) { try .fromDevice($0, device: sink, clock: { 0 }) }
        try player.setBounds(.init(playableRange: 2..<25, loopRange: 6..<13))
        player.setLooping(true)
        player.play()
        try #require(eventually { player.position.acceptedFrames == 36 })
        let captured = zip(sink.writes, [7, 0, 11, 13, 5]).flatMap { unpack($0).prefix($1) }
        #expect(captured == introAndLoop)
        #expect(player.loopCount == 4)
        #expect(player.takeEvents() == [.underrun])
    }

    @Test func oneShotDrainsReplaysAndReleases() throws {
        let sink = AudioRenderTests.Sink(channels: 1)
        weak var output: AudioOutput?
        do {
            let player = try AudioClipPlayer(ramp(12), spec: nil) { try .fromDevice($0, device: sink, clock: { 0 }) }
            output = player.output
            for i in 1...2 {
                sink.permit(20)
                sink.permit(20)
                player.play()
                try #require(eventually { player.state == .ended })
                #expect(sink.writes.count == i)
                #expect(player.framePosition == 12)
                #expect(player.takeEvents() == [.ended])
                #expect(unpack(sink.writes[i - 1]) == (0..<12).map(Float.init))
            }
        }
        #expect(output == nil)
    }
    #endif
}
