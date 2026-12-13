import Foundation
import Testing
@testable import Rune

@Suite("Device-clocked pull rendering and default-device changes")
struct AudioRenderTests {
    @Test func latencyAndSampleEncoding() throws {
        let spec = AudioOutputSpec()
        #expect(try spec.validate().quantumFrames == 480)
        let pull = spec.onRender { _, _ in 0 }
        #expect(try pull.validate().quantumFrames == 240)
        #expect(try pull.targetLatency(-1).validate().quantumFrames == 48)
        #expect(try pull.targetLatency(1).validate().quantumFrames == 2_048)
        #expect(try AudioOutputSpec(sampleRate: 8_000).targetLatency(0.002).validate().quantumFrames == 32)
        let samples: [Float] = [-4, -1, 0.5, .nan, .infinity, 4]
        var bytes = [UInt8](repeating: 255, count: samples.count * 4)
        AudioRender.encode(.f32, samples: samples[...], gain: 0.5, into: &bytes)
        let decoded = bytes.withUnsafeBytes { raw in
            samples.indices.map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        #expect(decoded == [-2, -0.5, 0.25, 0, 0, 2])
        AudioRender.encode(.i16, samples: samples[...], gain: 0.5, into: &bytes)
        let shorts = bytes.withUnsafeBytes { raw in
            samples.indices.map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
        #expect(shorts == [-32767, -16384, 8192, 0, 0, 32767])
        AudioRender.encode(.f32, samples: samples[...], gain: .nan, into: &bytes)
        #expect(bytes.allSatisfy { $0 == 0 })
    }

    @Test func cursorAdvancesOnAcceptanceAndRollsBack() throws {
        var state = AudioRenderState()
        let spec = try AudioOutputSpec().validate()
        state.commit(100)
        state.commit(0)
        let afterZero = state.info(spec: spec, latencyFrames: 48)
        #expect(afterZero.frameIndex == 100)
        #expect(afterZero.lastAcceptedFrames == 0)
        #expect(afterZero.latency == 0.001)
        #expect(afterZero.timestamp == 100 / 48_000.0)
        state.markUnderrun()
        #expect(state.info(spec: spec, latencyFrames: 0).discontinuity)
        state.rollback(to: 42)
        state.commit(10)
        let resumed = state.info(spec: spec, latencyFrames: 5)
        #expect(!resumed.discontinuity)
        #expect(resumed.frameIndex == 52)
        state.rollback(to: .max)
        state.commit(1024)
        #expect(state.info(spec: spec, latencyFrames: 0).frameIndex == .max)
    }

    @Test func headlessOverrideValidatesAndRestores() throws {
        let old = swapHeadlessAudioForThread(true)
        defer { setHeadlessAudioForThread(old) }
        #expect(isHeadlessAudio())
        let output = try AudioOutput.open(.init())
        #expect(output.backend == .silent)
        #expect(throws: AudioOutputError.self) { try AudioOutput.open(.init(channels: 0)) }
        let previous = swapHeadlessAudioForThread(false)
        #expect(previous == true)
        #expect(!isHeadlessAudio())
    }

    #if !os(WASI)
    final class Sink: AudioSinkDevice, @unchecked Sendable {
        struct Permit {
            let offered: Int
            let accepted: Int
            let latency: UInt64
            let failure: AudioSinkError?
        }
        let backend = AudioBackend.silent
        let deviceFormat: (sampleRate: UInt32, channels: UInt16)?
        private let condition = NSCondition()
        private var permits: [Permit] = []
        private var captures: [[UInt8]] = []
        private var reportedLatency: UInt64 = 0
        private var flushCount = 0
        private var probes = 0
        private var reads: [(AudioRenderInfo, Int)] = []
        private weak var output: AudioOutput?
        private var blocked = false

        init(rate: UInt32 = 48_000, channels: UInt16 = 2) {
            deviceFormat = (rate, channels)
        }
        func attach(_ handle: AudioOutput) { condition.withLock { output = handle } }
        func permit(_ count: Int, accepted: Int? = nil, latency: UInt64 = 0, failure: AudioSinkError? = nil) {
            condition.withLock {
                permits.append(.init(offered: count, accepted: accepted ?? count, latency: latency, failure: failure))
            }
        }
        func setBlocked(_ block: Bool) {
            condition.withLock { blocked = block; condition.broadcast() }
        }
        func wait(writes: Int = 0, flushes: Int = 0, polls: Int = 0) -> Bool {
            condition.withLock {
                let deadline = Date().addingTimeInterval(3)
                while captures.count < writes || flushCount < flushes || probes < polls {
                    if !condition.wait(until: deadline) { return false }
                }
                return true
            }
        }
        var callbacks: [(AudioRenderInfo, Int)] { condition.withLock { reads } }
        var writes: [[UInt8]] { condition.withLock { captures } }
        func callback(_ buffer: UnsafeMutableBufferPointer<Float>, _ info: AudioRenderInfo) -> Int {
            let handle = condition.withLock {
                reads.append((info, buffer.count))
                return output
            }
            // Reentrant queries are safe here even when the sink accepts only part of a quantum.
            _ = handle?.currentPosition()
            _ = handle?.state
            buffer.update(repeating: 0.5)
            return buffer.count / Int(info.channels)
        }
        func availableFrames() -> Result<Int?, AudioSinkError> {
            condition.withLock {
                probes += 1
                condition.broadcast()
                return .success(permits.first?.offered ?? 0)
            }
        }
        func write(_ pcm: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioSinkError> {
            condition.withLock {
                guard !permits.isEmpty else { return .success(0) }
                let permit = permits.removeFirst()
                captures.append(Array(pcm))
                condition.broadcast()
                while blocked { condition.wait() }
                if let error = permit.failure { return .failure(error) }
                reportedLatency = permit.latency
                return .success(permit.accepted)
            }
        }
        func latencyFrames() -> Result<UInt64, AudioSinkError> { condition.withLock { .success(reportedLatency) } }
        func flush() -> Result<Void, AudioSinkError> {
            condition.withLock {
                reportedLatency = 0
                flushCount += 1
                condition.broadcast()
                return .success(())
            }
        }
    }

    private func eventually(_ predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !predicate() {
            if Date() > deadline { return false }
            Thread.sleep(forTimeInterval: 0.001)
        }
        return true
    }

    @Test func backpressurePartialZeroAndReentrancy() throws {
        let sink = Sink()
        let spec = AudioOutputSpec().onRender(sink.callback)
        let output = try AudioOutput.fromDevice(spec, device: sink, clock: { 0 })
        sink.attach(output)
        #expect(output.isPullMode)
        #expect(output.capacityFrames == 0)
        #expect(output.freeFrames == 0)
        #expect(output.freeBytes == 0)
        #expect(output.pushBytes([]) == .failure(.pullMode))
        #expect(output.pushF32([0]) == .failure(.pullMode))
        #expect(output.pushI16([0, 0]) == .failure(.pullMode))
        output.play()
        try #require(sink.wait(polls: 2))
        #expect(sink.callbacks.isEmpty)
        sink.permit(48, accepted: 16, latency: 6)
        sink.permit(64, accepted: 0, latency: 6)
        sink.permit(400, accepted: 100, latency: 16)
        try #require(sink.wait(writes: 3))
        let calls = sink.callbacks
        #expect(calls.map { $0.0.frameIndex } == [0, 16, 16])
        #expect(calls.map { $0.0.lastAcceptedFrames } == [0, 16, 0])
        #expect(calls.map { $0.1 } == [96, 128, 480])
        #expect(eventually { output.heardFrames == 100 })
        #expect(output.acceptedFrames == 116)
        #expect(output.position.queuedFrames == 0)
        output.pause()
        try #require(sink.wait(flushes: 1))
        sink.permit(40)
        output.play()
        try #require(sink.wait(writes: 4))
        #expect(sink.callbacks[3].0.frameIndex == 100)
        #expect(sink.callbacks[3].0.discontinuity)
        output.flush()
        try #require(sink.wait(flushes: 2))
        sink.permit(16)
        try #require(sink.wait(writes: 5))
        #expect(sink.callbacks[4].0.frameIndex == 0)
        #expect(!sink.callbacks[4].0.discontinuity)
        output.finish()
        #expect(eventually { output.state == .ended })
        #expect(output.takeEvents() == [.ended])
    }

    @Test func rebindNegotiatesFormatAndRewindsPull() throws {
        let first = Sink(), second = Sink(rate: 44_100, channels: 1)
        first.permit(64, latency: 48)
        first.permit(32, failure: .rebind("changed"))
        second.permit(300, accepted: 100)
        let spec = AudioOutputSpec().negotiateFormat(true).onRender(first.callback)
        let output = try AudioOutput.fromDevice(spec, device: first, clock: { 0 }, reopen: { _ in second })
        output.play()
        try #require(second.wait(writes: 1))
        let calls = first.callbacks
        try #require(calls.count == 3)
        #expect(calls[2].0.frameIndex == 16)
        #expect(calls[2].0.discontinuity)
        #expect(calls[2].0.sampleRate == 44_100)
        #expect(calls[2].0.channels == 1)
        #expect(calls[2].1 == 220)
        #expect(output.channels == 1)
        #expect(output.sampleRate == 44_100)
        #expect(output.takeEvents() == [.deviceChanged(sampleRate: 44_100, channels: 1)])
    }

    @Test func rebindReplaysPushTailAndEmitsTerminalLossOnFailure() throws {
        let first = Sink(), second = Sink()
        first.permit(16, latency: 8)
        first.permit(1, failure: .rebind("changed"))
        second.permit(24)
        let output = try AudioOutput.fromDevice(.init(format: .i16), device: first, clock: { 0 }, reopen: { _ in second })
        let samples = (0..<64).map(Int16.init)
        #expect(output.pushI16(samples) == .success(32))
        output.play()
        try #require(second.wait(writes: 1))
        let bytes = samples.withUnsafeBytes { Array($0.dropFirst(32)) }
        #expect(second.writes.first == bytes)
        #expect(eventually { output.heardFrames == 32 })
        let failure = Sink()
        failure.permit(16, failure: .rebind("removed"))
        let lost = try AudioOutput.fromDevice(.init(format: .i16), device: failure, reopen: { _ in
            throw AudioOutputError.openFailed("offline")
        })
        lost.pushI16(samples)
        lost.play()
        #expect(eventually { if case .deviceLost = lost.state { return true }; return false })
        #expect(lost.pushI16(samples) == .failure(.deviceLost))
    }

    @Test func changedFormatDropsQueuedPushPcm() throws {
        let first = Sink(), second = Sink(rate: 96_000, channels: 1)
        first.permit(8, failure: .rebind("format"))
        second.permit(8)
        let output = try AudioOutput.fromDevice(.init(negotiatesFormat: true), device: first, reopen: { _ in second })
        output.pushF32([Float](repeating: 1, count: 32))
        output.play()
        try #require(eventually { output.channels == 1 })
        #expect(output.takeEvents() == [.deviceChanged(sampleRate: 96_000, channels: 1)])
        #expect(output.freeFrames == output.capacityFrames)
        #expect(output.pushF32([Float](repeating: 0, count: 8)) == .success(8))
        try #require(second.wait(writes: 1))
        #expect(second.writes.first == [UInt8](repeating: 0, count: 32))
    }

    @Test func blockedWriteDoesNotBlockDrop() throws {
        let sink = Sink()
        sink.permit(16)
        sink.setBlocked(true)
        defer { sink.setBlocked(false) }
        var output: AudioOutput? = try .fromDevice(.init(), device: sink)
        output?.pushF32([Float](repeating: 0, count: 32))
        output?.play()
        try #require(sink.wait(writes: 1))
        let before = ProcessInfo.processInfo.systemUptime
        output = nil
        #expect(ProcessInfo.processInfo.systemUptime - before < 0.5)
    }

    @Test func mixerOutputSeekAndLiveEvent() throws {
        var mixer = MultiTrackMixer(config: try .init(sampleRate: 48_000, channels: 2))
        let tone = try mixer.addTrack(CallbackPcmSource(sampleRate: 48_000, channels: 1,
                                                        samples: [Float](repeating: 0.5, count: 10_000)))
        let link = try AudioMixerOutput.openSilent(mixer, spec: .init(), clock: { 0 })
        link.seekFrame(2_048)
        #expect(link.positionFrame == 2_048)
        try link.scheduleEvent(.init(sampleFrame: 2_100, trackID: tone.id, kind: .setMute(true)))
        link.play()
        #expect(eventually { tone.isMuted && link.output.acceptedFrames >= 240 })
        link.pause()
        link.seekFrame(3_000)
        #expect(link.positionFrame == 3_000)
    }
    #endif
}
