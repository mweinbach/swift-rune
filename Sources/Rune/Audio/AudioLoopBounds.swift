import Foundation

/// A nonempty playable section and an optional nested loop, measured in source PCM frames.
/// Playback before the loop includes the intro. Seeking beyond the loop plays the outro once.
public struct AudioLoopBounds: Sendable, Equatable {
    public var playableRange: Range<UInt64>?
    public var loopRange: Range<UInt64>?

    public init(playableRange: Range<UInt64>? = nil, loopRange: Range<UInt64>? = nil) {
        self.playableRange = playableRange
        self.loopRange = loopRange
    }

    public func validate(totalFrames: UInt64) throws -> (playable: Range<UInt64>, loop: Range<UInt64>) {
        let playable = playableRange ?? 0..<totalFrames
        guard !playable.isEmpty, playable.upperBound <= totalFrames else {
            throw AudioClipError.invalidRange("The playable range must be nonempty and within the clip")
        }
        let loop = loopRange ?? playable
        guard !loop.isEmpty, loop.lowerBound >= playable.lowerBound, loop.upperBound <= playable.upperBound else {
            throw AudioClipError.invalidRange("The loop must be nonempty and within the playable range")
        }
        return (playable, loop)
    }
}

private struct AudioClipSegment: Sendable {
    var start: UInt64
    var offset: UInt64
    var rate: UInt32
    var playable: Range<UInt64>
    var loop: Range<UInt64>
    var looping: Bool
    var baseLoops: UInt64

    /// Rational interpolation avoids cumulative drift, even for long-running one-frame loops.
    func sourcePosition(_ frame: UInt64, clipRate: UInt32) -> (step: UInt64, fraction: Float) {
        let elapsed = frame - min(frame, start)
        guard rate > 0, rate != clipRate else { return (elapsed, 0) }
        let product = elapsed.multipliedFullWidth(by: UInt64(clipRate))
        let divisor = UInt64(rate)
        // Reduce only the high word when the integer offset saturates. The low remainder
        // still controls interpolation on the final representable step.
        let overflow = product.high >= divisor
        let high = overflow ? product.high % divisor : product.high
        let (whole, remainder) = divisor.dividingFullWidth((high: high, low: product.low))
        return (overflow ? .max : whole, Float(remainder) / Float(rate))
    }

    func map(_ step: UInt64) -> (frame: UInt64, loops: UInt64)? {
        if looping, offset < loop.upperBound {
            let intro = loop.upperBound - offset
            guard step >= intro else { return (offset + step, baseLoops) }
            let length = loop.upperBound - loop.lowerBound
            let (complete, inside) = (step - intro).quotientAndRemainder(dividingBy: length)
            let wraps = complete == .max ? UInt64.max : complete + 1
            return (loop.lowerBound + inside, baseLoops + min(UInt64.max - baseLoops, wraps))
        }
        guard offset < playable.upperBound, step < playable.upperBound - offset else { return nil }
        return (offset + step, baseLoops)
    }

    func position(_ frame: UInt64, rate: UInt32) -> (frame: UInt64, loops: UInt64) {
        map(sourcePosition(frame, clipRate: rate).step) ?? (playable.upperBound, baseLoops)
    }
}

/// Keep the old mapping for the samples already queued on the device. Rebase control edits at the
/// accepted cursor and retire each old segment only when the listener has heard its last sample.
internal struct AudioPlaybackCursor: Sendable {
    private let clipRate: UInt32
    private let totalFrames: UInt64
    private var segments: [AudioClipSegment] = []
    private var awaitingFlush = false
    private(set) var bounds = AudioLoopBounds()

    init(clip: AudioClip, outputRate: UInt32) {
        clipRate = clip.sampleRate
        totalFrames = clip.totalFrames
        segments.reserveCapacity(8)
        segments.append(.init(start: 0, offset: 0, rate: outputRate, playable: 0..<totalFrames,
                              loop: 0..<totalFrames, looping: false, baseLoops: 0))
    }

    private var latest: AudioClipSegment { segments[segments.count - 1] }
    var playableRange: Range<UInt64> { latest.playable }
    var loopRange: Range<UInt64> { latest.loop }
    var isLooping: Bool { latest.looping }

    private func index(at frame: UInt64) -> Int {
        var i = segments.count - 1
        while i > 0 && segments[i].start > frame { i -= 1 }
        return i
    }

    func position(at heard: UInt64) -> (frame: UInt64, loops: UInt64) {
        let frame = awaitingFlush ? 0 : heard
        return segments[index(at: frame)].position(frame, rate: clipRate)
    }

    mutating func reset(to frame: UInt64, outputRate: UInt32, awaitingFlush: Bool,
                        looping: Bool? = nil, loops: UInt64 = 0) {
        var first = latest
        first.start = 0
        first.offset = min(max(frame, first.playable.lowerBound), first.playable.upperBound)
        first.rate = outputRate
        first.looping = looping ?? first.looping
        first.baseLoops = loops
        segments.removeAll(keepingCapacity: true)
        segments.append(first)
        self.awaitingFlush = awaitingFlush
    }

