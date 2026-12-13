import Foundation
#if os(Android)
import Android
#endif

/// J and L accelerate in powers of two. Reversing direction always starts at unit speed.
public enum ShuttleRate: Int, CaseIterable, Sendable, Comparable, CustomStringConvertible {
    case rev8x = -8, rev4x = -4, rev2x = -2, rev1x = -1, paused = 0
    case fwd1x = 1, fwd2x = 2, fwd4x = 4, fwd8x = 8

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public var speedMultiplier: Int { rawValue }
    public var speedF64: Double { Double(rawValue) }
    public var isAudible: Bool { !isPaused && !isMutedShuttle }
    public var isMutedShuttle: Bool { abs(rawValue) > 2 }
    public var isPitchPreserved: Bool { abs(rawValue) == 2 }
    public var isReverse: Bool { rawValue < 0 }
    public var isForward: Bool { rawValue > 0 }
    public var isPaused: Bool { self == .paused }
    public func stepJ() -> Self { Self(rawValue: max(-8, min(-1, rawValue * 2)))! }
    public func stepL() -> Self { Self(rawValue: min(8, max(1, rawValue * 2)))! }
    public var description: String {
        (isForward ? "+" : "") + String(rawValue) + "x" + (isMutedShuttle ? " (muted)" : "")
    }
}

public enum ShuttleState: Sendable, Equatable {
    case paused(positionFrames: Double)
    case shuttling(rate: ShuttleRate, positionFrames: Double)
    case frameBlip(targetFrame: UInt64, blipStartFrame: UInt64, blipLenFrames: Int, emittedFrames: Int, direction: Int)

    public var positionFrames: Double {
        switch self {
        case .paused(let pos), .shuttling(_, let pos): pos
        case .frameBlip(let target, _, _, _, _): Double(target)
        }
    }
    public var rate: ShuttleRate {
        if case .shuttling(let rate, _) = self { return rate }
        return .paused
    }
    public var isAudible: Bool {
        if case .frameBlip(_, _, let length, let emitted, _) = self { return emitted < length }
        return rate.isAudible
    }
    public var isPaused: Bool { if case .paused = self { return true }; return false }
    public var isFrameBlip: Bool { if case .frameBlip = self { return true }; return false }
}

public enum ShuttleEvent: Sendable, Equatable {
    case pressJ, pressK, pressL, stepBackFrame, stepForwardFrame
    case setRate(ShuttleRate)
    case seekFrame(UInt64)
    case scrubVideoFrame(FrameIndex)
}

public enum ShuttleEffect: Sendable, Equatable {
    case declickRamp
    case prefetch(frame: UInt64, reverse: Bool)
    case reachedBoundary
}

public typealias ShuttleEffects = [ShuttleEffect]

public struct ShuttleConfig: Sendable, Equatable {
    public let sampleRate: UInt32
    public let channels: UInt16
    public let totalFrames: UInt64
    public let rationalFrameRate: FrameRate
    public let declickLen: Int
    public let olaWindowLen: Int
    fileprivate let blipMin: Int
    fileprivate let blipMax: Int

    public init(sampleRate: UInt32, channels: UInt16, totalFrames: UInt64, frameRate: FrameRate = .fps24,
                declickFrames: Int? = nil, blipMinFrames: Int? = nil, blipMaxFrames: Int? = nil,
                olaWindowFrames: Int = 1_024) throws {
        try validateScrubFormat(sampleRate, channels)
        self.sampleRate = sampleRate
        self.channels = channels
        self.totalFrames = totalFrames
        rationalFrameRate = frameRate
        declickLen = max(0, min(2_048, declickFrames ?? Int(sampleRate) * 4 / 1_000))
        blipMin = max(16, min(16_384, blipMinFrames ?? Int(sampleRate) * 25 / 1_000))
        blipMax = max(blipMin, min(16_384, blipMaxFrames ?? Int(sampleRate) * 50 / 1_000))
        olaWindowLen = max(64, min(4_096, olaWindowFrames)) & ~1
    }

    public static func stereo48k(totalFrames: UInt64) -> Self {
        // The constant sample rate and channel count are valid for all lengths.
        try! Self(sampleRate: 48_000, channels: 2, totalFrames: totalFrames)
    }

