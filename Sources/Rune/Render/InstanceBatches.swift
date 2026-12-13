/// Page zero of each atlas is always available. An image binding can share
/// a draw with glyphs from page zero. A secondary glyph page occupies the
/// alternate texture slot and is numbered from zero in the batch table.
public enum RenderBatchBind: Equatable, Sendable {
    case image(Int)
    case glyph(Int)
}

/// Page and effect plans use absolute wide instance indices even when all
/// glyphs in an interval use compact vertices. A retained prefix can end
/// inside a page run, an open layer or immediately after an effect.
struct InstanceBatchTables: Sendable {
    private(set) var kinds: [RunKind] = []
    private(set) var imageBatches: [(Range<Int>, RenderBatchBind)] = []
    private(set) var effects: [(Int, RenderInstance)] = []
    private(set) var firstLayer: Int?
    private(set) var firstMissingImage: Int?
    private(set) var firstMissingGlyph: Int?
    private(set) var resumedAt = 0
    private(set) var pageCounts = SIMD2<Int>.zero
    private(set) var valid = false
    private(set) var packed: [SIMD4<UInt32>] = []
    private let glBindings: Bool

    init(glBindings: Bool = false) {
        self.glBindings = glBindings
    }

    var usesMissingImagePage: Bool { firstMissingImage != nil }

    var heapBytes: Int {
        kinds.capacity * MemoryLayout<RunKind>.stride +
        imageBatches.capacity * MemoryLayout<(Range<Int>, RenderBatchBind)>.stride +
        effects.capacity * MemoryLayout<(Int, RenderInstance)>.stride +
        packed.capacity * MemoryLayout<SIMD4<UInt32>>.stride
    }

    mutating func trimUnused() {
        if kinds.capacity > max(1024, kinds.count) * 2 { kinds = kinds.map { $0 } }
        if imageBatches.capacity > max(16, imageBatches.count) * 2 { imageBatches = imageBatches.map { $0 } }
        if effects.capacity > max(16, effects.count) * 2 { effects = effects.map { $0 } }
        if packed.capacity > max(16, packed.count) * 2 { packed = packed.map { $0 } }
    }

    mutating func invalidate() {
        valid = false
        firstLayer = nil
        firstMissingImage = nil
        firstMissingGlyph = nil
        kinds.removeAll(keepingCapacity: true)
        imageBatches.removeAll(keepingCapacity: true)
        effects.removeAll(keepingCapacity: true)
        packed.removeAll(keepingCapacity: true)
    }

    /// A known-clean binding classification can still include a moved effect
    /// or a changed blur record. Refresh those slots without walking the list.
    @discardableResult
    mutating func prepare(_ instances: [RenderInstance], counts: SIMD2<Int>,
                          diff: InstanceDiffOutcome? = nil, previous: [RenderInstance]? = nil) -> Bool {
        guard valid, counts == pageCounts else {
            batch(instances, counts: counts)
            return true
        }
        let oldCount = kinds.count
        var start = 0
        var changed = oldCount != instances.count
        if let diff {
            changed = changed || diff.rebatch
            start = diff.firstChanged ?? 0
        } else if let previous, previous.count == oldCount {
            let common = min(previous.count, instances.count)
            while start < common && !InstanceDiffOutcome.changesBatch(previous[start], instances[start], patched: true) {
                start += 1
            }
            changed = changed || start < common
            // The prefix was compared by binding, not by value. Effect payloads
            // in this prefix may therefore have changed independently.
            for index in effects.indices where effects[index].0 < start {
                effects[index].1 = instances[effects[index].0]
            }
        } else {
            changed = true
        }
        if !changed {
            for index in effects.indices where effects[index].0 >= start {
                effects[index].1 = instances[effects[index].0]
            }
            resumedAt = instances.count
            return false
        }
        batchFrom(firstChanged: start, previousCount: oldCount, instances: instances, counts: counts)
        return true
    }

