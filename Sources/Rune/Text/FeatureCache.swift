import Foundation
import RunePerf

/// Shaping uses the leading valid CSS settings. The public, permissive
/// authoring parser remains available when recovering individual entries.
struct ShapingFeatures: Sendable {
    static let ligaturesOn = [FontFeature("liga"), FontFeature("clig")]
    static let empty = ShapingFeatures(features: [], tracked: true, stripped: false)
    let features: [FontFeature]
    let ligated: [FontFeature]?
    let tracked: Bool
    let stripped: Bool
    let css: String

    init(features: [FontFeature], tracked: Bool, stripped: Bool, transient: Bool = false) {
        self.features = features
        self.tracked = tracked
        self.stripped = stripped
        self.css = FontFeature.cssList(features)
        self.ligated = features.isEmpty ? Self.ligaturesOn : (transient ? nil : Self.ligaturesOn + features)
    }

    init(css: String) {
        var features: [FontFeature] = []
        var tracked = true
        var stripped = false
        for item in css.split(separator: ",", omittingEmptySubsequences: false) {
            guard !item.isEmpty, let feature = SpanStyle.parseCSSFeatures(String(item)).first else { break }
            if feature.tag == "trak" {
                tracked = feature.value != 0
                stripped = true
            } else {
                features.append(feature)
            }
        }
        self.init(features: features, tracked: tracked, stripped: stripped)
    }

    func replacing(_ extra: [FontFeature]) -> ShapingFeatures {
        if extra.isEmpty { return self }
        var list = features
        var tracked = tracked
        for feature in extra {
            if feature.tag == "trak" { tracked = feature.value != 0 }
            else { SpanStyle.pushFeature(&list, feature) }
        }
        return ShapingFeatures(features: list, tracked: tracked, stripped: true, transient: true)
    }
}

/// Per-system FIFO. Dynamic Swift feature strings are charged alongside
/// their parsed values so a long malformed suffix cannot defeat the cap.
final class TextFeatureCache: @unchecked Sendable {
    private struct Entry {
        let source: String
        let value: ShapingFeatures
        let cost: Int
    }

    private let lock = NSLock()
    private let lease = MemoryLease.empty(gauge: TextMemory.shaper)
    private static let limit = 32
    private static let budget = 4096
    private var ring: [Entry?] = []
    private var head = 0
    private var length = 0
    private var retained = 0

    // Shape preparation may enter another layout through a custom font.
    // Each borrower owns its buffers until the native shaper has returned.
    private var scratch: TextShapeScratch?
    private var scratchEpoch: UInt64 = 0
    private var reuses: UInt64 = 0
    private let scratchLease = MemoryLease.empty(gauge: TextMemory.shaper)
    private var lastScratchBytes = 0

    var scratchGaugeBytes: Int64 { scratchLease.bytes }

    // Called under the scratch owner's existing lock. Compare the cached
    // amount first so an ordinary borrow does not acquire either gauge lock.
    private func syncScratch(_ buffers: TextShapeScratch?) {
        guard Procwatch.gaugesEnabled() else { return }
        let bytes = buffers?.bytes ?? 0
        guard bytes != lastScratchBytes else { return }
        lastScratchBytes = bytes
        scratchLease.set(Int64(bytes))
    }

    var shapeScratchID: ObjectIdentifier? { lock.withLock { scratch.map(ObjectIdentifier.init) } }
    var shapeScratchCapacity: Int { lock.withLock { scratch?.capacity ?? 0 } }
    var scratchReuses: UInt64 { lock.withLock { reuses } }

    func withShapeScratch<T>(_ enabled: Bool, _ body: (TextShapeScratch?) -> T) -> T {
        guard enabled else { return body(nil) }
        let (buffers, epoch) = lock.withLock {
            let idle = scratch
            if idle != nil {
                scratch = nil
                reuses &+= 1
            }
            return (idle ?? TextShapeScratch(), scratchEpoch)
        }
        let result = body(buffers)
        // Discard borrowed text, fonts and images outside the cache lock.
        buffers.clear()
        lock.withLock {
            if scratch == nil, epoch == scratchEpoch {
                scratch = buffers
                syncScratch(buffers)
            }
        }
        return result
    }

    /// Advancing the epoch prevents an outstanding borrow from undoing a trim.
    private func dropScratchLocked() {
        scratchEpoch &+= 1
        scratch = nil
        syncScratch(nil)
    }

    func dropShapeScratch() { lock.withLock { dropScratchLocked() } }

    var count: Int { lock.withLock { length } }
    var bytes: Int { lock.withLock { retained } }

    func clear() {
        lock.withLock {
            ring = []
            head = 0
            length = 0
            retained = 0
            lease.set(0)
            dropScratchLocked()
        }
    }

