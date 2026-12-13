import Foundation

/// Work performed to establish a span proof and resolve geometry from it, on this UI thread.
public struct SpanProofStats: Sendable, Equatable {
    public fileprivate(set) var converted: UInt64 = 0
    public fileprivate(set) var classified: UInt64 = 0
    public fileprivate(set) var scanned: UInt64 = 0
    public fileprivate(set) var allocated: UInt64 = 0
    public init() {}
}

private final class SpanProofCounters {
    var stats = SpanProofStats()
    static var current: SpanProofCounters {
        runeExecutionLocal(forKey: "rune.spanProofStats", create: SpanProofCounters.init)
    }
}

internal func noteSpanLayoutScan(_ count: Int) {
    SpanProofCounters.current.stats.scanned &+= UInt64(count)
}

public func spanProofStats() -> SpanProofStats { SpanProofCounters.current.stats }
@discardableResult
public func resetSpanProofStats() -> SpanProofStats {
    let counters = SpanProofCounters.current
    defer { counters.stats = SpanProofStats() }
    return counters.stats
}
public func recordSpansConverted(_ count: Int) {
    SpanProofCounters.current.stats.converted &+= UInt64(clamping: count)
}

extension RichSpan {
    // A Swift span can explicitly clear inherited italic or mono, or choose a custom face.
    var affectsLayout: Bool {
        weight != nil || size != nil || italic != nil || monospace != nil ||
            background != nil || underline == true || strikethrough == true || overline == true ||
            fontFamily != nil || !fontFeatures.isEmpty
    }
}

/// Metadata derived from the actual spans. Clients can clear it, never assert it.
public struct SpanProof: Hashable, Sendable {
    private var bits: UInt8
    private init(_ bits: UInt8) { self.bits = bits }

    public static let uncertified = Self(0)
    internal static let empty = Self(3)
    public var isPaintOnly: Bool { bits & 1 != 0 }
    public var isSortedDisjoint: Bool { bits & 2 != 0 }
    public var isPaintOnlyAndDisjoint: Bool { bits == 3 }

    /// Compact spans cannot alter layout. Check only their order and extent.
    public static func verifyColorSpans(_ spans: [ColorSpan]) -> Self {
        SpanProofCounters.current.stats.classified &+= UInt64(spans.count)
        var end = 0
        for span in spans {
            guard span.start >= end, span.end > span.start else { return Self(1) }
            end = span.end
        }
        return .empty
    }

    public static func verify(_ spans: [RichSpan]) -> Self {
        classified(spans).proof
    }

    fileprivate static func classified(_ spans: [RichSpan]) -> (proof: Self, lastEnd: Int) {
        SpanProofCounters.current.stats.classified &+= UInt64(spans.count)
        var proof = empty
        var lastEnd = 0
        for span in spans { proof.inspect(span, lastEnd: &lastEnd) }
        return (proof, lastEnd)
    }

    fileprivate mutating func inspect(_ span: RichSpan, lastEnd: inout Int) {
        if span.affectsLayout { bits &= ~1 }
        if span.byteRange.isEmpty || span.byteRange.lowerBound < lastEnd { bits &= ~2 }
        lastEnd = max(lastEnd, span.byteRange.upperBound)
    }
}

/// Ordered syntax or document spans with proofs maintained incrementally during production.
/// Arbitrary mutation invalidates both proofs until the next explicit verification.
public struct CertifiedSpans: RandomAccessCollection, MutableCollection, Sendable, Equatable {
    private var storage: [RichSpan]
    private var lastEnd: Int
    public private(set) var proof: SpanProof

