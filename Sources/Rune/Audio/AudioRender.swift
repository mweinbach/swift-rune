import Foundation

/// Callback for pull-mode output. The buffer contains zeroed interleaved samples, valid only for
/// the duration of this call. Return the number of complete frames produced. The sink may accept
/// fewer frames. Always render from the supplied frame index, including after a discontinuity.
public typealias AudioRenderCallback = @Sendable (UnsafeMutableBufferPointer<Float>, AudioRenderInfo) -> Int

public struct AudioRenderInfo: Sendable, Equatable {
    public let frameIndex: UInt64
    public let sampleRate: UInt32
    public let channels: UInt16
    public let latencyFrames: UInt64
    public let lastAcceptedFrames: Int
    public let discontinuity: Bool
    /// Timestamp for the first frame in the current render call.
    public var timestampDuration: Duration { AudioMachine.framesToDuration(frameIndex, sampleRate: sampleRate) }
    public var latencyDuration: Duration { AudioMachine.framesToDuration(latencyFrames, sampleRate: sampleRate) }
    public var timestamp: Double { AudioMachine.framesToSeconds(frameIndex, sampleRate: sampleRate) }
    public var latency: Double { AudioMachine.framesToSeconds(latencyFrames, sampleRate: sampleRate) }
}

extension AudioOutputSpec {
    public func targetLatency(_ duration: Duration) -> Self {
        targetLatency(MediaDuration.requestedSeconds(duration))
    }

    public func targetLatency(_ seconds: Double) -> Self {
        var spec = self
        spec.targetLatencySeconds = AudioRender.clampedLatency(seconds)
        return spec
    }

    public func negotiateFormat(_ negotiate: Bool) -> Self {
        var spec = self
        spec.negotiatesFormat = negotiate
        return spec
    }

    public func onRender(_ callback: @escaping AudioRenderCallback) -> Self {
        var spec = self
        spec.renderCallback = callback
        return spec
    }
}

internal struct AudioRenderState {
    private var frameIndex: UInt64 = 0
    private var lastAccepted = 0
    private var discontinuity = false

    func info(spec: ValidatedAudioSpec, latencyFrames: UInt64) -> AudioRenderInfo {
        .init(frameIndex: frameIndex, sampleRate: spec.sampleRate, channels: spec.channels,
              latencyFrames: latencyFrames, lastAcceptedFrames: lastAccepted, discontinuity: discontinuity)
    }

    mutating func commit(_ accepted: Int) {
        lastAccepted = max(0, accepted)
        if accepted > 0 {
            frameIndex += min(UInt64.max - frameIndex, UInt64(accepted))
            discontinuity = false
        }
    }

    mutating func markUnderrun() {
        lastAccepted = 0
        discontinuity = true
    }

    mutating func rollback(to heard: UInt64) {
        frameIndex = heard
        markUnderrun()
    }
}

internal enum AudioRender {
    static func clampedLatency(_ seconds: Double) -> Double {
        seconds.isNaN ? 0.010 : min(0.200, max(0.002, seconds))
    }

    static func quantumFrames(rate: UInt32, targetLatency: Double?, capacityFrames: Int) -> Int {
        guard let targetLatency else {
            return AudioPcmBuffer.quantumFrames(sampleRate: rate, capacityFrames: capacityFrames)
        }
        let latency = MediaDuration.durationFromSeconds(clampedLatency(targetLatency))
        let frames = AudioMachine.durationToFrames(latency / 2, sampleRate: rate)
        return Int(min(2_048, max(32, frames)))
    }

    static func encode(_ format: SampleFormat, samples: ArraySlice<Float>, gain: Float, into bytes: inout [UInt8]) {
        let volume = gain.isFinite ? min(max(0, gain), 1) : 0
        let size = format.bytesPerSample
        bytes.withUnsafeMutableBytes { raw in
            let count = min(samples.count, raw.count / size)
            if volume == 0 {
                raw.prefix(count * size).initializeMemory(as: UInt8.self, repeating: 0)
                return
            }
            for i in 0..<count {
                let value = samples[samples.startIndex + i]
                let scaled = value.isFinite ? value * volume : 0
                switch format {
                case .f32:
                    raw.storeBytes(of: scaled.bitPattern.littleEndian, toByteOffset: i * size, as: UInt32.self)
                case .i16:
                    let clamped = min(1, max(-1, scaled))
                    let quantized = Int16((clamped * Float(Int16.max)).rounded())
                    raw.storeBytes(of: quantized.littleEndian, toByteOffset: i * size, as: Int16.self)
                }
            }
        }
    }
}

private final class HeadlessAudio: @unchecked Sendable {
    static let shared = HeadlessAudio()
    static let overrideKey = "rune.headlessAudio"
    private let lock = NSLock()
    private var configured: Bool?
    func set(_ value: Bool) { lock.withLock { configured = value } }
    func current() -> Bool {
        if let scoped = RuneExecutionContext.locals[Self.overrideKey] as? Bool { return scoped }
        if let override = lock.withLock({ configured }) { return override }
        return HeadlessRun.current != nil || Credentials.isHeadlessRuntimeNoted || ToolingProcessArgs.isHeadless()
    }
}

/// Use a clocked silent output when running without a hardware device.
public func setHeadlessAudio(_ enabled: Bool) { HeadlessAudio.shared.set(enabled) }
public func isHeadlessAudio() -> Bool { HeadlessAudio.shared.current() }

@discardableResult
public func swapHeadlessAudioForThread(_ enabled: Bool?) -> Bool? {
    let previous = RuneExecutionContext.locals[HeadlessAudio.overrideKey] as? Bool
    if let enabled { RuneExecutionContext.locals[HeadlessAudio.overrideKey] = enabled }
    else { RuneExecutionContext.locals.removeObject(forKey: HeadlessAudio.overrideKey) }
    return previous
}

public func setHeadlessAudioForThread(_ enabled: Bool?) { swapHeadlessAudioForThread(enabled) }
