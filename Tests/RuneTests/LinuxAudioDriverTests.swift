#if os(Linux)
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Testing
@testable import Rune

/// These tables have the same ABI as the dynamically resolved functions. Open and every
/// operation run on the test's calling thread, including teardown of the last reference.
private final class TestAudioDrivers {
    private static let key = "RuneTests.LinuxAudioDriverTests"

    static func withDrivers(_ body: (TestAudioDrivers) throws -> Void) rethrows {
        let drivers = TestAudioDrivers()
        let locals = Thread.current.threadDictionary
        locals[key] = drivers
        defer { locals.removeObject(forKey: key) }
        try body(drivers)
    }

    private static var current: TestAudioDrivers {
        Thread.current.threadDictionary[key] as! TestAudioDrivers
    }

    var app = ""
    var stream = ""
    var sample: PulseAudioSink.PaSampleSpec?
    var attributes: PulseAudioSink.PaBufferAttr?
    var pulseError: Int32 = 0
    var pulseLatency: UInt64 = 0
    var writes = [Int]()
    var releases = 0

    static var pulse: PulseAudioSink.Api {
        .init(
            newFn: { _, app, _, _, stream, sample, _, attributes, error in
                let state = TestAudioDrivers.current
                error?.pointee = state.pulseError
                guard state.pulseError == 0 else { return nil }
                state.app = app.map { String(cString: $0) } ?? ""
                state.stream = stream.map { String(cString: $0) } ?? ""
                state.sample = sample?.load(as: PulseAudioSink.PaSampleSpec.self)
                state.attributes = attributes?.load(as: PulseAudioSink.PaBufferAttr.self)
                return Unmanaged.passUnretained(state).toOpaque()
            },
            writeFn: { _, _, count, error in
                let state = TestAudioDrivers.current
                state.writes.append(count)
                error?.pointee = state.pulseError
                return state.pulseError == 0 ? 0 : -1
            },
            getLatencyFn: { _, error in
                let state = TestAudioDrivers.current
                error?.pointee = state.pulseError
                return state.pulseError == 0 ? state.pulseLatency : .max
            },
            flushFn: { _, error in
                let state = TestAudioDrivers.current
                error?.pointee = state.pulseError
                return state.pulseError == 0 ? 0 : -1
            },
            freeFn: { _ in TestAudioDrivers.current.releases += 1 },
            strerrorFn: nil
        )
    }

    var pcmName = ""
    var params: [Int64] = []
    var alsaError: Int32 = 0
    var writeCount: Int = 0
    var delayFrames: Int = 0
    var delayResult: Int32 = 0
    var prepareResult: Int32 = 0
    var recoverResult: Int32 = 0
    var dropResult: Int32 = 0
    var recoveries = [Int32]()
    var prepares = 0
    var drops = 0
    var closes = 0

    static var alsa: AlsaAudioSink.Api {
        .init(
            openFn: { handle, name, _, _ in
                let state = TestAudioDrivers.current
                state.pcmName = name.map { String(cString: $0) } ?? ""
                handle?.pointee = Unmanaged.passUnretained(state).toOpaque()
                return 0
            },
            closeFn: { _ in
                TestAudioDrivers.current.closes += 1
                return 0
            },
            setParamsFn: { _, format, access, channels, rate, resample, latency in
                let state = TestAudioDrivers.current
                state.params = [Int64(format), Int64(access), Int64(channels), Int64(rate),
                                Int64(resample), Int64(latency)]
                return state.alsaError
            },
            writeiFn: { _, _, count in
                let state = TestAudioDrivers.current
                state.writes.append(Int(count))
                return state.writeCount
            },
            delayFn: { _, frames in
                let state = TestAudioDrivers.current
                frames?.pointee = state.delayFrames
                return state.delayResult
            },
            dropFn: { _ in
                TestAudioDrivers.current.drops += 1
                return TestAudioDrivers.current.dropResult
            },
            prepareFn: { _ in
                TestAudioDrivers.current.prepares += 1
                return TestAudioDrivers.current.prepareResult
            },
            recoverFn: { _, error, _ in
                TestAudioDrivers.current.recoveries.append(error)
                return TestAudioDrivers.current.recoverResult
            },
            strerrorFn: nil
        )
    }
}

@Suite("Linux PCM driver negotiation and failures")
struct LinuxAudioDriverTests {
    @Test func pulseLatencyMathPreservesWholeFramesAndSaturates() {
        let attr = PulseAudioSink.bufferAttributes(sampleRate: 48_000, frameBytes: 4, targetMS: 60)
        #expect(attr.maxlength == .max)
        #expect(attr.prebuf == .max)
        #expect(attr.fragsize == .max)
        #expect(attr.tlength == 2_880 * 4)
        #expect(attr.minreq == 480 * 4)
        #expect(PulseAudioSink.frames(microseconds: 0, sampleRate: 48_000) == 0)
        #expect(PulseAudioSink.frames(microseconds: 60_000, sampleRate: 48_000) == 2_880)
        #expect(PulseAudioSink.frames(microseconds: 1_000_000, sampleRate: 44_100) == 44_100)
        #expect(PulseAudioSink.frames(microseconds: .max / 2, sampleRate: 192_000) == 1_770_887_431_076_116_954)
        #expect(PulseAudioSink.frames(microseconds: .max, sampleRate: 2_000_000) == .max)
    }