    public init(_ spans: [RichSpan] = []) {
        storage = spans
        (proof, lastEnd) = SpanProof.classified(spans)
    }
    public init(capacity: Int) {
        self.init()
        storage.reserveCapacity(Swift.max(0, capacity))
    }
    public static func fromSpans(_ spans: [RichSpan]) -> Self { Self(spans) }
    public static func withCapacity(_ capacity: Int) -> Self { Self(capacity: capacity) }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.storage == rhs.storage }

    public var startIndex: Int { storage.startIndex }
    public var endIndex: Int { storage.endIndex }
    public subscript(index: Int) -> RichSpan {
        get { storage[index] }
        set { invalidateProof(); storage[index] = newValue }
    }
    public var isPaintOnly: Bool { proof.isPaintOnly }
    public var isSortedDisjoint: Bool { proof.isSortedDisjoint }
    public var isPaintOnlyAndDisjoint: Bool { proof.isPaintOnlyAndDisjoint }
    public var capacity: Int { storage.capacity }
    public var asSlice: [RichSpan] { storage }
    public consuming func intoVec() -> [RichSpan] { storage }

    public mutating func push(_ span: RichSpan) {
        SpanProofCounters.current.stats.classified &+= 1
        proof.inspect(span, lastEnd: &lastEnd)
        storage.append(span)
    }
    public mutating func extend(_ spans: some Sequence<RichSpan>) {
        for span in spans { push(span) }
    }
    public mutating func clear() {
        storage.removeAll(keepingCapacity: true)
        lastEnd = 0
        proof = .empty
    }
    public mutating func truncate(_ length: Int) {
        guard length > 0 else { clear(); return }
        guard length < count else { return }
        storage.removeLast(count - length)
        if proof.isSortedDisjoint { lastEnd = storage.last?.byteRange.upperBound ?? 0 }
    }
    public mutating func shrinkTo(_ minimumCapacity: Int) {
        let target = Swift.max(count, minimumCapacity)
        guard target < capacity else { return }
        var next: [RichSpan] = []
        next.reserveCapacity(target)
        next.append(contentsOf: storage)
        storage = next
    }
    public mutating func shrinkToFit() { shrinkTo(count) }

    public mutating func invalidateProof() { proof = .uncertified }
    @discardableResult
    public mutating func recertify() -> SpanProof {
        (proof, lastEnd) = SpanProof.classified(storage)
        return proof
    }
    public mutating func withMutableSpans<R>(_ body: (inout [RichSpan]) throws -> R) rethrows -> R {
        invalidateProof()
        return try body(&storage)
    }
    public mutating func merge(_ extra: some Sequence<RichSpan>) {
        invalidateProof()
        storage.append(contentsOf: extra)
        storage = flattenSpans(storage)
    }
    public mutating func remapRanges(_ map: (Int, Int) -> (Int, Int)) {
        invalidateProof()
        for i in storage.indices {
            let old = storage[i].byteRange
            let (a, b) = map(old.lowerBound, old.upperBound)
            let start = Swift.max(0, a)
            storage[i].byteRange = start..<Swift.max(start, b)
        }
    }

    /// Rebase across one UTF-8 replacement. Surviving tails cling to their respective edge,
    /// spans covering both edges include inserted bytes and collapsed spans disappear.
    public mutating func replaceByteRange(_ oldRange: Range<Int>, newLen: Int) {
        invalidateProof()
        func plus(_ a: Int, _ b: Int) -> Int {
            a.addingReportingOverflow(b).overflow ? Int.max : a + b
        }
        let start = Swift.max(0, oldRange.lowerBound)
        let end = Swift.max(start, oldRange.upperBound)
        let replacementEnd = plus(start, Swift.max(0, newLen))
        var write = 0
        for i in storage.indices {
            var span = storage[i]
            var a = span.byteRange.lowerBound
            var b = span.byteRange.upperBound
            guard a < b else { continue }
            if b > start {
                if a >= end { a = plus(replacementEnd, a - end) }
                else if a >= start { a = replacementEnd }
                b = b > end ? plus(replacementEnd, b - end) : start
            }
            guard a < b else { continue }
            span.byteRange = a..<b
            storage[write] = span
            write += 1
        }
        storage.removeLast(storage.count - write)
    }

    /// Extract layout-affecting spans and classify both slices in one pass. A certified
    /// disjoint ink-only slice requires no rescanning or additional storage.
    public func resolveLayoutSpans() -> (spans: [RichSpan], layoutDisjoint: Bool, disjoint: Bool) {
        if storage.isEmpty || isPaintOnlyAndDisjoint { return ([], true, true) }
        let counters = SpanProofCounters.current
        counters.stats.scanned &+= UInt64(count)
        if isPaintOnly { return ([], true, spansAlreadyFlat(storage)) }
        var layout: [RichSpan] = []
        var lastEnd = 0, lastLayoutEnd = 0
        var disjoint = true, layoutDisjoint = true
        for span in storage {
            let range = span.byteRange
            if !isSortedDisjoint {
                if range.isEmpty || range.lowerBound < lastEnd { disjoint = false }
                lastEnd = Swift.max(lastEnd, range.upperBound)
            }
            if !range.isEmpty, span.affectsLayout {
                if !isSortedDisjoint, range.lowerBound < lastLayoutEnd { layoutDisjoint = false }
                lastLayoutEnd = Swift.max(lastLayoutEnd, range.upperBound)
                layout.append(span)
            }
        }
        counters.stats.allocated &+= UInt64(layout.count)
        return (layout, layoutDisjoint, disjoint)
    }
}

public extension TextShapeKey {
    /// Geometry keys ignore proven foreground-only runs while retaining their paint data.
    init(
        authText: String,
        spans: CertifiedSpans,
        pills: [PillChip],
        style: TextStyle,
        pixelScale: Float,
        fontEpoch: UInt64,
        languageTag: String?,
        maxWidth: Float?,
        pretty: Bool = false,
        defaultSmoothing: FontSmoothing = .platformDefault
    ) {
        let runs = RichSpanFlattener.flatten(spans, in: authText, base: style)
        let inkOnly = spans.isPaintOnly && !style.italic && style.family != .monospace
        self.init(authText: authText, spans: inkOnly ? nil : runs, pills: pills, style: style,
                  pixelScale: pixelScale, fontEpoch: fontEpoch, languageTag: languageTag,
                  maxWidth: maxWidth, pretty: pretty, defaultSmoothing: defaultSmoothing)
        if inkOnly { self = withPaintSpans(runs) }
    }
}