    private var samplesPerPeriod: UInt64 { UInt64(sampleRate) * UInt64(rationalFrameRate.den) }
    public var videoFramePcmLen: Int {
        max(1, Int(clamping: samplesPerPeriod / UInt64(rationalFrameRate.num)))
    }

    /// Full-width arithmetic keeps NTSC conversions exact on long timelines.
    public func videoFrameToPcm(_ frame: FrameIndex) -> UInt64 {
        let product = UInt64(clamping: frame.rawValue).multipliedFullWidth(by: samplesPerPeriod)
        let divisor = UInt64(rationalFrameRate.num)
        guard product.high < divisor else { return totalFrames }
        return min(totalFrames, divisor.dividingFullWidth(product).quotient)
    }

    public func pcmToVideoFrame(_ pcm: UInt64) -> FrameIndex {
        let product = pcm.multipliedFullWidth(by: UInt64(rationalFrameRate.num))
        guard product.high < samplesPerPeriod else { return FrameIndex(.max) }
        return FrameIndex(Int64(clamping: samplesPerPeriod.dividingFullWidth(product).quotient))
    }

    fileprivate func clamp(_ value: Double) -> UInt64 {
        guard value.isFinite, value > 0 else { return 0 }
        return value >= Double(totalFrames) ? totalFrames : UInt64(value)
    }
}

/// Pure transition function. A host can schedule prefetching separately from rendering.
@discardableResult
public func stepShuttle(_ state: inout ShuttleState, event: ShuttleEvent, config: ShuttleConfig) -> ShuttleEffects {
    let total = config.totalFrames
    let raw = state.positionFrames
    let position = raw.isFinite ? max(0, min(raw, Double(total))) : 0
    let next: ShuttleRate
    switch event {
    case .pressJ: next = state.rate.stepJ()
    case .pressK: next = .paused
    case .pressL: next = state.rate.stepL()
    case .setRate(let rate): next = rate
    case .seekFrame(let frame):
        let target = min(frame, total)
        let rate = state.rate
        state = rate.isPaused ? .paused(positionFrames: Double(target))
            : .shuttling(rate: rate, positionFrames: Double(target))
        return [.declickRamp, .prefetch(frame: target, reverse: rate.isReverse)]
    case .stepForwardFrame, .stepBackFrame, .scrubVideoFrame:
        guard total > 0 else {
            state = .paused(positionFrames: 0)
            return [.reachedBoundary]
        }
        let current = config.pcmToVideoFrame(config.clamp(position.rounded()))
        let target: UInt64
        let reverse: Bool
        if case .scrubVideoFrame(let frame) = event {
            target = config.videoFrameToPcm(frame)
            reverse = Double(target) < position
        } else {
            reverse = event == .stepBackFrame
            target = config.videoFrameToPcm(current.saturatingAdd(reverse ? -1 : 1))
        }
        let length = min(Int(clamping: total), max(config.blipMin, min(config.blipMax, config.videoFramePcmLen)))
        let start = min(target, total - UInt64(length))
        state = .frameBlip(targetFrame: target, blipStartFrame: start, blipLenFrames: length,
                           emittedFrames: 0, direction: reverse ? -1 : 1)
        return [.declickRamp, .prefetch(frame: start, reverse: reverse)]
    }
    let blocked = (next.isForward && position >= Double(total)) || (next.isReverse && position <= 0)
    if next.isPaused || blocked {
        var effects: ShuttleEffects = state.isPaused ? [] : [.declickRamp]
        if blocked { effects.append(.reachedBoundary) }
        state = .paused(positionFrames: position)
        return effects
    }
    var effects: ShuttleEffects = next == state.rate ? [] : [.declickRamp]
    state = .shuttling(rate: next, positionFrames: position)
    effects.append(.prefetch(frame: config.clamp(position), reverse: next.isReverse))
    return effects
}

/// Single-owner PCM transport with bounded source reads. Grain state survives
/// audio-buffer boundaries until a seek, speed change or timeline endpoint.
public final class ShuttleTransport {
    public let config: ShuttleConfig
    public private(set) var state: ShuttleState = .paused(positionFrames: 0)
    public var rate: ShuttleRate { state.rate }
    public var positionFrames: Double { state.positionFrames }
    public var currentVideoFrame: FrameIndex { config.pcmToVideoFrame(config.clamp(positionFrames)) }

