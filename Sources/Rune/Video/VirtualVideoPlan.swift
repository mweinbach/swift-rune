/// The headless reader decodes at the largest visible size requested so
/// far. Shrinking a clip never replaces an otherwise usable stream.
struct VideoDrawnCap: Sendable, Equatable {
    private(set) var maxSide: UInt32?

    static func requestedMaxSide(natural: SIMD2<UInt32>, drawnPixels: SIMD2<UInt32>?) -> UInt32 {
        let largest = max(1, natural.x, natural.y)
        guard let drawnPixels, drawnPixels.x > 0, drawnPixels.y > 0 else { return largest }
        return min(max(drawnPixels.x, drawnPixels.y), largest)
    }

    mutating func resolve(natural: SIMD2<UInt32>, drawnPixels: SIMD2<UInt32>?) -> (size: SIMD2<UInt32>, changed: Bool) {
        let requested = Self.requestedMaxSide(natural: natural, drawnPixels: drawnPixels)
        let changed = requested > (maxSide ?? 0)
        if changed { maxSide = requested }
        let size = LinearMipGenerator.scaledDimensions(width: natural.x, height: natural.y, maxPx: maxSide ?? requested)
        return (SIMD2(size.0, size.1), changed)
    }
}

struct TimedVideoSample<Frame> {
    let pts: Double
    let end: Double?
    let frame: Frame

    func covers(_ target: Double) -> Bool {
        pts <= target + virtualTimeTolerance && end.map { target < $0 - virtualTimeTolerance } == true
    }
}

/// Greater than decoder timebase rounding, much smaller than one frame.
private let virtualTimeTolerance = 1e-4

protocol VirtualVideoStream {
    associatedtype Frame
    mutating func nextSample() throws -> TimedVideoSample<Frame>?
}

enum VirtualVideoError: Error, CustomStringConvertible {
    case noFrames
    var description: String { "video reader produced no frames" }
}

/// Holds one landed sample and at most one lookahead. Real sample times
/// determine the visible frame, including during long holds in VFR clips.
struct VirtualVideoDecoder<Stream: VirtualVideoStream> {
    typealias Sample = TimedVideoSample<Stream.Frame>
    typealias Open = (_ start: Double, _ dimensions: SIMD2<UInt32>) throws -> Stream

    private var stream: Stream?
    private var current: Sample?
    private var next: Sample?
    private var atEnd = false
    private(set) var cap = VideoDrawnCap()

    mutating func resetStream() {
        stream = nil
        current = nil
        next = nil
        atEnd = false
    }

    mutating func decode(
        natural: SIMD2<UInt32>, at time: Double, frameStep: Double,
        drawnPixels: SIMD2<UInt32>?, open: Open
    ) throws -> Sample {
        let target = time.isFinite ? max(0, time) : 0
        let step = frameStep.isFinite && frameStep > 0 ? frameStep : VIDEO_DEFAULT_FRAME
        let resolved = cap.resolve(natural: natural, drawnPixels: drawnPixels)
        if resolved.changed { resetStream() }
        if needsSeek(target: target, step: step) {
            try seek(target: target, step: step, size: resolved.size, open: open)
        }
        try advance(to: target)
        guard let current else { throw VirtualVideoError.noFrames }
        return current
    }

    private func needsSeek(target: Double, step: Double) -> Bool {
        guard stream != nil, let current else { return true }
        if target < current.pts - virtualTimeTolerance { return true }
        if atEnd { return false }
        return target - (current.end ?? (current.pts + step)) > step * 12
    }

    private mutating func seek(target: Double, step: Double, size: SIMD2<UInt32>, open: Open) throws {
        // A seek can skip over a sample that lasts much longer than the
        // nominal step. Back up twice, then start at the beginning.
        for offset in [step * 0.5, step * 2, target] {
            let start = max(0, target - offset)
            resetStream()
            stream = try open(start, size)
            current = try read()
            if start == 0 || current.map({ $0.pts <= target + virtualTimeTolerance }) == true { return }
        }
    }

    private mutating func read() throws -> Sample? {
        if let sample = try stream?.nextSample() { return sample }
        atEnd = true
        return nil
    }

    private mutating func advance(to target: Double) throws {
        if let current {
            if let next {
                if next.pts > target + virtualTimeTolerance { return }
            } else if current.covers(target) { return }
            if atEnd { return }
        }
        while true {
            let candidate: Sample
            if let buffered = next {
                next = nil
                candidate = buffered
            } else if let sample = try read() {
                candidate = sample
            } else {
                return
            }
            if current != nil, candidate.pts > target + virtualTimeTolerance {
                next = candidate
                return
            }
            current = candidate
            if candidate.pts > target + virtualTimeTolerance || candidate.covers(target) { return }
        }
    }
}
