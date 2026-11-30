import Foundation
#if os(Linux)
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#endif

/// Monotonic clock provider for `AudioOutput` (`rune_media::audio::ClockFn`).
public typealias AudioClock = @Sendable () -> Double

/// Default monotonic clock in seconds (uptime, immune to wall-clock adjustments).
public func defaultAudioMonotonicNow() -> Double {
    ProcessInfo.processInfo.systemUptime
}

/// Sink-level write/poll failure returned by a `AudioSinkDevice` (`rune_media::audio::SinkError`).
internal enum AudioSinkError: Error, Sendable, Equatable {
    case underrun
    case lost(String)
}

/// Platform or virtual audio output sink driven exclusively by the worker thread (`rune_media::audio::SinkDevice`).
internal protocol AudioSinkDevice: AnyObject, Sendable {
    var backend: AudioBackend { get }
    func write(_ pcm: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioSinkError>
    func latencyFrames() -> Result<UInt64, AudioSinkError>
    func flush() -> Result<Void, AudioSinkError>
    var paceSeconds: Double { get }
}

extension AudioSinkDevice {
    var paceSeconds: Double { 0.0 }
}

/// Real-time clock-paced silent audio output sink (`rune_media::audio::silent::SilentDevice`).
///
/// Models a ~60 ms virtual hardware FIFO draining at `sampleRate` Hz against an injected clock.
internal final class SilentAudioDevice: AudioSinkDevice, @unchecked Sendable {
    private static let virtualBufferMs: UInt64 = 60

    private let sampleRate: UInt32
    private let frameBytes: Int
    private let maxBufferedFrames: UInt64
    private let clock: AudioClock
    private var bufferedFrames: UInt64 = 0
    private var lastUpdateAt: Double?

    init(spec: ValidatedAudioSpec, clock: @escaping AudioClock = defaultAudioMonotonicNow) {
        self.sampleRate = spec.sampleRate
        self.frameBytes = spec.frameBytes
        self.maxBufferedFrames = max(
            UInt64(spec.quantumFrames),
            (UInt64(spec.sampleRate) * Self.virtualBufferMs) / 1000
        )
        self.clock = clock
    }

    var backend: AudioBackend { .silent }

    private func advanceClock() {
        let now = clock()
        defer { lastUpdateAt = now }
        guard let prev = lastUpdateAt, bufferedFrames > 0 else { return }
        let dt = max(0.0, now - prev)
        let played = AudioMachine.secondsToFrames(dt, sampleRate: sampleRate)
        if played >= bufferedFrames {
            bufferedFrames = 0
        } else {
            bufferedFrames -= played
        }
    }

    func write(_ pcm: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioSinkError> {
        advanceClock()
        let frames = pcm.count / frameBytes
        guard frames > 0 else { return .success(0) }
        if bufferedFrames >= maxBufferedFrames {
            return .success(0)
        }
        let room = Int(clamping: maxBufferedFrames - bufferedFrames)
        let accept = min(frames, room)
        bufferedFrames &+= UInt64(accept)
        return .success(accept)
    }

    func latencyFrames() -> Result<UInt64, AudioSinkError> {
        advanceClock()
        return .success(bufferedFrames)
    }

    func flush() -> Result<Void, AudioSinkError> {
        bufferedFrames = 0
        lastUpdateAt = clock()
        return .success(())
    }

    var paceSeconds: Double {
        if bufferedFrames >= maxBufferedFrames {
            return 0.005
        }
        return 0.0
    }
}

/// Platform audio backend opener matching upstream `crates/rune-media/src/audio/{linux,unsupported}.rs`.
internal enum AudioPlatformBackend {
    static func open(spec: ValidatedAudioSpec) -> Result<any AudioSinkDevice, AudioOutputError> {
        #if os(Linux)
        return LinuxAudioBackend.open(spec: spec)
        #else
        return .failure(.unsupported)
        #endif
    }
}

#if os(Linux)
/// Linux runtime-`dlopen` PulseAudio (`libpulse-simple.so.0`) + ALSA (`libasound.so.2`) backend.
internal enum LinuxAudioBackend {
    static func open(spec: ValidatedAudioSpec) -> Result<any AudioSinkDevice, AudioOutputError> {
        let pulseResult = PulseAudioSink.open(spec: spec)
        if case .success(let dev) = pulseResult {
            return .success(dev)
        }
        let alsaResult = AlsaAudioSink.open(spec: spec)
        if case .success(let dev) = alsaResult {
            return .success(dev)
        }
        let pulseErr = (try? pulseResult.get()) == nil ? (pulseResult.errorMessage ?? "unavailable") : ""
        let alsaErr = (try? alsaResult.get()) == nil ? (alsaResult.errorMessage ?? "unavailable") : ""
        return .failure(.openFailed("PulseAudio: \(pulseErr); ALSA: \(alsaErr)"))
    }

