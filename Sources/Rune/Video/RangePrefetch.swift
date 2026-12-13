import Foundation

public struct PrefetchConfig: Sendable, Equatable {
    public var lookaheadChunks: Int
    public var maxCoalesceChunks: Int
    public var maxCoalesceGapBytes: UInt64

    public init(lookaheadChunks: Int = 2, maxCoalesceChunks: Int = 4, maxCoalesceGapBytes: UInt64 = 64 * 1024) {
        self.lookaheadChunks = lookaheadChunks
        self.maxCoalesceChunks = maxCoalesceChunks
        self.maxCoalesceGapBytes = maxCoalesceGapBytes
    }

    public func validate() throws {
        guard (0...16).contains(lookaheadChunks), (1...16).contains(maxCoalesceChunks) else {
            throw RemoteError.invalidConfig
        }
    }
}

public struct RangeSpan: Sendable, Equatable {
    public let offset: UInt64
    public let length: UInt64
    public init(offset: UInt64, length: UInt64) {
        self.offset = offset
        self.length = length
    }
}

public struct PrefetchPlan: Sendable, Equatable {
    public let generation: UInt64
    public let isSeek: Bool
    public let fetchRanges: [ByteRange]
}

/// Distinguish short sequential strides from discontinuities. A seek changes
/// the generation before a worker can enqueue follow-up lookahead requests.
public struct SeekCoalescer: Sendable {
    public let config: PrefetchConfig
    public private(set) var generation: UInt64 = 1
    private var lastEnd: UInt64?
    private var sequential = false

    public init(config: PrefetchConfig = .init()) { self.config = config }

    @discardableResult
    public mutating func notifySeek(_ offset: UInt64) -> UInt64 {
        generation &+= 1
        lastEnd = offset
        sequential = false
        return generation
    }

    private mutating func record(offset: UInt64, end: UInt64, chunkSize: UInt64) -> Bool {
        let previous = lastEnd
        lastEnd = end
        guard let previous else { return false }
        sequential = offset >= previous && offset - previous <= chunkSize
        if !sequential { generation &+= 1 }
        return !sequential
    }

    public mutating func recordCacheHit(offset: UInt64, length: Int, chunkSize: Int) {
        guard length > 0, chunkSize > 0 else { return }
        let end = offset + min(UInt64.max - offset, UInt64(length))
        _ = record(offset: offset, end: end, chunkSize: UInt64(chunkSize))
    }

    public mutating func planRead(
        offset: UInt64, length: Int, totalLength: UInt64, chunkSize: Int,
        maxSingleFetchBytes: Int, isCached: (UInt64) -> Bool
    ) -> PrefetchPlan {
        guard offset < totalLength, length > 0, chunkSize > 0 else {
            return PrefetchPlan(generation: generation, isSeek: false, fetchRanges: [])
        }
        let size = UInt64(chunkSize)
        let end = offset + min(totalLength - offset, UInt64(length))
        let seek = record(offset: offset, end: end, chunkSize: size)
        let required = (end - 1) / size
        let last = (totalLength - 1) / size
        let extra = sequential ? UInt64(clamping: min(config.lookaheadChunks, 16)) : 0
        let lastPlanned = required + min(last - required, extra)
        let maxRun = UInt64(max(1, min(config.maxCoalesceChunks, maxSingleFetchBytes / chunkSize, 16)))
        var ranges: [ByteRange] = []
        var cursor = offset / size
        while cursor <= lastPlanned {
            if isCached(cursor) {
                cursor += 1
                continue
            }
            let first = cursor
            while cursor < lastPlanned && cursor - first + 1 < maxRun && !isCached(cursor + 1) {
                cursor += 1
            }
            let start = first * size
            let end = cursor == last ? totalLength : (cursor + 1) * size
            if let range = try? ByteRange(start: start, end: end - 1) { ranges.append(range) }
            cursor += 1
        }
        return PrefetchPlan(generation: generation, isSeek: seek, fetchRanges: ranges)
    }
}

/// Coalesce nearby demands within a byte ceiling, then split oversized spans.
/// Exclusive bounds keep the final byte of a UInt64-sized stream representable.
public func coalesceSpans(
    _ spans: [RangeSpan], maxGapBytes: UInt64, maxSpanBytes: UInt64, totalLength: UInt64
) -> [ByteRange] {
    guard totalLength > 0, maxSpanBytes > 0 else { return [] }
    let sorted = spans.filter { $0.length > 0 && $0.offset < totalLength }.sorted {
        $0.offset == $1.offset ? $0.length < $1.length : $0.offset < $1.offset
    }
    var merged: [Range<UInt64>] = []
    for span in sorted {
        let end = span.offset + min(totalLength - span.offset, span.length)
        if let previous = merged.last {
            let gap = max(span.offset, previous.upperBound) - previous.upperBound
            let newEnd = max(end, previous.upperBound)
            if gap <= maxGapBytes && newEnd - previous.lowerBound <= maxSpanBytes {
                merged[merged.count - 1] = previous.lowerBound..<newEnd
                continue
            }
        }
        merged.append(span.offset..<end)
    }
    var result: [ByteRange] = []
    for span in merged {
        var offset = span.lowerBound
        while offset < span.upperBound {
            let length = min(span.upperBound - offset, maxSpanBytes)
            if let range = try? ByteRange(offset: offset, length: length) { result.append(range) }
            offset += length
        }
    }
    return result
}
