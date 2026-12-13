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
    case rebind(String)
    case lost(String)
}

/// Platform or virtual audio output sink driven exclusively by the worker thread (`rune_media::audio::SinkDevice`).
internal protocol AudioSinkDevice: AnyObject, Sendable {
    var backend: AudioBackend { get }
    var deviceFormat: (sampleRate: UInt32, channels: UInt16)? { get }
    func availableFrames() -> Result<Int?, AudioSinkError>
    func write(_ pcm: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioSinkError>
    func latencyFrames() -> Result<UInt64, AudioSinkError>
    func flush() -> Result<Void, AudioSinkError>
    var paceSeconds: Double { get }
}

extension AudioSinkDevice {
    var deviceFormat: (sampleRate: UInt32, channels: UInt16)? { nil }
    func availableFrames() -> Result<Int?, AudioSinkError> { .success(nil) }
    var paceSeconds: Double { 0.0 }
}

/// Real-time clock-paced silent audio output sink (`rune_media::audio::silent::SilentDevice`).
///
/// Models a ~60 ms virtual hardware FIFO draining at `sampleRate` Hz against an injected clock.
internal final class SilentAudioDevice: AudioSinkDevice, @unchecked Sendable {

    private let sampleRate: UInt32
    private let frameBytes: Int
    private let maxBufferedFrames: UInt64
    private let paceDelay: Double
    private let clock: AudioClock
    private var fractionalNanos: UInt64 = 0
    private var bufferedFrames: UInt64 = 0
    private var lastUpdateAt: Double?

    init(spec: ValidatedAudioSpec, clock: @escaping AudioClock = defaultAudioMonotonicNow) {
        self.sampleRate = spec.sampleRate
        self.frameBytes = spec.frameBytes
        let bufferMS = UInt64((spec.targetLatencySeconds ?? 0.040) * 1000)
        self.maxBufferedFrames = max(64, UInt64(spec.sampleRate) * bufferMS / 1000)
        self.paceDelay = Double(min(10, max(1, bufferMS / 2))) / 1000
        self.clock = clock
    }

    var backend: AudioBackend { .silent }

    private func advanceClock() {
        let now = clock()
        guard now.isFinite else { return }
        defer { lastUpdateAt = now }
        guard let previous = lastUpdateAt, bufferedFrames > 0 else {
            fractionalNanos = 0
            return
        }
        // Preserve sub-frame time across closely spaced write, latency and availability queries.
        // A second is longer than any configured virtual buffer, even at the minimum sample rate.
        let nanoseconds = UInt64((min(1, max(0, now - previous)) * 1_000_000_000).rounded())
        let total = nanoseconds * UInt64(sampleRate) + fractionalNanos
        bufferedFrames -= min(bufferedFrames, total / 1_000_000_000)
        fractionalNanos = bufferedFrames > 0 ? total % 1_000_000_000 : 0
    }

    func availableFrames() -> Result<Int?, AudioSinkError> {
        advanceClock()
        return .success(Int(clamping: maxBufferedFrames - min(bufferedFrames, maxBufferedFrames)))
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
        fractionalNanos = 0
        lastUpdateAt = nil
        return .success(())
    }

    var paceSeconds: Double {
        bufferedFrames < maxBufferedFrames ? 0 : paceDelay
    }
}

/// Opens and owns hardware on the audio worker, including after a default-device change.
internal enum AudioPlatformBackend {
    static func open(spec: ValidatedAudioSpec) -> Result<any AudioSinkDevice, AudioOutputError> {
        #if os(Linux)
        return LinuxAudioBackend.open(spec: spec)
        #elseif os(macOS) && canImport(CoreAudio) && canImport(AudioToolbox)
        do { return .success(try CoreAudioSink(spec)) }
        catch { return .failure(error) }
        #elseif os(Windows) && canImport(CRuneMedia)
        do { return .success(try WindowsAudioSink(spec)) }
        catch { return .failure(error) }
        #else
        return .failure(.unsupported)
        #endif
    }
}

#if os(Linux)
/// Linux runtime-`dlopen` PulseAudio (`libpulse-simple.so.0`) + ALSA (`libasound.so.2`) backend.
internal enum LinuxAudioBackend {
    static func open(spec: ValidatedAudioSpec, pulse: PulseAudioSink.Api? = nil, alsa: AlsaAudioSink.Api? = nil)
        -> Result<any AudioSinkDevice, AudioOutputError> {
        do {
            return .success(try PulseAudioSink.open(spec: spec, api: pulse).get())
        } catch let pulseError {
            do {
                return .success(try AlsaAudioSink.open(spec: spec, api: alsa).get())
            } catch {
                return .failure(.openFailed("PulseAudio: \(pulseError.message); ALSA: \(error.message)"))
            }
        }
    }

