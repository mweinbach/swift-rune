import Rune
import RunePerf

/// One code block in a document or source part, identified across stream updates.
public struct FenceId: Hashable, Sendable {
    public var document: UInt64
    public var index: Int
    public var offset: Int

    public init(document: UInt64, index: Int, offset: Int) {
        self.document = document
        self.index = index
        self.offset = offset
    }
}

/// The open fence's current drawing. A held drawing preserves the original
/// layout and element keys after a new complete line failed to draw.
public struct FenceDrawing<State> {
    public let el: El<State>
    public let held: Bool
}

/// Pass only the complete lines of a live, open fence. Replacing the source
/// or changing the style starts over. Call forgetFence when the fence closes.
public func tryRenderStreamingFence<State>(
    _ source: String, style: MermaidTheme, hover: MermaidHover, color: Color, fence: FenceId
) -> Result<FenceDrawing<State>, MermaidError> {
    let pair: (MermaidHover, Color)? = hover == .off ? nil : (hover, color)
    let drawn = MermaidScenes.growingFence(fence, source, style: style, hover: pair)
    return drawn.result.map { shared in
        FenceDrawing(el: shared.scene.el(paint: style, streaming: true), held: drawn.held)
    }
}

/// Discard the open fence's last successful drawing on close, end or unmount.
public func forgetFence(_ fence: FenceId) {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    MermaidBrowser.forget(fence)
    #endif
    MermaidScenes.fencesSlot().withValue { $0.forget(fence) }
}

extension MermaidError {
    var recoverable: Bool {
        switch self {
        case .noItems, .itemLimitExceeded, .depthLimitExceeded, .layoutLimitExceeded: return true
        case .empty, .unsupportedDiagram, .internalError, .moduleUnavailable: return false
        }
    }
}

extension MermaidScenes {
    static let fencesGauge = MemoryGauge.heap("rune.mermaid.fences")

    /// A failed scene never becomes a cache hit for a successful drawing.
    /// Only this document's open fence can hold a prior scene over that error.
    struct Fences {
        struct Slot {
            let id: FenceId
            var settled = false
            var key: Lookup
            var built: Built
            var held: Bool
            var goodSource: String?
            var bytes: Int
            var used: UInt64
            var commit: UInt64
        }

        static let limit = 8
        static let stale: UInt64 = 4_096
        private(set) var slots: [Slot] = []
        private var clock: UInt64 = 0
        private var gauge = MemoryLease.empty(gauge: MermaidScenes.fencesGauge)
        var trackedBytes: Int64 { gauge.bytes }

        private mutating func syncGauge() {
            if !isKnownUniquelyReferenced(&gauge) { gauge = .empty(gauge: MermaidScenes.fencesGauge) }
            gauge.set(Int64(slots.reduce(0) { $0 + $1.bytes }))
        }

        mutating func touch(_ id: FenceId, key: Lookup, at commit: UInt64) -> Slot? {
            clock &+= 1
            if let index = slots.firstIndex(where: { $0.id == id }) {
                if slots[index].key.sameButSource(key) {
                    slots[index].used = clock
                    slots[index].commit = commit
                    return slots[index].settled ? slots[index] : nil
                }
                slots.remove(at: index)
            }
            if slots.count == Self.limit, let i = slots.indices.min(by: { slots[$0].used < slots[$1].used }) {
                slots.remove(at: i)
            }
            slots.append(Slot(id: id, key: key, built: Built(result: .failure(.empty), memory: nil),
                              held: false, goodSource: nil, bytes: MemoryLayout<Slot>.stride, used: clock,
                              commit: commit))
            syncGauge()
            return nil
        }

        mutating func store(_ id: FenceId, key: Lookup, postEpoch: UInt64, built: Built, held: Bool, good: String?) {
            guard let i = slots.firstIndex(where: { $0.id == id && $0.key.sameButSource(key) }) else { return }
            let sceneBytes = built.scene.map(MermaidScenes.sceneBytesFor) ?? 0
            let bytes = MemoryLayout<Slot>.stride + key.src.utf8.count + (good?.utf8.count ?? 0)
                + sceneBytes + (built.memory?.heapBytes() ?? 0)
            let settledKey = Lookup(src: key.src, style: key.style, hover: key.hover, growing: true,
                                    hash: 0, fontEpoch: postEpoch, webGeneration: key.webGeneration)
            slots[i] = Slot(id: id, settled: true, key: settledKey, built: built, held: held, goodSource: good,
                            bytes: bytes, used: slots[i].used, commit: slots[i].commit)
            syncGauge()
        }

