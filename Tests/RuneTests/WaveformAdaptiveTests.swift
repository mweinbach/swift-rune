import Foundation
import Testing
@testable import Rune

@Suite("Adaptive waveform analysis")
struct WaveformAdaptiveTests {
    @Test func onsetStrengthsRemainStableWhenTheHistoryWindowWraps() throws {
        // Eighty samples per 10 ms hop. The detector replaces the oldest
        // entry after hop 43, independently of the PCM read boundaries.
        var samples: [Float] = []
        for hop in 0..<83 {
            let value: Float = hop.isMultiple(of: 7) ? Float((hop * 23 + 19) % 17) / 20 : 0
            samples.append(contentsOf: repeatElement(value, count: 80))
        }
        let frames: [UInt64] = [0, 560, 1680, 2800, 3360, 3920, 4480, 5040, 5600, 6160]
        let strengths: [Float] = [
            1, 1, 1, 1, 1, Float(bitPattern: 0x3f6b62d9), 1,
            Float(bitPattern: 0x3f21685a), 1, Float(bitPattern: 0x3ee02d61),
        ]
        for chunk in [256, 517, 8192] {
            let config = WaveformConfig(chunkFrames: chunk, detectBeats: true, beatSensitivity: 0.4, minBeatSpacingMs: 50)
            let map = try WaveformMipmap.fromPcmF32(sampleRate: 8_000, channels: 1, samples: samples, config: config)
            #expect(map.beatMarkers.map(\.frame) == frames)
            #expect(map.beatMarkers.map(\.strength) == strengths)
        }
    }

    @Test func existingColumnBufferKeepsMarginsAndHandlesFullWidthArithmetic() throws {
        let values = (0..<50).map { Float($0) / 64 }
        let config = WaveformConfig(baseSamplesPerBin: 16)
        let map = try WaveformMipmap.fromPcmF32(sampleRate: 48_000, channels: 1, samples: values, config: config)
        let sentinel = WaveformBin(min: -1, max: 1, rms: 1)
        var out = [WaveformBin](repeating: sentinel, count: 8)
        let count = out.withUnsafeMutableBufferPointer {
            map.queryRangeInto(startFrame: 0, endFrame: .max, out: .init(rebasing: $0[1..<7]))
        }
        #expect(count == 6)
        #expect(out[0] == sentinel && out[7] == sentinel)
        #expect(out[1].max == 49.0 / 64.0)
        #expect(out[2..<7].allSatisfy { $0 == .silent })
        #expect(map.queryRange(startFrame: .max - 3, endFrame: .max, targetBins: 4) == Array(repeating: .silent, count: 4))
    }

    @Test func failedJobPreservesSourceErrorAndPartialProgress() async throws {
        let source = try CallbackPcmSource(sampleRate: 8_000, channels: 1, totalFrames: 512) { start, dst in
            guard start == 0 else { throw ScrubError.source("interrupted") }
            dst.update(repeating: 1)
            return dst.count
        }
        let job = try WaveformBuilder(source: source, config: .init(chunkFrames: 256)).start()
        #if os(WASI)
        #expect(job.isDone)
        #endif
        await #expect(throws: ScrubError.source("interrupted")) { try await job.wait() }
        #expect(job.error == .source(.source("interrupted")))
        #expect(job.progress.fraction == 0.5)
        #expect(job.mipmap == nil)
    }
}
