#if canImport(CRuneMedia)
import Foundation
import Testing
@testable import Rune

@Suite("Windows video PCM transport")
struct WindowsVideoAudioTests {
    private final class Probe: @unchecked Sendable {
        struct State {
            var readers = 0
            var opened = 0
            var attempts = 0
            var closed = 0
            var flushed = 0
            var reads = 0
            var seeks: [Double] = []
            var minSample: Float = 0
            var maxSample: Float = 0
            var writes = 0
            var gate = false
            var opening = false
            var failOnce = false
            var failRead = false
        }
        private let lock = NSCondition()
        private var state = State()
        var snapshot: State { lock.withLock { state } }
        @discardableResult
        func modify<T>(_ body: (inout State) -> T) -> T {
            lock.lock()
            let result = body(&state)
            lock.broadcast()
            lock.unlock()
            return result
        }
        func wait(for predicate: (State) -> Bool) -> Bool {
            let deadline = Date(timeIntervalSinceNow: 3)
            lock.lock()
            defer { lock.unlock() }
            while !predicate(state) {
                if !lock.wait(until: deadline) { return predicate(state) }
            }
            return true
        }
    }

    private final class Reader: WindowsAudioReader {
        let probe: Probe
        let rate: UInt32 = 8_000
        let channels: UInt16 = 1
        var cursor = 0.0
        let end: Double

        init(probe: Probe, end: Double) {
            self.probe = probe
            self.end = end
            probe.modify { $0.readers += 1 }
        }
        func seek(to time: Double) throws {
            cursor = time
            probe.modify { $0.seeks.append(time) }
        }
        func read() throws -> (pts: Double, samples: [Float])? {
            let blocked = probe.modify { state in
                state.reads += 1
                return state.gate
            }
            if blocked && !probe.wait(for: { !$0.gate }) { throw CocoaError(.fileReadUnknown) }
            if probe.snapshot.failRead { throw CocoaError(.fileReadCorruptFile) }
            guard cursor < end else { return nil }
            defer { cursor += 0.1 }
            return (cursor, [Float](repeating: cursor < 2 ? 0.8 : -0.8, count: 800))
        }
    }

    private final class Device: AudioSinkDevice, @unchecked Sendable {
        let probe: Probe
        let backend = AudioBackend.wasapi
        init(probe: Probe) {
            self.probe = probe
            probe.modify { $0.opened += 1 }
        }
        deinit { probe.modify { $0.closed += 1 } }
        func availableFrames() -> Result<Int?, AudioSinkError> {
            if probe.modify({ state in
                defer { state.failOnce = false }
                return state.failOnce
            }) { return .failure(.rebind("default endpoint changed")) }
            Thread.sleep(forTimeInterval: 0.01)
            return .success(80)
        }
        func latencyFrames() -> Result<UInt64, AudioSinkError> { .success(0) }
        func flush() -> Result<Void, AudioSinkError> {
            probe.modify { $0.flushed += 1 }
            return .success(())
        }
        func write(_ pcm: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioSinkError> {
            let floats = UnsafeRawBufferPointer(pcm).bindMemory(to: Float.self)
            probe.modify {
                $0.writes += 1
                $0.minSample = min($0.minSample, floats.min() ?? 0)
                $0.maxSample = max($0.maxSample, floats.max() ?? 0)
            }
            return .success(floats.count)
        }
    }

    private func transport(_ probe: Probe, end: Double = 8) -> WindowsVideoAudio {
        WindowsVideoAudio(reader: { Reader(probe: probe, end: end) }, sink: { _ in Device(probe: probe) })
    }

    @Test func mutedPausedAndVariableSpeedPlaybackOpenNoOutput() {
        let probe = Probe()
        let audio = transport(probe)
        audio.update(time: 0, playing: false, muted: false, rate: 1, volume: 1, seek: false)
        audio.update(time: 1, playing: true, muted: true, rate: 1, volume: 1, seek: true)
        audio.update(time: 2, playing: true, muted: false, rate: 2, volume: 1, seek: true)
        audio.update(time: 3, playing: true, muted: false, rate: 1, volume: 0, seek: true)
        #expect(probe.snapshot.readers == 0)
        #expect(probe.snapshot.opened == 0)
        audio.update(time: 0, playing: true, muted: false, rate: 1, volume: 1, seek: true)
        #expect(probe.wait(for: { $0.maxSample > 0.5 }))
        audio.update(time: 0.1, playing: false, muted: false, rate: 1, volume: 1, seek: false)
        #expect(probe.wait(for: { $0.closed == 1 }))
        #expect(probe.snapshot.flushed == 1)
        #expect(!audio.status().draining)
        #expect(probe.snapshot.reads < 40)
    }