    private mutating func append(_ segment: AudioClipSegment, heard: UInt64) {
        let retire = index(at: heard)
        if retire > 0 { segments.removeFirst(retire) }
        if latest.start == segment.start { segments[segments.count - 1] = segment }
        else {
            if segments.count == 8 { segments.removeFirst() }
            segments.append(segment)
        }
    }

    private func nextSegment(at accepted: UInt64) -> AudioClipSegment {
        var current = latest
        let start = max(accepted, current.start)
        let (position, loops) = current.position(start, rate: clipRate)
        current.start = start
        current.offset = position
        current.baseLoops = loops
        return current
    }

    mutating func setLooping(_ value: Bool, at pos: AudioPosition) {
        guard value != isLooping else { return }
        var next = nextSegment(at: pos.acceptedFrames)
        next.looping = value
        append(next, heard: pos.heardFrames)
    }

    mutating func setBounds(_ bounds: AudioLoopBounds, at pos: AudioPosition) throws {
        let resolved = try bounds.validate(totalFrames: totalFrames)
        var next = nextSegment(at: pos.acceptedFrames)
        let beforeEnd = next.offset < next.loop.upperBound
        if !resolved.playable.contains(next.offset) { next.offset = resolved.playable.lowerBound }
        else if next.looping, beforeEnd, next.offset >= resolved.loop.upperBound {
            next.offset = resolved.loop.lowerBound
        }
        self.bounds = bounds
        next.playable = resolved.playable
        next.loop = resolved.loop
        append(next, heard: pos.heardFrames)
    }

    mutating func render(_ clip: AudioClip, into dst: UnsafeMutableBufferPointer<Float>,
                         info: AudioRenderInfo) -> (frames: Int, eof: Bool) {
        let ch = Int(info.channels)
        guard ch > 0, dst.count >= ch else { return (0, false) }
        let count = dst.count / ch
        let start = info.frameIndex
        if awaitingFlush {
            guard start == 0 else { return (0, false) }
            awaitingFlush = false
        }
        let current = segments[index(at: start)]
        let outputRate = max(info.sampleRate, 1)
        if current.rate != outputRate {
            var updated = latest
            let (frame, loops) = current.position(start, rate: clipRate)
            updated.start = start
            updated.rate = outputRate
            updated.offset = frame
            updated.baseLoops = loops
            segments.removeAll(keepingCapacity: true)
            segments.append(updated)
        }
        let inputChannels = Int(clip.channels)
        let written = clip.samples.withUnsafeBufferPointer { samples in
            // Direct channel adaptation must preserve the source bits at exact sample
            // positions and on the tail frame, where no second sample exists.
            func adapt(_ a: Int, into offset: Int, interpolating b: Int? = nil, fraction: Float = 0) {
                func value(_ c: Int) -> Float {
                    let sample = samples[a + c]
                    guard let b else { return sample }
                    return sample + (samples[b + c] - sample) * fraction
                }
                if inputChannels == 1 {
                    let mono = value(0)
                    for c in 0..<ch { dst[offset + c] = mono }
                } else if ch == 1 {
                    var sum: Float = -0.0
                    for c in 0..<inputChannels { sum += value(c) }
                    dst[offset] = sum / Float(inputChannels)
                } else {
                    for c in 0..<ch { dst[offset + c] = c < inputChannels ? value(c) : 0 }
                }
            }
            var n = 0
            while n < count {
                let frame = start + min(UInt64.max - start, UInt64(n))
                let i = index(at: frame)
                let segment = segments[i]
                let (step, fraction) = segment.sourcePosition(frame, clipRate: clipRate)
                guard let first = segment.map(step)?.frame else { break }
                let a = Int(first) * inputChannels
                let offset = n * ch
                if segment.rate == clipRate {
                    let end = segment.looping && first < segment.loop.upperBound
                        ? segment.loop.upperBound : segment.playable.upperBound
                    var available = min(count - n, Int(end - first))
                    if i + 1 < segments.count {
                        available = min(available, Int(clamping: segments[i + 1].start - frame))
                    }
                    guard available > 0 else { break }
                    if ch == inputChannels {
                        dst.baseAddress!.advanced(by: offset).update(
                            from: samples.baseAddress!.advanced(by: a), count: available * ch)
                    } else {
                        for j in 0..<available {
                            adapt(a + j * inputChannels, into: offset + j * ch)
                        }
                    }
                    n += available
                    continue
                }
                if fraction > 0, let second = segment.map(step == .max ? .max : step + 1)?.frame {
                    adapt(a, into: offset, interpolating: Int(second) * inputChannels, fraction: fraction)
                } else {
                    adapt(a, into: offset)
                }
                n += 1
            }
            return n
        }
        // A short final block still needs to be accepted by the device before requesting drain.
        return (written, written == 0)
    }
}