    private let ch: Int
    private var scratch: [Float]
    private var last: [Float]
    private var rampFrom: [Float]
    private var ramp = 0
    private let window: [Float]
    private var grain: [Float]
    private var tail: [Float]
    private var grainPos = 0
    private var primed = false

    public init(config: ShuttleConfig) {
        self.config = config
        ch = Int(config.channels)
        let width = config.olaWindowLen
        scratch = [Float](repeating: 0, count: max(4_096, width + 256) * ch)
        last = [Float](repeating: 0, count: ch)
        rampFrom = [Float](repeating: 0, count: ch)
        grain = [Float](repeating: 0, count: width * ch)
        tail = [Float](repeating: 0, count: width / 2 * ch)
        window = (0..<width).map { 0.5 * (1 - cos(2 * Float(Double.pi) * Float($0) / Float(width))) }
    }

    @discardableResult
    public func handleEvent(_ event: ShuttleEvent) -> ShuttleEffects {
        let old = rate
        let effects = stepShuttle(&state, event: event, config: config)
        if effects.contains(.declickRamp) { armRamp() }
        if case .seekFrame = event { primed = false }
        if rate != old || !rate.isPitchPreserved { primed = false }
        return effects
    }

    private func armRamp() {
        ramp = config.declickLen
        for c in 0..<ch { rampFrom[c] = last[c] }
    }

    private func fade(_ dst: UnsafeMutableBufferPointer<Float>, at frame: Int) {
        let mix: Float
        if ramp > 0 {
            let t = Float(config.declickLen - ramp + 1) / Float(config.declickLen)
            mix = 0.5 * (1 - cos(Float(Double.pi) * t))
        } else {
            mix = 1
        }
        for c in 0..<ch {
            let index = frame * ch + c
            let value = rampFrom[c] * (1 - mix) + dst[index] * mix
            last[c] = value.isFinite ? value : 0
            dst[index] = last[c]
        }
        if ramp > 0 { ramp -= 1 }
    }

    /// Fill the scratch window, preserving silence at boundaries and after short source reads.
    private func read(_ source: any PcmWindowSource, start: UInt64, frames: Int, padding: Int = 0) throws {
        let count = min(frames - padding, Int(clamping: config.totalFrames - start))
        for i in 0..<(frames * ch) { scratch[i] = 0 }
        guard count > 0 else { return }
        let first = padding * ch
        let read = try scratch.withUnsafeMutableBufferPointer { buffer in
            try source.readWindow(startFrame: start, into: .init(rebasing: buffer[first..<(first + count * ch)]))
        }
        let end = first + min(count, max(0, read)) * ch
        for i in first..<(first + count * ch) where i >= end || !scratch[i].isFinite { scratch[i] = 0 }
    }

    /// WSOLA aligns the next grain to the previous tail on channel zero and applies the
    /// same lag to all channels, preserving their relative phase.
    private func loadGrain(_ source: any PcmWindowSource, at anchor: UInt64, reverse: Bool) throws {
        let width = config.olaWindowLen
        let half = width / 2
        let search = primed ? min(128, half / 4) : 0
        let back = search + (reverse ? width - 1 : 0)
        let pad = max(0, back - Int(clamping: anchor))
        try read(source, start: anchor - UInt64(back - pad), frames: width + 2 * search, padding: pad)
        for i in tail.indices { tail[i] = primed ? grain[half * ch + i] : 0 }
        var best = search
        var bestScore = -Float.infinity
        // Correlation uses the first channel of both overlapping grains.
        var referenceEnergy: Float = 0
        if primed {
            for i in stride(from: 0, to: tail.count, by: ch) { referenceEnergy += tail[i] * tail[i] }
        }
        if referenceEnergy > 1e-10 {
            for lag in 0...(search * 2) {
                var dot: Float = 0, energy: Float = 0
                for i in stride(from: 0, to: half, by: max(1, half / 64)) {
                    let sample = scratch[(lag + (reverse ? width - 1 - i : i)) * ch]
                    dot += sample * tail[i * ch]
                    energy += sample * sample
                }
                let score = energy > 1e-10 ? dot / sqrt(energy) : 0
                if score > bestScore { best = lag; bestScore = score }
            }
        }
        for i in 0..<width {
            let offset = (best + (reverse ? width - 1 - i : i)) * ch
            for c in 0..<ch { grain[i * ch + c] = scratch[offset + c] }
        }
        grainPos = 0
        primed = true
    }

