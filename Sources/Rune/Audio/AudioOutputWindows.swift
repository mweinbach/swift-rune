#if os(Windows) && canImport(CRuneMedia)
import CRuneMedia
import Foundation

/// WASAPI owns the endpoint and event on the creating worker. A default-device notification or
/// invalidated stream requests a rebind, preserving unplayed client PCM where the format allows.
internal final class WindowsAudioSink: AudioSinkDevice, @unchecked Sendable {
    private let handle: OpaquePointer
    private let stride: Int
    let deviceFormat: (sampleRate: UInt32, channels: UInt16)?
    let backend = AudioBackend.wasapi

    init(_ spec: ValidatedAudioSpec, video: Bool = false, status: UnsafeMutablePointer<UInt32>? = nil) throws(AudioOutputError) {
        var rate = spec.sampleRate
        var channels = spec.channels
        var message = [CChar](repeating: 0, count: 256)
        let capacity = message.count
        let ms = UInt32((spec.targetLatencySeconds ?? 0.040) * 1000)
        let output = video
            ? rune_wasapi_open_video_checked(rate, channels, &message, capacity, status)
            : rune_wasapi_open(&rate, &channels, spec.format == .f32 ? 1 : 0,
                               spec.negotiatesFormat ? 1 : 0, ms, &message, capacity)
        guard let opened = output else {
            throw .openFailed(message.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
        }
        handle = opened
        stride = spec.format.frameBytes(channels: channels)
        deviceFormat = (rate, channels)
    }

    static func video(_ spec: ValidatedAudioSpec) throws -> WindowsAudioSink {
        var status: UInt32 = 0
        do { return try WindowsAudioSink(spec, video: true, status: &status) }
        catch {
            let kind = WasapiErrorKind(hresult: status)
            if kind.requiresRebind { throw kind }
            throw error
        }
    }

    var failureKind: WasapiErrorKind { WasapiErrorKind(hresult: rune_wasapi_last_status(handle)) }
    var changed: Bool { rune_wasapi_output_changed(handle) != 0 }
    func waitForBuffer(_ wake: WindowsEndpointWake) -> WindowsEndpointWake.Result {
        wake.wait(WindowsEndpointRecovery.activeWait, output: handle)
    }

    deinit { rune_wasapi_close(handle) }

    private func frames(_ result: Int32) -> Result<Int, AudioSinkError> {
        if result >= 0 { return .success(Int(result)) }
        let reason = String(cString: rune_wasapi_error(handle))
        return .failure(result == -2 ? .rebind(reason) : .lost(reason))
    }

    func availableFrames() -> Result<Int?, AudioSinkError> {
        frames(rune_wasapi_available(handle)).map { Optional($0) }
    }

    func write(_ pcm: UnsafeBufferPointer<UInt8>) -> Result<Int, AudioSinkError> {
        if pcm.isEmpty { return .success(0) }
        guard AudioHardwareBuffers.byteCount(frames: pcm.count / stride, stride: stride, capacity: pcm.count) == pcm.count else {
            return .failure(.lost("Unaligned WASAPI buffer"))
        }
        return frames(rune_wasapi_write(handle, pcm.baseAddress, pcm.count))
    }

    func fadeOutAndStop() { rune_wasapi_fade_and_stop(handle) }

    /// Predict when the next packet reaches the speakers. GetPosition's
    /// timestamp uses 100 ns units independently of QueryPerformanceCounter.
    func videoWait(rate: Double, padding: UInt32, written: UInt64, bias: Double) -> Double {
        var time = RuneWasapiTiming()
        let sampled = rune_wasapi_timing(handle, &time) != 0
        return VideoPlayout.heardWait(latency: time.latency, padding: padding, rate: rate, bias: bias,
                                      written: written,
                                      reading: sampled ? (time.position, time.frequency, time.qpc100ns) : nil,
                                      qpc: sampled ? (time.now, time.qpc_frequency) : nil)
    }

    func latencyFrames() -> Result<UInt64, AudioSinkError> { frames(rune_wasapi_latency(handle)).map { UInt64($0) } }
    func flush() -> Result<Void, AudioSinkError> { frames(rune_wasapi_flush(handle)).map { _ in () } }
    var paceSeconds: Double { rune_wasapi_full(handle) == 0 ? 0 : 0.001 }
}
#endif