    static func sanitizeCString(_ input: String, fallback: String) -> String {
        let cleaned = input.replacingOccurrences(of: "\0", with: "")
        return cleaned.isEmpty ? fallback.replacingOccurrences(of: "\0", with: "") : cleaned
    }

    static func dlopenLibrary(_ soname: String) -> Result<UnsafeMutableRawPointer, String> {
        if let handle = dlopen(soname, RTLD_LAZY | RTLD_LOCAL) {
            return .success(handle)
        }
        let msg = dlerror().map { String(cString: $0) } ?? "unknown dynamic loader error"
        return .failure("could not load \(soname): \(msg)")
    }
}

private extension Result {
    var errorMessage: String? {
        if case .failure(let err) = self {
            return "\(err)"
        }
        return nil
    }
}

internal final class PulseAudioSink: AudioSinkDevice, @unchecked Sendable {
    private struct PaSampleSpec {
        var format: Int32
        var rate: UInt32
        var channels: UInt8
    }

    private struct PaBufferAttr {
        var maxlength: UInt32
        var tlength: UInt32
        var prebuf: UInt32
        var minreq: UInt32
        var fragsize: UInt32
    }

    private typealias PaSimpleNew = @convention(c) (
        UnsafePointer<CChar>?, UnsafePointer<CChar>?, Int32, UnsafePointer<CChar>?,
        UnsafePointer<CChar>?, UnsafePointer<PaSampleSpec>?, UnsafeRawPointer?,
        UnsafePointer<PaBufferAttr>?, UnsafeMutablePointer<Int32>?
    ) -> UnsafeMutableRawPointer?
    private typealias PaSimpleWrite = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeRawPointer?, Int, UnsafeMutablePointer<Int32>?
    ) -> Int32
    private typealias PaSimpleGetLatency = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>?
    ) -> UInt64
    private typealias PaSimpleFlush = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>?
    ) -> Int32
    private typealias PaSimpleFree = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias PaStrerror = @convention(c) (Int32) -> UnsafePointer<CChar>?

    private struct Api: @unchecked Sendable {
        let newFn: PaSimpleNew
        let writeFn: PaSimpleWrite
        let getLatencyFn: PaSimpleGetLatency
        let flushFn: PaSimpleFlush
        let freeFn: PaSimpleFree
        let strerrorFn: PaStrerror?
    }

    private static let loadedApi: Result<Api, String> = {
        guard case .success(let h) = LinuxAudioBackend.dlopenLibrary("libpulse-simple.so.0") else {
            return .failure("libpulse-simple.so.0 not available")
        }
        guard let pNew = dlsym(h, "pa_simple_new"),
              let pWrite = dlsym(h, "pa_simple_write"),
              let pLat = dlsym(h, "pa_simple_get_latency"),
              let pFlush = dlsym(h, "pa_simple_flush"),
              let pFree = dlsym(h, "pa_simple_free") else {
            return .failure("missing required PulseAudio symbols")
        }
        let pStr = dlsym(h, "pa_strerror")
        return .success(Api(
            newFn: unsafeBitCast(pNew, to: PaSimpleNew.self),
            writeFn: unsafeBitCast(pWrite, to: PaSimpleWrite.self),
            getLatencyFn: unsafeBitCast(pLat, to: PaSimpleGetLatency.self),
            flushFn: unsafeBitCast(pFlush, to: PaSimpleFlush.self),
            freeFn: unsafeBitCast(pFree, to: PaSimpleFree.self),
            strerrorFn: pStr.map { unsafeBitCast($0, to: PaStrerror.self) }
        ))
    }()

    private let api: Api
    private var handle: UnsafeMutableRawPointer?
    private let sampleRate: UInt32
    private let frameBytes: Int

    private init(api: Api, handle: UnsafeMutableRawPointer, sampleRate: UInt32, frameBytes: Int) {
        self.api = api
        self.handle = handle
        self.sampleRate = sampleRate
        self.frameBytes = frameBytes
    }

    deinit {
        if let h = handle {
            api.freeFn(h)
            handle = nil
        }
    }

    static func open(spec: ValidatedAudioSpec) -> Result<PulseAudioSink, String> {
        switch loadedApi {
        case .failure(let err):
            return .failure(err)
        case .success(let api):
            let app = LinuxAudioBackend.sanitizeCString(spec.appName, fallback: "Rune")
            let stream = LinuxAudioBackend.sanitizeCString(spec.streamName, fallback: "Audio")
            var ss = PaSampleSpec(
                format: spec.format == .i16 ? 3 : 5,
                rate: spec.sampleRate,
                channels: UInt8(spec.channels)
            )
            let fb = UInt64(max(1, spec.frameBytes))
            let tlengthFrames = max(UInt64(1), (UInt64(spec.sampleRate) * 60) / 1000)
            let minreqFrames = min(tlengthFrames, max(UInt64(1), (UInt64(spec.sampleRate) * 10) / 1000))
            let tlength = UInt32(min(tlengthFrames &* fb, UInt64(UInt32.max - 1)))
            let minreq = UInt32(min(minreqFrames &* fb, UInt64(tlength)))
            var attr = PaBufferAttr(
                maxlength: UInt32.max,
                tlength: tlength,
                prebuf: UInt32.max,
                minreq: minreq,
                fragsize: UInt32.max
            )
            var err: Int32 = 0
            let h = app.withCString { appPtr in
                stream.withCString { streamPtr in
                    api.newFn(nil, appPtr, 1, nil, streamPtr, &ss, nil, &attr, &err)
                }
            }
            guard let h else {
                return .failure(Self.formatError(api, err))
            }
            return .success(PulseAudioSink(api: api, handle: h, sampleRate: spec.sampleRate, frameBytes: spec.frameBytes))
        }
    }

    private static func formatError(_ api: Api, _ code: Int32) -> String {
        if let fn = api.strerrorFn, let ptr = fn(code) {
            return String(cString: ptr)
        }
        return "PulseAudio error \(code)"
    }

    var backend: AudioBackend { .pulseAudio }

    func write(_ pcm: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioSinkError> {
        guard !pcm.isEmpty else { return .success(0) }
        guard let h = handle else { return .failure(.lost("PulseAudio closed")) }
        var err: Int32 = 0
        let rc = api.writeFn(h, pcm.baseAddress, pcm.count, &err)
        if rc < 0 {
            return .failure(.lost(Self.formatError(api, err)))
        }
        return .success(pcm.count / frameBytes)
    }

    func latencyFrames() -> Result<UInt64, AudioSinkError> {
        guard let h = handle else { return .failure(.lost("PulseAudio closed")) }
        var err: Int32 = 0
        let usec = api.getLatencyFn(h, &err)
        if usec == UInt64.max {
            return .failure(.lost(Self.formatError(api, err)))
        }
        let frames = UInt64((Double(usec) * Double(sampleRate) / 1_000_000.0).rounded(.towardZero))
        return .success(frames)
    }

    func flush() -> Result<Void, AudioSinkError> {
        guard let h = handle else { return .failure(.lost("PulseAudio closed")) }
        var err: Int32 = 0
        let rc = api.flushFn(h, &err)
        if rc < 0 {
            return .failure(.lost(Self.formatError(api, err)))
        }
        return .success(())
    }
}

