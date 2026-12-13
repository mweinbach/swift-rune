import CRuneVoice
import Foundation
#if os(Android)
import Android
#endif

/// Independent of RuneMotion.TrackId. Audio identifiers remain stable until a track is removed.
public struct AudioTrackID: Sendable, Hashable, RawRepresentable, CustomStringConvertible {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public var description: String { "track#\(rawValue)" }
}

public enum TrackRole: Sendable, Hashable {
    case dialogue, music, effects, reference, custom(UInt32)
}

public struct TrackConfig: Sendable, Equatable {
    public let role: TrackRole
    public fileprivate(set) var gain: Float
    public fileprivate(set) var pan: Float
    public fileprivate(set) var muted: Bool
    public fileprivate(set) var solo: Bool
    public fileprivate(set) var startFrame: UInt64

    public init(role: TrackRole = .dialogue, gain: Float = 1, pan: Float = 0,
                muted: Bool = false, solo: Bool = false, startFrame: UInt64 = 0) {
        self.role = role
        self.gain = gain.isFinite ? min(max(gain, 0), 4) : 1
        self.pan = pan.isFinite ? min(max(pan, -1), 1) : 0
        self.muted = muted
        self.solo = solo
        self.startFrame = startFrame
    }
}

/// Independent acquire/release controls let UI edits reach the next
/// mixer span without blocking an audio callback behind the caller.
public final class TrackHandle: @unchecked Sendable {
    public let id: AudioTrackID
    public let role: TrackRole
    private let controls: OpaquePointer

    internal init(_ id: AudioTrackID, _ config: TrackConfig) throws {
        guard let controls = rune_mixer_controls_new(
            config.gain.bitPattern, config.pan.bitPattern, config.muted ? 1 : 0, config.solo ? 1 : 0, config.startFrame
        ) else { throw MixerError.invalidConfig("Unable to allocate mixer controls") }
        self.id = id
        self.role = config.role
        self.controls = controls
    }

    deinit { rune_mixer_controls_dispose(controls) }

    public var gain: Float { Float(bitPattern: rune_mixer_gain(controls)) }
    public var pan: Float { Float(bitPattern: rune_mixer_pan(controls)) }
    public var isMuted: Bool { rune_mixer_muted(controls) != 0 }
    public var isSolo: Bool { rune_mixer_solo(controls) != 0 }
    public var startFrame: UInt64 { rune_mixer_start(controls) }

    public func setGain(_ gain: Float) {
        if gain.isFinite { rune_mixer_set_gain(controls, min(4, max(0, gain)).bitPattern) }
    }

    public func setPan(_ pan: Float) {
        if pan.isFinite { rune_mixer_set_pan(controls, min(1, max(-1, pan)).bitPattern) }
    }

    public func setMuted(_ muted: Bool) { rune_mixer_set_muted(controls, muted ? 1 : 0) }
    public func setSolo(_ solo: Bool) { rune_mixer_set_solo(controls, solo ? 1 : 0) }
    public func setStartFrame(_ frame: UInt64) { rune_mixer_set_start(controls, frame) }

    internal func apply(_ kind: MixerEventKind) {
        switch kind {
        case .setGain(let value): setGain(value)
        case .setPan(let value): setPan(value)
        case .setMute(let value): setMuted(value)
        case .setSolo(let value): setSolo(value)
        }
    }
}

internal struct MixerTrack: Sendable {
    let handle: TrackHandle
    let source: any PcmWindowSource
    let channels: Int
    var smoothedGain: Float?

    mutating func mix(startFrame: UInt64, count: Int, soloing: Bool, config: MixerConfig,
                      scratch: inout [Float], output: UnsafeMutableBufferPointer<Float>) throws {
        let muted = handle.isMuted, solo = handle.isSolo
        let audible = soloing ? solo && (config.soloMode == .soloOverridesMute || !muted)
                              : !muted
        let target = audible ? handle.gain : 0
        let previous = smoothedGain ?? target
        let ramp = config.rampFrames
        guard target != 0 || (previous != 0 && ramp > 0) else {
            smoothedGain = 0
            return
        }
        func advance(_ current: Float, _ frames: Int) -> Float {
            guard ramp > 0, current != target else { return target }
            let step = (target - current) / Float(ramp)
            let moved = current + step * Float(frames)
            return step > 0 ? min(moved, target) : max(moved, target)
        }
        let trackStart = handle.startFrame
        let skip = startFrame >= trackStart ? 0 : Int(min(UInt64(count), trackStart - startFrame))
        let offset = startFrame > trackStart ? startFrame - trackStart : 0
        let total = source.totalFrames
        guard skip < count, offset < total else {
            smoothedGain = advance(previous, count)
            return
        }
        let wanted = Int(min(total - offset, UInt64(count - skip)))
        let n: Int
        do {
            n = try scratch.withUnsafeMutableBufferPointer { buf in
                let window = UnsafeMutableBufferPointer(rebasing: buf.prefix(wanted * channels))
                let received = try source.readWindow(startFrame: offset, into: window)
                return min(max(received, 0), wanted)
            }
        } catch {
            throw MixerError.source(error as? ScrubError ?? .source(String(describing: error)))
        }
        let pan = handle.pan, halfPi = Float(Double.pi / 2)
        let left: Float = pan > 0 ? sin((1 - pan) * halfPi) : 1
        let right: Float = pan < 0 ? sin((1 + pan) * halfPi) : 1
        let increment = ramp > 0 ? (target - previous) / Float(ramp) : 0
        var gain = advance(previous, skip)
        let dstChannels = Int(config.channels)
        for frame in 0..<n {
            if gain != target {
                if increment > 0 { gain = min(gain + increment, target) }
                else if increment < 0 { gain = max(gain + increment, target) }
                else { gain = target }
            }
            let src = frame * channels
            let dst = (frame + skip) * dstChannels
            func sample(_ index: Int) -> Float {
                let value = scratch[src + index]
                return value.isFinite ? value : 0
            }
            if dstChannels == 2 {
                output[dst] += sample(0) * gain * left
                output[dst + 1] += sample(channels == 1 ? 0 : 1) * gain * right
            } else if dstChannels == 1 {
                var sum: Float = 0
                for i in 0..<channels { sum += sample(i) }
                output[dst] += sum / Float(channels) * gain
            } else if channels == 1 {
                let value = sample(0) * gain
                for i in 0..<dstChannels { output[dst + i] += value }
            } else {
                for i in 0..<min(channels, dstChannels) { output[dst + i] += sample(i) * gain }
            }
        }
        smoothedGain = advance(gain, count - skip - n)
    }
}
