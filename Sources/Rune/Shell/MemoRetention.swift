import Foundation
import RunePerf

/// A nested memo owns its root buffers even when a parent returns that
/// same element directly. Copy-on-write modifiers release the corresponding
/// flag so the enclosing entry accounts for its new allocation.
struct MemoSharedBuffers: OptionSet {
    let rawValue: UInt8
    static let label = Self(rawValue: 1)
    static let spans = Self(rawValue: 2)
    static let handlers = Self(rawValue: 4)
    static let extras = Self(rawValue: 8)
    static let all: Self = [.label, .spans, .handlers, .extras]
}

/// A memo's retained Swift buffers, accumulated while its children are sealed.
/// A nested memo owns its own descendants. Charge them only to that entry,
/// but propagate their largest subtree and any privacy or device restrictions.
internal struct MemoFootprint {
    var own = 0
    // Captured handlers beyond the structural storage counted by own.
    // HandlerHeap deduplicates shared functions when a memo is sealed.
    var handlerBytes = 0
    var largestNested = 0
    var mustDrop = false
    var hasSurface = false
    var hasPixels = false
    var hasPathBinding = false
    var hasRetained = false
    var hasEditor = false
    var maximum: Int { max(own + handlerBytes, largestNested) }

    private static func bytes<T>(_ array: [T]?) -> Int {
        (array?.capacity ?? 0) * MemoryLayout<T>.stride
    }

    private mutating func chargeVisual(_ bytes: Int) {
        // An overflowing estimate already exceeds any cold cache budget.
        // Mark this memo for immediate retirement without wrapping the count.
        guard bytes <= Int.max / 2 - own else { mustDrop = true; return }
        own += bytes
    }

    mutating func includeShared(_ nested: Self) {
        largestNested = max(largestNested, nested.maximum)
        includeFlags(nested)
    }

    mutating func includeOwned(_ nested: Self) {
        own += nested.own
        handlerBytes += nested.handlerBytes
        largestNested = max(largestNested, nested.largestNested)
        includeFlags(nested)
    }

    private mutating func includeFlags(_ nested: Self) {
        mustDrop = mustDrop || nested.mustDrop
        hasSurface = hasSurface || nested.hasSurface
        hasPixels = hasPixels || nested.hasPixels
        hasPathBinding = hasPathBinding || nested.hasPathBinding
        hasRetained = hasRetained || nested.hasRetained
        hasEditor = hasEditor || nested.hasEditor
    }

    mutating func charge<State>(_ el: borrowing El<State>, includeCold: Bool = true) {
        own += el.keyId?.utf8.count ?? 0
        if el._cold?.memoShared.contains(.label) != true { own += el.textContent?.heapBytes ?? 0 }
        own += el.textStyleRef.heapBytes
        own += Self.bytes(el.shadows) + Self.bytes(el.shapes)
        for shape in el.shapes { chargeVisual(shape.retainedBytes) }
        if el.isSecure { mustDrop = true }
        guard includeCold, let data = el._cold else { return }
        if data.pixelsPayload != nil || data.imageMenu != nil || data.imagePayload != nil
            || data.pillImageLookup != nil || data.pillInlineImageLookup != nil {
            hasPixels = true
            mustDrop = true
        }
        if data.surfacePayload != nil { hasSurface = true; mustDrop = true }
        if let builder = data.shapeBuilder { chargeVisual(builder.retainedBytes) }
        if let grid = data.terminalGridPayload {
            own += MemoryLayout<TerminalGrid>.stride
            chargeVisual(grid.retainedBytes)
        }
        if let mask = data.mask { own += MemoryLayout<LinearMask>.stride + Self.bytes(mask.stops) }
        if data.retainedRegion != nil { hasRetained = true }
        if data.memoLabelKey != nil { own += MemoryLayout<TextShapeKey>.stride }
        if let large = data.largeContent {
            // The optional storage owns the spec. Its icon is a shared
            // handle, so do not charge the icon's document to every memo.
            own += MemoryLayout<LargeContentSpec>.stride + (large.title?.utf8.count ?? 0)
        }
        if let handlers = data.handlersBox {
            if !data.memoShared.contains(.handlers) { own += MemoryLayout<ElementHandlers<State>>.stride }
            if handlers.value.onPathBind != nil { hasPathBinding = true }
            if handlers.hasEditLens { hasEditor = true }
        }
        if !data.memoShared.contains(.spans), let spans = data.richSpans {
            own += Self.bytes(spans)
            for span in spans { own += span.text.utf8.count }
        }
        own += Self.bytes(data.textHighlights) + Self.bytes(data.textLinks) + Self.bytes(data.textDecorations)
        own += Self.bytes(data.lineFills) + Self.bytes(data.spanBoxes) + Self.bytes(data.spanRings)
        own += Self.bytes(data.isolates)
        if let icon = data.iconPayload?.0 {
            own += Self.bytes(icon.paths)
            for path in icon.paths { own += path.utf8.count }
            own += icon.body?.utf8.count ?? 0
        }
        if let inline = data.inlineBoxes {
            own += Self.bytes(inline)
            for item in inline { includeOwned(Self.root(item.child)) }
        }
        if let portal = data.portalData {
            own += Self.bytes(portal.entries)
            for entry in portal.entries { includeOwned(Self.root(entry.content)) }
        }
        if !data.runtimeExtras.isEmpty {
            if let radial = data.runtimeExtras[RenderExtrasKey.radialGradient] as? RenderRadialGradientSpec {
                own += MemoryLayout<RenderRadialGradientSpec>.stride + Self.bytes(radial.stops)
            }
            if let linear = data.runtimeExtras[RenderExtrasKey.linearGradient] as? RenderLinearGradientSpec {
                own += MemoryLayout<RenderLinearGradientSpec>.stride + Self.bytes(linear.stops)
            }
            if let spec = el.textPathSpec {
                own += MemoryLayout<TextPath>.stride + spec.path.retainedBytes
            }
            own += el.appDropTarget?.drops.extraHeapBytes ?? 0
            let chips = el.pillChips, icons = el.inlineIcons
            own += Self.bytes(chips) + Self.bytes(icons)
            if chips.contains(where: { $0.pillPixels != nil || $0.inlineImage != nil || $0.bareImage != nil })
                || icons.contains(where: { $0.image != nil || $0.pixels != nil }) { hasPixels = true; mustDrop = true }
        }
    }

