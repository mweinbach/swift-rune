import Foundation
import Testing
@testable import Rune

@Suite("Waveform mipmaps and JKL audio shuttle")
struct WaveformShuttleTests {
    @Test func weightedPyramidAndPixelColumns() throws {
        var samples = [Float](repeating: 0, count: 66)
        samples[0] = -1
        samples[1] = .nan
        samples[32] = 0.5
        samples[65] = 1
        let map = try WaveformMipmap.fromPcmF32(sampleRate: 48_000, channels: 2, samples: samples,
                                                config: .init(baseSamplesPerBin: 16))
        #expect(map.levels.map { $0.bins.count } == [3, 2, 1])
        let bin = try #require(map.level(2)?.get(0))
        #expect(bin.min == -1 && bin.max == 1)
        #expect(abs(bin.rms - sqrt(Float(2.25 / 66))) < 1e-6)
        let columns = map.queryRange(startFrame: 0, endFrame: 64, targetBins: 4)
        #expect(columns.map { $0.peak } == [1, 0.5, 1, 0])
        #expect(map.queryRange(startFrame: 4, endFrame: 4, targetBins: 1) == [.silent])
        #expect(map.queryRange(startFrame: 0, endFrame: .max, targetBins: 2) == [bin, .silent])
    }

    @Test func streamingBeatsAndPartialChunks() throws {
        let source = try CallbackPcmSource(sampleRate: 8_000, channels: 1, totalFrames: 16_000) { start, dst in
            let n = min(137, dst.count)
            for i in 0..<n { dst[i] = (Int(start) + i) % 4_000 < 80 ? 1 : 0 }
            return n
        }
        var progress: UInt64 = 0
        let map = try WaveformMipmap.buildFromSource(source, config: .init(chunkFrames: 256, detectBeats: true)) {
            progress = $0
            #expect($0 <= $1)
        }
        #expect(progress == 16_000)
        #expect(map.beatMarkers.map { $0.frame } == [0, 4_000, 8_000, 12_000])
        #expect(map.levels.last?.bins.first?.peak == 1)
    }

    @Test func shuttleStepsAndBoundaries() throws {
        let config = try ShuttleConfig(sampleRate: 48_000, channels: 1, totalFrames: 100_000, frameRate: .ntsc29_97)
        #expect(config.videoFrameToPcm(30) == 48_048)
        #expect(config.pcmToVideoFrame(48_048) == 30)
        #expect(config.videoFrameToPcm(FrameIndex(.max)) == config.totalFrames)
        let shuttle = ShuttleTransport(config: config)
        #expect(shuttle.handleEvent(.pressJ) == [.reachedBoundary])
        shuttle.handleEvent(.seekFrame(50_000))
        for expected in [ShuttleRate.rev1x, .rev2x, .rev4x, .rev8x, .rev8x] {
            shuttle.handleEvent(.pressJ)
            #expect(shuttle.rate == expected)
        }
        shuttle.handleEvent(.pressL)
        #expect(shuttle.rate == .fwd1x)
        shuttle.handleEvent(.pressK)
        #expect(shuttle.state.isPaused)
    }

    @Test func pitchIsPreservedInBothDirections() throws {
        let source = try CallbackPcmSource(sampleRate: 48_000, channels: 1, totalFrames: 96_000) { start, dst in
            for i in dst.indices { dst[i] = Float(sin(2 * Double.pi * 440 * Double(Int(start) + i) / 48_000)) }
            return dst.count
        }
        let config = try ShuttleConfig(sampleRate: 48_000, channels: 1, totalFrames: 96_000)
        let shuttle = ShuttleTransport(config: config)
        shuttle.handleEvent(.seekFrame(24_000))
        var out = [Float](repeating: 0, count: 24_000)
        for rate in [ShuttleRate.fwd2x, .rev2x] {
            shuttle.handleEvent(.setRate(rate))
            let frames = try shuttle.render(source, into: &out)
            #expect(frames == 24_000)
            #expect(shuttle.positionFrames == (rate.isForward ? 72_000 : 24_000))
            var crossings = 0
            for i in 2_048..<out.count where out[i] > 0 && out[i - 1] <= 0 { crossings += 1 }
            let hz = Double(crossings) * 48_000 / Double(out.count - 2_048)
            #expect(abs(hz - 440) < 35)
        }
        shuttle.handleEvent(.setRate(.fwd4x))
        try shuttle.render(source, into: &out)
        #expect(out.dropFirst(config.declickLen).allSatisfy { $0 == 0 })
        #expect(shuttle.state.isPaused)
    }