    mutating func batch(_ instances: [RenderInstance], counts: SIMD2<Int>) {
        invalidate()
        pageCounts = counts
        kinds.reserveCapacity(instances.count)
        appendTail(instances, from: 0, start: 0, bind: .image(0))
    }

    private func retainedCount<T>(_ values: [T], before: Int, index: (T) -> Int) -> Int {
        var low = 0, high = values.count
        while low < high {
            let middle = low + (high - low) / 2
            if index(values[middle]) < before { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Return false after a complete rebuild if the suffix boundary cannot
    /// be attested against the currently held table.
    @discardableResult
    mutating func batchFrom(firstChanged cut: Int, previousCount: Int, instances: [RenderInstance],
                            counts: SIMD2<Int>) -> Bool {
        guard valid, pageCounts == counts, cut > 0, cut <= previousCount, cut <= instances.count,
              kinds.count == previousCount, imageBatches.last?.0.upperBound == previousCount else {
            batch(instances, counts: counts)
            return false
        }
        let kept = retainedCount(imageBatches, before: cut) { $0.0.lowerBound }
        guard kept > 0 else {
            batch(instances, counts: counts)
            return false
        }
        let (range, bind) = imageBatches[kept - 1]
        imageBatches.removeLast(imageBatches.count - kept + 1)
        if glBindings { packed.removeLast(packed.count - kept + 1) }
        kinds.removeLast(kinds.count - cut)
        let keepEffects = retainedCount(effects, before: cut) { $0.0 }
        effects.removeLast(effects.count - keepEffects)
        if let firstLayer, firstLayer >= cut { self.firstLayer = nil }
        if let firstMissingImage, firstMissingImage >= cut { self.firstMissingImage = nil }
        if let firstMissingGlyph, firstMissingGlyph >= cut { self.firstMissingGlyph = nil }
        appendTail(instances, from: cut, start: range.lowerBound, bind: bind)
        return true
    }

    private mutating func append(_ start: Int, _ end: Int, _ bind: RenderBatchBind) {
        guard start < end else { return }
        imageBatches.append((start..<end, bind))
        if glBindings {
            var pages = SIMD4(UInt32(clamping: start), UInt32(clamping: end), 0, 0)
            switch bind {
            case .glyph(let page): pages.z = UInt32(clamping: page + 1)
            case .image(let page): pages.w = UInt32(clamping: page)
            }
            packed.append(pages)
        }
    }

    private mutating func appendTail(_ instances: [RenderInstance], from: Int, start: Int, bind: RenderBatchBind) {
        var first = start, current = bind
        resumedAt = from
        for i in from..<instances.count {
            let instance = instances[i]
            kinds.append(RunKind.of(instance))
            let next: RenderBatchBind
            switch instance.primitiveKind {
            case .layer, .layerEnd:
                if firstLayer == nil, instance.primitiveKind == .layer { firstLayer = i }
                // Each isolated pass starts with the base bindings. In
                // particular, a solid or page-zero glyph inside a layer
                // must not inherit a root or isolated child's overflow page.
                next = .image(0)
            case .effect, .backdropBlur:
                effects.append((i, instance))
                continue
            case .image:
                let raw = instance.params.x
                let page = raw < 1 ? 0 : Int(exactly: raw.rounded(.towardZero)) ?? Int.max
                if page >= pageCounts.y && firstMissingImage == nil { firstMissingImage = i }
                next = .image(page)
            case .glyph:
                let raw = instance.params.z
                let page = raw >= 1 ? Int(exactly: raw.rounded(.towardZero)) ?? Int.max : 0
                if page == 0 {
                    if case .image = current { continue }
                    next = .image(0)
                } else {
                    if page >= pageCounts.x, firstMissingGlyph == nil { firstMissingGlyph = i }
                    next = .glyph(page - 1)
                }
            default:
                continue
            }
            if next != current {
                append(first, i, current)
                current = next
                first = i
            }
        }
        append(first, instances.count, current)
        valid = true
    }
}