    struct OpenFailure: Error {
        let message: String
    }

    static func sanitizeCString(_ input: String, fallback: String) -> String {
        let cleaned = input.replacingOccurrences(of: "\0", with: "")
        return cleaned.isEmpty ? fallback.replacingOccurrences(of: "\0", with: "") : cleaned
    }

    static func requiredSymbol(_ library: UnsafeMutableRawPointer, _ name: String)
        throws(OpenFailure) -> UnsafeMutableRawPointer {
        guard let symbol = dlsym(library, name) else {
            throw OpenFailure(message: "missing required audio symbol \(name)")
        }
        return symbol
    }

    static func dlopenLibrary(_ soname: String) -> Result<UnsafeMutableRawPointer, OpenFailure> {
        if let handle = dlopen(soname, RTLD_LAZY | RTLD_LOCAL) {
            return .success(handle)
        }
        let msg = dlerror().map { String(cString: $0) } ?? "unknown dynamic loader error"
        return .failure(.init(message: "could not load \(soname): \(msg)"))
    }
}

internal final class PulseAudioSink: AudioSinkDevice, @unchecked Sendable {
    struct PaSampleSpec {
        var format: Int32
        var rate: UInt32
        var channels: UInt8
    }

    struct PaBufferAttr {
        var maxlength: UInt32
        var tlength: UInt32
        var prebuf: UInt32
        var minreq: UInt32
        var fragsize: UInt32
    }

