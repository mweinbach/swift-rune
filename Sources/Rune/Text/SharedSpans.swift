import Foundation

/// Authored UTF-8 spans with Swift array copy-on-write storage. A producer can hand the
/// same slice to many static text elements. Editing a copy detaches it from the producer.
public struct SharedSpans: RandomAccessCollection, MutableCollection, Sendable, Hashable {
    private var storage: [RichSpan]
    private var colors: [ColorSpan]?
    public private(set) var proof: SpanProof
    public private(set) var isShared: Bool
    public static let empty = Self()

    public init(_ spans: [RichSpan] = []) {
        storage = spans
        proof = spans.isEmpty ? .empty : .uncertified
        isShared = false
    }

    public static func fromShared(_ spans: [RichSpan]) -> Self {
        var result = Self(spans)
        result.isShared = !spans.isEmpty
        return result
    }
    public static func fromVec(_ spans: [RichSpan]) -> Self { Self(spans) }

    public static func fromCertified(_ spans: CertifiedSpans) -> Self {
        var result = Self(spans.asSlice)
        if !spans.isEmpty { result.proof = spans.proof }
        return result
    }
    public static func fromCertifiedShared(_ spans: CertifiedSpans) -> Self {
        var result = fromCertified(spans)
        result.isShared = !spans.isEmpty
        return result
    }

    /// Already sorted, disjoint ranges retain their original CoW buffer.
    public static func fromColorShared(_ spans: [ColorSpan]) -> Self {
        guard !spans.isEmpty else { return .empty }
        let proof = SpanProof.verifyColorSpans(spans)
        let flat = proof.isSortedDisjoint ? spans : flattenColorSpans(spans)
        guard !flat.isEmpty else { return .empty }
        var result = Self.empty
        result.colors = flat
        return result
    }

    fileprivate init(_ spans: [RichSpan], sharing: Bool, proof: SpanProof) {
        self.init(spans)
        if !spans.isEmpty {
            self.isShared = sharing
            self.proof = proof
        }
    }

    public var asColorSpans: [ColorSpan]? { colors }
    public var asColorShared: [ColorSpan]? { colors }
    public var isColorShared: Bool { colors != nil }

    public func color(at byte: Int) -> Color? {
        guard byte >= 0 else { return nil }
        if let colors {
            let i = colors.colorIndex(at: byte)
            return i < colors.count && colors[i].start <= byte ? colors[i].color : nil
        }
        return storage.last { $0.byteRange.contains(byte) }?.color
    }
    public func colorAt(_ byte: Int) -> Color? { color(at: byte) }

    public func color(in range: Range<Int>) -> Color? {
        if let colors {
            let i = colors.colorIndex(at: range.lowerBound)
            guard i < colors.count, colors[i].start <= range.lowerBound, range.upperBound <= colors[i].end else { return nil }
            return colors[i].color
        }
        return storage.last {
            $0.byteRange.lowerBound <= range.lowerBound && $0.byteRange.upperBound >= range.upperBound
        }?.color
    }

    public func forEachColorRange(_ body: (Int, Int, Color?) throws -> Void) rethrows {
        if let colors {
            for span in colors { try body(span.start, span.end, span.color) }
        } else {
            for span in storage { try body(span.byteRange.lowerBound, span.byteRange.upperBound, span.color) }
        }
    }

    public func clipRange(_ range: Range<Int>) -> Self {
        guard !range.isEmpty, range.lowerBound >= 0 else { return .empty }
        if let colors {
            var result: [ColorSpan] = []
            for span in colors[colors.colorIndex(at: range.lowerBound)...] {
                guard span.start < range.upperBound else { break }
                result.append(ColorSpan(Swift.max(0, span.start - range.lowerBound),
                                        Swift.min(span.end, range.upperBound) - range.lowerBound, span.color))
            }
            return .fromColorShared(result)
        }
        return Self(storage.compactMap { span in
            let r = span.byteRange.clamped(to: range)
            guard !r.isEmpty else { return nil }
            var result = span
            result.byteRange = (r.lowerBound - range.lowerBound)..<(r.upperBound - range.lowerBound)
            return result
        })
    }

    mutating func remapByteRanges(_ map: (Range<Int>) -> Range<Int>) {
        if let colors {
            self = .fromColorShared(colors.map { ColorSpan(map($0.byteRange), color: $0.color) })
        } else {
            detach()
            for i in storage.indices { storage[i].byteRange = map(storage[i].byteRange) }
        }
    }