internal final class AlsaAudioSink: AudioSinkDevice, @unchecked Sendable {
    private typealias SndPcmOpen = @convention(c) (
        UnsafeMutablePointer<UnsafeMutableRawPointer?>?, UnsafePointer<CChar>?, Int32, Int32
    ) -> Int32
    private typealias SndPcmClose = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias SndPcmSetParams = @convention(c) (
        UnsafeMutableRawPointer?, Int32, Int32, UInt32, UInt32, Int32, UInt32
    ) -> Int32
    private typealias SndPcmWritei = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeRawPointer?, UInt
    ) -> Int
    private typealias SndPcmDelay = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutablePointer<Int>?
    ) -> Int32
    private typealias SndPcmDrop = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias SndPcmPrepare = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias SndPcmRecover = @convention(c) (UnsafeMutableRawPointer?, Int32, Int32) -> Int32
    private typealias SndStrerror = @convention(c) (Int32) -> UnsafePointer<CChar>?

    private struct Api: @unchecked Sendable {
        let openFn: SndPcmOpen
        let closeFn: SndPcmClose
        let setParamsFn: SndPcmSetParams
        let writeiFn: SndPcmWritei
        let delayFn: SndPcmDelay
        let dropFn: SndPcmDrop
        let prepareFn: SndPcmPrepare
        let recoverFn: SndPcmRecover
        let strerrorFn: SndStrerror?
    }

    private static let loadedApi: Result<Api, String> = {
        guard case .success(let h) = LinuxAudioBackend.dlopenLibrary("libasound.so.2") else {
            return .failure("libasound.so.2 not available")
        }
        guard let pOpen = dlsym(h, "snd_pcm_open"),
              let pClose = dlsym(h, "snd_pcm_close"),
              let pSet = dlsym(h, "snd_pcm_set_params"),
              let pWrite = dlsym(h, "snd_pcm_writei"),
              let pDelay = dlsym(h, "snd_pcm_delay"),
              let pDrop = dlsym(h, "snd_pcm_drop"),
              let pPrep = dlsym(h, "snd_pcm_prepare"),
              let pRec = dlsym(h, "snd_pcm_recover") else {
            return .failure("missing required ALSA symbols")
        }
        let pStr = dlsym(h, "snd_strerror")
        return .success(Api(
            openFn: unsafeBitCast(pOpen, to: SndPcmOpen.self),
            closeFn: unsafeBitCast(pClose, to: SndPcmClose.self),
            setParamsFn: unsafeBitCast(pSet, to: SndPcmSetParams.self),
            writeiFn: unsafeBitCast(pWrite, to: SndPcmWritei.self),
            delayFn: unsafeBitCast(pDelay, to: SndPcmDelay.self),
            dropFn: unsafeBitCast(pDrop, to: SndPcmDrop.self),
            prepareFn: unsafeBitCast(pPrep, to: SndPcmPrepare.self),
            recoverFn: unsafeBitCast(pRec, to: SndPcmRecover.self),
            strerrorFn: pStr.map { unsafeBitCast($0, to: SndStrerror.self) }
        ))
    }()

    private let api: Api
    private var handle: UnsafeMutableRawPointer?
    private let frameBytes: Int

    private init(api: Api, handle: UnsafeMutableRawPointer, frameBytes: Int) {
        self.api = api
        self.handle = handle
        self.frameBytes = frameBytes
    }

    deinit {
        if let h = handle {
            _ = api.dropFn(h)
            _ = api.closeFn(h)
            handle = nil
        }
    }

    static func open(spec: ValidatedAudioSpec) -> Result<AlsaAudioSink, String> {
        switch loadedApi {
        case .failure(let err):
            return .failure(err)
        case .success(let api):
            var h: UnsafeMutableRawPointer?
            let rc = "default".withCString { api.openFn(&h, $0, 0, 0) }
            guard rc >= 0, let pcm = h else {
                return .failure(Self.formatError(api, rc))
            }
            let fmt: Int32 = spec.format == .i16 ? 2 : 14
            let setRc = api.setParamsFn(pcm, fmt, 3, UInt32(spec.channels), spec.sampleRate, 1, 60_000)
            if setRc < 0 {
                _ = api.closeFn(pcm)
                return .failure(Self.formatError(api, setRc))
            }
            return .success(AlsaAudioSink(api: api, handle: pcm, frameBytes: spec.frameBytes))
        }
    }

    private static func formatError(_ api: Api, _ code: Int32) -> String {
        if let fn = api.strerrorFn, let ptr = fn(code) {
            return String(cString: ptr)
        }
        return "ALSA error \(code)"
    }

    var backend: AudioBackend { .alsa }

    func write(_ pcm: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioSinkError> {
        let frames = pcm.count / frameBytes
        guard frames > 0 else { return .success(0) }
        guard let h = handle else { return .failure(.lost("ALSA closed")) }
        let rc = api.writeiFn(h, pcm.baseAddress, UInt(frames))
        if rc >= 0 {
            return .success(min(rc, frames))
        }
        let err = Int32(rc)
        if err == -EPIPE {
            let prep = api.prepareFn(h)
            if prep < 0 { return .failure(.lost(Self.formatError(api, prep))) }
            return .failure(.underrun)
        }
        let rec = api.recoverFn(h, err, 1)
        if rec == 0 { return .success(0) }
        return .failure(.lost(Self.formatError(api, err)))
    }

    func latencyFrames() -> Result<UInt64, AudioSinkError> {
        guard let h = handle else { return .failure(.lost("ALSA closed")) }
        var delay: Int = 0
        let rc = api.delayFn(h, &delay)
        if rc == 0 {
            return .success(UInt64(max(0, delay)))
        }
        if rc == -EPIPE {
            let prep = api.prepareFn(h)
            if prep < 0 { return .failure(.lost(Self.formatError(api, prep))) }
            return .failure(.underrun)
        }
        let rec = api.recoverFn(h, rc, 1)
        if rec == 0 { return .success(0) }
        return .failure(.lost(Self.formatError(api, rc)))
    }

    func flush() -> Result<Void, AudioSinkError> {
        guard let h = handle else { return .failure(.lost("ALSA closed")) }
        let dropRc = api.dropFn(h)
        if dropRc < 0 { return .failure(.lost(Self.formatError(api, dropRc))) }
        let prepRc = api.prepareFn(h)
        if prepRc < 0 { return .failure(.lost(Self.formatError(api, prepRc))) }
        return .success(())
    }
}
#endif
