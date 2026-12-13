import Foundation
import Testing
@testable import Rune

@Suite("Sample-accurate multitrack mixing")
struct AudioMixerTests {
    private func source(_ amplitude: Float, frames: Int = 512, rate: UInt32 = 48_000) throws -> CallbackPcmSource {
        try .init(sampleRate: rate, channels: 1, samples: [Float](repeating: amplitude, count: frames))
    }

    @Test func liveTrackMixSoloAndMute() throws {
        var mixer = MultiTrackMixer(config: try .init(sampleRate: 48_000, channels: 2, maxBlockFrames: 5))
        let dialogue = try mixer.addTrack(source(0.4))
        let music = try mixer.addTrack(source(0.2), config: .init(role: .music, gain: 0.5))
        let reference = try mixer.addTrack(source(0.3), config: .init(role: .reference))
        let bytes = mixer.scratchBytes
        var out = [Float](repeating: .nan, count: 64)
        func check(_ expected: Float) throws {
            let count = try mixer.mixBlock(startFrame: 0, into: &out)
            #expect(count == 32)
            #expect(out.allSatisfy { abs($0 - expected) < 0.00001 })
        }
        try check(0.8)
        dialogue.setSolo(true)
        #expect(mixer.anySolo)
        try check(0.4)
        reference.setSolo(true)
        try check(0.7)
        dialogue.setMuted(true)
        try check(0.3)
        reference.setSolo(false)
        dialogue.setSolo(false)
        try check(0.4)
        mixer.setMasterGain(0.25)
        try check(0.1)
        mixer.setMasterMuted(true)
        try check(0)
        #expect(mixer.scratchBytes == bytes)
        #expect(mixer.trackHandle(music.id)?.role == .music)
        #expect(mixer.trackCount == 3)
    }

    @Test func scheduledChangesSplitBlocksAndPreserveInsertionOrder() throws {
        var mixer = MultiTrackMixer(config: try .init(sampleRate: 48_000, channels: 1, maxBlockFrames: 8))
        let a = try mixer.addTrack(source(0.5))
        let b = try mixer.addTrack(source(0.25))
        try mixer.scheduleEvent(.init(sampleFrame: 50, trackID: a.id, kind: .setSolo(false)))
        try mixer.scheduleEvent(.init(sampleFrame: 50, trackID: b.id, kind: .setGain(0)))
        try mixer.scheduleEvent(.init(sampleFrame: 17, trackID: a.id, kind: .setMute(true)))
        try mixer.scheduleEvent(.init(sampleFrame: 35, trackID: a.id, kind: .setMute(false)))
        try mixer.scheduleEvent(.init(sampleFrame: 35, trackID: a.id, kind: .setSolo(true)))
        try mixer.scheduleEvent(.init(sampleFrame: 50, trackID: b.id, kind: .setGain(2)))
        var out = [Float](repeating: 0, count: 64)
        try mixer.mixBlock(startFrame: 0, into: &out)
        #expect(out[0..<17].allSatisfy { $0 == 0.75 })
        #expect(out[17..<35].allSatisfy { $0 == 0.25 })
        #expect(out[35..<50].allSatisfy { $0 == 0.5 })
        #expect(out[50...].allSatisfy { $0 == 1.0 })
        #expect(mixer.pendingEventCount == 0)
    }

    @Test func stereoPanStartLimitersAndRamps() throws {
        var mixer = MultiTrackMixer(config: try .init(sampleRate: 48_000, channels: 2, limiter: .hardClip))
        let a = try mixer.addTrack(source(0.75, frames: 8), config: .init(gain: 2, pan: -1, startFrame: 10))
        var out = [Float](repeating: 1, count: 40)
        try mixer.mixBlock(startFrame: 0, into: &out)
        #expect(out[..<20].allSatisfy { $0 == 0 })
        #expect(Array(out[20..<36]) == (0..<8).flatMap { _ in [Float(1), 0] })
        #expect(out[36...].allSatisfy { $0 == 0 })
        a.setPan(1)
        a.setStartFrame(0)
        try mixer.mixBlock(startFrame: 0, into: &out)
        #expect(Array(out[..<16]) == (0..<8).flatMap { _ in [Float(0), 1] })

        var soft = MultiTrackMixer(config: try .init(sampleRate: 48_000, channels: 1,
            soloMode: .soloOverridesMute, limiter: .softClip, rampFrames: 16))
        let tone = try soft.addTrack(source(1), config: .init(muted: true, solo: true))
        try soft.mixBlock(startFrame: 0, into: &out)
        #expect(out.allSatisfy { abs($0 - tanh(Float(1))) < 0.00001 })
        tone.setSolo(false)
        try soft.mixBlock(startFrame: 40, into: &out)
        #expect(abs(out[0] - tanh(Float(15) / 16)) < 0.00001)
        #expect(out[15...].allSatisfy { $0 == 0 })
    }

    @Test func boundedEventsValidationAndRemoval() throws {
        var mixer = MultiTrackMixer(config: try .init(sampleRate: 48_000, channels: 2, maxEvents: 1))
        #expect(throws: MixerError.sampleRateMismatch(expected: 48_000, actual: 44_100)) {
            try mixer.addTrack(source(0, rate: 44_100))
        }
        let track = try mixer.addTrack(source(0))
        let event = MixerEvent(sampleFrame: 8, trackID: track.id, kind: .setPan(1))
        try mixer.scheduleEvent(event)
        #expect(throws: MixerError.eventQueueFull(capacity: 1)) { try mixer.scheduleEvent(event) }
        var unaligned: [Float] = [0]
        #expect(throws: MixerError.self) { try mixer.mixBlock(startFrame: 0, into: &unaligned) }
        try mixer.removeTrack(track.id)
        #expect(mixer.trackCount == 0)
        #expect(mixer.pendingEventCount == 0)
        #expect(throws: MixerError.trackNotFound(track.id)) { try mixer.scheduleEvent(event) }
        #expect(throws: MixerError.trackNotFound(track.id)) { try mixer.removeTrack(track.id) }
    }

    @Test func shortAndInvalidReadsDoNotBleedIntoLaterBlocks() throws {
        let partial = try CallbackPcmSource(sampleRate: 48_000, channels: 2, totalFrames: 24) { start, samples in
            if start >= 16 { throw ScrubError.source("EOF") }
            if start == 0 { samples.update(repeating: 1); return samples.count / 2 }
            samples[0] = .nan
            samples[1] = 0.5
            return 1
        }
        var mixer = MultiTrackMixer(config: try .init(sampleRate: 48_000, channels: 1, maxBlockFrames: 8))
        try mixer.addTrack(partial)
        var out = [Float](repeating: .nan, count: 16)
        try mixer.mixBlock(startFrame: 0, into: &out)
        #expect(out[..<8].allSatisfy { $0 == 1 })
        #expect(out[8] == 0.25)
        #expect(out[9...].allSatisfy { $0 == 0 })
        #expect(throws: MixerError.source(.source("EOF"))) { try mixer.mixBlock(startFrame: 16, into: &out) }
    }
}
