import Foundation
import Testing
@testable import Rune

@Suite("Wave 1B rune-media AudioOutput parity (eff95e80..596e51e7)")
struct Sync2921ImageMediaAudioTests {

    private final class FakeClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Double = 100.0

        func now() -> Double { lock.withLock { current } }
        func advance(_ seconds: Double) { lock.withLock { current += seconds } }
    }

    private final class FakeAudioSink: AudioSinkDevice, @unchecked Sendable {
        let condition = NSCondition()
        let frameBytes: Int
        var captured: [UInt8] = []
        var writes: Int = 0
        var flushes: Int = 0
        var latencyCalls: Int = 0
        var latency: UInt64 = 0
        var writePermits: Int? = nil
        var failWrite: AudioSinkError? = nil
        var dropped: Bool = false

        init(frameBytes: Int) {
            self.frameBytes = frameBytes
        }

        deinit {
            condition.lock()
            dropped = true
            condition.broadcast()
            condition.unlock()
        }

        var backend: AudioBackend { .pulseAudio }

        func setPermits(_ permits: Int?) {
            condition.lock()
            writePermits = permits
            condition.broadcast()
            condition.unlock()
        }

        func setLatency(_ frames: UInt64) {
            condition.lock()
            latency = frames
            condition.broadcast()
            condition.unlock()
        }

        func failNextWrite(_ err: AudioSinkError) {
            condition.lock()
            failWrite = err
            writePermits = nil
            condition.broadcast()
            condition.unlock()
        }

        func capturedI16() -> [Int16] {
            condition.lock()
            let bytes = captured
            condition.unlock()
            var out: [Int16] = []
            out.reserveCapacity(bytes.count / 2)
            for i in stride(from: 0, to: bytes.count - 1, by: 2) {
                let lo = UInt16(bytes[i])
                let hi = UInt16(bytes[i + 1])
                out.append(Int16(bitPattern: lo | (hi << 8)))
            }
            return out
        }

        func clearCaptured() {
            condition.lock()
            captured.removeAll(keepingCapacity: true)
            condition.unlock()
        }

        func waitFor(timeout: Double = 5.0, _ pred: (FakeAudioSink) -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            condition.lock()
            defer { condition.unlock() }
            while !pred(self) {
                if !condition.wait(until: deadline) {
                    return pred(self)
                }
            }
            return true
        }

        func write(_ pcm: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioSinkError> {
            condition.lock()
            defer { condition.unlock() }
            if let err = failWrite {
                failWrite = nil
                condition.broadcast()
                return .failure(err)
            }
            if let permits = writePermits {
                if permits == 0 { return .success(0) }
                writePermits = permits - 1
            }
            writes += 1
            captured.append(contentsOf: pcm)
            let frames = pcm.count / frameBytes
            condition.broadcast()
            return .success(frames)
        }

        func latencyFrames() -> Result<UInt64, AudioSinkError> {
            condition.lock()
            defer { condition.unlock() }
            latencyCalls += 1
            let lat = latency
            condition.broadcast()
            return .success(lat)
        }

        func flush() -> Result<Void, AudioSinkError> {
            condition.lock()
            defer { condition.unlock() }
            flushes += 1
            latency = 0
            condition.broadcast()
            return .success(())
        }

        var paceSeconds: Double {
            condition.lock()
            defer { condition.unlock() }
            return writePermits == 0 ? 0.002 : 0.0
        }
    }

    private func waitUntil(timeout: Double = 5.0, _ pred: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !pred() {
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.002)
        }
        return true
    }

    @Test("AudioOutput validates spec ranges and returns unsupported on non-Linux")
    func specValidationAndUnsupported() {
        #if !os(Linux)
        do {
            _ = try AudioOutput.open(AudioOutputSpec.new(format: .i16, sampleRate: 48_000, channels: 2))
            Issue.record("expected AudioOutputError.unsupported on non-Linux")
        } catch let err as AudioOutputError {
            #expect(err == .unsupported)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        #endif

        for badSpec in [
            AudioOutputSpec.new(format: .i16, sampleRate: 7_999, channels: 2),
            AudioOutputSpec.new(format: .i16, sampleRate: 192_001, channels: 2),
            AudioOutputSpec.new(format: .i16, sampleRate: 48_000, channels: 0),
            AudioOutputSpec.new(format: .i16, sampleRate: 48_000, channels: 9),
        ] {
            do {
                _ = try AudioOutput.openSilent(badSpec)
                Issue.record("expected invalidSpec")
            } catch let err as AudioOutputError {
                if case .invalidSpec = err {
                    // ok
                } else {
                    Issue.record("expected invalidSpec, got \(err)")
                }
            } catch {
                Issue.record("unexpected error: \(error)")
            }
        }
    }

    @Test("Post-buffer volume and mute apply immediately with 2.4s queued")
    func postBufferVolumeAndMute() throws {
        let clock = FakeClock()
        let spec = AudioOutputSpec.new(format: .i16, sampleRate: 48_000, channels: 2)
            .bufferDuration(2.5)
            .volume(1.0)
        let sink = FakeAudioSink(frameBytes: 4)
        sink.setPermits(1)
        let audio = try AudioOutput.fromDevice(spec, device: sink, clock: { clock.now() })

        let samples = [Int16](repeating: 20_000, count: 115_200 * 2)
        #expect(audio.pushI16(samples) == .success(115_200))
        audio.play()
        #expect(sink.waitFor { $0.writes >= 1 })
        let q1 = sink.capturedI16()
        #expect(q1.count == 480 * 2)
        #expect(q1.allSatisfy { $0 == 20_000 })

        sink.clearCaptured()
        audio.setVolume(0.25)
        #expect(abs(audio.volume - 0.25) < 1e-6)
        sink.setPermits(1)
        #expect(sink.waitFor { $0.writes >= 2 })
        let q2 = sink.capturedI16()
        #expect(q2.count == 480 * 2)
        #expect(q2.allSatisfy { $0 == 5_000 })

        sink.clearCaptured()
        audio.setMuted(true)
        #expect(audio.muted)
        sink.setPermits(1)
        #expect(sink.waitFor { $0.writes >= 3 })
        let q3 = sink.capturedI16()
        #expect(q3.count == 480 * 2)
        #expect(q3.allSatisfy { $0 == 0 })

        sink.clearCaptured()
        audio.setMuted(false)
        sink.setPermits(1)
        #expect(sink.waitFor { $0.writes >= 4 })
        let q4 = sink.capturedI16()
        #expect(q4.allSatisfy { $0 == 5_000 })
    }

    @Test("Pause flushes, rewinds exact unheard tail, and resumes monotonically with new volume")
    func pauseFlushesRewindsExactTail() throws {
        let clock = FakeClock()
        let spec = AudioOutputSpec.new(format: .i16, sampleRate: 48_000, channels: 1)
            .bufferDuration(0.5)
        let sink = FakeAudioSink(frameBytes: 2)
        sink.setPermits(4)
        sink.setLatency(960)
        let audio = try AudioOutput.fromDevice(spec, device: sink, clock: { clock.now() })

        let samples: [Int16] = (0..<2_880).map { Int16(($0 + 1) * 10) }
        #expect(audio.pushI16(samples) == .success(2_880))
        audio.play()
        #expect(sink.waitFor { $0.writes == 4 })
        #expect(waitUntil { audio.heardFrames == 960 })

        audio.pause()
        #expect(audio.state == .paused)
        #expect(sink.waitFor { $0.flushes == 1 })
        #expect(waitUntil { audio.currentPosition().queuedFrames == 1_920 })
        #expect(audio.heardFrames == 960)

        sink.clearCaptured()
        audio.setVolume(0.5)
        sink.setLatency(480)
        sink.setPermits(1)
        audio.play()
        #expect(sink.waitFor { $0.writes == 5 })

        let resumed = sink.capturedI16()
        #expect(resumed.count == 480)
        for (offset, got) in resumed.enumerated() {
            let frameIdx = 960 + offset
            let want = Int16((Float((frameIdx + 1) * 10) * 0.5).rounded())
            #expect(got == want)
        }
        #expect(audio.heardFrames >= 960)
    }

    @Test("Backpressure, single underrun wake, recovery, and non-blocking drain")
    func backpressureUnderrunAndDrain() throws {
        let clock = FakeClock()
        let spec = AudioOutputSpec.new(format: .i16, sampleRate: 48_000, channels: 2)
            .bufferDuration(0.1) // 4_800 frames
        let sink = FakeAudioSink(frameBytes: 4)
        let wakeLock = NSLock()
        let wakeCounter = AudioWakeBox()
        let audio = try AudioOutput.fromDevice(spec, device: sink, clock: { clock.now() })
        audio.setWaker(Waker {
            wakeLock.withLock { wakeCounter.count += 1 }
        })

        #expect(audio.capacityFrames == 4_800)
        #expect(audio.hasCapacity(4_800))
        let chunk = [Int16](repeating: 0, count: 3_000 * 2)
        #expect(audio.pushI16(chunk) == .success(3_000))
        #expect(audio.pushI16(chunk) == .success(1_800))
        #expect(!audio.hasCapacity(1))
        #expect(audio.pushI16(chunk) == .failure(.full))
        #expect(wakeLock.withLock { wakeCounter.count } == 0)

        sink.setLatency(0)
        audio.play()
        #expect(waitUntil { wakeLock.withLock { wakeCounter.count } == 1 })
        #expect(audio.takeEvents() == [.underrun])

        Thread.sleep(forTimeInterval: 0.04)
        #expect(wakeLock.withLock { wakeCounter.count } == 1)
        #expect(audio.takeEvents().isEmpty)

        let tail = [Int16](repeating: 100, count: 480 * 2)
        #expect(audio.pushI16(tail) == .success(480))
        sink.setLatency(480)
        audio.finish()
        #expect(audio.pushI16(tail) == .failure(.draining))
        #expect(waitUntil { audio.currentPosition().queuedFrames == 0 })
        #expect(audio.state == .draining)

        sink.setLatency(0)
        #expect(waitUntil { audio.state == .ended })
        #expect(audio.takeEvents() == [.ended])
        #expect(wakeLock.withLock { wakeCounter.count } == 2)
    }

    @Test("Flush resets clock without underrun; DeviceLost is terminal; openSilent drains cleanly")
    func flushDeviceLostAndSilent() throws {
        let clock = FakeClock()
        let spec = AudioOutputSpec.new(format: .i16, sampleRate: 48_000, channels: 2).bufferDuration(0.2)
        let sink = FakeAudioSink(frameBytes: 4)
        let audio = try AudioOutput.fromDevice(spec, device: sink, clock: { clock.now() })

        sink.setLatency(480)
        #expect(audio.pushI16([Int16](repeating: 1, count: 1_440 * 2)) == .success(1_440))
        audio.play()
        #expect(waitUntil { audio.heardFrames >= 960 })
        #expect(audio.takeEvents().isEmpty)

        audio.flush()
        #expect(audio.state == .playing)
        #expect(audio.heardFrames == 0)
        #expect(sink.waitFor { $0.flushes >= 1 })
        Thread.sleep(forTimeInterval: 0.03)
        #expect(audio.takeEvents().isEmpty)

        sink.failNextWrite(.lost("headphones unplugged"))
        #expect(audio.pushI16([Int16](repeating: 2, count: 480 * 2)) == .success(480))
        #expect(waitUntil { audio.state == .deviceLost("headphones unplugged") })
        #expect(audio.takeEvents() == [.deviceLost("headphones unplugged")])
        #expect(audio.pushI16([Int16](repeating: 0, count: 480 * 2)) == .failure(.deviceLost))

        // Real-clock silent backend + replaced waker reading state in deinit never deadlocks
        let silent = try AudioOutput.openSilent(
            AudioOutputSpec.new(format: .f32, sampleRate: 48_000, channels: 2).bufferDuration(0.2)
        )
        #expect(silent.backend == .silent)
        final class ReentrantDropProbe: @unchecked Sendable {
            let audio: AudioOutput
            init(_ audio: AudioOutput) { self.audio = audio }
            deinit { _ = audio.state }
        }
        do {
            let probe = ReentrantDropProbe(silent)
            silent.setWaker(Waker { _ = probe })
        }
        silent.setWaker(Waker {})
        #expect(silent.pushF32([Float](repeating: 0, count: 480 * 2)) == .success(480))
        silent.play()
        silent.finish()
        #expect(waitUntil { silent.state == .ended })
        #expect(silent.heardFrames == 480)
    }

    private final class AudioWakeBox: @unchecked Sendable {
        var count: Int = 0
    }
}
