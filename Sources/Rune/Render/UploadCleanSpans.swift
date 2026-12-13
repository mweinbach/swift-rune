/// Same-offset, half-open instance range in an upload certificate.
public struct UploadCleanSpan: Sendable, Equatable {
    public var start: UInt32
    public var end: UInt32

    public init(_ start: UInt32, _ end: UInt32) { self.start = start; self.end = end }
    public static let empty = Self(0, 0)
    public var isEmpty: Bool { start >= end }
    public var count: Int { isEmpty ? 0 : Int(end - start) }
}

public let MAX_UPLOAD_CLEAN_SPANS = 16
public let MAX_NORMALIZED_CLEAN_SPANS = MAX_UPLOAD_CLEAN_SPANS + 2

/// The two outer ranges and sixteen interior spans fit in the value itself.
/// The renderer iterates these by index so reading a certificate never allocates.
public struct UploadCleanSpans: RandomAccessCollection, Equatable, Sendable {
    private var starts = SIMD16<UInt32>.zero
    private var ends = SIMD16<UInt32>.zero
    private var extraStarts = SIMD2<UInt32>.zero
    private var extraEnds = SIMD2<UInt32>.zero
    public private(set) var count = 0
    public var startIndex: Int { 0 }
    public var endIndex: Int { count }
    public static let empty = Self()
    public init() {}
    public subscript(index: Int) -> UploadCleanSpan {
        get {
            precondition(index >= 0 && index < count)
            if index < MAX_UPLOAD_CLEAN_SPANS { return UploadCleanSpan(starts[index], ends[index]) }
            return UploadCleanSpan(extraStarts[index - MAX_UPLOAD_CLEAN_SPANS], extraEnds[index - MAX_UPLOAD_CLEAN_SPANS])
        }
        set {
            precondition(index >= 0 && index < count)
            if index < MAX_UPLOAD_CLEAN_SPANS {
                starts[index] = newValue.start
                ends[index] = newValue.end
            } else {
                extraStarts[index - MAX_UPLOAD_CLEAN_SPANS] = newValue.start
                extraEnds[index - MAX_UPLOAD_CLEAN_SPANS] = newValue.end
            }
        }
    }

    @discardableResult
    public mutating func append(_ value: UploadCleanSpan) -> Bool {
        guard count < MAX_NORMALIZED_CLEAN_SPANS else { return false }
        count += 1
        self[count - 1] = value
        return true
    }

    public func totalInstances() -> Int {
        var total = 0
        for index in 0..<count { total += self[index].count }
        return total
    }

    public static func fromEdgesAndSpans(prefixLen: Int, cleanSpans: Self, suffixLen: Int,
                                         sharedLen: Int, sameLen: Bool) -> Self {
        var result = Self()
        let bound = UInt32(clamping: sharedLen)
        func push(_ start: UInt32, _ rawEnd: UInt32) {
            let end = Swift.min(rawEnd, bound)
            guard start < end else { return }
            let n = result.count
            if n > 0 && result[n - 1].end >= start {
                result[n - 1].end = Swift.max(result[n - 1].end, end)
            } else {
                result.append(UploadCleanSpan(start, end))
            }
        }
        push(0, UInt32(clamping: prefixLen))
        for i in 0..<Swift.min(MAX_UPLOAD_CLEAN_SPANS, cleanSpans.count) {
            let span = cleanSpans[i]
            push(span.start, span.end)
        }
        if sameLen && suffixLen > 0 {
            push(UInt32(clamping: Swift.max(0, sharedLen) - suffixLen), bound)
        }
        return result
    }

    /// Preserve the earliest ranges on equal lengths and keep submission order.
    mutating func keepLargest(_ start: Int, _ end: Int) {
        guard end - start >= UploadPrefixTracker.minimumCleanSpanCount,
              let a = UInt32(exactly: start), let b = UInt32(exactly: end) else { return }
        let candidate = UploadCleanSpan(a, b)
        if count < MAX_UPLOAD_CLEAN_SPANS { append(candidate); return }
        var smallest = 0
        for i in 1..<count where self[i].count < self[smallest].count { smallest = i }
        guard candidate.count > self[smallest].count else { return }
        for i in smallest..<(count - 1) { self[i] = self[i + 1] }
        self[count - 1] = candidate
    }

    func ordered(between prefix: Int, and limit: Int) -> Bool {
        guard count <= MAX_UPLOAD_CLEAN_SPANS else { return false }
        var cursor = prefix
        for i in 0..<count {
            let span = self[i]
            guard !span.isEmpty, span.end <= limit, span.start >= cursor else { return false }
            cursor = Int(span.end)
        }
        return true
    }
}

extension UploadPrefixProof {
    public var spanCount: UInt8 { UInt8(cleanSpans.count) }
    public var hasCleanRanges: Bool { prefixLen > 0 || suffixLen > 0 || !cleanSpans.isEmpty }
    public func totalCleanInstances() -> Int {
        let leading = Swift.max(0, prefixLen)
        let trailing = Swift.max(0, suffixLen)
        let edges = leading + Swift.min(Int.max - leading, trailing)
        return edges + Swift.min(Int.max - edges, cleanSpans.totalInstances())
    }
}
