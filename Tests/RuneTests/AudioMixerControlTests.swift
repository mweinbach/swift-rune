import Foundation
import Testing
@testable import Rune
#if canImport(Dispatch)
import Dispatch
#endif

@Suite("Audio source alignment and live mixer controls")
struct AudioMixerControlTests {
    @Test func windowReadsAlwaysRequireWholeFrames() throws {
        let callback = try CallbackPcmSource(sampleRate: 48_000, channels: 2, totalFrames: 8) { _, _ in
            Issue.record("Misaligned reads must not reach the callback")
            return 0
        }
        let clip = try AudioClip.fromPcmF32(sampleRate: 48_000, channels: 2, samples: [0.25, 0.75])
        for source in [callback as any PcmWindowSource, clip] {
            var buffer: [Float] = [9, 8, 7]
            for frame in [UInt64(0), 8, .max] {
                #expect(throws: ScrubError.self) {
                    try buffer.withUnsafeMutableBufferPointer {
                        try source.readWindow(startFrame: frame, into: $0)
                    }
                }
                #expect(buffer == [9, 8, 7])
            }
        }
    }

    @Test func masterGainIgnoresSingleUnitRoundingAtUnity() throws {
        var mixer = MultiTrackMixer(config: try .init(sampleRate: 48_000, channels: 1, masterGain: Float(1).nextUp))
        try mixer.addTrack(CallbackPcmSource(sampleRate: 48_000, channels: 1, samples: [1, -1, 0.5]))
        var output = [Float](repeating: 0, count: 3)
        try mixer.mixBlock(startFrame: 0, into: &output)
        #expect(output == [1, -1, 0.5])
        mixer.setMasterGain(Float(1).nextUp.nextUp)
        try mixer.mixBlock(startFrame: 0, into: &output)
        #expect(output[0] == Float(1).nextUp.nextUp)
        mixer.setMasterMuted(true)
        try mixer.mixBlock(startFrame: 0, into: &output)
        #expect(output.allSatisfy { $0.bitPattern == 0 })
    }

    private final class Edit: @unchecked Sendable {
        private let lock = NSLock()
        private var track: TrackHandle?
        func bind(_ handle: TrackHandle) { lock.withLock { track = handle } }
        func apply() {
            guard let handle = lock.withLock({ track }) else { return }
            handle.setGain(0.5)
            handle.setPan(1)
        }
    }

    @Test func panIsReadAfterTheSourceReturnsAndGainOnTheNextSpan() throws {
        let edit = Edit()
        let source = try CallbackPcmSource(sampleRate: 48_000, channels: 1, totalFrames: 4) { _, samples in
            edit.apply()
            samples.update(repeating: 1)
            return samples.count
        }
        var mixer = MultiTrackMixer(config: try .init(sampleRate: 48_000, channels: 2, maxBlockFrames: 2))
        let handle = try mixer.addTrack(source)
        edit.bind(handle)
        var output = [Float](repeating: 0, count: 8)
        try mixer.mixBlock(startFrame: 0, into: &output)
        #expect(output == [0, 1, 0, 1, 0, 0.5, 0, 0.5])
        try mixer.removeTrack(handle.id)
        handle.setGain(8)
        handle.setGain(.nan)
        handle.setPan(-5)
        handle.setPan(.infinity)
        #expect(handle.gain == 4 && handle.pan == -1)
    }

    #if canImport(Dispatch) && !os(WASI)
    @Test func concurrentControlUpdatesPublishWholeFramePositions() throws {
        var mixer = MultiTrackMixer(config: try .init(sampleRate: 48_000, channels: 1))
        let source = try CallbackPcmSource(sampleRate: 48_000, channels: 1, samples: [1])
        let low: UInt64 = 0x0000_0000_ffff_ffff, high: UInt64 = 0xffff_ffff_0000_0000
        let handle = try mixer.addTrack(source, config: .init(startFrame: low))
        DispatchQueue.concurrentPerform(iterations: 3) { worker in
            for iteration in 0..<10_000 {
                switch worker {
                case 0:
                    handle.setStartFrame(iteration.isMultiple(of: 2) ? high : low)
                case 1:
                    handle.setMuted(iteration.isMultiple(of: 3))
                    handle.setSolo(iteration.isMultiple(of: 7))
                default:
                    let frame = handle.startFrame
                    if frame != high && frame != low {
                        Issue.record("Torn 64-bit track position \(frame)")
                        return
                    }
                }
            }
        }
        #expect(handle.startFrame == low)
        #expect(handle.isMuted == 9_999.isMultiple(of: 3))
        #expect(handle.isSolo == 9_999.isMultiple(of: 7))
    }
    #endif
}