    @Test func missingDriverAndSymbolIncludeTheirNames() throws {
        let soname = "libnonexistent_rune_audio_test_9477.so.0"
        guard case .failure(let error) = LinuxAudioBackend.dlopenLibrary(soname) else {
            Issue.record("unexpected audio driver")
            return
        }
        #expect(error.message.contains(soname))
        let image = try #require(dlopen(nil, RTLD_LAZY | RTLD_LOCAL))
        defer { dlclose(image) }
        do {
            _ = try LinuxAudioBackend.requiredSymbol(image, "rune_missing_pcm_9477")
            Issue.record("unexpected audio symbol")
        } catch {
            #expect(error.message.contains("rune_missing_pcm_9477"))
        }
    }

    @Test func pulseOpensWithSanitizedNamesAndAccountsForFramesAndFailures() throws {
        try TestAudioDrivers.withDrivers { state in
            let spec = try AudioOutputSpec(format: .i16, appName: "Strata\0Audio", streamName: "\0\0")
                .targetLatency(0.008).validate()
            do {
                let sink = try PulseAudioSink.open(spec: spec, api: TestAudioDrivers.pulse).get()
                #expect(state.app == "StrataAudio")
                #expect(state.stream == "Audio")
                let sample = try #require(state.sample)
                #expect(sample.format == 3)
                #expect(sample.channels == 2)
                #expect(sample.rate == 48_000)
                let attributes = try #require(state.attributes)
                #expect(attributes.tlength == 384 * 4)
                #expect(attributes.minreq == 192 * 4)
                let samples = [UInt8](repeating: 0, count: 64)
                #expect(samples.withUnsafeBufferPointer(sink.write) == .success(16))
                #expect(state.writes == [64])
                state.pulseLatency = 10_000
                #expect(sink.latencyFrames() == .success(480))
                try sink.flush().get()
                state.pulseError = 42
                let lost = AudioSinkError.lost("PulseAudio error 42")
                #expect(samples.withUnsafeBufferPointer(sink.write) == .failure(lost))
                #expect(sink.latencyFrames() == .failure(lost))
                #expect(throws: lost) { try sink.flush().get() }
            }
            #expect(state.releases == 1)
            guard case .failure(let error) = PulseAudioSink.open(spec: spec, api: TestAudioDrivers.pulse) else {
                Issue.record("expected an open failure")
                return
            }
            #expect(error.message == "PulseAudio error 42")
            #expect(state.releases == 1)
        }
    }

    @Test func alsaHandlesPartialWritesUnderrunRecoveryAndLoss() throws {
        try TestAudioDrivers.withDrivers { state in
            let spec = try AudioOutputSpec(format: .f32).validate()
            do {
                let sink = try AlsaAudioSink.open(spec: spec, api: TestAudioDrivers.alsa).get()
                #expect(state.pcmName == "default")
                #expect(state.params == [14, 3, 2, 48_000, 1, 60_000])
                let samples = [UInt8](repeating: 0, count: 64)
                state.writeCount = 3
                #expect(samples.withUnsafeBufferPointer(sink.write) == .success(3))
                #expect(state.writes == [8])
                state.writeCount = -Int(EPIPE)
                #expect(samples.withUnsafeBufferPointer(sink.write) == .failure(.underrun))
                #expect(state.prepares == 1)
                state.writeCount = -Int(EINTR)
                #expect(samples.withUnsafeBufferPointer(sink.write) == .success(0))
                #expect(state.recoveries == [-EINTR])
                state.writeCount = -Int(ENODEV)
                state.recoverResult = -ENODEV
                let lost = AudioSinkError.lost("ALSA error \(-ENODEV)")
                #expect(samples.withUnsafeBufferPointer(sink.write) == .failure(lost))
                state.delayFrames = -3
                #expect(sink.latencyFrames() == .success(0))
                state.delayFrames = 111
                #expect(sink.latencyFrames() == .success(111))
                state.delayResult = -EPIPE
                #expect(sink.latencyFrames() == .failure(.underrun))
                state.delayResult = -ENODEV
                #expect(sink.latencyFrames() == .failure(lost))
                try sink.flush().get()
                state.dropResult = -EIO
                let io = AudioSinkError.lost("ALSA error \(-EIO)")
                #expect(throws: io) { try sink.flush().get() }
                state.dropResult = 0
                state.prepareResult = -EIO
                #expect(throws: io) { try sink.flush().get() }
                state.writeCount = -Int(EPIPE)
                #expect(samples.withUnsafeBufferPointer(sink.write) == .failure(io))
            }
            #expect(state.closes == 1)
            #expect(state.drops == 4)
        }
    }

    @Test func fallbackRetriesOnlyAfterPulseFailureAndReportsBothErrors() throws {
        try TestAudioDrivers.withDrivers { state in
            let spec = try AudioOutputSpec(format: .i16).onRender { _, _ in 0 }.validate()
            func open() -> Result<any AudioSinkDevice, AudioOutputError> {
                LinuxAudioBackend.open(spec: spec, pulse: TestAudioDrivers.pulse, alsa: TestAudioDrivers.alsa)
            }
            #expect(try open().get().backend == .pulseAudio)
            #expect(state.params.isEmpty)
            state.pulseError = 42
            #expect(try open().get().backend == .alsa)
            #expect(state.params == [2, 3, 2, 48_000, 1, 10_000])
            state.alsaError = -EIO
            guard case .failure(.openFailed(let detail)) = open() else {
                Issue.record("expected both drivers to fail")
                return
            }
            #expect(detail.contains("PulseAudio error 42"))
            #expect(detail.contains("ALSA error \(-EIO)"))
            #expect(state.closes == 2)
        }
    }
}
#endif