    private mutating func detach() {
        if let colors {
            storage = colors.map { $0.toSpan() }
            self.colors = nil
        }
        isShared = false
        proof = .uncertified
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { colors?.count ?? storage.count }
    public subscript(index: Int) -> RichSpan {
        get { colors?[index].toSpan() ?? storage[index] }
        set { detach(); storage[index] = newValue }
    }

    public var asShared: [RichSpan]? { isShared ? storage : nil }
    /// Full-span storage only. Use the collection view or intoVec() to
    /// expand compact colors, or asColorSpans for direct paint access.
    public var asSlice: [RichSpan] { storage }
    public consuming func intoVec() -> [RichSpan] { colors?.map { $0.toSpan() } ?? storage }

    public mutating func clear() { self = .empty }
    public mutating func push(_ span: RichSpan) {
        detach()
        storage.append(span)
    }
    public mutating func extend(_ spans: some Sequence<RichSpan>) {
        var iterator = spans.makeIterator()
        guard let first = iterator.next() else { return }
        push(first)
        while let item = iterator.next() { storage.append(item) }
    }
    public mutating func withMutableSpans<R>(_ body: (inout [RichSpan]) throws -> R) rethrows -> R {
        detach()
        return try body(&storage)
    }

    /// Capacity attributable to this handle alone. The producer owns a shared buffer.
    public var capacity: Int { isShared ? 0 : storage.capacity }
    /// Logical size of the referenced slice, including its share of the producer's buffer.
    public var heapBytes: Int { count * (isColorShared ? MemoryLayout<ColorSpan>.stride : MemoryLayout<RichSpan>.stride) }
    public mutating func shrinkToFit() {
        if !isShared, storage.capacity > count { storage = storage.map { $0 } }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        if let a = lhs.colors, let b = rhs.colors { return a == b }
        if lhs.colors == nil && rhs.colors == nil { return lhs.storage == rhs.storage }
        return lhs.elementsEqual(rhs)
    }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(count)
        for span in self { hasher.combine(span) }
    }
}

extension ElColdData {
    var compactSpans: SharedSpans? { runtimeExtras["compactColorSpans"] as? SharedSpans }
    var compactColors: [ColorSpan]? { compactSpans?.asColorSpans }
}

public extension El {
    /// Reuses a producer's array on static text unless overlays require flattening. Input
    /// decorations follow the edit and IME mapping path even when supplied as a shared slice.
    func spansShared(_ spans: [RichSpan]) -> Self {
        applyingSpans(spans, proof: .uncertified, share: true)
    }
    func spansShared(_ spans: SharedSpans) -> Self {
        if spans.isColorShared { return applyingColors(spans) }
        return applyingSpans(spans.asSlice, proof: spans.proof, share: true)
    }
    func spans(_ spans: SharedSpans) -> Self {
        if spans.isColorShared { return applyingColors(spans) }
        return applyingSpans(spans.asSlice, proof: spans.proof, share: spans.isShared)
    }

    /// Reuses color ranges through static text layout and paint. Inputs and
    /// pills need full decorations for editing, IME and overlay precedence.
    func colorSpansShared(_ colors: [ColorSpan]) -> Self {
        if hasEditLens || !pillChips.isEmpty {
            return spans(colors.map { $0.toSpan() })
        }
        return applyingColors(.fromColorShared(colors))
    }

    private func applyingColors(_ colors: SharedSpans) -> Self {
        if hasEditLens || !pillChips.isEmpty { return spans(colors.intoVec()) }
        guard let content = plainText ?? richSpans?.map(\.text).joined() else { return self }
        var copy = self
        copy.plainText = content
        copy.richSpans = nil
        copy.runtimeExtras.removeValue(forKey: "richSpanDefs")
        copy.runtimeExtras.removeValue(forKey: "richSpansShared")
        if colors.isColorShared { copy.runtimeExtras["compactColorSpans"] = colors }
        return copy
    }

    internal var compactSpans: SharedSpans? {
        _cold?.compactSpans
    }

    internal var compactColors: [ColorSpan]? { compactSpans?.asColorSpans }

    /// Resolve authored color ranges only for display. A case conversion or
    /// replacement can change the byte positions without changing storage.
    internal func displayedColors(_ text: ElResolvedText) -> [ColorSpan]? {
        guard !text.maskedDisplay, var colors = compactSpans else { return nil }
        if let map = text.caseMap {
            colors.remapByteRanges { map.displayedRange(forSourceUTF8Range: $0) }
        }
        return colors.asColorSpans
    }

    func spansCertified(_ spans: CertifiedSpans) -> Self { self.spans(spans) }
    func spans(_ spans: CertifiedSpans) -> Self {
        applyingSpans(spans.asSlice, proof: spans.proof, share: true)
    }
    func decorations(_ spans: SharedSpans) -> Self { self.spans(spans) }
    func decorations(_ spans: CertifiedSpans) -> Self { self.spans(spans) }

    /// The authored slice, before pill styles. Useful for inspecting storage reuse.
    var sharedSpans: SharedSpans {
        if let compactSpans { return compactSpans }
        let authored = runtimeExtras["richSpanDefs"] as? [RichSpan] ?? inputDecorations
        if pillChips.isEmpty, runtimeExtras["richSpansShared"] as? Bool == true {
            return SharedSpans(authored, sharing: true,
                               proof: runtimeExtras["paragraphSpanProof"] as? SpanProof ?? .uncertified)
        }
        return SharedSpans(authored)
    }
}

public func rich<State>(_ content: String, _ spans: SharedSpans) -> El<State> {
    text(content).spans(spans)
}

public func richCertified<State>(_ content: String, _ spans: CertifiedSpans) -> El<State> {
    text(content).spansCertified(spans)
}

public func rich<State>(_ content: String, _ spans: CertifiedSpans) -> El<State> {
    text(content).spans(spans)
}