    @discardableResult
    public func render(_ source: any PcmWindowSource, into dst: inout [Float]) throws -> Int {
        try dst.withUnsafeMutableBufferPointer { try render(source, into: $0) }
    }

    /// Renders directly into the interleaved buffer supplied by an audio callback.
    @discardableResult
    public func render(_ source: any PcmWindowSource, into dst: UnsafeMutableBufferPointer<Float>) throws -> Int {
        guard source.channels == config.channels, source.sampleRate == config.sampleRate,
              dst.count.isMultiple(of: ch) else { throw ScrubError.invalidFormat("Mismatched shuttle PCM format") }
        let frames = dst.count / ch
        var written = 0
        while written < frames {
            let remaining = min(4_096, frames - written)
            let count: Int
            switch state {
            case .paused:
                count = remaining
                for i in (written * ch)..<((written + count) * ch) { dst[i] = 0 }
                for i in written..<(written + count) { fade(dst, at: i) }
            case let .frameBlip(target, start, length, emitted, direction):
                count = min(remaining, length - emitted)
                let offset = direction > 0 ? emitted : length - emitted - count
                try read(source, start: start + UInt64(offset), frames: count)
                for i in 0..<count {
                    let gain = 0.5 * (1 - cos(2 * Float(Double.pi) * (Float(emitted + i) + 0.5) / Float(length)))
                    let from = (direction > 0 ? i : count - i - 1) * ch
                    for c in 0..<ch { dst[(written + i) * ch + c] = scratch[from + c] * gain }
                    fade(dst, at: written + i)
                }
                state = emitted + count == length ? .paused(positionFrames: Double(target))
                    : .frameBlip(targetFrame: target, blipStartFrame: start, blipLenFrames: length,
                                 emittedFrames: emitted + count, direction: direction)
            case let .shuttling(rate, position):
                let pos = config.clamp(position)
                let available = rate.isReverse ? pos : config.totalFrames - pos
                let speed = UInt64(abs(rate.rawValue))
                let limit = available / speed + (available % speed == 0 ? 0 : 1)
                let chunk = min(remaining, Int(clamping: limit))
                if rate.isMutedShuttle {
                    count = frames - written
                    for i in (written * ch)..<((written + count) * ch) { dst[i] = 0 }
                } else if rate.isPitchPreserved && limit > 0 {
                    let half = config.olaWindowLen / 2
                    if !primed || grainPos >= half { try loadGrain(source, at: pos, reverse: rate.isReverse) }
                    // The last overlap still contributes valid PCM after the
                    // 2x timeline cursor reaches the edge. Finish this step
                    // using the padded grain, then declick to silence.
                    count = min(remaining, half - grainPos)
                    for i in 0..<count {
                        let index = grainPos + i
                        for c in 0..<ch {
                            let offset = index * ch + c
                            dst[(written + i) * ch + c] = tail[offset] * window[index + half] + grain[offset] * window[index]
                        }
                    }
                    grainPos += count
                } else {
                    count = chunk
                    try read(source, start: rate.isReverse ? pos - UInt64(count) : pos, frames: count)
                    for i in 0..<count {
                        let from = (rate.isReverse ? count - i - 1 : i) * ch
                        for c in 0..<ch { dst[(written + i) * ch + c] = scratch[from + c] }
                    }
                }
                for i in written..<(written + count) { fade(dst, at: i) }
                if UInt64(count) >= limit {
                    state = .paused(positionFrames: rate.isReverse ? 0 : Double(config.totalFrames))
                    primed = false
                    grainPos = 0
                    if !rate.isMutedShuttle { armRamp() }
                } else {
                    state = .shuttling(rate: rate, positionFrames: position + Double(count) * rate.speedF64)
                }
            }
            written += count
        }
        return frames
    }
}