        mutating func forget(_ id: FenceId) {
            if let i = slots.firstIndex(where: { $0.id == id }) {
                slots.remove(at: i)
                syncGauge()
            }
        }

        mutating func trim(at commit: UInt64) {
            slots.removeAll { $0.commit > 0 && commit > $0.commit && commit - $0.commit > Self.stale }
            if slots.isEmpty { slots = [] }
            else if slots.capacity > min(Self.limit, 2 * slots.count) { slots = slots.map { $0 } }
            syncGauge()
        }
    }

    static func fencesSlot() -> RuntimeSlot<Fences> {
        runtimeSlotWithTrim(Fences.init, rest: { $0.trim(at: $1) }, trim: { $0.trim(at: $1) })
    }

    private static func extendsLines(_ src: String, previous: String) -> Bool {
        guard !previous.isEmpty, src.utf8.starts(with: previous.utf8) else { return false }
        let next = src.utf8.dropFirst(previous.utf8.count).first
        return next == 10 || next == 13
    }

    static func growingFence(
        _ id: FenceId, _ source: String, style: MermaidTheme, hover: (MermaidHover, Color)?
    ) -> (result: Result<Shared, MermaidError>, held: Bool) {
        var end = source.endIndex
        while end > source.startIndex {
            let i = source.index(before: end)
            guard source[i] == "\n" || source[i] == "\r" || source[i] == "\r\n" else { break }
            end = i
        }
        let src = end == source.endIndex ? source : String(source[..<end])
        let key = Lookup(src: src, style: style, hover: hover, growing: true, hash: 0)
        let slot = fencesSlot()
        let previous = slot.withValue { $0.touch(id, key: key, at: runtimeCommitGeneration()) }
        if let previous, previous.key.src.utf8.elementsEqual(src.utf8) {
            return (previous.built.result, previous.held)
        }

        #if os(WASI) && RUNE_BROWSER_ASSETS
        if MermaidBrowser.usesPackets {
            let growing = previous?.goodSource.map { extendsLines(src, previous: $0) } ?? false
            let built = MermaidBrowser.scene(src, style: style, hover: hover, previous: .some(nil),
                                             fence: id, reset: !growing)
            if case .failure(.moduleUnavailable) = built.result {
                if growing, let previous, previous.built.shared != nil { return (previous.built.result, true) }
                return (built.result, false)
            }
            return settleFence(id, key: key, previous: previous, result: built)
        }
        #endif
        var built: Built
        if let previous, extendsLines(src, previous: previous.key.src) {
            let pre = Lookup(src: src, style: style, hover: hover, growing: true)
            built = build(src, theme: style, hover: hover, prev: .some(previous.built.memory))
            cacheBuilt(pre, built)
        } else {
            built = growingBuilt(src, theme: style, hover: hover)
        }
        return settleFence(id, key: key, previous: previous, result: built)
    }

    private static func settleFence(
        _ id: FenceId, key: Lookup, previous: Fences.Slot?, result: Built
    ) -> (result: Result<Shared, MermaidError>, held: Bool) {
        if case .failure(.moduleUnavailable) = result.result { return (result.result, false) }
        let src = key.src, slot = fencesSlot()
        var built = result
        var held = false
        var good: String? = src
        if case .failure(let error) = built.result {
            if error.recoverable, let previous, let lastGood = previous.goodSource,
               extendsLines(src, previous: lastGood), previous.built.shared != nil {
                held = true
                good = lastGood
                built = previous.built
            } else {
                good = nil
                built.memory = nil
            }
        }
        if let epoch = settledEpoch(key.fontEpoch, TextMeasure.currentFontEpoch),
           key.webGeneration == webModuleGeneration() {
            slot.withValue { $0.store(id, key: key, postEpoch: epoch, built: built, held: held, good: good) }
        }
        return (built.result, held)
    }
}
