import Foundation
import Testing
@testable import Rune

@Suite("Bounded PCM queues and replay")
struct AudioBufferMachineTests {
    private func words(_ samples: [Int16]) -> [UInt8] {
        samples.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }
    }

    private func push(_ samples: [Int16], into buffer: inout AudioPcmBuffer) -> Result<Int, AudioPushError> {
        words(samples).withUnsafeBufferPointer { buffer.pushBytes($0) }
    }

    @Test func pushUsesTheDurationAndByteBoundsAndPullAllocatesNoPCMQueues() throws {
        let spec = AudioOutputSpec.new(format: .i16, sampleRate: 48_000, channels: 2)
        #expect(try spec.validate().capacityFrames == 120_000)
        #expect(try AudioOutputSpec().validate().capacityFrames == 120_000)
        #expect(try spec.bufferDuration(0).validate().capacityFrames == 4_800)
        #expect(try spec.bufferDuration(0.005).validate().capacityFrames == 4_800)
        #expect(try spec.bufferDuration(0.25).validate().capacityFrames == 12_000)
        #expect(try spec.bufferDuration(60).validate().capacityFrames == 480_000)
        let largest = try AudioOutputSpec(format: .f32, sampleRate: 192_000, channels: 8)
            .bufferDuration(10).validate()
        #expect(largest.capacityFrames == 524_288)
        let buffer = AudioPcmBuffer(format: largest.format, frameBytes: largest.frameBytes,
                                    capacityFrames: largest.capacityFrames, sampleRate: largest.sampleRate)
        #expect(buffer.freeBytes == 16 * 1024 * 1024)
        #expect(buffer.tailCapacityFrames == 65_536)
        let stereo = AudioPcmBuffer(format: .i16, frameBytes: 4, capacityFrames: 120_000, sampleRate: 48_000)
        #expect(stereo.tailCapacityFrames == 24_000)
        let pull = try spec.onRender { _, _ in 0 }.validate()
        let empty = AudioPcmBuffer(format: pull.format, frameBytes: pull.frameBytes,
                                   capacityFrames: pull.capacityFrames, sampleRate: pull.sampleRate)
        #expect(empty.tailCapacityFrames == 0)
        #expect(empty.capacityFrames == 0)
        #expect(empty.freeBytes == 0)
        #expect(empty.isEmpty)
    }

    @Test func rawPushReportsBytesWhileTypedPushReportsFrames() throws {
        let output = try AudioOutput.openSilent(
            .new(format: .i16, sampleRate: 48_000, channels: 2).bufferDuration(.milliseconds(100))
        )
        let capacity = output.capacityFrames
        #expect(output.pushI16([1, 2, 3, 4]) == .success(2))
        #expect(output.pushBytes([1, 2]) == .failure(.unaligned))
        #expect(output.pushBytes([]) == .success(0))
        let available = (capacity - 2) * 4
        #expect(output.freeBytes == available)
        let oversized = [UInt8](repeating: 0, count: capacity * 4)
        #expect(output.pushBytes(oversized) == .success(available))
        #expect(output.freeFrames == 0)
        #expect(output.pushBytes([1, 2, 3, 4]) == .failure(.full))
        output.flush()
        #expect(output.pushBytes([1, 2, 3, 4]) == .success(4))
        #expect(output.freeFrames == capacity - 1)

        let floatOutput = try AudioOutput.openSilent(.new(format: .f32, sampleRate: 48_000, channels: 2))
        #expect(floatOutput.pushF32([0, 1]) == .success(1))
        #expect(floatOutput.pushBytes([UInt8](repeating: 0, count: 16)) == .success(16))
        #expect(floatOutput.freeFrames == floatOutput.capacityFrames - 3)
    }

    @Test func stereoWritesStayAlignedAcrossFullPartialAndWrappedReads() throws {
        var pcm = AudioPcmBuffer(format: .i16, frameBytes: 4, capacityFrames: 16, sampleRate: 48_000)
        var bytes = [UInt8](repeating: 0, count: 20)
        let short = push([1], into: &pcm)
        #expect(short == .failure(.unaligned))
        let empty = push([], into: &pcm)
        #expect(empty == .success(0))
        var written = 0
        var read = 0
        for _ in 0..<40 {
            let input = (1...7).flatMap { [Int16(written + $0), -Int16(written + $0)] }
            let count = try push(input, into: &pcm).get()
            #expect(count > 0 && count <= 7)
            written += count
            if count < 7 {
                let full = push([1, -1], into: &pcm)
                #expect(full == .failure(.full))
            }
            let frames = pcm.peekScaled(maxFrames: .max, gain: 1, scratch: &bytes)
            #expect(frames == 5)
            #expect(bytes == words((1...5).flatMap { [Int16(read + $0), -Int16(read + $0)] }))
            pcm.commitRead(frames: frames)
            read += frames
            #expect(pcm.queuedFrames == UInt64(written - read))
        }
        #expect(pcm.retainedFrames == pcm.tailCapacityFrames)
    }

    @Test func rewoundSamplesReplayBeforeNewDataAtTheCurrentGain() throws {
        var pcm = AudioPcmBuffer(format: .i16, frameBytes: 2, capacityFrames: 16, sampleRate: 48_000)
        var output = [UInt8](repeating: 0, count: 16)
        let input = (1...10).map { Int16($0 * 1_000) }
        let accepted = try push(input, into: &pcm).get()
        #expect(accepted == 10)
        pcm.commitRead(frames: 6)
        #expect(pcm.retainedFrames == 6)
        let returned = pcm.rewindTail(unheardFrames: 4)
        #expect(returned == 4)
        #expect(pcm.queuedFrames == 8)
        #expect(pcm.retainedFrames == 0)
        #expect(pcm.peekScaled(maxFrames: 8, gain: 0, scratch: &output) == 8)
        #expect(output == Array(repeating: 0, count: 16))
        #expect(pcm.peekScaled(maxFrames: 8, gain: 0.5, scratch: &output) == 8)
        #expect(output == words((3...10).map { Int16($0 * 500) }))
        pcm.commitRead(frames: .max)
        #expect(pcm.isEmpty)
        let all = pcm.rewindTail(unheardFrames: .max)
        #expect(all == 8)
        pcm.clear()
        #expect(pcm.isEmpty)
        #expect(pcm.retainedFrames == 0)
    }

    @Test func floatingPointHeadroomAndFullScaleBitPatternsSurviveGain() throws {
        let samples: [Float] = [-4, 4, .nan, .infinity, 0.5, -0.25]
        let original = samples.map { $0.bitPattern.littleEndian }.withUnsafeBytes { Array($0) }
        var bytes = original
        AudioPcmBuffer.applyGainInPlace(&bytes, byteCount: original.count, format: .f32, gain: 1)
        #expect(bytes == original)
        AudioPcmBuffer.applyGainInPlace(&bytes, byteCount: original.count, format: .f32, gain: 0.5)
        let decoded = bytes.withUnsafeBytes { raw in
            samples.indices.map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        #expect(decoded == [-2, 2, 0, 0, 0.25, -0.125])
        var integers = words([.min, -1_000, 0, 1_000, .max])
        AudioPcmBuffer.applyGainInPlace(&integers, byteCount: 10, format: .i16, gain: 0.5)
        #expect(integers == words([-16_384, -500, 0, 500, 16_384]))
        let output = try AudioOutput.openSilent(AudioOutputSpec().volume(0.6).volume(.nan))
        #expect(output.volume == 0.6)
        output.setVolume(.infinity)
        #expect(output.volume == 0.6)
        output.setVolume(-1)
        #expect(output.volume == 0)
    }

    @Test func aPauseFollowedByImmediatePlayWaitsForTheExactUnheardTail() {
        var phase = AudioPhase.initial
        @discardableResult func send(_ e: AudioMachineEvent) -> [AudioMachineEffect] {
            AudioMachine.step(phase: &phase, sampleRate: 48_000, event: e)
        }
        #expect(send(.play(now: 0)) == [.wakeWorker])
        #expect(send(.play(now: 0)).isEmpty)
        send(.wrote(frames: 4_800, latency: 2_400, now: 0))
        send(.observe(now: 0.01))
        #expect(phase.heardAt(0.01, sampleRate: 48_000) == 2_880)
        send(.wrote(frames: 0, latency: 2_200, now: 0.01))
        #expect(phase.heardAt(0.01, sampleRate: 48_000) == 2_880)
        #expect(send(.pause(now: 0.01)) == [.wakeWorker])
        #expect(phase.heardAt(5, sampleRate: 48_000) == 2_880)
        send(.play(now: 5))
        #expect(phase.pendingDevice == .pauseRewind(totalWritten: 4_800, heardFloor: 2_880))
        #expect(send(.pauseFlushed(latency: 1_920)) == [.rewindTail(1_920)])
        #expect(phase.pendingDevice == nil)
        send(.wrote(frames: 1_920, latency: 1_920, now: 5))
        #expect(phase.heardAt(5, sampleRate: 48_000) == 2_880)
        #expect(phase.heardAt(10, sampleRate: 48_000) == 4_800)
        #expect(phase.latencyAt(10, sampleRate: 48_000) == 0)
    }

    @Test func pausePreservesDrainingAndAStuckDeviceRetiresAfterItsLastProgress() {
        var phase = AudioPhase.initial
        @discardableResult func send(_ e: AudioMachineEvent) -> [AudioMachineEffect] {
            AudioMachine.step(phase: &phase, sampleRate: 48_000, event: e)
        }
        send(.play(now: 0))
        send(.wrote(frames: 1_920, latency: 960, now: 0))
        send(.finish(now: 0, hasBuffered: true))
        send(.pause(now: 0))
        #expect(phase.rejectsPushDraining)
        #expect(send(.pauseFlushed(latency: 960)) == [.rewindTail(960)])
        send(.play(now: 0))
        #expect(phase.publicState == .draining)
        send(.wrote(frames: 960, latency: 960, now: 0))
        #expect(send(.drainPoll(latency: 960, now: 0)).isEmpty)
        #expect(send(.drainPoll(latency: 480, now: 1)).isEmpty)
        #expect(send(.drainPoll(latency: 480, now: 2.999)).isEmpty)
        #expect(send(.drainPoll(latency: 480, now: 3)) == [.emit(.ended)])
        #expect(phase.publicState == .ended)
        #expect(phase.heardAt(10, sampleRate: 48_000) == 1_920)
        #expect(send(.flush(now: 10)) == [.clearBuffer, .wakeWorker])
        #expect(phase.publicState == .paused)
        #expect(!phase.rejectsPushDraining)
        #expect(phase.heardAt(10, sampleRate: 48_000) == 0)
    }

    @Test func flushSuppressesFalseUnderrunsAndTerminalLossEmitsOnlyOnce() {
        var phase = AudioPhase.initial
        @discardableResult func send(_ e: AudioMachineEvent) -> [AudioMachineEffect] {
            AudioMachine.step(phase: &phase, sampleRate: 48_000, event: e)
        }
        send(.play(now: 0))
        send(.wrote(frames: 480, latency: 480, now: 0))
        #expect(send(.flush(now: 0.005)) == [.clearBuffer, .wakeWorker])
        #expect(phase.publicState == .playing)
        send(.deviceFlushed)
        #expect(send(.dryPoll(latency: 0, now: 0.01)).isEmpty)
        for t in [0.02, 0.04] {
            send(.wrote(frames: 480, latency: 480, now: t))
            #expect(send(.dryPoll(latency: 0, now: t + 0.01)) == [.emit(.underrun)])
            #expect(send(.deviceUnderrun(now: t + 0.015)).isEmpty)
        }
        #expect(send(.deviceLost(reason: "unplugged", now: 0.1)) == [.clearBuffer, .emit(.deviceLost("unplugged"))])
        #expect(send(.play(now: 1)).isEmpty)
        #expect(send(.deviceLost(reason: "again", now: 2)).isEmpty)
        #expect(send(.flush(now: 2)) == [.clearBuffer])
        #expect(phase.publicState == .deviceLost("unplugged"))
    }

    private final class Notifications: @unchecked Sendable {
        let lock = NSLock()
        var count = 0
        var events: [AudioEvent] = []
        func record(_ received: [AudioEvent] = []) {
            lock.withLock {
                count += 1
                events += received
            }
        }
    }

    @Test func lateWakerReceivesUnreadEventsOnceAndMayReenter() throws {
        let calls = Notifications()
        var original: Waker? = Waker { calls.record() }
        weak var previous: Waker?
        previous = original
        let output = try AudioOutput.openSilent(AudioOutputSpec(waker: original))
        original = nil
        #expect(output.spec.waker === previous)
        output.finish()
        #expect(calls.lock.withLock { calls.count } == 1)
        output.setWaker(Waker { [weak output] in
            calls.record(output?.takeEvents() ?? [])
            output?.setWaker(nil)
        })
        #expect(previous == nil)
        #expect(output.spec.waker == nil)
        #expect(calls.lock.withLock { calls.events } == [.ended])
        output.setWaker(Waker { calls.record() })
        #expect(calls.lock.withLock { calls.count } == 2)
        #expect(output.takeEvents().isEmpty)
    }

    @Test func pendingEventsRetainTheNewest64TransitionsInFIFOOrder() throws {
        var request = AudioOutputSpec().onRender { _, _ in 0 }
        let shared = try AudioOutputShared(requested: request, spec: request.validate(),
                                           backend: .silent, clock: { 0 })
        for i in 1...100 {
            request.sampleRate = UInt32(48_000 + i)
            shared.rebound(try request.validate(), backend: .silent)
        }
        let calls = Notifications()
        shared.setWaker(Waker { calls.record() })
        #expect(calls.lock.withLock { calls.count } == 1)
        let expected = (37...100).map { AudioEvent.deviceChanged(sampleRate: UInt32(48_000 + $0), channels: 2) }
        #expect(shared.takeEvents() == expected)
        #expect(shared.takeEvents().isEmpty)
        shared.rebound(try request.validate(), backend: .silent)
        #expect(calls.lock.withLock { calls.count } == 2)
    }

    private final class Clock: @unchecked Sendable {
        let lock = NSLock()
        var nanos: UInt64 = 0
        func now() -> Double { lock.withLock { Double(nanos) / 1_000_000_000 } }
        func step(_ amount: UInt64) { lock.withLock { nanos += amount } }
    }

    @Test func virtualDeviceAccumulatesFractionalFramesAndResetsOnFlush() throws {
        let clock = Clock()
        let spec = try AudioOutputSpec(format: .i16).validate()
        let sink = SilentAudioDevice(spec: spec, clock: clock.now)
        #expect(sink.availableFrames() == .success(1_920))
        let samples = [UInt8](repeating: 0, count: 10_000)
        #expect(samples.withUnsafeBufferPointer(sink.write) == .success(1_920))
        #expect(sink.paceSeconds == 0.010)
        // No individual poll spans even one 48 kHz sample.
        for _ in 0..<100 {
            clock.step(10_000)
            _ = sink.availableFrames()
        }
        #expect(sink.latencyFrames() == .success(1_872))
        #expect(sink.availableFrames() == .success(48))
        #expect(sink.paceSeconds == 0)
        clock.step(20_000)
        _ = sink.availableFrames()
        try sink.flush().get()
        #expect(sink.latencyFrames() == .success(0))
        #expect(samples.withUnsafeBufferPointer(sink.write) == .success(1_920))
        clock.step(1_000)
        #expect(sink.latencyFrames() == .success(1_920))
        clock.step(1_000_000_000)
        #expect(sink.latencyFrames() == .success(0))
        let lowRate = try AudioOutputSpec(format: .i16, sampleRate: 8_000).targetLatency(0.002).validate()
        let lowLatency = SilentAudioDevice(spec: lowRate, clock: clock.now)
        #expect(samples.withUnsafeBufferPointer(lowLatency.write) == .success(64))
        #expect(lowLatency.paceSeconds == 0.001)
    }

    #if !os(WASI)
    @Test func silentWorkerDrainsAtTheSuppliedClockRate() throws {
        let clock = Clock()
        let output = try AudioOutput.openSilent(.init(format: .i16), clock: clock.now)
        let accepted = output.pushI16([Int16](repeating: 0, count: 9_600))
        #expect(accepted == .success(4_800))
        output.play()
        output.finish()
        let deadline = Date().addingTimeInterval(5)
        while output.state != .ended && Date() < deadline {
            clock.step(20_000_000)
            Thread.sleep(forTimeInterval: 0.002)
        }
        #expect(output.state == .ended)
        #expect(output.heardFrames == 4_800)
        #expect(output.heardDurationSeconds == 0.1)
        #expect(output.heardDuration == .milliseconds(100))
        #expect(output.takeEvents() == [.ended])
    }

    @Test func concurrentPushAndPositionReadsStayMonotonic() throws {
        let output = try AudioOutput.openSilent(.init(format: .i16))
        output.play()
        let producer = Thread {
            let chunk = [Int16](repeating: 1234, count: 480)
            for i in 0..<80 {
                if i.isMultiple(of: 10) { output.setVolume(i.isMultiple(of: 20) ? 0.5 : 1) }
                _ = output.pushI16(chunk)
                Thread.sleep(forTimeInterval: 0.001)
            }
            output.finish()
        }
        producer.start()
        var previous: UInt64 = 0
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let position = output.position
            #expect(position.heardFrames >= previous)
            #expect(position.heardFrames <= position.acceptedFrames)
            previous = position.heardFrames
            _ = output.takeEvents()
            if producer.isFinished && output.state == .ended { break }
            Thread.sleep(forTimeInterval: 0.001)
        }
        #expect(producer.isFinished)
        #expect(output.state == .ended)
        #expect(output.heardFrames == 80 * 240)
    }

    @Test(arguments: [false, true])
    func workerReleasesItsLastOutputFromTheTerminalWaker(deviceLost: Bool) throws {
        final class LastOwner: @unchecked Sendable {
            let lock = NSCondition()
            var handle: AudioOutput?
            var events: [AudioEvent] = []
            func drop() {
                lock.withLock {
                    events = handle?.takeEvents() ?? []
                    handle = nil
                    lock.signal()
                }
            }
            func wait() -> [AudioEvent] {
                lock.withLock {
                    let deadline = Date().addingTimeInterval(3)
                    while handle != nil && lock.wait(until: deadline) {}
                    return events
                }
            }
        }
        let owner = LastOwner()
        weak var releasedSink: AudioRenderTests.Sink?
        do {
            let sink = AudioRenderTests.Sink()
            releasedSink = sink
            sink.setBlocked(true)
            defer { sink.setBlocked(false) }
            sink.permit(480, failure: deviceLost ? .lost("unplugged") : nil)
            do {
                let output = try AudioOutput.fromDevice(.init(format: .i16), device: sink)
                let result = output.pushI16(Array(repeating: 1, count: 960))
                #expect(result == .success(480))
                output.play()
                output.finish()
                try #require(sink.wait(writes: 1))
                owner.lock.withLock { owner.handle = output }
                output.setWaker(Waker { owner.drop() })
            }
        }
        #expect(owner.wait() == [deviceLost ? .deviceLost("unplugged") : .ended])
        let deadline = Date().addingTimeInterval(3)
        while releasedSink != nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
        #expect(releasedSink == nil)
    }
    #endif
}