    @Test func frameBlipsAndReverseStereo() throws {
        let config = try ShuttleConfig(sampleRate: 48_000, channels: 2, totalFrames: 8_000, declickFrames: 0)
        let shuttle = ShuttleTransport(config: config)
        let source = try CallbackPcmSource(sampleRate: 48_000, channels: 2, totalFrames: 8_000) { start, dst in
            for i in 0..<(dst.count / 2) {
                dst[i * 2] = 1
                dst[i * 2 + 1] = Float(Int(start) + i)
            }
            return dst.count / 2
        }
        shuttle.handleEvent(.stepForwardFrame)
        #expect(shuttle.state.isFrameBlip)
        var out = [Float](repeating: 0, count: 4_200)
        try shuttle.render(source, into: &out)
        #expect(out[0] < 0.001 && out[2_000] > 0.99 && out[4_000] == 0)
        #expect(shuttle.state == .paused(positionFrames: 2_000))
        shuttle.handleEvent(.pressJ)
        try shuttle.render(source, into: &out)
        #expect(Array(out.prefix(4)) == [1, 1_999, 1, 1_998])
        #expect(shuttle.positionFrames == 0 && shuttle.state.isPaused)
    }

    @Test func reversePlaybackKeepsChannelsInOrderAndPadsTheUnavailableTail() throws {
        let source = try CallbackPcmSource(sampleRate: 48_000, channels: 2, totalFrames: 16) { start, dst in
            let count = min(dst.count / 2, max(0, 12 - Int(start)))
            for index in 0..<count {
                let value = Float(Int(start) + index + 1) * 0.05
                dst[index * 2] = value
                dst[index * 2 + 1] = -2 * value
            }
            return count
        }
        let shuttle = ShuttleTransport(config: .stereo48k(totalFrames: 16))
        shuttle.handleEvent(.seekFrame(16))
        shuttle.handleEvent(.setRate(.rev1x))
        var output = [Float](repeating: -1, count: 16)
        let rendered = try shuttle.render(source, into: &output)
        #expect(rendered == 8)
        #expect(output.prefix(8).allSatisfy { $0 == 0 })
        for index in stride(from: 8, to: 16, by: 2) {
            #expect(output[index] > 0)
            #expect(abs(output[index + 1] + 2 * output[index]) < 0.000_001)
        }
    }

    @Test func backgroundJobFinishesAndCancels() async throws {
        let samples = [Float](repeating: 0.4, count: 8_000)
        let source = try CallbackPcmSource(sampleRate: 8_000, channels: 1, samples: samples)
        let job = try WaveformBuilder(source: source).start()
        let output = try await job.wait()
        #expect(output.totalFrames == 8_000)
        #expect(job.state == .ready && job.progress.fraction == 1)
        #expect(job.mipmap?.levelCount == output.levelCount)

        let long = try CallbackPcmSource(sampleRate: 48_000, channels: 2, totalFrames: .max) { _, dst in dst.count / 2 }
        let cancelled = try WaveformBuilder(source: long).start()
        cancelled.cancel()
        do {
            _ = try await cancelled.wait()
            Issue.record("A cancelled job returned a waveform")
        } catch is CancellationError {}
        #expect(cancelled.state == .cancelled)
    }

    @Test func invalidFormatsAndEmptyTimelines() throws {
        #expect(throws: ScrubError.self) {
            try WaveformMipmap.fromPcmF32(sampleRate: 8_000, channels: 2, samples: [0])
        }
        #expect(throws: ScrubError.self) {
            try ShuttleConfig(sampleRate: 44_100, channels: 0, totalFrames: 4)
        }
        let source = try CallbackPcmSource(sampleRate: 48_000, channels: 2, samples: [])
        let map = try WaveformMipmap.buildFromSource(source)
        #expect(map.levels.isEmpty)
        let transport = ShuttleTransport(config: .stereo48k(totalFrames: 0))
        #expect(transport.handleEvent(.pressL) == [.reachedBoundary])
        var out: [Float] = [1, 1]
        try transport.render(source, into: &out)
        #expect(out == [0, 0])
    }

    @Test func grainBoundariesAndPauseFadesSurviveShortOutputBuffers() throws {
        let samples = (0..<8_000).map { sin(Float($0) * 0.13) }
        let source = try CallbackPcmSource(sampleRate: 8_000, channels: 1, samples: samples)
        let config = try ShuttleConfig(sampleRate: 8_000, channels: 1, totalFrames: 8_000)
        let full = ShuttleTransport(config: config)
        let split = ShuttleTransport(config: config)
        full.handleEvent(.setRate(.fwd2x))
        split.handleEvent(.setRate(.fwd2x))
        var single = [Float](repeating: 0, count: 2_560)
        try full.render(source, into: &single)
        var pieces: [Float] = []
        for count in [17, 495, 123, 1_000, 925] {
            var chunk = [Float](repeating: 0, count: count)
            try split.render(source, into: &chunk)
            pieces += chunk
        }
        #expect(single == pieces)
        #expect(full.positionFrames == split.positionFrames)
        split.handleEvent(.pressK)
        var fade = [Float](repeating: 0, count: config.declickLen + 1)
        try split.render(source, into: &fade)
        #expect(abs(fade[0] - single[single.count - 1]) < 0.01)
        #expect(fade[config.declickLen] == 0)
    }
}