    @Test func seekDropsAnInFlightSampleBeforeItReachesTheNewEndpoint() {
        let probe = Probe()
        probe.modify { $0.gate = true }
        let audio = transport(probe)
        audio.update(time: 0, playing: true, muted: false, rate: 1, volume: 1, seek: false)
        #expect(probe.wait(for: { $0.reads == 1 }))
        audio.update(time: 3.5, playing: true, muted: false, rate: 1, volume: 0.5, seek: true)
        probe.modify { $0.gate = false }
        #expect(probe.wait(for: { $0.minSample < -0.3 }))
        let state = probe.snapshot
        #expect(state.seeks == [3.5])
        #expect(state.maxSample == 0)
        #expect(state.minSample >= -0.401)
        #expect(audio.status().failure == nil)
    }

    @Test func initialMissingDeviceRecoversOnTheSameDecoderWithoutReportingTrackFailure() {
        let probe = Probe()
        let audio = WindowsVideoAudio(reader: { Reader(probe: probe, end: 5) }, sink: { _ in
            let attempt = probe.modify { state in state.attempts += 1; return state.attempts }
            if attempt == 1 { throw WasapiErrorKind.endpointNotFound }
            if attempt == 2 { throw WasapiErrorKind.serviceNotRunning }
            return Device(probe: probe)
        })
        audio.update(time: 0, playing: true, muted: false, rate: 1, volume: 1, seek: false)
        #expect(probe.wait(for: { $0.attempts == 1 }))
        #expect(audio.status().failure == nil)
        #expect(probe.wait(for: { $0.maxSample > 0.5 }))
        #expect(probe.snapshot.attempts == 3)
        #expect(probe.snapshot.opened == 1)
        #expect(probe.snapshot.readers == 1)
        #expect(audio.status().failure == nil)
    }

    @Test func rebindPreservesQueuedSamplesAndDecoderLifetime() {
        let probe = Probe()
        probe.modify { $0.failOnce = true }
        var audio: WindowsVideoAudio? = transport(probe)
        audio?.update(time: 0.5, playing: true, muted: false, rate: 1, volume: 1, seek: true)
        #expect(probe.wait(for: { $0.maxSample > 0.5 }))
        let state = probe.snapshot
        #expect(state.opened == 2)
        #expect(state.closed == 1)
        #expect(state.readers == 1)
        #expect(state.seeks == [0.5])
        audio = nil
        #expect(probe.wait(for: { $0.closed == 2 }))
    }

    @Test func decodeCompletionRetainsTheUnheardTailAndReopensOnSeek() {
        let probe = Probe()
        let audio = transport(probe, end: 0.3)
        audio.update(time: 0, playing: true, muted: false, rate: 1, volume: 1, seek: false)
        #expect(probe.wait(for: { $0.writes >= 1 }))
        #expect(audio.status().draining)
        #expect(!audio.status().drained)
        #expect(probe.wait(for: { $0.closed == 1 }))
        #expect(audio.status().drained)
        audio.update(time: 0.1, playing: true, muted: false, rate: 1, volume: 1, seek: true)
        #expect(probe.wait(for: { $0.opened == 2 }))
        #expect(!audio.status().drained)
        #expect(probe.snapshot.seeks == [0.1])
    }

    @Test func mutedDrainKeepsUnreadPCMAvailableForAnImmediateUnmute() {
        let probe = Probe()
        let audio = transport(probe)
        audio.update(time: 0, playing: true, muted: false, rate: 1, volume: 1, seek: false)
        #expect(probe.wait(for: { $0.reads >= 10 && $0.writes > 0 }))
        audio.update(time: 0.5, playing: true, muted: true, rate: 1, volume: 1, seek: false)
        #expect(probe.wait(for: { $0.closed == 1 && $0.reads > 12 }))
        let old = probe.snapshot.writes
        audio.update(time: 0.55, playing: true, muted: false, rate: 1, volume: 1, seek: false)
        #expect(probe.wait(for: { $0.opened == 2 && $0.writes > old }))
        #expect(probe.snapshot.seeks.isEmpty)
        #expect(probe.snapshot.readers == 1)
    }

    @Test func lateEndpointAfterStartupTimeoutCannotSubmitStalePCM() {
        let probe = Probe()
        let audio = WindowsVideoAudio(reader: { Reader(probe: probe, end: 5) }, sink: { _ in
            probe.modify { $0.opening = true }
            _ = probe.wait(for: { !$0.opening })
            return Device(probe: probe)
        })
        audio.update(time: 0, playing: true, muted: false, rate: 1, volume: 1, seek: false)
        #expect(probe.wait(for: { $0.opening }))
        let deadline = Date(timeIntervalSinceNow: 2)
        while audio.status().failure == nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        #expect(audio.status().failure == "opening sound output timed out")
        probe.modify { $0.opening = false }
        #expect(probe.wait(for: { $0.closed == 1 }))
        #expect(probe.snapshot.writes == 0)
    }

    @Test func failedReadsAreReportedWithoutSpinningUpADevice() {
        let probe = Probe()
        probe.modify { $0.failRead = true }
        let audio = transport(probe)
        audio.update(time: 0, playing: true, muted: false, rate: 1, volume: 1, seek: false)
        let deadline = Date(timeIntervalSinceNow: 3)
        while audio.status().failure == nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.002) }
        #expect(audio.status().failure != nil)
        #expect(probe.snapshot.opened == 0)
        #expect(!audio.status().draining)
    }
}
#endif
