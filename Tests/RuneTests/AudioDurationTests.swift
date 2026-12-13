import Testing
@testable import Rune

@Suite("Media durations and audio buffer sizing")
struct AudioDurationTests {
    @Test func frameTimesUseWholeNanosecondsAndSaturate() {
        #expect(AudioPosition(heardFrames: 1, sampleRate: 0).duration == .zero)
        #expect(AudioPosition(heardFrames: 1, sampleRate: 44_100).duration == .nanoseconds(22_675))
        #expect(AudioPosition(heardFrames: .max, sampleRate: 1).duration == .seconds(UInt64.max))
        #expect(AudioMachine.durationToFrames(.seconds(UInt64.max - 1), sampleRate: 1) == UInt64.max - 1)
        #expect(AudioMachine.durationToFrames(.seconds(Int64.max), sampleRate: 2) == UInt64.max - 1)
        #expect(AudioMachine.durationToFrames(.seconds(Int64.max) + .milliseconds(500), sampleRate: 2) == .max)
        #expect(AudioMachine.durationToFrames(.seconds(Int64.max), sampleRate: 3) == .max)
        #expect(AudioMachine.durationToFrames(.seconds(-1), sampleRate: .max) == 0)
        #expect(AudioMachine.durationToFrames(.seconds(UInt64.max), sampleRate: 0) == 0)
        #expect(AudioMachine.durationToFrames(.nanoseconds(22_675), sampleRate: 44_100) == 0)
        #expect(AudioMachine.durationToFrames(.nanoseconds(22_676), sampleRate: 44_100) == 1)
    }

    @Test func playbackAndPullSnapshotsReportTheSameDurations() {
        let phase = AudioPhase.playing(heard: 1, written: 2, segmentBase: 0, latency: 1,
                                       anchorAt: 0, anchorHeard: 1, started: true, underrun: false, pending: nil)
        var position = phase.position(at: 0, sampleRate: 44_100, queuedFrames: 0)
        let render = AudioRenderInfo(frameIndex: 1, sampleRate: 44_100, channels: 2, latencyFrames: 1,
                                     lastAcceptedFrames: 0, discontinuity: false)
        #expect(position.latency == .nanoseconds(22_675))
        #expect(position.duration == render.timestampDuration)
        #expect(position.latency == render.latencyDuration)
        #expect(position.latencySeconds == render.latency)
        #expect(position == AudioPosition(heardFrames: 1, acceptedFrames: 2, sampleRate: 44_100,
                                          latencySeconds: render.latency))
        position.latencySeconds = 0.05
        #expect(position.latency == .milliseconds(50))
        position.latencySeconds = .nan
        #expect(position.latency == .zero)
    }

    @Test func clipSeekAndStreamingUseMediaTimestamps() throws {
        let clip = try AudioClip.fromPcmF32(sampleRate: 48_000, channels: 1, samples: [Float](repeating: 1, count: 128))
        let player = try AudioClipPlayer.openSilent(clip)
        #expect(clip.playbackDuration == .nanoseconds(2_666_666))
        #expect(player.playbackDuration == clip.playbackDuration)
        player.seek(.nanoseconds(999_999))
        #expect(player.framePosition == 47)
        player.seek(.milliseconds(1))
        #expect(player.framePosition == 48)
        player.seek(.seconds(UInt64.max))
        #expect(player.framePosition == 127)
        player.seek(.seconds(-1))
        #expect(player.framePosition == 0)
        let stream = try PcmWindowStreamer(source: clip)
        #expect(stream.waitUntilBuffered(0..<128, timeout: .seconds(UInt64.max)))
        #expect(stream.waitUntilBuffered(0..<128, timeout: .zero))
    }

    @Test func voiceDurationsResolveToBoundedFrameRings() throws {
        let spec = VoiceSpec().sampleRate(8_000).micBuffer(.milliseconds(64)).speakerBuffer(.milliseconds(65))
        let fake = FakeVoice().withSettleDelay(.milliseconds(20))
        #expect(fake.settleDelay == 0.02)
        let (voice, mic, speaker) = try Voice.openFake(spec, fake: fake)
        #expect(voice.sampleRate == 8_000)
        #expect(mic.capacityFrames == 512)
        #expect(speaker.capacityFrames == 1_024)
    }

    @Test func durationsFollowFinalRateAndChannelCount() throws {
        let first = AudioInputConfig().bufferDuration(.milliseconds(500)).channels(2).sampleRate(16_000)
        let last = AudioInputConfig.new(16_000, 2).bufferDuration(0.5)
        #expect(first.bufferCapacitySamples == 16_000)
        #expect(try first.validate().bufferCapacitySamples == last.validate().bufferCapacitySamples)
        #expect(first.bufferCapacitySamples(1_000).channels(6).bufferCapacitySamples == 1_000)
        #expect(first.bufferDuration(.zero).bufferCapacitySamples == 1)
        let huge = AudioInputConfig.new(192_000, 8).bufferDuration(.seconds(UInt64.max))
        #expect(huge.bufferCapacitySamples == AUDIO_INPUT_MAX_BUFFER_SAMPLES)
        let out = AudioOutputSpec().bufferDuration(.milliseconds(250)).targetLatency(.milliseconds(10))
        #expect(try out.validate().capacityFrames == 12_000)
        #expect(try out.validate().quantumFrames == 240)
        let tick = Duration(secondsComponent: 0, attosecondsComponent: 1)
        #expect(try out.bufferDuration(.milliseconds(250) - tick).validate().capacityFrames == 11_999)
        #expect(try out.targetLatency(.milliseconds(10) - tick).validate().quantumFrames == 239)
    }
}