    static func root<State>(_ element: borrowing El<State>, ownsChildren: Bool = true) -> Self {
        var result = Self(own: MemoryLayout<El<State>>.stride)
        result.charge(element)
        if let data = element._cold {
            var heap = HandlerHeap()
            heap.include(data)
            result.handlerBytes += heap.bytes
        }
        guard !element.children.isEmpty else { return result }
        if let sealed = element.memoLayoutChildren, sealed.matches(element.children) {
            if ownsChildren { result.includeOwned(sealed.footprint) }
            else { result.includeShared(sealed.footprint) }
        } else {
            // Unsealed portal and inline subtrees are rare. Their dependency
            // data is still part of the owning entry's privacy boundary.
            for child in element.children { result.includeOwned(root(child)) }
        }
        return result
    }

    static func extraBytes(for reads: MemoReadSet, nested: [MemoEntryID]) -> Int {
        var size = bytes(reads.immediate) + bytes(reads.deferred) + bytes(nested)
        for id in nested { size += id.stringBytes }
        for read in reads.immediate {
            switch read {
            case .layout(let key, _), .layoutWith(let key, _, _), .windowLayout(let key, _),
                 .windowLayoutWith(let key, _, _), .layoutSize(let key, _),
                 .anchorPlacement(let key, _, _), .caret(let key, _):
                size += key.utf8.count
            case .selectionRects(let rects), .fieldSelectionRects(_, let rects):
                if case .fieldSelectionRects(let key, _) = read { size += key.utf8.count }
                size += bytes(rects)
                for box in rects { size += bytes(box) }
            default: break
            }
        }
        return size
    }
}

/// Runtime-owned policy. No global budget or registration crosses windows.
internal final class MemoRetention {
    #if os(iOS) || os(Android) || os(WASI)
    static let grace: UInt64 = 16
    static let entryLimit = 256
    static let byteLimit = 2 << 20
    static let ageLimit: Double = 15
    #else
    static let grace: UInt64 = 128
    static let entryLimit = 2_048
    static let byteLimit = 3 << 20
    static let ageLimit: Double = 120
    #endif
    static let liveGauge = MemoryGauge.heap("rune.runtime.memo.live")
    static let coldGauge = MemoryGauge.heap("rune.runtime.memo.cold")
    private let tableLease = MemoryLease.empty(gauge: MemoRetention.liveGauge)
    var tableBytes: Int { Int(tableLease.bytes) }
    private(set) var liveClosureBytes = 0
    private(set) var coldClosureBytes = 0
    private let liveLease = MemoryLease.empty(gauge: MemoRetention.liveGauge)
    private let coldLease = MemoryLease.empty(gauge: MemoRetention.coldGauge)
    // The closure totals are a breakdown of the corresponding lease.
    // A cold admission and the memory gauge use the same byte count.
    var chargedLiveBytes: Int { Int(liveLease.bytes) }
    var chargedColdBytes: Int { Int(coldLease.bytes) }
    var epoch: UInt64 = 0
    var since: UInt64 = 0
    private(set) var liveBytes = 0
    private(set) var coldBytes = 0
    private(set) var coldCount = 0

    func setTables(_ value: Int) { tableLease.set(Int64(value)) }

    func add(_ size: Int, cold: Bool, handlerBytes: Int) {
        if cold {
            coldBytes += size + handlerBytes
            coldClosureBytes += handlerBytes
            coldCount += size > 0 ? 1 : -1
        } else {
            liveBytes += size + handlerBytes
            liveClosureBytes += handlerBytes
        }
    }
    func publish() {
        liveLease.set(Int64(liveBytes))
        coldLease.set(Int64(coldBytes))
    }
    func clear() {
        since = 0
        epoch = 0
        tableLease.set(0)
        liveClosureBytes = 0
        coldClosureBytes = 0
        coldCount = 0
        liveBytes = 0
        coldBytes = 0
        publish()
    }

    struct Candidate {
        let id: MemoEntryID
        let coldSince: UInt64
        let pass: UInt64
        let depth: Int
        static func older(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.coldSince != rhs.coldSince { return lhs.coldSince < rhs.coldSince }
            if lhs.pass != rhs.pass { return lhs.pass < rhs.pass }
            if lhs.depth != rhs.depth { return lhs.depth < rhs.depth }
            return lhs.id.stringBytes < rhs.id.stringBytes
        }
    }
}