    func resolve(_ source: String, _ extra: [FontFeature] = []) -> ShapingFeatures {
        guard !source.isEmpty else { return ShapingFeatures.empty.replacing(extra) }
        let base: ShapingFeatures = lock.withLock {
            for position in 0..<length {
                if let entry = ring[(head + position) % Self.limit],
                   TextUTF8Key.equalBytes(source, entry.source) { return entry.value }
            }
            let value = ShapingFeatures(css: source)
            let count = value.features.count
            guard count <= 16 else { return value }
            let values = count + (count > 0 ? value.ligated?.count ?? 0 : 0)
            let cost = source.utf8.count + value.css.utf8.count + MemoryLayout<Entry>.stride
                + values * MemoryLayout<FontFeature>.stride
            guard cost <= Self.budget else { return value }
            while length >= Self.limit || retained + cost > Self.budget {
                retained -= ring[head]?.cost ?? 0
                ring[head] = nil
                head = (head + 1) % Self.limit
                length -= 1
            }
            if ring.isEmpty { ring = Array(repeating: nil, count: Self.limit) }
            let next = (head + length) % Self.limit
            ring[next] = Entry(source: source, value: value, cost: cost)
            length += 1
            retained += cost
            let capacity = ring.capacity * MemoryLayout<Entry?>.stride
            let payload = retained - length * MemoryLayout<Entry>.stride
            lease.set(Int64(capacity + payload))
            return value
        }
        return base.replacing(extra)
    }

    func shapingStyle(_ style: TextStyle) -> TextStyle {
        guard !style.features.isEmpty else { return style }
        let settings = resolve(style.features)
        return settings.css == style.features ? style : style.features(settings.css)
    }
}

/// Transient range and shaping buffers. A layout keeps its own geometry.
/// Discard oversize arrays after an unusually large paste, retaining small ones.
final class TextShapeScratch {
    typealias Span = (utf8Range: Range<Int>, span: TextSpan)
    typealias Pill = (idx: Int, pill: PillChip)

    var spans: [Span] = []
    var pills: [Pill] = []
    var pillRanges: [Range<Int>] = []
    var cuts: [Int] = []
    var resolved: [ResolvedSpanSegment] = []
    #if canImport(CoreText) && canImport(CoreGraphics)
    typealias Tab = (u16Range: Range<Int>, spacePx: CGFloat, isMonospace: Bool)
    var tabs: [Tab] = []
    var paragraphEnds: [Int] = []
    #elseif canImport(CRuneDesktopText) && !canImport(CoreText)
    typealias Group = (start: Int, font: DesktopFont, text: String, inlineHeightPx: Float?)
    var groups: [Group] = []
    #endif

    var capacity: Int {
        var n = spans.capacity + pills.capacity + pillRanges.capacity + cuts.capacity + resolved.capacity
        #if canImport(CoreText) && canImport(CoreGraphics)
        n += tabs.capacity + paragraphEnds.capacity
        #elseif canImport(CRuneDesktopText) && !canImport(CoreText)
        n += groups.capacity
        #endif
        return n
    }

    var bytes: Int {
        var n = spans.capacity * MemoryLayout<Span>.stride
        n += pills.capacity * MemoryLayout<Pill>.stride
        n += pillRanges.capacity * MemoryLayout<Range<Int>>.stride
        n += cuts.capacity * MemoryLayout<Int>.stride
        n += resolved.capacity * MemoryLayout<ResolvedSpanSegment>.stride
        #if canImport(CoreText) && canImport(CoreGraphics)
        n += tabs.capacity * MemoryLayout<Tab>.stride
        n += paragraphEnds.capacity * MemoryLayout<Int>.stride
        #elseif canImport(CRuneDesktopText) && !canImport(CoreText)
        n += groups.capacity * MemoryLayout<Group>.stride
        #endif
        return n
    }

    func clear() {
        func discard<T>(_ a: inout [T]) {
            a.removeAll(keepingCapacity: a.capacity <= 256)
        }
        discard(&spans)
        discard(&pills)
        discard(&pillRanges)
        discard(&cuts)
        discard(&resolved)
        #if canImport(CoreText) && canImport(CoreGraphics)
        discard(&tabs)
        discard(&paragraphEnds)
        #elseif canImport(CRuneDesktopText) && !canImport(CoreText)
        discard(&groups)
        #endif
    }

    /// Project each nonempty layout span once, including spans carrying
    /// weight, direction or size but no additional style properties.
    static func index(_ input: [TextSpan]?, scratch: TextShapeScratch?) -> [Span] {
        guard let input, !input.isEmpty else { return [] }
        var entries = [Span]()
        if let scratch { swap(&entries, &scratch.spans) }
        entries.reserveCapacity(input.count)
        var start = 0
        for span in input where !span.text.isEmpty {
            let end = start + span.text.utf8.count
            entries.append((start..<end, span))
            start = end
        }
        scratch?.spans = entries
        return entries
    }
}