    typealias PaSimpleNew = @convention(c) (
        UnsafePointer<CChar>?, UnsafePointer<CChar>?, Int32, UnsafePointer<CChar>?,
        UnsafePointer<CChar>?, UnsafeRawPointer?, UnsafeRawPointer?,
        UnsafeRawPointer?, UnsafeMutablePointer<Int32>?
    ) -> UnsafeMutableRawPointer?
    typealias PaSimpleWrite = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeRawPointer?, Int, UnsafeMutablePointer<Int32>?
    ) -> Int32
    typealias PaSimpleGetLatency = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>?
    ) -> UInt64
    typealias PaSimpleFlush = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>?
    ) -> Int32
    typealias PaSimpleFree = @convention(c) (UnsafeMutableRawPointer?) -> Void
    typealias PaStrerror = @convention(c) (Int32) -> UnsafePointer<CChar>?

    struct Api: @unchecked Sendable {
        let newFn: PaSimpleNew
        let writeFn: PaSimpleWrite
        let getLatencyFn: PaSimpleGetLatency
        let flushFn: PaSimpleFlush
        let freeFn: PaSimpleFree
        let strerrorFn: PaStrerror?
    }

    private static let loadedApi: Result<Api, LinuxAudioBackend.OpenFailure> = {
        let h: UnsafeMutableRawPointer
        do throws(LinuxAudioBackend.OpenFailure) {
            h = try LinuxAudioBackend.dlopenLibrary("libpulse-simple.so.0").get()
        } catch {
            return .failure(error)
        }
        do throws(LinuxAudioBackend.OpenFailure) {
            return .success(Api(
                newFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "pa_simple_new"), to: PaSimpleNew.self),
                writeFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "pa_simple_write"), to: PaSimpleWrite.self),
                getLatencyFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "pa_simple_get_latency"), to: PaSimpleGetLatency.self),
                flushFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "pa_simple_flush"), to: PaSimpleFlush.self),
                freeFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "pa_simple_free"), to: PaSimpleFree.self),
                strerrorFn: dlsym(h, "pa_strerror").map { unsafeBitCast($0, to: PaStrerror.self) }
            ))
        } catch {
            dlclose(h)
            return .failure(error)
        }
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

    static func bufferAttributes(sampleRate: UInt32, frameBytes: Int, targetMS: UInt64) -> PaBufferAttr {
        let rate = UInt128(sampleRate)
        let frameSize = UInt128(max(1, frameBytes))
        let limit = UInt128(UInt32.max - 1)
        let totalFrames = min(limit, max(1, rate * UInt128(max(1, targetMS)) / 1000))
        let requestFrames = min(totalFrames, max(1, rate * UInt128(min(10, max(1, targetMS / 2))) / 1000))
        let total = UInt32(min(totalFrames * frameSize, limit))
        let request = UInt32(min(requestFrames * frameSize, UInt128(total)))
        return PaBufferAttr(maxlength: .max, tlength: total, prebuf: .max, minreq: request, fragsize: .max)
    }

    static func frames(microseconds: UInt64, sampleRate: UInt32) -> UInt64 {
        UInt64(clamping: UInt128(microseconds) * UInt128(sampleRate) / 1_000_000)
    }

    static func open(spec: ValidatedAudioSpec, api: Api? = nil) -> Result<PulseAudioSink, LinuxAudioBackend.OpenFailure> {
        switch api.map(Result.success) ?? loadedApi {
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
            var attr = bufferAttributes(sampleRate: spec.sampleRate, frameBytes: spec.frameBytes,
                                        targetMS: spec.latencyMS)
            var err: Int32 = 0
            let h = app.withCString { appPtr in
                stream.withCString { streamPtr in
                    api.newFn(nil, appPtr, 1, nil, streamPtr, &ss, nil, &attr, &err)
                }
            }
            guard let h else {
                return .failure(.init(message: Self.formatError(api, err)))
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
        return .success(Self.frames(microseconds: usec, sampleRate: sampleRate))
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
    typealias SndPcmOpen = @convention(c) (
        UnsafeMutablePointer<UnsafeMutableRawPointer?>?, UnsafePointer<CChar>?, Int32, Int32
    ) -> Int32
    typealias SndPcmClose = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    typealias SndPcmSetParams = @convention(c) (
        UnsafeMutableRawPointer?, Int32, Int32, UInt32, UInt32, Int32, UInt32
    ) -> Int32
    typealias SndPcmWritei = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeRawPointer?, UInt
    ) -> Int
    typealias SndPcmDelay = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutablePointer<Int>?
    ) -> Int32
    typealias SndPcmDrop = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    typealias SndPcmPrepare = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    typealias SndPcmRecover = @convention(c) (UnsafeMutableRawPointer?, Int32, Int32) -> Int32
    typealias SndStrerror = @convention(c) (Int32) -> UnsafePointer<CChar>?

    struct Api: @unchecked Sendable {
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

    private static let loadedApi: Result<Api, LinuxAudioBackend.OpenFailure> = {
        let h: UnsafeMutableRawPointer
        do throws(LinuxAudioBackend.OpenFailure) {
            h = try LinuxAudioBackend.dlopenLibrary("libasound.so.2").get()
        } catch {
            return .failure(error)
        }
        do throws(LinuxAudioBackend.OpenFailure) {
            return .success(Api(
                openFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "snd_pcm_open"), to: SndPcmOpen.self),
                closeFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "snd_pcm_close"), to: SndPcmClose.self),
                setParamsFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "snd_pcm_set_params"), to: SndPcmSetParams.self),
                writeiFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "snd_pcm_writei"), to: SndPcmWritei.self),
                delayFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "snd_pcm_delay"), to: SndPcmDelay.self),
                dropFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "snd_pcm_drop"), to: SndPcmDrop.self),
                prepareFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "snd_pcm_prepare"), to: SndPcmPrepare.self),
                recoverFn: unsafeBitCast(try LinuxAudioBackend.requiredSymbol(h, "snd_pcm_recover"), to: SndPcmRecover.self),
                strerrorFn: dlsym(h, "snd_strerror").map { unsafeBitCast($0, to: SndStrerror.self) }
            ))
        } catch {
            dlclose(h)
            return .failure(error)
        }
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

    static func open(spec: ValidatedAudioSpec, api: Api? = nil) -> Result<AlsaAudioSink, LinuxAudioBackend.OpenFailure> {
        switch api.map(Result.success) ?? loadedApi {
        case .failure(let err):
            return .failure(err)
        case .success(let api):
            var h: UnsafeMutableRawPointer?
            let rc = "default".withCString { api.openFn(&h, $0, 0, 0) }
            guard rc >= 0, let pcm = h else {
                return .failure(.init(message: Self.formatError(api, rc)))
            }
            let fmt: Int32 = spec.format == .i16 ? 2 : 14
            let setRc = api.setParamsFn(pcm, fmt, 3, UInt32(spec.channels), spec.sampleRate, 1,
                                        UInt32((spec.targetLatencySeconds ?? 0.060) * 1_000_000))
            if setRc < 0 {
                _ = api.closeFn(pcm)
                return .failure(.init(message: Self.formatError(api, setRc)))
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
        let err = Int32(truncatingIfNeeded: rc)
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
