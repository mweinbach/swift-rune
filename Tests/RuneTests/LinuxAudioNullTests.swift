#if os(Linux)
import Foundation
import Rune
import Testing

/// Run Tests/Support/LinuxAudioNull/run.sh to supply private, hardware-free
/// sinks. These tests stay disabled during ordinary desktop audio playback.
@Suite("Linux null-device audio output", .serialized)
struct LinuxAudioNullTests {
    private final class Wakes: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        func notify() { lock.withLock { calls += 1 } }
        var count: Int { lock.withLock { calls } }
    }

    private func open(_ spec: AudioOutputSpec) throws -> AudioOutput {
        let previous = swapHeadlessAudioForThread(false)
        defer { setHeadlessAudioForThread(previous) }
        return try AudioOutput.open(spec)
    }

    private func sine(from start: Int = 0, frames: Int) -> [Int16] {
        var result = [Int16]()
        result.reserveCapacity(frames * 2)
        for i in start..<(start + frames) {
            let t = Double(i) / 48_000
            let sample = Int16((sin(2 * Double.pi * 440 * t) * 16_000).rounded())
            result.append(sample)
            result.append(sample)
        }
        return result
    }

    private func wait(_ name: String, limit: Duration, until ready: () -> Bool) throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: limit)
        while !ready() {
            try #require(clock.now < deadline, "Timed out waiting for \(name)")
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_LINUX_AUDIO_NULL_TEST"] == "1"))
    func pulseNullClockPauseResumeFlushAndDrain() throws {
        let spec = AudioOutputSpec.new(format: .i16, sampleRate: 48_000, channels: 2)
            .bufferDuration(.milliseconds(2_500)).appName("rune-null-test").streamName("10s-sine").volume(0.8)
        let audio = try open(spec)
        try #require(audio.backend == .pulseAudio)
        let wakes = Wakes()
        audio.setWaker(Waker { wakes.notify() })
        var produced = 0
        while produced < 96_000 {
            produced += try audio.pushI16(sine(from: produced, frames: 960)).get()
        }

        audio.play()
        try wait("steady playback", limit: .seconds(5)) { audio.heardFrames >= 12_000 }
        let clock = ContinuousClock()
        let start = clock.now
        let initial = audio.heardFrames
        var last = initial
        var nextEventRead = start.advanced(by: .seconds(1))
        var peakLatency = Duration.zero
        while start.duration(to: clock.now) < .seconds(10) {
            fill: while audio.hasCapacity(960) {
                switch audio.pushI16(sine(from: produced, frames: 960)) {
                case .success(let frames): produced += frames
                case .failure(.full): break fill
                case .failure(let error): throw error
                }
            }
            let pos = audio.position
            try #require(pos.heardFrames >= last)
            last = pos.heardFrames
            peakLatency = max(peakLatency, pos.latency)
            if clock.now >= nextEventRead {
                _ = audio.takeEvents()
                nextEventRead = nextEventRead.advanced(by: .seconds(1))
            }
            Thread.sleep(forTimeInterval: 0.010)
        }
        let elapsed = start.duration(to: clock.now)
        let heard = audio.heardFrames
        try #require(heard >= initial)
        let delta = Duration.nanoseconds((heard - initial) * 1_000_000_000 / 48_000)
        let drift = delta - elapsed
        print("PulseAudio elapsed \(elapsed), heard \(delta), drift \(drift), peak latency \(peakLatency)")
        #expect(abs(drift / .milliseconds(1)) < 250)

        audio.pause()
        #expect(audio.state == .paused)
        Thread.sleep(forTimeInterval: 0.040)
        let paused = audio.heardFrames
        Thread.sleep(forTimeInterval: 0.120)
        #expect(audio.heardFrames == paused)
        audio.setVolume(0.4)
        audio.play()
        let resumeStart = clock.now
        try wait("resumed playback", limit: .seconds(2)) { audio.heardFrames > paused }
        let jump = Double(audio.heardFrames - paused) / 48
        #expect(jump <= resumeStart.duration(to: clock.now) / .milliseconds(1) + 120)

        audio.flush()
        #expect(audio.state == .playing)
        #expect(audio.heardFrames == 0)
        Thread.sleep(forTimeInterval: 0.040)
        #expect(!audio.takeEvents().contains(.underrun))
        let before = wakes.count
        #expect(audio.pushI16(sine(frames: 7_200)) == .success(7_200))
        audio.finish()
        try wait("PulseAudio drain", limit: .seconds(5)) { audio.state == .ended && wakes.count > before }
        #expect(audio.heardFrames == 7_200)
        #expect(audio.takeEvents().contains(.ended))
        #expect(wakes.count > before)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_LINUX_AUDIO_DROP_MARKER"] != nil))
    func pulseDisconnectReportsOneLoss() throws {
        let spec = AudioOutputSpec.new(format: .i16, sampleRate: 48_000, channels: 2)
            .bufferDuration(.seconds(1)).appName("rune-null-disconnect")
        let audio = try open(spec)
        try #require(audio.backend == .pulseAudio)
        let wakes = Wakes()
        audio.setWaker(Waker { wakes.notify() })
        #expect(audio.pushI16(sine(frames: 24_000)) == .success(24_000))
        audio.play()
        try wait("playback before disconnect", limit: .seconds(3)) { audio.heardFrames > 0 }

        // The test runner owns the temporary daemon. The test never signals
        // an arbitrary process supplied through the environment.
        let path = try #require(ProcessInfo.processInfo.environment["RUNE_LINUX_AUDIO_DROP_MARKER"])
        try Data().write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        try wait("device loss", limit: .seconds(5)) {
            if case .deviceLost = audio.state { return wakes.count > 0 }
            return false
        }
        let lost = audio.takeEvents().filter { event in
            if case .deviceLost = event { return true }
            return false
        }
        #expect(lost.count == 1)
        let before = wakes.count
        #expect(before >= 1)
        Thread.sleep(forTimeInterval: 0.1)
        #expect(wakes.count == before)
        #expect(audio.takeEvents().isEmpty)
        #expect(audio.pushI16([Int16](repeating: 0, count: 96)) == .failure(.deviceLost))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_LINUX_AUDIO_ALSA_TEST"] == "1"))
    func alsaNullFallbackPlaysPausesFlushesAndDrains() throws {
        let spec = AudioOutputSpec.new(format: .i16, sampleRate: 48_000, channels: 2)
            .bufferDuration(.seconds(1)).appName("rune-alsa-null")
        let audio = try open(spec)
        try #require(audio.backend == .alsa)
        let chunk = sine(frames: 9_600)
        #expect(audio.pushI16(chunk) == .success(9_600))
        audio.play()
        try wait("ALSA playback", limit: .seconds(3)) { audio.heardFrames > 0 }
        audio.pause()
        #expect(audio.state == .paused)
        let paused = audio.heardFrames
        Thread.sleep(forTimeInterval: 0.050)
        #expect(audio.heardFrames == paused)
        audio.flush()
        #expect(audio.heardFrames == 0)
        #expect(audio.pushI16(chunk) == .success(9_600))
        audio.play()
        audio.finish()
        try wait("ALSA drain", limit: .seconds(5)) { audio.state == .ended }
        #expect(audio.heardFrames == 9_600)
        #expect(audio.takeEvents().contains(.ended))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_LINUX_AUDIO_MISSING_LIBS_TEST"] == "1"))
    func missingLibrariesPreserveSilentOutput() throws {
        let spec = AudioOutputSpec.new(format: .i16, sampleRate: 48_000, channels: 2)
        do {
            _ = try open(spec)
            Issue.record("Opening the unavailable desktop backends unexpectedly succeeded")
        } catch AudioOutputError.openFailed(let message) {
            #expect(message.contains("PulseAudio") && message.contains("ALSA"))
        }
        let silent = try AudioOutput.openSilent(spec)
        #expect(silent.backend == .silent)
        #expect(silent.pushI16([Int16](repeating: 0, count: 960)) == .success(480))
        silent.play()
        silent.finish()
        try wait("silent drain", limit: .seconds(2)) { silent.state == .ended }
        #expect(silent.heardFrames == 480)
    }
}
#endif
