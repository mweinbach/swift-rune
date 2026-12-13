import Foundation
import Testing
@testable import Rune

@Suite("Echo-cancelled voice")
struct VoiceTests {
    private func wait(_ ready: () -> Bool) -> Bool {
        #if !os(WASI)
        for _ in 0..<2_000 {
            if ready() { return true }
            Thread.sleep(forTimeInterval: 0.001)
        }
        #endif
        return ready()
    }

    private final class WakeCounter: @unchecked Sendable {
        let lock = NSLock()
        private var count = 0
        func wake() { lock.withLock { count += 1 } }
        var fired: Bool { lock.withLock { count > 0 } }
    }

    @Test func validateSpecAndLimits() throws {
        let fake = FakeVoice()
        let invalid = [UInt32(0), 7_999, 192_001, .max].map { VoiceSpec().sampleRate($0) }
            + [UInt16(0), 3, 8].map { VoiceSpec().channels($0) }
            + [VoiceSpec().micBuffer(.nan), VoiceSpec().speakerBuffer(.nan)]
        for spec in invalid {
            do {
                _ = try Voice.openFake(spec, fake: fake)
                Issue.record("Expected invalid voice spec")
            } catch VoiceError.invalidSpec {}
        }
        let (low, mic, speaker) = try Voice.openFake(
            .new(sampleRate: 8_000, channels: 1).micBuffer(0).speakerBuffer(600), fake: fake
        )
        #expect(low.sampleRate == 8_000)
        #expect(mic.capacityFrames == 512)
        #expect(speaker.capacityFrames == 131_072)
        let (high, bigMic, bigSpeaker) = try Voice.openFake(
            .init(sampleRate: 192_000, channels: 2, micBufferSeconds: 10, speakerBufferSeconds: .infinity),
            fake: FakeVoice()
        )
        #expect(high.channels == 2)
        #expect(bigMic.capacityFrames == 524_288)
        #expect(bigSpeaker.capacityFrames == 2_097_152)
    }

    @Test func hardwarePreflightDoesNotOpenTheMic() throws {
        #if os(macOS)
        #expect(AppleVoiceDevice.componentAvailable)
        if Bundle.main.bundleURL.pathExtension != "app" {
            let (voice, _, _) = try Voice.open()
            #expect(voice.state == .stopped)
        }
        #elseif !os(iOS) || targetEnvironment(macCatalyst)
        #expect(throws: VoiceError.unsupported) { try Voice.open() }
        #endif
    }

    @Test func prequeueReadbackSilenceAndSynchronousClose() throws {
        let fake = FakeVoice()
        let wake = WakeCounter()
        let spec = VoiceSpec().sampleRate(16_000).channels(1).waker(Waker { wake.wake() })
        var session: Voice?
        let mic: VoiceMic, speaker: VoiceSpeaker
        (session, mic, speaker) = try Voice.openFake(spec, fake: fake)
        #expect(session?.state == .stopped)
        #expect(session?.muted == false)
        #expect(session?.echoCancellation == true)
        #expect(mic.sampleRate == 16_000 && speaker.sampleRate == 16_000)
        #expect(fake.startCount == 0)
        #expect(speaker.push([0.25, 0.5, 0.75, 1]) == .success(4))
        #expect(speaker.queuedFrames == 4 && speaker.playedFrames == 0)
        speaker.clear()
        #expect(speaker.queuedFrames == 0 && speaker.playedFrames == 0)
        #expect(speaker.push([0.1, 0.2, 0.3]) == .success(3))
        session?.start()
        try #require(wait { session?.state == .running && wake.fired })
        #expect(fake.startCount == 1 && fake.isRunning)
        #expect(session?.takeEvents() == [.started])
        var output = [Float](repeating: 99, count: 5)
        #expect(fake.drainSpeaker(&output) == 3)
        #expect(output == [0.1, 0.2, 0.3, 0, 0])
        #expect(speaker.playedFrames == 3 && speaker.queuedFrames == 0)
        #expect(fake.pushMic([-0.5, 0.5, 0.25]) == 3)
        #expect(mic.read(&output) == 3)
        #expect(output.prefix(3) == [-0.5, 0.5, 0.25])
        session = nil
        #expect(fake.disposeCount == 1 && !fake.isRunning)
        #expect(mic.isClosed && speaker.isClosed)
        #expect(speaker.push([1]) == .failure(.closed))
    }

    @Test func muteAndEcho() throws {
        let fake = FakeVoice()
        let (voice, mic, _) = try Voice.openFake(fake: fake)
        voice.start()
        try #require(wait { voice.state == .running })
        voice.setMuted(true)
        voice.setEchoCancellation(false)
        #expect(voice.muted && !voice.echoCancellation)
        try #require(wait { fake.muted && !fake.echoCancellation })
        #expect(fake.pushMic([0.8, -0.7, 0.6]) == 3)
        var output: [Float] = [1, 1, 1]
        #expect(mic.read(&output) == 3)
        #expect(output == [0, 0, 0])
        voice.setMuted(false)
        try #require(wait { !fake.muted })
        #expect(fake.pushMic([0.4, -0.4]) == 2)
        #expect(mic.read(&output) == 2)
        #expect(output == [0.4, -0.4, 0])
    }

    @Test func routeChangeInterruptionResetAndBackground() throws {
        let fake = FakeVoice().withSettleDelay(0)
        let (voice, _, _) = try Voice.openFake(fake: fake)
        voice.start()
        try #require(wait { voice.state == .running })
        #expect(voice.takeEvents() == [.started])
        fake.enterBackground()
        fake.enterForeground()
        fake.triggerDeviceChange()
        try #require(wait { fake.rebuildCount == 1 && voice.state == .running })
        #expect(voice.takeEvents() == [.deviceChanged])
        fake.beginInterruption()
        try #require(wait { voice.state == .interrupted })
        #expect(!fake.isRunning)
        fake.endInterruption(shouldResume: true)
        try #require(wait { voice.state == .running })
        #expect(voice.takeEvents() == [.interrupted, .interruptionEnded(resumed: true), .started])
        fake.triggerMediaServerReset()
        try #require(wait { fake.rebuildCount == 2 && voice.state == .running })
        #expect(voice.takeEvents() == [.mediaServerReset])
        voice.stop()
        try #require(wait { voice.state == .stopped })
        #expect(voice.takeEvents() == [.stopped])
    }

    @Test func failuresRetryAndBoundedEventHistory() throws {
        let fake = FakeVoice().withSettleDelay(0)
        fake.failNextStart("device busy")
        let (voice, _, _) = try Voice.openFake(fake: fake)
        voice.start()
        try #require(wait { voice.state == .failed("device busy") })
        #expect(voice.takeEvents() == [.failed("device busy")])
        voice.start()
        try #require(wait { voice.state == .running })
        #expect(voice.takeEvents() == [.started])
        fake.failNextRebuild("disconnected")
        fake.triggerDeviceChange()
        try #require(wait { voice.state == .failed("disconnected") })
        #expect(voice.takeEvents() == [.failed("disconnected")])
        for _ in 0..<40 {
            voice.start()
            voice.stop()
        }
        try #require(wait { fake.stopCount == 40 && voice.state == .stopped })
        #expect(voice.takeEvents() == Array(repeating: [.started, .stopped] as [VoiceEvent], count: 32).flatMap { $0 })
        #expect(voice.takeEvents().isEmpty)
    }
}
