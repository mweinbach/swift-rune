/// A circular PCM window indexed by absolute, interleaved frame number. Storage never grows.
public struct StreamingPcmRing: Sendable {
    public static let maximumBytes = 8 * 1_024 * 1_024
    public let sampleRate: UInt32
    public let channels: UInt16
    public let capacityFrames: Int
    public private(set) var lenFrames = 0
    private var data: [Float]
    private var head = 0
    private var origin: UInt64 = 0

    public init(sampleRate: UInt32, channels: UInt16, capacityFrames: Int) throws {
        try validateScrubFormat(sampleRate, channels)
        guard capacityFrames > 0 else {
            throw ScrubError.invalidConfig("ring capacity_frames must be at least 1")
        }
        let (count, countOverflow) = capacityFrames.multipliedReportingOverflow(by: Int(channels))
        guard !countOverflow else { throw ScrubError.invalidConfig("ring sample count overflow") }
        let (bytes, byteOverflow) = count.multipliedReportingOverflow(by: MemoryLayout<Float>.stride)
        guard !byteOverflow else { throw ScrubError.invalidConfig("ring byte size overflow") }
        guard bytes <= Self.maximumBytes else { throw ScrubError.oversize(bytes) }
        self.sampleRate = sampleRate
        self.channels = channels
        self.capacityFrames = capacityFrames
        data = Array(repeating: 0, count: count)
    }

    public var capacityBytes: Int { data.count * MemoryLayout<Float>.size }
    public var freeFrames: Int { capacityFrames - lenFrames }
    public var isEmpty: Bool { lenFrames == 0 }
    public var bufferedRange: Range<UInt64> { origin..<advance(by: lenFrames) }
    public func containsFrame(_ frame: UInt64) -> Bool { bufferedRange.contains(frame) }

    public mutating func clear(at frame: UInt64) {
        head = 0
        lenFrames = 0
        origin = frame
    }

    private func advance(by count: Int) -> UInt64 { origin + min(UInt64.max - origin, UInt64(count)) }

    /// Append chronological frames. If full, discard old frames from the front.
    @discardableResult
    public mutating func pushBackRolling(_ samples: [Float]) throws -> Int {
        try samples.withUnsafeBufferPointer { try push($0, prepend: false) }
    }

    /// Prepend chronological frames immediately preceding the current origin.
    @discardableResult
    public mutating func pushFrontRolling(_ samples: [Float]) throws -> Int {
        try samples.withUnsafeBufferPointer { try push($0, prepend: true) }
    }

    @discardableResult
    mutating func push(_ samples: UnsafeBufferPointer<Float>, prepend: Bool) throws -> Int {
        let ch = Int(channels)
        guard samples.count.isMultiple(of: ch) else {
            throw ScrubError.misaligned(samples.count, channels: channels, input: true)
        }
        let incoming = samples.count / ch
        guard incoming > 0 else { return 0 }
        let keep = min(incoming, capacityFrames)
        let dropped = incoming - keep
        let slot: Int
        if prepend {
            lenFrames = min(lenFrames, capacityFrames - keep)
            head = (head + capacityFrames - keep) % capacityFrames
            origin -= min(origin, UInt64(keep))
            slot = head
        } else {
            consumeFront(max(keep - freeFrames, 0))
            origin = advance(by: dropped)
            slot = (head + lenFrames) % capacityFrames
        }
        let start = slot * ch
        let count = keep * ch
        let first = min(count, data.count - start)
        let src = dropped * ch
        for i in 0..<first {
            let value = samples[src + i]
            data[start + i] = value.isFinite ? value : 0
        }
        for i in first..<count {
            let value = samples[src + i]
            data[i - first] = value.isFinite ? value : 0
        }
        lenFrames += keep
        return prepend ? keep : incoming
    }

    public mutating func consumeFront(_ frames: Int) {
        let count = max(0, min(lenFrames, frames))
        lenFrames -= count
        origin = advance(by: count)
        head = isEmpty ? 0 : (head + count) % capacityFrames
    }

    public mutating func consumeBack(_ frames: Int) {
        lenFrames -= max(0, min(lenFrames, frames))
        if isEmpty { head = 0 }
    }

    private func sampleIndex(_ frame: UInt64) -> Int {
        ((head + Int(frame - origin)) % capacityFrames) * Int(channels)
    }

    @discardableResult
    public func readFrame(_ frame: UInt64, into out: inout [Float]) -> Bool {
        guard out.count >= Int(channels), containsFrame(frame) else { return false }
        let i = sampleIndex(frame)
        for c in 0..<Int(channels) { out[c] = data[i + c] }
        return true
    }

    @discardableResult
    public func readInterpolated(_ position: Double, into out: inout [Float]) -> Bool {
        guard position.isFinite, position >= 0, position < Double(UInt64.max),
              out.count >= Int(channels), containsFrame(UInt64(position)) else { return false }
        let base = UInt64(position)
        let a = sampleIndex(base)
        let b = sampleIndex(min(base + 1, bufferedRange.upperBound - 1))
        let fraction = Float(position - Double(base))
        for c in 0..<Int(channels) {
            out[c] = data[a + c] + (data[b + c] - data[a + c]) * fraction
        }
        return true
    }

    @discardableResult
    public func copyRange(startFrame: UInt64, into out: inout [Float]) -> Int {
        out.withUnsafeMutableBufferPointer { copyRange(startFrame: startFrame, into: $0) }
    }

    @discardableResult
    public func copyRange(startFrame: UInt64, into out: UnsafeMutableBufferPointer<Float>) -> Int {
        guard containsFrame(startFrame), let dst = out.baseAddress else { return 0 }
        let ch = Int(channels)
        let frames = min(out.count / ch, lenFrames - Int(startFrame - origin))
        let start = sampleIndex(startFrame)
        let count = frames * ch
        let first = min(count, data.count - start)
        data.withUnsafeBufferPointer { src in
            guard let p = src.baseAddress else { return }
            dst.update(from: p + start, count: first)
            if count > first { (dst + first).update(from: p, count: count - first) }
        }
        return frames
    }
}
