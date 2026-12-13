import Foundation
#if os(Android)
import Android
#endif
import RuneMotion
import RuneTaffy
#if canImport(CoreText) && canImport(CoreGraphics)
import CoreText
#endif

/// The node and inherited layout state produced before a subtree is visited.
fileprivate struct SyncPrepared {
    var myIndex: Int
    var storePathId: RuneMotion.NodeId
    var runtimePathId: RuneMotion.NodeId
    var keyHash: UInt64
    var areas: [String: RuneTaffy.GridTemplateArea]?
    var childSX: TaffyBridge.ScrollXChild?
    var nodeFlow: Flow
    var nodeDirected: Bool
    var isRow: Bool
    var measureHash: UInt64?
    var isRedacted: Bool
    var aspectFit: Int?
    var trailingChildOrd: Int? = nil
    var trailingEntryIndex: Int? = nil
    var inlineEntryIndex: Int? = nil
    /// `El.lineWidget` children laid out in their text gaps, outside the flex flow (8f48c9eb7).
    var lineWidgetEntryIndex: Int? = nil
}

private final class TrailingChildSizesBox: @unchecked Sendable {
    var byParent: [Int: Vec2] = [:]
}

private struct TrailingEntry {
    var parentIndex: Int
    var childOrd: Int
    var childFlatIndex: Int
    var gap: Float
    var resolved: ElResolvedText
    var nodeFlow: Flow
    var textAlignY: Align?
}

/// Label children participate in the text run instead of the parent's flex layout.
private struct InlineEntry {
    var parentIndex: Int
    var resolved: ElResolvedText
    var usesLiveContent: Bool = false
    var align: TextAlign
    var textAlignY: Align?
    var ordinals: [Int]
    var childFlat: [Int: Int] = [:]
}

/// A text field's `El.lineWidget` children: placed in the gaps its layout opens below visual
/// lines (`commit/inline.rs::place_line_widgets`, 8f48c9eb7).
private final class LineWidgetEntry {
    let parentIndex: Int
    let nodeId: RuneMotion.NodeId
    /// Shared by the input's measurement closure and the placement pass.
    /// The authored element and the text cache retain the ungapped layout.
    var resolved: ElResolvedInput
    var measuredWidth: Float?
    /// Direct child ordinal -> flat index, filled as the children are visited.
    var childFlat: [Int: Int] = [:]

    init(parentIndex: Int, nodeId: RuneMotion.NodeId, resolved: ElResolvedInput) {
        self.parentIndex = parentIndex
        self.nodeId = nodeId
        self.resolved = resolved
    }
}

/// Reconciles Rune elements with the per-runtime Taffy store, retaining node styles,
/// child lists, measurements and solved geometry across view commits.
final class RetainedLayoutCoordinator {
    /// Set only on an isolated FrameSnapshot pass. A secure ancestor may
    /// contain ordinary leaves whose displayed text must remain unchanged.
    var maskedSnapshotLeaves = Set<RuneMotion.NodeId>()

    /// Initial context of an independently sized subtree. IDs and paragraph
    /// direction must be identical to a full root-down solve.
    struct SubtreeRoot {
        let path: String
        let parentFlow: Flow
        let parentDirected: Bool
    }

    struct TextLayoutRecord {
        var box: TextLayoutBox
        var isInput: Bool
    }

    final class TextLayoutCollector: @unchecked Sendable {
        var map: [RuneMotion.NodeId: TextLayoutRecord] = [:]
        var mounted: [RuneMotion.NodeId: TextLayoutRecord]?
        var liveIds: Set<RuneMotion.NodeId> = []
        let intrinsicShapes = IntrinsicTextShapes()
    }

    private struct TextLeafFallback {
        var index: Int
        var nodeId: RuneMotion.NodeId
        var shapeKey: TextShapeKey
        var text: String {
            // Paint-only spans keep the authored text in the paragraph request.
            !isInput && paragraphs == nil && shapeKey.spans?.isEmpty == false ? "" : shapeKey.authText
        }
        var isInput: Bool
        /// A field or by-line label keeps its paragraph route even when only ink changed and measurement was skipped.
        var paragraphs: ParagraphRequest? = nil
    }

    /// Flat storage for label text measurement avoiding a per-leaf heap closure allocation.
    private struct LabelMeasure: @unchecked Sendable {
        var resolved: ElResolvedText
        var labelKey: TextShapeKey?
        var byLineReq: ParagraphRequest?
        var isClampedOrEllipsis: Bool
        var widthIndependent: Bool
    }

    // Supply the current pass's collector and node identity to transferred input measures.
    private struct TextMeasurement {
        var size: Vec2
        var first: Float?
        var last: Float?
        var textHeight: Float
    }
    private typealias Measure = (Float?, Bool, TextLayoutCollector?, RuneMotion.NodeId) -> TextMeasurement
    private enum MeasureBox: @unchecked Sendable {
        case label(Int32)
        case fixed(Vec2)
        case content(Measure)
        case picture(ratio: Float)
    }

    private struct MemoEnvironment: Equatable {
        let textSystem: ObjectIdentifier
        let fontEpoch: UInt64
        let language: String?
        let smoothing: FontSmoothing
        let scale: Float
        let collectsText: Bool
    }

    private typealias OverflowLeaf = (index: Int, id: RuneMotion.NodeId, text: ElResolvedText)

    /// Postorder ranges while a disjoint outer memo is being prepared. Nested memos retain
    /// slices of the same captured storage, so a changed outer version can still transfer
    /// its unchanged inner cards without storing the tree once per nesting level.
    private struct MemoRecord {
        weak var identity: AnyObject?
        var root: SyncPrepared
        var nodes: Range<Int>
        var leaves: Range<Int>
        var overflow: Range<Int>
        var labelMeasures: Range<Int>
        var nestedStart: Int
    }

    /// The solver may move a memo root while every descendant keeps its local layout.
    /// Keep the solved child buffer intact for the flatten pass in that case.
    private final class MemoGeometry {
        let descendants: ArraySlice<RetainedLayoutKey>
        init(descendants: ArraySlice<RetainedLayoutKey>) { self.descendants = descendants }

        // A cached subtree can sit out entire solves. Only the copy used by
        // the previous publication can be validated with this frame's bits.
        var checkedGeneration: UInt64?
        var checkedKey: UInt64?
        var checkedSlot: SlotId?
        var rootBox = RuneTaffy.Layout.zero
        var descendantBoxes: [RuneTaffy.Layout] = []
        var result: LayoutEngine.ResultNode?
    }

    /// A virtual row builder returned this exact immutable root. Retain its slot as well
    /// as its children only while its path, inherited style and flow context still match.
    private final class VirtualRowRoot {
        weak var source: AnyObject?
        let key: String
        let parent: SyncPrepared

        init(_ source: AnyObject, key: String, parent: SyncPrepared) {
            self.source = source
            self.key = key
            self.parent = parent
        }

        func matches(_ row: AnyObject, key: String, parent current: SyncPrepared) -> Bool {
            source === row && self.key.utf8.elementsEqual(key.utf8) && parent.storePathId == current.storePathId &&
                parent.runtimePathId == current.runtimePathId && parent.nodeFlow == current.nodeFlow &&
                parent.nodeDirected == current.nodeDirected && parent.isRow == current.isRow &&
                parent.childSX == current.childSX && parent.areas == current.areas
        }
    }

    private final class MemoSpan {
        let record: MemoRecord
        var root: SyncPrepared { record.root }
        let nodes: ArraySlice<PreparedNode>
        let childOffsets: ArraySlice<Int>
        let childOffsetBase: Int32
        let slotKeys: ArraySlice<RetainedLayoutKey>
        let leaves: ArraySlice<TextLeafFallback>
        let overflow: ArraySlice<OverflowLeaf>
        let labelMeasures: ArraySlice<LabelMeasure>
        let nested: ArraySlice<MemoRecord>
        let isGroupRoot: Bool
        let geometry: MemoGeometry?
        var virtualRoot: VirtualRowRoot?

        init(record: MemoRecord, nodes: ArraySlice<PreparedNode>, childOffsets: ArraySlice<Int>,
             childOffsetBase: Int32, slotKeys: ArraySlice<RetainedLayoutKey>,
             leaves: ArraySlice<TextLeafFallback>, overflow: ArraySlice<OverflowLeaf>,
             labelMeasures: ArraySlice<LabelMeasure>, nested: ArraySlice<MemoRecord>,
             isGroupRoot: Bool, geometry: MemoGeometry?) {
            self.record = record
            self.nodes = nodes
            self.childOffsets = childOffsets
            self.childOffsetBase = childOffsetBase
            self.slotKeys = slotKeys
            self.leaves = leaves
            self.overflow = overflow
            self.labelMeasures = labelMeasures
            self.nested = nested
            self.isGroupRoot = isGroupRoot
            self.geometry = geometry
        }

        func hasSameChildContext(_ prepared: SyncPrepared) -> Bool {
            root.isRow == prepared.isRow && root.childSX == prepared.childSX &&
                root.nodeFlow == prepared.nodeFlow && root.nodeDirected == prepared.nodeDirected &&
                root.areas == prepared.areas
        }
    }

    private typealias SyncResult = (idx: Int, slot: SlotId, dirty: Bool)

    private struct MemoMark {
        let identity: AnyObject
        let wasRecording: Bool
        let firstLeaf: Int
        let firstOverflow: Int
        let firstLabelMeasure: Int
        let previousLabels: (base: Int, keys: [Int: TextShapeKey])?
        let firstRecord: Int
        let virtualRoot: VirtualRowRoot?
    }

    private struct SyncVisit<State> {
        let prepared: SyncPrepared
        let childMark: Int
        let childOffsetMark: Int
        let children: [El<State>]
        let virtualRows: [String: Runtime<State>.CachedVirtualRow]?
        var childKeys: [String: Int] = [:]
        var childCountSoFar: Int = 0
        var childrenDirty = false
        let memo: MemoMark?
    }

    private enum SyncStep<State> {
        case visit(SyncVisit<State>)
        case finished(SyncResult)
    }

    /// Preorder edges are relative to this node, so sibling insertions preserve an entire memo slice.
    private struct PreparedNode: Sendable {
        var segmentKey: String?
        var segmentIndexOrDup: Int32
        var storeKey: UInt64
        var runtimeId: RuneMotion.NodeId
        var screenIdentity: Bool
        var parentOffset: Int?
        var slot: SlotId = SlotId()
        var contentStyle: TaffyBridge.ContentExtent.Child
        var scrollsX: Bool
        var clipsLinesX: Bool
        var measure: MeasureBox?
        var childOffsetStart: Int32 = 0
        var childOffsetCount: Int32 = 0
        var flow: Flow = .ltr
        var pin: DirPin = .flowing
        var textAlignY: Align = .start
    }

    private var store = RuneTaffy.LayoutEngine()
    private var boxGeneration: UInt64 = 0
    private var publishedBoxes: UInt64?
    private(set) var skippedBoxReads = 0

    /// Arm tracking only when the corresponding flattened tree was installed.
    /// Aborted measurements and size probes must not erase pending writes.
    func commitLayout() {
        #if !BaselineTaffy
        publishedBoxes = boxGeneration
        store.clearBoxWritten()
        #endif
    }

    private func descendantsUnchanged(
        _ cache: MemoGeometry, root: RuneTaffy.Layout, node: borrowing PreparedNode
    ) -> Bool {
        #if !BaselineTaffy
        if let publishedBoxes, cache.checkedGeneration == publishedBoxes,
           boxGeneration == publishedBoxes &+ 1, store.boxesCleanSinceApply,
           node.storeKey == cache.checkedKey, node.slot == cache.checkedSlot,
           root == cache.rootBox, root.size.width > 0, root.size.height > 0,
           root.location.x.bitPattern == cache.rootBox.location.x.bitPattern,
           root.location.y.bitPattern == cache.rootBox.location.y.bitPattern,
           cache.descendants.count == cache.descendantBoxes.count {
            // LayoutStore checked key ownership before lending these slots.
            // Moved or discarded candidates still use full box comparison.
            var untouched = true
            for child in cache.descendants where store.isBoxWritten(child.slot) {
                untouched = false
                break
            }
            if untouched {
                skippedBoxReads += cache.descendants.count
                return true
            }
        }
        #endif
        return store.geometryMatches(cache.descendants, reversedBoxes: cache.descendantBoxes)
    }
    /// Detached memo projections must not pin retired layout slots.
    internal var liveSlotCount: Int { store.liveCount }
    var supportsSubtreeLayout: Bool { store.supportsSubtreeLayout }

    /// Counters cover every solve in a commit (including size fitting,
    /// placement retries and changing row heights). Node count itself is the
    /// size of the applied tree, independent of the number of trials.
    struct LayoutWork {
        var solverVisits = 0
        var placedNodes = 0
        var textVisitedNodes = 0
        var kind: String?

        mutating func append(_ other: Self) {
            solverVisits += other.solverVisits
            placedNodes += other.placedNodes
            textVisitedNodes += other.textVisitedNodes
        }
    }
    var work = LayoutWork()
    let boundary = RemountBoundaryCache()
    var liveSizes: [LiveSizeSlot: LiveSizeSample] = [:]
    private var memoSpans: [ObjectIdentifier: MemoSpan] = [:]
    private var memoEnvironment: MemoEnvironment?
    private var lastMemoLayout: LayoutEngine.ResultNode?
    private(set) var reusedMemoGeometry = false
    /// Number of descendants whose prepared style and measurement were transferred on this pass.
    private(set) var reusedMemoNodeCount = 0
    private(set) var reusedVirtualRowRootCount = 0
    private var lastViewport: Vec2 = Vec2(-1, -1)
    private var lastFitHeight: Bool = false
    private var lastFitWidth: Bool = false

    // Reusable scratch buffers across commits (trimmed on sparse shrink so swap memory stays tight).
    private var spareFlat: [PreparedNode] = []
    private var spareFlatChildOffsets: [Int] = []
    private var spareVisitChildOffsets: [Int] = []
    private var sparePendingStyles: [RuneTaffy.TaffyStyle] = []
    private var spareLabelMeasures: [LabelMeasure] = []
    private var spareNonSecretLeaves: [TextLeafFallback] = []
    private var spareOverflowLeaves: [OverflowLeaf] = []
    private var spareMemoRecords: [MemoRecord] = []
    private var spareGeometryRuns: [(range: Range<Int>, cache: MemoGeometry)] = []
    private var spareSolved: [(RuneTaffy.Layout, LayoutEngine.ResultNode)] = []
    // Track writes separately from displayed bytes. An instant write of the
    // same label is a command to finish the current frame animation.
    var liveTextModes: [RuneMotion.NodeId: (source: ObjectIdentifier, revision: UInt64)] = [:]

    /// The retained Taffy tree already owns the layout. Keep its compact
    /// measurement inputs only while this window has live layout bindings.
    /// The next ordinary solve replaces the entire index, including slots
    /// that Taffy has compacted and nodes currently playing an exit.
    private struct LiveDimension {
        let index: Int
        let style: RuneTaffy.TaffyStyle
        let fit: Int?
        let parentRow: Bool
    }

    private struct LiveLabel {
        let index: Int
        let direction: TextFlow?
        let source: ObjectIdentifier
        var text: String
    }

    private final class LiveLayoutIndex {
        var nodes: [PreparedNode] = []
        var children: [Int] = []
        var labels: [LabelMeasure] = []
        var leaves: [TextLeafFallback] = []
        var overflow: [OverflowLeaf] = []
        var inline: [InlineEntry] = []
        var trailing: [TrailingEntry] = []
        var trailingSizes: TrailingChildSizesBox?
        var dimensions: [LiveDimension] = []
        var texts: [LiveLabel] = []
        var fits: [(ratio: Float, raw: RuneTaffy.TaffyStyle)] = []
        var fitOrder: [(index: Int, fit: Int)] = []
        var anchors: [Int: RuneTaffy.TaffyStyle] = [:]
        var ids: Set<RuneMotion.NodeId> = []
        var limits: OverlaySizingConfig?
        var intrinsicRoot: RuneTaffy.TaffyStyle?
        var mirrored = false
        var armed = false
        var allowsTextSubtree = false
        var textDependencies: [Int] = []
        var textSubtree: Range<Int>?
        var bytes: Int {
            func bytes<T>(_ values: borrowing [T]) -> Int { values.capacity * MemoryLayout<T>.stride }
            return bytes(nodes) + bytes(children) + bytes(labels) + bytes(leaves)
                + bytes(overflow) + bytes(inline) + bytes(trailing) + bytes(dimensions) + bytes(texts)
                + bytes(fits) + bytes(fitOrder) + bytes(textDependencies) + ids.capacity * MemoryLayout<RuneMotion.NodeId>.stride
                + anchors.capacity * MemoryLayout<(Int, RuneTaffy.TaffyStyle)>.stride
        }
    }

    private var liveIndex: LiveLayoutIndex?
    // The generic label payload lives only across a synchronous invocation
    // of tryRelayoutPass. A failed or skipped invocation must also clear it.
    private var livePatch: Any?
    private(set) var indexedLiveSolves: UInt64 = 0
    private(set) var indexedLivePatches: Int = 0
    private(set) var indexedLiveReflows: Int = 0
    private(set) var lastIndexedTextSubtree: Range<Int>?
    var indexedLiveBytes: Int { liveIndex?.bytes ?? 0 }

    func armLiveIndex<State>(in runtime: Runtime<State>) {
        guard let index = liveIndex, !index.armed else { return }
        guard index.nodes.count == runtime.flatNodes.count, !boundary.admitted else {
            liveIndex = nil
            return
        }
        var dimensions = 0, labels = 0
        for i in runtime.layoutObservers.liveSamples {
            let el = runtime.flatNodes[i].el
            if el.hasLiveSize { dimensions += 1 }
            if el._cold?.liveTextLayout?.reflow == true { labels += 1 }
        }
        // A retained memo can supply a live leaf without calling syncPrepare.
        // Never patch an incomplete index.
        guard dimensions == index.dimensions.count, labels == index.texts.count,
              index.nodes.indices.allSatisfy({ index.nodes[$0].runtimeId == runtime.flatNodes[$0].nodeId })
        else { liveIndex = nil; return }
        // A fitted box or dependent overlay locks its own branch, not
        // every unrelated label in the window. Capture the endpoints once
        // per mount so a reflow doesn't rescan the surrounding tree.
        index.allowsTextSubtree = store.supportsSubtreeLayout && !index.texts.isEmpty
            && index.dimensions.isEmpty && index.trailing.isEmpty
            && index.inline.isEmpty && index.limits == nil
        if index.allowsTextSubtree {
            let nodes = runtime.flatNodes
            for i in nodes.indices {
                let el = nodes[i].el
                if el.portalMeta != nil { index.allowsTextSubtree = false; break }
                if el.layout.aspectFit != nil { index.textDependencies.append(i) }
                if el._cold?.spanYOfKey != nil {
                    index.textDependencies.append(i)
                    if let target = Runtime<State>.verticalSpanTarget(i, nodes: nodes) {
                        index.textDependencies.append(target.target)
                    }
                }
                if let anchor = el.anchor {
                    index.textDependencies.append(i)
                    if !anchor.backdrop || anchor.fit,
                       let target = runtime.anchorPaintOrder.targets[nodes[i].nodeId] {
                        index.textDependencies.append(target)
                    }
                    if let key = anchor.boundaryKey {
                        let end = runtime.retainedSubtreeEnd(i)
                        if let target = nodes.indices.first(where: {
                            ($0 < i || $0 >= end) && matchesAuthoredKey(nodes[$0].key, key)
                        }) {
                            index.textDependencies.append(target)
                        }
                    }
                }
            }
        }
        index.armed = true
    }

    /// In a preorder tree the first and last dirty leaves identify the
    /// smallest common enclosing range. A definite ancestor of that range
    /// can retain its external position, size and the surrounding solve.
    private func textSubtree<State>(
        in runtime: Runtime<State>, changed: [Int: El<State>]
    ) -> Range<Int>? {
        guard let first = changed.keys.min(), let last = changed.keys.max() else { return nil }
        var current = runtime.flatNodes[first].ancestorIndex
        while let i = current, i > 0 {
            let node = runtime.flatNodes[i]
            if runtime.independentReflowAncestor(i), node.el.layout.scrollbarWidth == 0 {
                let end = runtime.retainedSubtreeEnd(i)
                if end > last {
                    let range = i..<end
                    guard liveIndex?.textDependencies.contains(where: range.contains) != true else { return nil }
                    return range
                }
            }
            current = node.ancestorIndex
        }
        return nil
    }

    func prepareLivePatch<State>(in runtime: Runtime<State>) {
        livePatch = nil
        guard let index = liveIndex, index.armed, !boundary.admitted,
              index.nodes.count == runtime.flatNodes.count,
              !runtime.pendingResizeRelayout, runtime.frozenSelectionTexts.isEmpty else { return }
        var changed: [Int: El<State>] = [:]
        for slot in index.texts {
            let node = runtime.flatNodes[slot.index]
            guard node.nodeId == index.nodes[slot.index].runtimeId,
                  let source = node.el.liveText, ObjectIdentifier(source) == slot.source else { return }
            if !source.get().utf8.elementsEqual(slot.text.utf8) { changed[slot.index] = node.el }
        }
        for slot in index.dimensions {
            guard runtime.flatNodes[slot.index].nodeId == index.nodes[slot.index].runtimeId else { return }
        }
        index.textSubtree = index.allowsTextSubtree ? textSubtree(in: runtime, changed: changed) : nil
        livePatch = changed
    }

    func discardLivePatch() { livePatch = nil }

    func rejectLiveIndex() {
        livePatch = nil
        liveIndex = nil
    }

    /// The bounded solver has its own slot namespace. Follow authored child
    /// indices in the outer tree, including through a keyed root. Never copy
    /// slot IDs from the subtree into the full store.
    func applyBoundaryBaselines(_ values: [Float?], at path: [Int]) {
        guard var slot = boundary.rootSlot, !values.isEmpty else { return }
        var changed = false
        for depth in 0...path.count {
            let index = path.count - depth
            if index < values.count, store.firstBaseline(slot) != values[index] {
                store.setFirstBaseline(slot, values[index])
                changed = true
            }
            guard depth < path.count else { break }
            var children = store.childIds(slot)
            for _ in 0..<path[depth] { _ = children.next() }
            guard let next = children.next() else { break }
            slot = SlotId.from(next)
        }
        if changed {
            lastMemoLayout = nil
            // Per-span box checks omit baselines. Invalidate the solved
            // geometry only, retaining the cached styles and measurements.
            for span in memoSpans.values { span.geometry?.result = nil }
        }
    }

    var storageStats: RuneTaffy.StorageStats {
        store.storageStats()
    }

    var estimatedStorageBytes: Int {
        func bytes<T>(_ buffer: borrowing [T]) -> Int { buffer.capacity * MemoryLayout<T>.stride }
        var size = storageStats.totalRetainedBytes
        size += bytes(spareFlat) + bytes(spareFlatChildOffsets) + bytes(spareVisitChildOffsets)
        size += bytes(sparePendingStyles) + bytes(spareLabelMeasures) + bytes(spareNonSecretLeaves)
        size += bytes(spareOverflowLeaves) + bytes(spareMemoRecords) + bytes(spareGeometryRuns) + bytes(spareSolved)
        size += indexedLiveBytes
        return size
    }

    /// Memo spans keep stable slot identities. Reclaim capacity in place so a
    /// post-rest commit can continue to reuse mounted spans and measurement keys.
    func trim(idleRest: Bool) {
        store.trimInPlace(idleRest: idleRest)
        if idleRest {
            rejectLiveIndex()
            spareFlat = []
            spareFlatChildOffsets = []
            spareVisitChildOffsets = []
            sparePendingStyles = []
            spareLabelMeasures = []
            spareNonSecretLeaves = []
            spareOverflowLeaves = []
            spareMemoRecords = []
            spareGeometryRuns = []
            spareSolved = []
        }
    }

    /// Drops retained memo spans and forces a full Taffy re-solve on the next commit (hot reload).
    func invalidateForHotReload() {
        rejectLiveIndex()
        liveTextModes.removeAll()
        memoSpans.removeAll(keepingCapacity: true)
        lastMemoLayout = nil
        store.markAllDirty()
    }

    @inline(__always)
    private static func resetSpare<T>(_ array: inout [T], highWater: Int) {
        let keep = array.capacity <= max(128, highWater * 4)
        array.removeAll(keepingCapacity: keep)
    }

    /// A picture derives its automatic side from the clamped size of the other one.
    /// Percentages with limits resolve during layout, once the parent's size is known.
    private static func configurePicture(_ pixels: Pixels?, style: inout LayoutStyle) -> Float? {
        guard let pixels, style.aspectRatio == nil, (style.width == .auto) != (style.height == .auto) else { return nil }
        let size = pixels.size
        guard size.width > 0, size.height > 0 else { return nil }
        let ratio = Float(size.width) / Float(size.height)
        let hasWidth = style.height == .auto
        let lower = hasWidth ? style.minWidth : style.minHeight
        let upper = hasWidth ? style.maxWidth : style.maxHeight
        if lower != .auto || upper != .auto {
            let specified = hasWidth ? style.width : style.height
            let minimum = lower.resolve(against: nil)
            let maximum = upper.resolve(against: nil)
            guard var points = specified.resolve(against: nil), lower == .auto || minimum != nil,
                  upper == .auto || maximum != nil else { return ratio }
            if let maximum { points = min(points, maximum) }
            if let minimum { points = max(points, minimum) }
            if hasWidth { style.width = .points(points) } else { style.height = .points(points) }
        }
        style.aspectRatio = ratio
        return nil
    }

    func compute<State>(
        root rootEl: El<State>,
        state: State,
        viewport: Vec2,
        pixelScale: Float,
        textSystem: TextSystem,
        sampleLiveScalar: ((LiveSource) -> Float)? = nil,
        anchorBounds: SIMD4<Float>? = nil,
        fitHeight: Bool = false,
        fitWidth: Bool = false,
        overlayLimits: OverlaySizingConfig? = nil,
        textLayouts: TextLayoutCollector? = nil,
        virtualRows: [String: [String: Runtime<State>.CachedVirtualRow]] = [:],
        subtree: SubtreeRoot? = nil,
        onLiveIdsReady: ((Set<RuneMotion.NodeId>) -> Void)? = nil
    ) -> LayoutEngine.ResultNode {
        boxGeneration &+= 1
        skippedBoxReads = 0
        var flat: [PreparedNode] = []
        var flatChildOffsets: [Int] = []
        var visitChildOffsetScratch: [Int] = []
        var pendingStyles: [RuneTaffy.TaffyStyle] = []
        var labelMeasures: [LabelMeasure] = []
        var nonSecretLeaves: [TextLeafFallback] = []
        var overflowLeaves: [OverflowLeaf] = []
        var memoRecords: [MemoRecord] = []
        var geometryRuns: [(range: Range<Int>, cache: MemoGeometry)] = []
        var solved: [(RuneTaffy.Layout, LayoutEngine.ResultNode)] = []

        swap(&flat, &spareFlat)
        swap(&flatChildOffsets, &spareFlatChildOffsets)
        swap(&visitChildOffsetScratch, &spareVisitChildOffsets)
        swap(&pendingStyles, &sparePendingStyles)
        swap(&labelMeasures, &spareLabelMeasures)
        swap(&nonSecretLeaves, &spareNonSecretLeaves)
        swap(&overflowLeaves, &spareOverflowLeaves)
        swap(&memoRecords, &spareMemoRecords)
        swap(&geometryRuns, &spareGeometryRuns)
        swap(&solved, &spareSolved)

        var indexForNextFrame: LiveLayoutIndex?
        defer {
            if let retained = indexForNextFrame {
                swap(&retained.nodes, &flat)
                swap(&retained.children, &flatChildOffsets)
                swap(&retained.labels, &labelMeasures)
                swap(&retained.leaves, &nonSecretLeaves)
                swap(&retained.overflow, &overflowLeaves)
            }
            liveIndex = indexForNextFrame
            let flatCount = flat.count
            let childCount = flatChildOffsets.count
            let labelCount = labelMeasures.count
            let leafCount = nonSecretLeaves.count
            let ovCount = overflowLeaves.count
            Self.resetSpare(&flat, highWater: flatCount)
            Self.resetSpare(&flatChildOffsets, highWater: childCount)
            Self.resetSpare(&visitChildOffsetScratch, highWater: 64)
            Self.resetSpare(&pendingStyles, highWater: 64)
            Self.resetSpare(&labelMeasures, highWater: labelCount)
            Self.resetSpare(&nonSecretLeaves, highWater: leafCount)
            Self.resetSpare(&overflowLeaves, highWater: ovCount)
            Self.resetSpare(&memoRecords, highWater: 32)
            Self.resetSpare(&geometryRuns, highWater: 32)
            Self.resetSpare(&solved, highWater: 64)
            swap(&flat, &spareFlat)
            swap(&flatChildOffsets, &spareFlatChildOffsets)
            swap(&visitChildOffsetScratch, &spareVisitChildOffsets)
            swap(&pendingStyles, &sparePendingStyles)
            swap(&labelMeasures, &spareLabelMeasures)
            swap(&nonSecretLeaves, &spareNonSecretLeaves)
            swap(&overflowLeaves, &spareOverflowLeaves)
            swap(&memoRecords, &spareMemoRecords)
            swap(&geometryRuns, &spareGeometryRuns)
            swap(&solved, &spareSolved)
        }

        let liveHint = max(32, store.liveCount)
        if flat.capacity < liveHint { flat.reserveCapacity(liveHint) }
        if flatChildOffsets.capacity < liveHint { flatChildOffsets.reserveCapacity(liveHint) }
        var aspectFits: [(ratio: Float, raw: RuneTaffy.TaffyStyle)] = []
        var aspectFitOrder: [(index: Int, fit: Int)] = []
        var anchorStyles: [Int: RuneTaffy.TaffyStyle] = [:]
        let fEpoch = textSystem.currentFontEpoch
        let langTag = textSystem.language
        let storeRootPath = subtree?.path ?? "/0"
        let keyedRootPath = subtree == nil ? rootEl.storageKeyId.map { "/@\($0)" } : nil

        let storeRootId = RuneMotion.NodeId.hash(storeRootPath)
        let runtimeRootId = keyedRootPath.map(RuneMotion.NodeId.hash) ?? storeRootId

        if lastViewport != viewport || lastFitHeight != fitHeight || lastFitWidth != fitWidth {
            rejectLiveIndex()
            lastMemoLayout = nil
            lastViewport = viewport
            lastFitHeight = fitHeight
            lastFitWidth = fitWidth
            store.markAllDirty()
        }

        let scale = pixelScale
        let environment = MemoEnvironment(textSystem: ObjectIdentifier(textSystem), fontEpoch: fEpoch,
            language: langTag, smoothing: textSystem.smoothing, scale: scale, collectsText: textLayouts != nil)
        if memoEnvironment != environment {
            rejectLiveIndex()
            if memoEnvironment != nil { store.markAllDirty() }
            lastMemoLayout = nil
            memoEnvironment = environment
            memoSpans.removeAll(keepingCapacity: true)
        }
        let liveLabels = livePatch as? [Int: El<State>]
        let patch = liveLabels != nil && liveIndex?.limits == overlayLimits
            && subtree == nil && onLiveIdsReady != nil ? liveIndex : nil
        livePatch = nil
        liveIndex = nil
        lastIndexedTextSubtree = nil
        if patch == nil { store.beginCommit() }
        var liveDimensions: [LiveDimension] = []
        var liveTexts: [LiveLabel] = []
        var canIndex = subtree == nil && onLiveIdsReady != nil && textLayouts != nil
        var nextMemoSpans: [ObjectIdentifier: MemoSpan] = [:]
        if !memoSpans.isEmpty { nextMemoSpans.reserveCapacity(memoSpans.count) }
        var recordingMemo = false
        var memoLabels: (base: Int, keys: [Int: TextShapeKey])?
        reusedMemoNodeCount = 0
        reusedVirtualRowRootCount = 0
        reusedMemoGeometry = false
        var geometryChanged = false
        var hasMirroredFlow = false
        let trailingSizes = patch?.trailingSizes ?? TrailingChildSizesBox()
        var trailingEntries: [TrailingEntry] = []
        var inlineEntries: [InlineEntry] = []
        var lineWidgetEntries: [LineWidgetEntry] = []
        var trailingOverrideRects: [Int: MotionRect] = [:]

        /// Reconstructs the runtime path string on demand (only for containers with `virtualEstimate` when `virtualRows` is non-empty).
        func runtimePathString(for index: Int) -> String {
            var chain: [Int] = []
            var cur = index
            while let offset = flat[cur].parentOffset {
                chain.append(cur)
                cur += offset
            }
            var result = keyedRootPath ?? storeRootPath
            for nodeIdx in chain.reversed() {
                let n = flat[nodeIdx]
                result.append("/")
                if let key = n.segmentKey {
                    result.append("@")
                    result.append(key)
                    if n.segmentIndexOrDup > 0 {
                        result.append("#dup")
                        result.append(String(n.segmentIndexOrDup))
                    }
                } else {
                    result.append(String(n.segmentIndexOrDup))
                }
            }
            return result
        }

        func hashTextGeometry(_ hasher: inout Hasher, key: TextShapeKey?, text: String,
                              spans: [TextSpan]?, pills: [PillChip], style: TextStyle) {
            if let key {
                // The mounted leaf already fingerprinted its UTF-8 text and metric attributes.
                hasher.combine(key)
            } else {
                var content = text
                content.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
                hasher.combine(TextSpan.layoutSpans(spans))
                hasher.combine(pills)
                hasher.combine(style)
                hasher.combine(scale)
                if style.fontSmoothing == .systemDefault { hasher.combine(textSystem.smoothing) }
            }
        }

        func makeMeasure(el: borrowing El<State>, nodeId: RuneMotion.NodeId, flatIndex: Int, forcedTextFlow: TextFlow?, nodeFlow: Flow) -> (box: MeasureBox?, hash: UInt64?, redacted: Bool, trailingResolved: ElResolvedText?) {
            if !maskedSnapshotLeaves.isEmpty, maskedSnapshotLeaves.contains(nodeId) {
                // As in layout_masked_secure_snapshot, no authored spans, byte
                // ranges, paragraph breaks, line widgets or wrapping survive.
                let text = textSystem.shapeSecureSnapshot(
                    mask: TextSystem.secureSnapshotMask, style: el.textStyle, pixelScale: scale
                )
                let measurement = TextMeasurement(size: text.size, first: text.lineBaselinesPx.first,
                    last: text.lineBaselinesPx.last, textHeight: text.size.y)
                return (.content { _, _, _, _ in measurement }, 0, true, nil)
            }
            let trailingSpec = el.trailingLastLineSpec
            guard el.children.isEmpty || trailingSpec != nil || el._cold?.inlineBoxes != nil || (el.hasEditLens && el.hasLineWidgets) else { return (nil, nil, false, nil) }
            if el.hasEditLens, let editLens = el.handlers.editLens {
                let rawEdit = editLens.get(state)
                let resolved = ElDisplayResolver.resolveInput(
                    el: el,
                    edit: rawEdit,
                    fallbackDirection: forcedTextFlow
                )
                let widgetEntry: LineWidgetEntry?
                if el.hasLineWidgets {
                    let entry = LineWidgetEntry(parentIndex: flatIndex, nodeId: nodeId, resolved: resolved)
                    lineWidgetEntries.append(entry)
                    widgetEntry = entry
                } else {
                    widgetEntry = nil
                }
                let measureStr = resolved.renderedString.isEmpty ? " " : resolved.renderedString
                // A wrapped field of more than one paragraph lays out by paragraph (`layout_text`);
                // one with line widgets lays out whole so its gaps open in one layout.
                let paragraphs = resolved.lineWidgets.isEmpty
                    ? Runtime<State>.paragraphRequest(field: nodeId, el: el, edit: rawEdit, resolved: resolved)
                    : nil
                let fieldKey: TextShapeKey?
                if !resolved.isSecure, textLayouts != nil {
                    let sKey = TextShapeKey(
                        authText: measureStr,
                        spans: resolved.spans,
                        pills: resolved.pills,
                        style: resolved.style,
                        pixelScale: max(scale, 1.0),
                        fontEpoch: fEpoch,
                        languageTag: langTag,
                        maxWidth: nil,
                        defaultSmoothing: textSystem.smoothing
                    )
                    nonSecretLeaves.append(TextLeafFallback(
                        index: flatIndex,
                        nodeId: nodeId,
                        shapeKey: sKey,
                        isInput: true,
                        paragraphs: paragraphs
                    ))
                    fieldKey = sKey
                } else {
                    fieldKey = nil
                }
                var hasher = Hasher()
                hasher.combine(1)
                if !resolved.isSecure {
                    hashTextGeometry(&hasher, key: fieldKey, text: measureStr, spans: resolved.spans,
                                     pills: resolved.pills, style: resolved.style)
                }
                hasher.combine(el._cold?.textAlignY ?? .start)
                hasher.combine(resolved.isSingleLine)
                hasher.combine(rawEdit.multiline)
                hasher.combine(LineWidgetLayout.mixShapeKey(0, resolved.lineWidgets))
                let h = UInt64(bitPattern: Int64(hasher.finalize()))
                let keep: TextKeep = resolved.isSecure ? .secret : .cached
                let fn: Measure = { maxW, isRealLayout, textLayouts, nodeId in
                    // Wraps at `w * scale + FIT_SLACK` device px, as every text node lays out (#948).
                    let shapeW = TextBoxGeometry.wrapWidth(resolved.measureWidth(maxW), scale: scale)
                    let box = textSystem.layoutInput(
                        text: measureStr,
                        spans: resolved.spans,
                        pills: resolved.pills,
                        style: resolved.style,
                        maxWidth: shapeW,
                        pixelScale: scale,
                        emitGlyphs: false,
                        keep: keep,
                        countAsRebreak: (textLayouts != nil) && isRealLayout,
                        request: paragraphs, forMeasurement: true, maskedDisplay: resolved.maskedDisplay && !resolved.showingPlaceholder
                    )
                    if !resolved.isSecure, isRealLayout, let collector = textLayouts {
                        collector.map[nodeId] = TextLayoutRecord(box: box, isInput: true)
                    }
                    let lineH = TextSystem.specLineHeight(
                        lineCount: 1,
                        lineHeightPt: resolved.style.resolvedLineHeight,
                        scale: scale,
                        exact: resolved.style.exactLines
                    )
                    // `El.lineWidget` gaps add their height (`ParagraphLayout::line_widgets`).
                    let runs = widgetEntry?.resolved.lineWidgets ?? []
                    let shaped = runs.isEmpty ? box.shaped : box.shaped.withLineWidgetGaps(runs, scale: scale).shaped
                    return TextMeasurement(size: Vec2(shaped.size.x, max(shaped.size.y, lineH)),
                                           first: shaped.lineBaselinesPx.first,
                                           last: shaped.lineBaselinesPx.last, textHeight: shaped.size.y)
                }
                return (.content(fn), resolved.isSecure ? 0 : h, resolved.isSecure, nil)
            } else if el.richSpans != nil || el.liveText != nil || el.plainText != nil || el.advanceInRun != nil {
                let rawTxt = el.liveMeasurementText
                let resolved = ElDisplayResolver.resolveText(
                    el: el,
                    rawText: rawTxt,
                    isSecure: el.isSecure,
                    fallbackDirection: forcedTextFlow
                )
                // A label may supply both fallback text and the spans actually being measured.
                let shapeText: String
                if !resolved.isSecure, rawTxt != nil, let spans = resolved.spans {
                    shapeText = spans.map(\.text).joined()
                } else {
                    shapeText = resolved.displayedText
                }
                let isClampedOrEllipsis = (resolved.style.maxLines > 0 && !resolved.style.usesColumns)
                    || resolved.style.wrap == .ellipsis
                if textLayouts != nil, !resolved.isSecure, resolved.advanceRun == nil,
                   !shapeText.isEmpty, resolved.truncateFade || isClampedOrEllipsis {
                    overflowLeaves.append((flatIndex, nodeId, resolved))
                }
                let byLineReq = el.isByLine ? Runtime<State>.staticByLineParagraphRequest(
                    nodeId: nodeId, el: el, style: resolved.style, spans: resolved.spans, pills: resolved.pills
                ) : nil
                let labelKey: TextShapeKey?
                if !resolved.isSecure, !shapeText.isEmpty, !resolved.truncateFade, resolved.advanceRun == nil, !isClampedOrEllipsis, textLayouts != nil {
                    let stored = el._cold?.memoLabelKey ?? memoLabels.flatMap { $0.keys[flatIndex - $0.base] }
                    let sKey = stored?.rebound(
                        text: shapeText, style: resolved.style, spans: resolved.spans, pills: resolved.pills,
                        scale: scale, epoch: fEpoch, language: langTag, pretty: resolved.pretty,
                        smoothing: textSystem.smoothing
                    ) ?? TextShapeKey(
                        authText: shapeText,
                        spans: resolved.spans,
                        pills: resolved.pills,
                        style: resolved.style,
                        pixelScale: max(scale, 1.0),
                        fontEpoch: fEpoch,
                        languageTag: langTag,
                        maxWidth: nil,
                        pretty: resolved.pretty,
                        defaultSmoothing: textSystem.smoothing
                    )
                    nonSecretLeaves.append(TextLeafFallback(
                        index: flatIndex,
                        nodeId: nodeId,
                        shapeKey: sKey,
                        isInput: false,
                        paragraphs: trailingSpec == nil ? byLineReq : nil
                    ))
                    labelKey = sKey
                } else {
                    labelKey = nil
                }
                var hasher = Hasher()
                hasher.combine(3)
                if !resolved.isSecure {
                    hashTextGeometry(&hasher, key: labelKey, text: shapeText, spans: resolved.spans,
                                     pills: resolved.pills, style: resolved.style)
                    if let adv = resolved.advanceRun {
                        hasher.combine(adv.run)
                        hasher.combine(adv.byteOffset)
                    }
                }
                hasher.combine(el._cold?.textAlignY ?? .start)
                hasher.combine(el.isRevealed)
                hasher.combine(el.isByLine)
                let textPath = el.textPathSpec
                if let textPath { hasher.combine(textPath.hashBits() ^ 0x7465_7874_7061_7468) }
                hasher.combine(resolved.truncateFade)
                hasher.combine(resolved.pretty)
                if let tr = trailingSpec {
                    hasher.combine(tr.gap.bitPattern)
                    hasher.combine(tr.childIndex)
                }
                let h = UInt64(bitPattern: Int64(hasher.finalize()))
                let keep: TextKeep = resolved.isSecure ? .secret : .cached
                if let textPath {
                    // A view box or path bounds determine intrinsic size. The
                    // line itself is shaped once, unconstrained and unwrapped.
                    let intrinsic = textPath.intrinsicSize(resolved.style)
                    let fn: Measure = { _, realLayout, layouts, id in
                        if realLayout, !resolved.isSecure, let layouts {
                            let box = textSystem.layoutKeyed(
                                retaining: labelKey, intrinsicShapes: nil,
                                text: resolved.spans?.isEmpty == false ? "" : resolved.displayedText,
                                spans: resolved.spans, pills: resolved.pills, style: resolved.style,
                                maxWidth: nil, pixelScale: scale, emitGlyphs: false, keep: keep,
                                countAsRebreak: true, pretty: resolved.pretty, forMeasurement: true,
                                maskedDisplay: resolved.maskedDisplay
                            )
                            layouts.map[id] = TextLayoutRecord(box: box, isInput: false)
                        }
                        return TextMeasurement(size: intrinsic, first: nil, last: nil, textHeight: intrinsic.y)
                    }
                    return (.content(fn), resolved.isSecure ? 0 : h, resolved.isSecure, nil)
                }
                let widthIndependent = labelKey != nil && resolved.style.wrap == .noWrap && trailingSpec == nil
                if let tr = trailingSpec {
                    // Trailing-last-line labels also size around their trailing child, so they keep
                    // a dedicated closure measure instead of the flat label path.
                    let fn: Measure = { maxW, isRealLayout, textLayouts, nodeId in
                        let wrapW = (resolved.style.wrap == .noWrap && resolved.style.maxLines == 0)
                            ? nil
                            : resolved.style.layoutWrapWidth(maxW, scale: scale)
                        let shaped: ShapedText
                        if resolved.truncateFade || resolved.advanceRun != nil || isClampedOrEllipsis {
                            shaped = resolved.shape(using: textSystem, maxWidth: wrapW, pixelScale: scale, emitGlyphs: false)
                        } else {
                            let hasSpans = (resolved.spans?.isEmpty == false)
                            let box = textSystem.layoutKeyed(
                                retaining: labelKey,
                                intrinsicShapes: labelKey != nil ? textLayouts?.intrinsicShapes : nil,
                                text: hasSpans ? "" : resolved.displayedText,
                                spans: resolved.spans,
                                pills: resolved.pills,
                                style: resolved.style,
                                maxWidth: wrapW,
                                pixelScale: scale,
                                emitGlyphs: false,
                                keep: keep,
                                countAsRebreak: (textLayouts != nil) && isRealLayout,
                                pretty: resolved.pretty, forMeasurement: true, maskedDisplay: resolved.maskedDisplay
                            )
                            if !resolved.isSecure, isRealLayout, let collector = textLayouts {
                                collector.map[nodeId] = TextLayoutRecord(box: box, isInput: false)
                            }
                            shaped = box.shaped
                        }
                        let childSz = trailingSizes.byParent[flatIndex] ?? .zero
                        let tp = TrailingLastLineLayout.compute(
                            shaped: shaped,
                            style: resolved.style,
                            nodeFlow: nodeFlow.textFlow,
                            content: isClampedOrEllipsis ? nil : resolved.displayedText,
                            gap: tr.gap,
                            childSize: childSz,
                            containerWidth: maxW,
                            scale: scale
                        )
                        var outW = max(shaped.size.x, tp.minWidth)
                        if isClampedOrEllipsis, let mw = maxW, mw.isFinite {
                            outW = min(outW, max(0, mw))
                        }
                        return TextMeasurement(size: Vec2(outW, tp.totalHeight),
                                               first: shaped.lineBaselinesPx.first,
                                               last: shaped.lineBaselinesPx.last, textHeight: shaped.size.y)
                    }
                    return (.content(fn), resolved.isSecure ? 0 : h, resolved.isSecure, resolved)
                }
                let labelIdx = Int32(labelMeasures.count)
                labelMeasures.append(LabelMeasure(
                    resolved: resolved,
                    labelKey: labelKey,
                    byLineReq: byLineReq,
                    isClampedOrEllipsis: isClampedOrEllipsis,
                    widthIndependent: widthIndependent
                ))
                return (.label(labelIdx), resolved.isSecure ? 0 : h, resolved.isSecure, el._cold?.inlineBoxes == nil ? nil : resolved)
            } else if let (_, iconSize) = el.iconPayload {
                var hasher = Hasher()
                hasher.combine(4)
                hasher.combine(iconSize)
                let h = UInt64(bitPattern: Int64(hasher.finalize()))
                return (.fixed(Vec2(iconSize, iconSize)), h, false, nil)
            } else if let grid = el.terminalGridPayload {
                var hasher = Hasher()
                hasher.combine(5)
                hasher.combine(grid.columns)
                hasher.combine(grid.cellSize.x)
                hasher.combine(grid.cellSize.y)
                hasher.combine(grid.rows.count)
                let h = UInt64(bitPattern: Int64(hasher.finalize()))
                let w = Float(grid.columns) * grid.cellSize.x
                let rowH = Float(grid.rows.count) * grid.cellSize.y
                return (.fixed(Vec2(w, rowH)), h, false, nil)
            }
            return (nil, nil, false, nil)
        }

        /// Prepare one node before visiting its children. Large style and measure temporaries
        /// stay outside the traversal loop's stack frame.
        @inline(never)
        func syncPrepare(
            _ el: borrowing El<State>,
            parent: SyncPrepared?,
            siblingIndex: Int,
            siblingCount: Int,
            siblingKeysSeen: inout [String: Int]
        ) -> SyncPrepared {
            let pin: DirPin = (el.isUnmirrored || el.anchor != nil) ? .physical : .flowing
            let portal = el.portalMeta
            let effectiveParentFlow: Flow = el.isUnmirrored ? .ltr :
                (portal?.ownerDirected == true ? portal!.ownerFlow : (parent?.nodeFlow ?? subtree?.parentFlow ?? .ltr))
            let (nodeFlow, _) = stepDirection(parent: effectiveParentFlow, el: el, state: state)
            if nodeFlow == .rtl { hasMirroredFlow = true }
            let nodeDirected = (el.explicitDir != nil) || el.isUnmirrored || portal?.ownerDirected == true ||
                (parent?.nodeDirected ?? subtree?.parentDirected ?? false)
            let forcedTextFlow: TextFlow? = (nodeDirected && !el.textDirByParagraph) ? nodeFlow.textFlow : nil
            let rawKey = el.storageKeyId
            let dupCount: Int
            if let rawK = rawKey, portal == nil {
                if siblingCount > 1 {
                    let count = siblingKeysSeen[rawK, default: 0]
                    siblingKeysSeen[rawK] = count + 1
                    dupCount = count
                } else {
                    dupCount = 0
                }
            } else {
                dupCount = 0
            }
            let storePathId: RuneMotion.NodeId
            if let portal {
                storePathId = RuneMotion.NodeId.hash(portal.path(rawKey))
            } else if let parent {
                storePathId = rawKey.map { parent.storePathId.child(key: $0, dup: dupCount) }
                    ?? parent.storePathId.child(index: siblingIndex)
            } else {
                storePathId = storeRootId
            }
            let runtimePathId: RuneMotion.NodeId
            if keyedRootPath == nil || portal != nil {
                runtimePathId = storePathId
            } else if let parent {
                runtimePathId = rawKey.map { parent.runtimePathId.child(key: $0, dup: dupCount) }
                    ?? parent.runtimePathId.child(index: siblingIndex)
            } else {
                runtimePathId = runtimeRootId
            }
            // Screen travel overrides this node's identity only. Children still derive
            // their stable IDs from the authored parent path.
            let screenId: RuneMotion.NodeId? = portal == nil && el.layoutAnim?.travel == .screen
                ? rawKey.map { RuneMotion.NodeId.screenKey($0, dup: dupCount) }
                : nil
            let keyHash = (screenId ?? storePathId).rawValue
            let runtimeNodeId = screenId ?? runtimePathId
            if let collector = textLayouts {
                collector.liveIds.insert(runtimeNodeId)
            }

            var style = el.layout
            if el._cold?.liveBindings != nil { applyLiveSize(of: el, to: &style, id: runtimeNodeId, sampleLiveScalar: sampleLiveScalar) }
            if parent == nil {
                if let overlayLimits {
                    overlayLimits.applyRootSizing(&style, viewport: viewport)
                } else {
                    if !fitWidth && style.width == .auto { style.width = .points(viewport.x) }
                    if !fitHeight && style.height == .auto { style.height = .points(viewport.y) }
                }
            }
            let pictureRatioToMeasure = Self.configurePicture(el.pixelsPayload, style: &style)

            if let font = el.outsideListDiscFont {
                #if canImport(CoreText) && canImport(CoreGraphics)
                let primary = textSystem.resolveCTFont(style: font, pixelScale: 1)
                let ascent = Float(CTFontGetAscent(primary))
                let descent = Float(abs(CTFontGetDescent(primary)))
                #else
                let ascent = font.size * 0.8
                let descent = font.size * 0.2
                #endif
                let a = (ascent * scale).rounded()
                let twoThirds = floor(a * 2 / 3)
                let diameter = floor((twoThirds + 1) / 2)
                let leading = floor((font.linePx() * scale - a - (descent * scale).rounded()) / 2)
                style.width = .points(diameter / scale)
                style.height = .points(diameter / scale)
                style.isAbsolute = true
                style.pinLeft = nil
                style.pinRight = (twoThirds + 7 - diameter) / scale
                style.pinTop = (leading + floor(1.5 * (a - twoThirds))) / scale
                style.pinBottom = nil
            }

            var borderOverride: Sides?
            if style.borderLayout {
                let rawBorder = el.borderSides ?? Sides.all(el.borderWidth)
                borderOverride = TaffyBridge.snappedBorderSides(rawBorder, pixelScale: scale)
            } else {
                borderOverride = nil
            }

            // A growth track can reveal less than the row's insets. Flex layout gets the
            // revealed slot; its contents keep their positions from the natural layout.
            if style.usesNaturalGrowthContents {
                style.padding.top = 0
                style.padding.bottom = 0
                var border = borderOverride ?? style.border
                border.top = 0
                border.bottom = 0
                borderOverride = border
                style.clipOverflow = true
            }

            let areas: [String: RuneTaffy.GridTemplateArea]? = style.grid.map {
                TaffyBridge.mapGridAreas($0.templateAreas)
            }
            let hasScrollX = style.scrollAxes.contains(.horizontal)
            let forceRow = style.forcesHorizontalFlexRow(childCount: el.children.count)
            let childSX: TaffyBridge.ScrollXChild?
            if hasScrollX {
                let v = style.scrollAxes.contains(.vertical)
                childSX = (el.children.count == 1) ? .single(vertical: v) : .many(vertical: v)
            } else {
                childSX = nil
            }

            let rawTaffy = TaffyBridge.toTaffyStyle(
                style,
                parentAreas: parent?.areas,
                borderOverride: borderOverride,
                scrollXChild: parent?.childSX,
                forceScrollXRow: forceRow
            )
            let ratio = style.aspectFit.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
            let effectiveTaffy = ratio != nil
                ? TaffyBridge.fitRoomStyle(raw: rawTaffy, parentRow: parent?.isRow == true)
                : rawTaffy

            let myIndex = flat.count
            pendingStyles.append(effectiveTaffy)
            if el.anchor?.fit == true { anchorStyles[myIndex] = effectiveTaffy }
            flat.append(PreparedNode(
                segmentKey: rawKey,
                segmentIndexOrDup: rawKey != nil ? Int32(dupCount) : Int32(siblingIndex),
                storeKey: keyHash,
                runtimeId: runtimeNodeId,
                screenIdentity: screenId != nil,
                parentOffset: parent.map { $0.myIndex - myIndex },
                contentStyle: TaffyBridge.ContentExtent.Child(effectiveTaffy),
                scrollsX: hasScrollX,
                clipsLinesX: (style.clipOverflow || el.clipFade != nil) && el.childClipAxes != .y,
                measure: nil,
                flow: nodeFlow,
                pin: pin,
                textAlignY: el._cold?.textAlignY ?? .start
            ))

            let fit = ratio.map { ratio in
                aspectFits.append((ratio, rawTaffy))
                return aspectFits.count - 1
            }

            let measurement: (box: MeasureBox?, hash: UInt64?, redacted: Bool, trailingResolved: ElResolvedText?)
            if nodeDirected && el.textDirByParagraph && el.hasEditLens {
                // A `dirByParagraph` field's paragraphs start from the element's flow (`TextDir::Plaintext`).
                var measured = copy el
                measured.textStyle.byParagraphStart = nodeFlow.textFlow
                measurement = makeMeasure(el: measured, nodeId: runtimeNodeId, flatIndex: myIndex, forcedTextFlow: forcedTextFlow, nodeFlow: nodeFlow)
            } else if el.needsTextIsolates {
                // Painting and hit testing use the flat element's directional
                // markers. Retain layout in that same UTF-8 coordinate space.
                let measured = el.applyingIsolates()
                measurement = makeMeasure(el: measured, nodeId: runtimeNodeId, flatIndex: myIndex, forcedTextFlow: forcedTextFlow, nodeFlow: nodeFlow)
            } else {
                measurement = makeMeasure(el: el, nodeId: runtimeNodeId, flatIndex: myIndex, forcedTextFlow: forcedTextFlow, nodeFlow: nodeFlow)
            }
            let (measureBox, measureHash, isRedacted, trailingResolved) = measurement
            if canIndex {
                if isRedacted || el.hasEditLens || el.pixelsPayload != nil {
                    // Do not keep an input measure, secure text or a mutable image
                    // aspect in a reusable patch. The ordinary solve rebinds them.
                    canIndex = false
                } else {
                    if el.hasLiveSize {
                        if el.outsideListDiscFont != nil || (parent == nil && overlayLimits != nil) {
                            canIndex = false
                        } else {
                            liveDimensions.append(LiveDimension(index: myIndex, style: rawTaffy,
                                fit: fit, parentRow: parent?.isRow == true))
                        }
                    }
                    if el._cold?.liveTextLayout?.reflow == true, let source = el.liveText {
                        if case .label = measureBox, el._cold?.inlineBoxes == nil {
                            liveTexts.append(LiveLabel(index: myIndex, direction: forcedTextFlow,
                                source: ObjectIdentifier(source), text: el.liveMeasurementText ?? ""))
                        } else {
                            canIndex = false
                        }
                    }
                }
            }
            flat[myIndex].measure = measureBox ?? pictureRatioToMeasure.map(MeasureBox.picture)

            var trailingChildOrd: Int? = nil
            var trailingEntryIndex: Int? = nil
            if let tr = el.trailingLastLineSpec, let resolved = trailingResolved {
                trailingChildOrd = tr.childIndex
                trailingEntryIndex = trailingEntries.count
                trailingEntries.append(TrailingEntry(
                    parentIndex: myIndex,
                    childOrd: tr.childIndex,
                    childFlatIndex: -1,
                    gap: tr.gap,
                    resolved: resolved,
                    nodeFlow: nodeFlow,
                    textAlignY: el._cold?.textAlignY
                ))
            }
            var inlineEntryIndex: Int? = nil
            if let resolved = trailingResolved, el._cold?.inlineBoxes != nil {
                let live = el.liveText?.get()
                if live != nil { canIndex = false }
                let placement = live.map { value in
                    ElDisplayResolver.resolveText(el: el, rawText: value, isSecure: el.isSecure,
                        fallbackDirection: forcedTextFlow)
                } ?? resolved
                inlineEntryIndex = inlineEntries.count
                inlineEntries.append(InlineEntry(parentIndex: myIndex, resolved: placement, usesLiveContent: live != nil,
                    align: el.textStyle.align, textAlignY: el._cold?.textAlignY, ordinals: el.inlineChildIndices))
            }
            let lineWidgetEntryIndex = lineWidgetEntries.last?.parentIndex == myIndex
                ? lineWidgetEntries.count - 1 : nil

            return SyncPrepared(
                myIndex: myIndex,
                storePathId: storePathId,
                runtimePathId: runtimePathId,
                keyHash: keyHash,
                areas: areas,
                childSX: childSX,
                nodeFlow: nodeFlow,
                nodeDirected: nodeDirected,
                isRow: effectiveTaffy.flexDirection.isRow,
                measureHash: measureHash ?? pictureRatioToMeasure.map { 0x7069_6300_0000_0000 | UInt64($0.bitPattern) },
                isRedacted: isRedacted,
                aspectFit: fit,
                trailingChildOrd: trailingChildOrd,
                trailingEntryIndex: trailingEntryIndex,
                inlineEntryIndex: inlineEntryIndex,
                lineWidgetEntryIndex: lineWidgetEntryIndex
            )
        }

        @inline(never)
        func syncFinish(_ p: SyncPrepared, childMark: Int, childrenDirty: Bool) -> (slot: SlotId, dirty: Bool) {
            let (slot, dirty) = store.syncNode(
                key: p.keyHash,
                nodeIndex: UInt32(p.myIndex),
                style: pendingStyles.removeLast(),
                measure: p.measureHash,
                forceMeasureDirty: p.isRedacted || p.trailingChildOrd != nil || p.lineWidgetEntryIndex != nil,
                childMark: childMark,
                childrenDirty: childrenDirty
            )
            if dirty { geometryChanged = true }
            flat[p.myIndex].slot = slot
            if let fit = p.aspectFit { aspectFitOrder.append((p.myIndex, fit)) }
            return (slot, dirty)
        }

        /// Claim the old subtree atomically, including destination paths before any rekey.
        /// General memos prepare root modifiers again. A retained virtual row can also claim its root.
        @inline(never)
        func reuseChildren(
            _ span: MemoSpan,
            _ p: SyncPrepared,
            syncingRoot: Bool = true
        ) -> (reused: Bool, rebasedStore: [RuneMotion.NodeId], rebasedRuntime: [RuneMotion.NodeId]) {
            guard span.hasSameChildContext(p),
                  store.canReuse(span.slotKeys)
            else { return (false, [], []) }
            let oldStart = span.root.myIndex
            let shift = p.myIndex - oldStart
            let moved = span.root.storePathId != p.storePathId
            let changedIds = moved || span.root.runtimePathId != p.runtimePathId

            var rebasedStore: [RuneMotion.NodeId] = []
            var rebasedRuntime: [RuneMotion.NodeId] = []
            if changedIds {
                let count = span.nodes.count
                rebasedStore.reserveCapacity(count)
                rebasedRuntime.reserveCapacity(count)
                rebasedStore.append(p.storePathId)
                rebasedRuntime.append(p.runtimePathId)
                let base = span.nodes.startIndex
                for offset in 1..<count {
                    let node = span.nodes[base + offset]
                    let parentLocal = offset + node.parentOffset!
                    let sId: RuneMotion.NodeId
                    if let key = node.segmentKey {
                        sId = rebasedStore[parentLocal].child(key: key, dup: Int(node.segmentIndexOrDup))
                    } else {
                        sId = rebasedStore[parentLocal].child(index: Int(node.segmentIndexOrDup))
                    }
                    let rId: RuneMotion.NodeId
                    if keyedRootPath == nil {
                        rId = sId
                    } else if let key = node.segmentKey {
                        rId = rebasedRuntime[parentLocal].child(key: key, dup: Int(node.segmentIndexOrDup))
                    } else {
                        rId = rebasedRuntime[parentLocal].child(index: Int(node.segmentIndexOrDup))
                    }
                    rebasedStore.append(sId)
                    rebasedRuntime.append(rId)
                }
            }

            if moved {
                var slots: [(UInt64, UInt64, SlotId, UInt32)] = []
                slots.reserveCapacity(span.nodes.count)
                let base = span.nodes.startIndex
                for offset in 0..<span.nodes.count {
                    let node = span.nodes[base + offset]
                    let key: UInt64
                    if offset == 0 {
                        key = p.keyHash
                    } else {
                        key = node.screenIdentity ? node.storeKey : rebasedStore[offset].rawValue
                    }
                    guard !store.isUsedThisCommit(key: key) else { return (false, [], []) }
                    slots.append((node.storeKey, key, node.slot, UInt32(p.myIndex + offset)))
                }
                store.rekeyAndReuseBatch(slots)
            } else {
                store.reuseSlots(span.slotKeys.dropFirst(), startingAt: UInt32(p.myIndex + 1))
            }

            let dstChildBase = Int32(flatChildOffsets.count) - span.childOffsetBase
            if !span.childOffsets.isEmpty {
                flatChildOffsets.append(contentsOf: span.childOffsets)
            }
            let labelShift = Int32(labelMeasures.count - span.labelMeasures.startIndex)
            if !span.labelMeasures.isEmpty {
                labelMeasures.append(contentsOf: span.labelMeasures)
            }

            let oldRoot = span.nodes.first!
            flat[p.myIndex].childOffsetStart = oldRoot.childOffsetStart + dstChildBase
            flat[p.myIndex].childOffsetCount = oldRoot.childOffsetCount

            let base = span.nodes.startIndex
            let nodeCount = span.nodes.count
            for offset in 1..<nodeCount {
                var node = span.nodes[base + offset]
                if node.childOffsetCount > 0 {
                    node.childOffsetStart += dstChildBase
                }
                if case .label(let lIdx) = node.measure {
                    node.measure = .label(lIdx + labelShift)
                }
                if moved && !node.screenIdentity {
                    node.storeKey = rebasedStore[offset].rawValue
                }
                if changedIds && !node.screenIdentity {
                    node.runtimeId = rebasedRuntime[offset]
                }
                if node.flow == .rtl { hasMirroredFlow = true }
                textLayouts?.liveIds.insert(node.runtimeId)
                flat.append(node)
            }

            for var leaf in span.leaves {
                leaf.index += shift
                leaf.nodeId = flat[leaf.index].runtimeId
                nonSecretLeaves.append(leaf)
            }
            for leaf in span.overflow {
                let index = leaf.index + shift
                overflowLeaves.append((index, flat[index].runtimeId, leaf.text))
            }
            if syncingRoot {
                let cStart = Int(flat[p.myIndex].childOffsetStart)
                let cEnd = cStart + Int(flat[p.myIndex].childOffsetCount)
                for idx in cStart..<cEnd {
                    store.pushChild(flat[p.myIndex + flatChildOffsets[idx]].slot)
                }
            }
            reusedMemoNodeCount += nodeCount - 1
            return (true, rebasedStore, rebasedRuntime)
        }

        @inline(never)
        func installMemoGroup() {
            let group = memoRecords.last!
            let records = memoRecords
            memoRecords.removeAll(keepingCapacity: true)
            var nodes = Array(flat[group.nodes])
            // Screen-space travel keys can alias a slot even in distinct sibling branches.
            var seenSlots = Set<SlotId>()
            seenSlots.reserveCapacity(nodes.count)
            for n in nodes {
                if !seenSlots.insert(n.slot).inserted { return }
            }
            var groupChildOffsets: [Int] = []
            for i in nodes.indices {
                let cStart = Int(nodes[i].childOffsetStart)
                let cCount = Int(nodes[i].childOffsetCount)
                nodes[i].childOffsetStart = Int32(groupChildOffsets.count)
                if cCount > 0 {
                    groupChildOffsets.append(contentsOf: flatChildOffsets[cStart..<(cStart + cCount)])
                }
            }
            let labelBase = Int32(group.labelMeasures.lowerBound)
            if labelBase != 0 {
                for i in nodes.indices {
                    if case .label(let idx) = nodes[i].measure {
                        nodes[i].measure = .label(idx - labelBase)
                    }
                }
            }
            let slotKeys = nodes.map { RetainedLayoutKey(key: $0.storeKey, slot: $0.slot) }
            let leaves = Array(nonSecretLeaves[group.leaves])
            let overflow = Array(overflowLeaves[group.overflow])
            let groupLabels = Array(labelMeasures[group.labelMeasures])
            func local(_ range: Range<Int>, _ start: Int) -> Range<Int> {
                (range.lowerBound - start)..<(range.upperBound - start)
            }
            for (index, record) in records.enumerated() {
                guard let id = record.identity else { continue }
                let localNodes = local(record.nodes, group.nodes.lowerBound)
                let keys = slotKeys[localNodes]
                let coStart = localNodes.isEmpty ? 0 : Int(nodes[localNodes.lowerBound].childOffsetStart)
                let coEnd = localNodes.isEmpty ? 0 : Int(nodes[localNodes.upperBound - 1].childOffsetStart) + Int(nodes[localNodes.upperBound - 1].childOffsetCount)
                nextMemoSpans[ObjectIdentifier(id)] = MemoSpan(
                    record: record, nodes: nodes[localNodes],
                    childOffsets: groupChildOffsets[coStart..<coEnd],
                    childOffsetBase: Int32(coStart),
                    slotKeys: keys,
                    leaves: leaves[local(record.leaves, group.leaves.lowerBound)],
                    overflow: overflow[local(record.overflow, group.overflow.lowerBound)],
                    labelMeasures: groupLabels[local(record.labelMeasures, group.labelMeasures.lowerBound)],
                    nested: records[record.nestedStart..<index], isGroupRoot: index == records.count - 1,
                    geometry: index == records.count - 1 ? MemoGeometry(descendants: keys.dropFirst()) : nil
                )
            }
        }

        @inline(never)
        func moveNestedRecords(
            _ span: MemoSpan,
            _ p: SyncPrepared,
            firstLeaf: Int,
            firstOverflow: Int,
            firstLabelMeasure: Int,
            rebasedStore: [RuneMotion.NodeId],
            rebasedRuntime: [RuneMotion.NodeId]
        ) {
            let shift = p.myIndex - span.root.myIndex
            let recordShift = memoRecords.count - span.nested.startIndex
            let leafShift = firstLeaf - span.record.leaves.lowerBound
            let overflowShift = firstOverflow - span.record.overflow.lowerBound
            let labelShift = firstLabelMeasure - span.record.labelMeasures.lowerBound
            func moved(_ range: Range<Int>, _ by: Int) -> Range<Int> {
                (range.lowerBound + by)..<(range.upperBound + by)
            }
            for var record in span.nested {
                let localOffset = record.root.myIndex - span.root.myIndex
                record.nodes = moved(record.nodes, shift)
                record.root.myIndex += shift
                let node = flat[record.root.myIndex]
                record.root.keyHash = node.storeKey
                if !rebasedStore.isEmpty {
                    record.root.storePathId = rebasedStore[localOffset]
                    record.root.runtimePathId = rebasedRuntime[localOffset]
                } else if !node.screenIdentity {
                    record.root.storePathId = RuneMotion.NodeId(node.storeKey)
                    record.root.runtimePathId = node.runtimeId
                }
                record.leaves = moved(record.leaves, leafShift)
                record.overflow = moved(record.overflow, overflowShift)
                record.labelMeasures = moved(record.labelMeasures, labelShift)
                record.nestedStart += recordShift
                memoRecords.append(record)
            }
        }

        func forwardGroup(_ span: MemoSpan, _ key: ObjectIdentifier) {
            nextMemoSpans[key] = span
            for inner in span.nested {
                if let id = inner.identity {
                    let nestedKey = ObjectIdentifier(id)
                    nextMemoSpans[nestedKey] = memoSpans[nestedKey]
                }
            }
        }

        @inline(never)
        func beginVisit(
            _ el: borrowing El<State>,
            parent: SyncPrepared?,
            siblingIndex: Int,
            siblingCount: Int,
            siblingKeysSeen: inout [String: Int],
            sourceRows: [String: Runtime<State>.CachedVirtualRow]? = nil
        ) -> SyncStep<State> {
            var virtualRoot: VirtualRowRoot?
            if let sourceRows, !el.children.isEmpty, let key = el.storageKeyId, let row = sourceRows[key],
               let authored = row.layoutRootMemo, !recordingMemo, let parent, siblingKeysSeen[key] == nil,
               let current = el.memoLayoutChildren, (current === authored || current === row.layoutProjection?.children),
               current.matches(el.children) {
                let memo = row.layoutProjection?.children ?? authored
                let memoKey = ObjectIdentifier(memo)
                if let span = memoSpans[memoKey], span.isGroupRoot, span.record.identity === memo,
                   span.virtualRoot?.matches(row.layoutProjection?.owner ?? row.rootIdentity, key: key, parent: parent) == true, var node = span.nodes.first {
                    let index = flat.count
                    node.parentOffset = parent.myIndex - index
                    flat.append(node)
                    var prepared = span.root
                    prepared.myIndex = index
                    let reused = reuseChildren(span, prepared, syncingRoot: false)
                    if reused.reused {
                        store.reuseSlot(node.slot, nodeIndex: UInt32(index))
                        textLayouts?.liveIds.insert(node.runtimeId)
                        if node.flow == .rtl { hasMirroredFlow = true }
                        if siblingCount > 1 { siblingKeysSeen[key] = 1 }
                        forwardGroup(span, memoKey)
                        if let geometry = span.geometry { geometryRuns.append((index..<flat.count, geometry)) }
                        reusedVirtualRowRootCount += 1
                        return .finished((index, node.slot, false))
                    }
                    flat.removeLast()
                }
                if current !== memo {
                    // The counterpart has identical intrinsic geometry. Materialize its child tree only
                    // when its prepared slot span is missing. Input and paint use the authored row.
                    var projected = copy el
                    projected.children = memo.children
                    projected.memoLayoutChildren = memo
                    return beginVisit(projected, parent: parent, siblingIndex: siblingIndex,
                                      siblingCount: siblingCount, siblingKeysSeen: &siblingKeysSeen,
                                      sourceRows: sourceRows)
                }
                virtualRoot = VirtualRowRoot(row.layoutProjection?.owner ?? row.rootIdentity, key: key, parent: parent)
            }
            let p = syncPrepare(el, parent: parent, siblingIndex: siblingIndex,
                                siblingCount: siblingCount, siblingKeysSeen: &siblingKeysSeen)
            let myIndex = p.myIndex
            let childMark = store.beginChildren()
            if el.children.isEmpty {
                let (slot, dirty) = syncFinish(p, childMark: childMark, childrenDirty: false)
                return .finished((myIndex, slot, dirty))
            }
            let wasRecording = recordingMemo
            let firstRecord = memoRecords.count
            let identity = el.memoLayoutChildren
            let memoKey = identity.flatMap { memo -> ObjectIdentifier? in
                // Inline and trailing children are placed after the text has
                // broken. Replaying a flex span skips the ordinal-to-child
                // bindings required by the post-layout placement pass.
                guard p.inlineEntryIndex == nil, p.trailingEntryIndex == nil, p.lineWidgetEntryIndex == nil,
                      memo.traits.isDisjoint(with: [.mutableLayout, .virtual, .growth]),
                      memo.matches(el.children) else { return nil }
                return ObjectIdentifier(memo)
            }
            let firstLeaf = nonSecretLeaves.count
            let firstOverflow = overflowLeaves.count
            let firstLabelMeasure = labelMeasures.count
            if let memoKey, let span = memoSpans[memoKey], span.record.identity === identity {
                let reuseResult = reuseChildren(span, p)
                if reuseResult.reused {
                    let (slot, dirty) = syncFinish(p, childMark: childMark, childrenDirty: false)
                    if !wasRecording, span.isGroupRoot, p.storePathId == span.root.storePathId,
                       p.runtimePathId == span.root.runtimePathId, span.nodes.first?.slot == slot {
                        forwardGroup(span, memoKey)
                    } else {
                        moveNestedRecords(span, p, firstLeaf: firstLeaf, firstOverflow: firstOverflow,
                                          firstLabelMeasure: firstLabelMeasure,
                                          rebasedStore: reuseResult.rebasedStore,
                                          rebasedRuntime: reuseResult.rebasedRuntime)
                        memoRecords.append(MemoRecord(identity: identity, root: p, nodes: myIndex..<flat.count,
                            leaves: firstLeaf..<nonSecretLeaves.count, overflow: firstOverflow..<overflowLeaves.count,
                            labelMeasures: firstLabelMeasure..<labelMeasures.count, nestedStart: firstRecord))
                        if !wasRecording { installMemoGroup() }
                    }
                    if !wasRecording, let current = nextMemoSpans[memoKey] {
                        current.virtualRoot = virtualRoot
                        if let geometry = current.geometry { geometryRuns.append((myIndex..<flat.count, geometry)) }
                    }
                    return .finished((myIndex, slot, dirty))
                }
            }
            var mark: MemoMark?
            if memoKey != nil, let identity {
                mark = MemoMark(identity: identity, wasRecording: wasRecording, firstLeaf: firstLeaf,
                                firstOverflow: firstOverflow, firstLabelMeasure: firstLabelMeasure,
                                previousLabels: memoLabels, firstRecord: firstRecord, virtualRoot: virtualRoot)
                memoLabels = identity.labels.isEmpty ? nil : (myIndex + 1, identity.labels)
                recordingMemo = true
            }
            let rows: [String: Runtime<State>.CachedVirtualRow]?
            if !virtualRows.isEmpty, el.virtualEstimate != nil {
                rows = virtualRows[runtimePathString(for: myIndex)]
            } else {
                rows = nil
            }
            let visit = SyncVisit(
                prepared: p,
                childMark: childMark,
                childOffsetMark: visitChildOffsetScratch.count,
                children: el.children,
                virtualRows: rows,
                memo: mark
            )
            return .visit(visit)
        }

        @inline(never)
        func finishVisit(_ visit: SyncVisit<State>) -> SyncResult {
            let p = visit.prepared
            let offsetCount = visitChildOffsetScratch.count - visit.childOffsetMark
            let offsetStart = flatChildOffsets.count
            if offsetCount > 0 {
                flatChildOffsets.append(contentsOf: visitChildOffsetScratch[visit.childOffsetMark...])
                visitChildOffsetScratch.removeSubrange(visit.childOffsetMark...)
            }
            flat[p.myIndex].childOffsetStart = Int32(offsetStart)
            flat[p.myIndex].childOffsetCount = Int32(offsetCount)
            let (slot, dirty) = syncFinish(p, childMark: visit.childMark, childrenDirty: visit.childrenDirty)
            if let mark = visit.memo {
                recordingMemo = mark.wasRecording
                memoLabels = mark.previousLabels
                memoRecords.append(MemoRecord(identity: mark.identity, root: p, nodes: p.myIndex..<flat.count,
                    leaves: mark.firstLeaf..<nonSecretLeaves.count, overflow: mark.firstOverflow..<overflowLeaves.count,
                    labelMeasures: mark.firstLabelMeasure..<labelMeasures.count, nestedStart: mark.firstRecord))
                if !mark.wasRecording {
                    installMemoGroup()
                    if let current = nextMemoSpans[ObjectIdentifier(mark.identity)] {
                        current.virtualRoot = mark.virtualRoot
                        if let geometry = current.geometry { geometryRuns.append((p.myIndex..<flat.count, geometry)) }
                    }
                }
            }
            return (p.myIndex, slot, dirty)
        }

        // Swift Testing and app worker threads have small native stacks. Keep the pending
        // parent frames on the heap and preserve Taffy's postorder child-list synchronization.
        func syncTree() -> SyncResult {
            var rootKeys: [String: Int] = [:]
            var next = beginVisit(rootEl, parent: nil, siblingIndex: 0, siblingCount: 1, siblingKeysSeen: &rootKeys)
            var stack: [SyncVisit<State>] = []
            while true {
                switch next {
                case .visit(let visit):
                    stack.append(visit)
                case .finished(let result):
                    guard !stack.isEmpty else { return result }
                    let parent = stack.count - 1
                    let childOrd = stack[parent].childCountSoFar
                    let offset = result.idx - stack[parent].prepared.myIndex
                    visitChildOffsetScratch.append(offset)
                    stack[parent].childCountSoFar += 1
                    if result.dirty { stack[parent].childrenDirty = true }
                    if stack[parent].prepared.trailingChildOrd == childOrd,
                       let entryIdx = stack[parent].prepared.trailingEntryIndex {
                        trailingEntries[entryIdx].childFlatIndex = result.idx
                    } else if let inline = stack[parent].prepared.inlineEntryIndex,
                              inlineEntries[inline].ordinals.contains(childOrd) {
                        inlineEntries[inline].childFlat[childOrd] = result.idx
                    } else if let lw = stack[parent].prepared.lineWidgetEntryIndex {
                        // Line-widget children sit in the field's text gaps, outside its flex flow.
                        lineWidgetEntries[lw].childFlat[childOrd] = result.idx
                    } else {
                        store.pushChild(result.slot)
                    }
                }
                let parent = stack.count - 1
                let index = stack[parent].childCountSoFar
                let count = stack[parent].children.count
                if index == count {
                    next = .finished(finishVisit(stack.removeLast()))
                } else {
                    let prepared = stack[parent].prepared
                    // Hold the immutable sibling storage outside the parent's mutating key map.
                    let children = stack[parent].children
                    let rows = stack[parent].virtualRows
                    next = children.withUnsafeBufferPointer { buffer in
                        beginVisit(buffer.baseAddress!.advanced(by: index).pointee, parent: prepared,
                                   siblingIndex: index, siblingCount: count,
                                   siblingKeysSeen: &stack[parent].childKeys, sourceRows: rows)
                    }
                }
            }
        }

        func restoreFitStyles(_ index: LiveLayoutIndex) {
            for (i, style) in index.anchors {
                store.setStyleAndMarkAncestors(flat[i].slot, style: style, ancestors: ancestorSlots(of: i))
            }
            for (i, fit) in aspectFitOrder {
                let horizontal = flat[i].parentOffset.map { store.style(flat[i + $0].slot).flexDirection.isRow } ?? false
                let style = TaffyBridge.fitRoomStyle(raw: aspectFits[fit].raw, parentRow: horizontal)
                store.setStyleAndMarkAncestors(flat[i].slot, style: style, ancestors: ancestorSlots(of: i))
            }
        }

        let rootRes: SyncResult
        var rootSlot: SlotId
        var slotsRemapped = false
        if let patch, let liveLabels {
            // Tree order and slot ownership are certified by the successful
            // commit. Reuse prepared text and child offsets by moving their
            // buffers out of the index until this pass finishes.
            swap(&flat, &patch.nodes)
            swap(&flatChildOffsets, &patch.children)
            swap(&labelMeasures, &patch.labels)
            swap(&nonSecretLeaves, &patch.leaves)
            swap(&overflowLeaves, &patch.overflow)
            rootSlot = flat[0].slot
            rootRes = (0, rootSlot, true)
            indexForNextFrame = patch
            hasMirroredFlow = patch.mirrored
            inlineEntries = patch.inline
            trailingEntries = patch.trailing
            aspectFits = patch.fits
            aspectFitOrder = patch.fitOrder
            anchorStyles = patch.anchors
            textLayouts?.liveIds = patch.ids
            geometryChanged = true
            lastMemoLayout = nil

            // Fitted and overlay styles belong to the previous room. Restore
            // their unconstrained styles before applying this frame's samples.
            if let original = patch.intrinsicRoot {
                store.setStyleAndMarkAncestors(rootSlot, style: original, ancestors: [])
                patch.intrinsicRoot = nil
            }
            if patch.textSubtree == nil { restoreFitStyles(patch) }
            for dimension in patch.dimensions {
                let i = dimension.index
                let id = flat[i].runtimeId
                var style = dimension.style
                if let value = liveSizes[LiveSizeSlot(node: id, target: .width)] {
                    style.size.width = .length(value.points)
                }
                if let value = liveSizes[LiveSizeSlot(node: id, target: .height)] {
                    style.size.height = .length(value.points)
                }
                if let fit = dimension.fit {
                    aspectFits[fit].raw = style
                    style = TaffyBridge.fitRoomStyle(raw: style, parentRow: dimension.parentRow)
                }
                if anchorStyles[i] != nil { anchorStyles[i] = style }
                if store.style(flat[i].slot) != style {
                    store.setStyleAndMarkAncestors(flat[i].slot, style: style, ancestors: ancestorSlots(of: i))
                }
            }
            if !liveLabels.isEmpty {
                nonSecretLeaves.removeAll { liveLabels[$0.index] != nil }
                overflowLeaves.removeAll { liveLabels[$0.index] != nil }
                for ord in patch.texts.indices {
                    let binding = patch.texts[ord], i = binding.index
                    guard let el = liveLabels[i], case .label(let old) = flat[i].measure else { continue }
                    let observed = el.liveMeasurementText ?? ""
                    let measurement = makeMeasure(el: el, nodeId: flat[i].runtimeId, flatIndex: i,
                        forcedTextFlow: binding.direction, nodeFlow: flat[i].flow)
                    if case .label = measurement.box {
                        let newLabel = labelMeasures.removeLast()
                        labelMeasures[Int(old)] = newLabel
                    }
                    patch.texts[ord].text = observed
                    // Also invalidate the authored hash on the next normal
                    // commit, even if the label returns to its original text.
                    let style = store.style(flat[i].slot)
                    store.setStyleAndMarkAncestors(flat[i].slot, style: style, ancestors: ancestorSlots(of: i))
                }
                nonSecretLeaves.sort { $0.index < $1.index }
                overflowLeaves.sort { $0.index < $1.index }
            }
            indexedLiveSolves &+= 1
            indexedLivePatches = patch.dimensions.count
            indexedLiveReflows = liveLabels.count
        } else {
            var synced = syncTree()
            rootSlot = synced.slot
            store.endCommit(root: &rootSlot) { nodeIdx, newSlot in
                slotsRemapped = true
                let i = Int(nodeIdx)
                if i < flat.count {
                    flat[i].slot = newSlot
                }
            }
            synced.slot = rootSlot
            rootRes = synced
            memoSpans = nextMemoSpans
            if canIndex, !flat.isEmpty, !liveDimensions.isEmpty || !liveTexts.isEmpty,
               lineWidgetEntries.isEmpty,
               // The only replayable custom measurements are authored
               // trailing labels. A memo may have supplied other closures.
               flat.reduce(into: 0, { count, node in
                   if case .content = node.measure { count += 1 }
               }) == trailingEntries.count {
                let retained = LiveLayoutIndex()
                retained.limits = overlayLimits
                retained.mirrored = hasMirroredFlow
                retained.dimensions = liveDimensions
                retained.texts = liveTexts
                retained.fits = aspectFits
                retained.fitOrder = aspectFitOrder
                retained.anchors = anchorStyles
                retained.inline = inlineEntries
                retained.trailing = trailingEntries
                if !trailingEntries.isEmpty { retained.trailingSizes = trailingSizes }
                retained.ids = textLayouts?.liveIds ?? []
                indexForNextFrame = retained
            }
        }

        if let collector = textLayouts {
            onLiveIdsReady?(collector.liveIds)
        }

        let available = RuneTaffy.Size<RuneTaffy.AvailableSpace>(
            width: fitWidth ? .maxContent : .definite(viewport.x),
            height: fitHeight ? .maxContent : .definite(viewport.y)
        )

        // Scope closure capture inside a helper so `flat` and `labelMeasures` drop back to
        // refcount 1 immediately after layout and can be reused without COW copies on `defer`.
        func solveStore(
            root: SlotId? = nil,
            availableSpace: RuneTaffy.Size<RuneTaffy.AvailableSpace>? = nil
        ) {
            let prepared = flat
            let capturedLabels = labelMeasures
            let measure: @Sendable (RuneTaffy.LayoutInput, Int?, RuneTaffy.TaffyStyle) -> RuneTaffy.LayoutOutput = { input, ctx, style in
                guard let idx = ctx, idx >= 0, idx < prepared.count,
                      let box = prepared[idx].measure
                else {
                    return RuneTaffy.LayoutOutput.fromOuterSize(.zero)
                }
                let maxW: Float?
                let isRealLayout: Bool
                switch input.availableSpace.width {
                case .definite(let w):
                    maxW = max(0, w)
                    isRealLayout = true
                case .minContent:
                    maxW = 0
                    isRealLayout = (input.knownDimensions.width != nil)
                case .maxContent:
                    maxW = nil
                    isRealLayout = (input.knownDimensions.width != nil)
                }
                let effectiveMaxW = input.knownDimensions.width.map { max(0, $0) } ?? maxW
                let measured: Vec2
                var textHeight: Float?
                var baselines: (first: Float?, last: Float?) = (nil, nil)
                switch box {
                case .label(let labelIdx):
                    var m = capturedLabels[Int(labelIdx)]
                    if m.resolved.style.usesColumns, m.resolved.style.textColumns.columnPolicy == .sequential,
                       input.knownDimensions.height != nil || !style.size.height.isAuto || !style.maxSize.height.isAuto {
                        // Taffy passes the content height after padding, borders,
                        // and the scrollbar. An unconstrained label stays a
                        // single vertical stack through intrinsic measurement.
                        if case .definite(let available) = input.availableSpace.height {
                            m.resolved.style.columnHeight = max(0, available)
                        } else if let known = input.knownDimensions.height {
                            m.resolved.style.columnHeight = max(0, known)
                        }
                    }
                    let nodeId = prepared[idx].runtimeId
                    if m.widthIndependent, let labelKey = m.labelKey, let record = textLayouts?.map[nodeId],
                       !record.isInput, record.box.maxWidth == nil, record.box.shapeKey == labelKey {
                        measured = record.box.shaped.size
                        let ys = record.box.shaped.lineBaselinesPx
                        baselines = (ys.first, ys.last)
                    } else if let (run, at) = m.resolved.advanceRun, !m.resolved.isSecure,
                              let cell = textSystem.runSliceMetrics(run, at: at, style: m.resolved.style, pixelScale: scale) {
                        measured = cell.size
                        baselines = (cell.baselinePx, cell.baselinePx)
                    } else if m.resolved.truncateFade || m.resolved.advanceRun != nil || m.isClampedOrEllipsis {
                        let wrapWidth = m.resolved.style.layoutWrapWidth(effectiveMaxW, scale: scale)
                        var sz: Vec2
                        if !m.resolved.isSecure, input.runMode == .performLayout,
                           let box = textSystem.preparedOverflowLayout(
                               m.resolved, width: wrapWidth, scale: scale, create: true, forMeasurement: true
                           ) {
                            sz = box.shaped.size
                            baselines = (box.shaped.lineBaselinesPx.first, box.shaped.lineBaselinesPx.last)
                        } else {
                            sz = m.resolved.measure(using: textSystem, maxWidth: wrapWidth, pixelScale: scale)
                        }
                        if m.resolved.advanceRun == nil, let mw = effectiveMaxW, mw.isFinite {
                            sz.x = min(sz.x, max(0, mw))
                        }
                        measured = sz
                    } else {
                        let shapeMaxW: Float? = (m.resolved.style.wrap == .noWrap && m.resolved.style.maxLines == 0)
                            ? nil : m.resolved.style.layoutWrapWidth(effectiveMaxW, scale: scale)
                        let hasSpans = (m.resolved.spans?.isEmpty == false)
                        let keep: TextKeep = m.resolved.isSecure ? .secret : .cached
                        let lBox: TextLayoutBox
                        if let byLineReq = m.byLineReq {
                            lBox = textSystem.layoutInput(
                                text: m.resolved.displayedText,
                                spans: m.resolved.spans,
                                pills: m.resolved.pills,
                                style: m.resolved.style,
                                maxWidth: shapeMaxW,
                                pixelScale: scale,
                                emitGlyphs: false,
                                keep: keep,
                                countAsRebreak: (textLayouts != nil) && (isRealLayout || m.widthIndependent),
                                request: byLineReq,
                                forMeasurement: true
                            )
                        } else {
                            lBox = textSystem.layoutKeyed(
                                retaining: m.labelKey,
                                intrinsicShapes: m.labelKey != nil && !m.widthIndependent ? textLayouts?.intrinsicShapes : nil,
                                text: hasSpans ? "" : m.resolved.displayedText,
                                spans: m.resolved.spans,
                                pills: m.resolved.pills,
                                style: m.resolved.style,
                                maxWidth: shapeMaxW,
                                pixelScale: scale,
                                emitGlyphs: false,
                                keep: keep,
                                countAsRebreak: (textLayouts != nil) && (isRealLayout || m.widthIndependent),
                                pretty: m.resolved.pretty, forMeasurement: true, maskedDisplay: m.resolved.maskedDisplay
                            )
                        }
                        if !m.resolved.isSecure, isRealLayout || m.widthIndependent, let collector = textLayouts {
                            collector.map[nodeId] = TextLayoutRecord(box: lBox, isInput: false)
                        }
                        // Parley gives an empty line a synthetic space when
                        // measuring its intrinsic width. Keep the real layout
                        // empty for paint, caret positions and textSize.
                        if shapeMaxW == nil, m.resolved.displayedText.isEmpty,
                           !hasSpans, m.resolved.pills.isEmpty, !m.resolved.isSecure, !textSystem.hasMeasurer {
                            let width = textSystem.measure(" ", style: m.resolved.style, maxWidth: nil, pixelScale: scale).x
                            measured = Vec2(width, lBox.shaped.size.y)
                        } else {
                            measured = lBox.shaped.size
                        }
                        baselines = (lBox.shaped.lineBaselinesPx.first, lBox.shaped.lineBaselinesPx.last)
                    }
                case .fixed(let size):
                    measured = size
                case .content(let measure):
                    let metrics = measure(effectiveMaxW, isRealLayout, textLayouts, prepared[idx].runtimeId)
                    measured = metrics.size
                    baselines = (metrics.first, metrics.last)
                    textHeight = metrics.textHeight
                case .picture(let ratio):
                    // Rust's picture measure receives known border-box dimensions, and
                    // available content-box space when neither side is known.
                    let p = style.padding, b = style.border, parent = input.parentSize.width
                    let width = input.knownDimensions.width.map {
                        $0 + p.left.resolveOrZero(parent) + p.right.resolveOrZero(parent)
                            + b.left.resolveOrZero(parent) + b.right.resolveOrZero(parent)
                            + (style.overflow.y == .scroll ? style.scrollbarWidth : 0)
                    } ?? input.knownDimensions.height.map {
                        ($0 + p.top.resolveOrZero(parent) + p.bottom.resolveOrZero(parent)
                            + b.top.resolveOrZero(parent) + b.bottom.resolveOrZero(parent)
                            + (style.overflow.x == .scroll ? style.scrollbarWidth : 0)) * ratio
                    } ?? maxW ?? 0
                    measured = Vec2(width, width / ratio)
                }
                var result = RuneTaffy.LayoutOutput.fromOuterSize(RuneTaffy.Size(
                    width: input.knownDimensions.width ?? measured.x,
                    height: input.knownDimensions.height ?? measured.y
                ))
                if input.runMode == .performLayout, let first = baselines.first, scale > 0 {
                    let width = input.parentSize.width
                    let top = style.padding.top.resolveOrZero(width) + style.border.top.resolveOrZero(width)
                    var origin = top
                    let align = prepared[idx].textAlignY
                    if align != .start {
                        let bottom = style.padding.bottom.resolveOrZero(width) + style.border.bottom.resolveOrZero(width)
                        var height = result.size.height + top + bottom
                        if let maximum = style.maxSize.height.maybeResolve(input.parentSize.height) {
                            height = min(height, maximum)
                        }
                        if let minimum = style.minSize.height.maybeResolve(input.parentSize.height) {
                            height = max(height, minimum)
                        }
                        origin += align.textOffset(in: height - top - bottom, text: textHeight ?? measured.y)
                    }
                    let baseline = origin + first / scale
                    if baseline.isFinite {
                        result.firstBaselines.y = baseline
                        result.lastBaselines.y = origin + (baselines.last ?? first) / scale
                    }
                }
                return result
            }
            if let range = patch?.textSubtree, root == nil, availableSpace == nil,
               !fitWidth && !fitHeight && overlayLimits == nil {
                let slot = flat[range.lowerBound].slot
                let size = store.layout(slot).size
                let room = RuneTaffy.Size<RuneTaffy.AvailableSpace>(
                    width: .definite(size.width), height: .definite(size.height)
                )
                store.computeSubtreeLayout(subroot: slot, availableSpace: room, rounding: false, measureLeaf: measure)
                #if !BaselineTaffy
                work.solverVisits += store.lastComputedNodes
                #endif
                if store.layout(slot).size == size {
                    lastIndexedTextSubtree = range
                    return
                }
                // Percentage min/max constraints can resolve differently
                // under a local proposal. Keep the whole-root solve as the
                // recovery path and invalidate every visited ancestor.
                store.markDirtyAndAncestors(slot, ancestors: ancestorSlots(of: range.lowerBound))
                if let patch {
                    patch.textSubtree = nil
                    restoreFitStyles(patch)
                }
            }
            store.computeLayout(root: root ?? rootSlot, availableSpace: availableSpace ?? available,
                                rounding: false, measureLeaf: measure)
            #if !BaselineTaffy
            work.solverVisits += store.lastComputedNodes
            #endif
        }

        // Detached children have their own width proposals. Reconcile only fields
        // in the current Taffy tree, then recurse when a detached root is solved.
        // This also works inside trailing children, inline boxes and other widgets.
        var autoFields: [Int: [LineWidgetEntry]] = [:]
        if lineWidgetEntries.contains(where: { $0.resolved.lineWidgets.contains(where: { $0.auto }) }) {
            var detached = Set<Int>()
            for e in lineWidgetEntries { detached.formUnion(e.childFlat.values) }
            for e in inlineEntries { detached.formUnion(e.childFlat.values) }
            for e in trailingEntries where e.childFlatIndex >= 0 { detached.insert(e.childFlatIndex) }
            for entry in lineWidgetEntries where entry.resolved.lineWidgets.contains(where: { $0.auto }) {
                var parent = entry.parentIndex
                while !detached.contains(parent), let offset = flat[parent].parentOffset {
                    parent += offset
                }
                autoFields[parent, default: []].append(entry)
            }
        }

        func runStoreComputeLayout(
            detached rootIndex: Int = 0,
            availableSpace room: RuneTaffy.Size<RuneTaffy.AvailableSpace>? = nil
        ) {
            let slot = rootIndex == 0 ? nil : flat[rootIndex].slot
            solveStore(root: slot, availableSpace: room)
            guard let fields = autoFields[rootIndex] else { return }
            if rootIndex == 0 {
                // Later whole-tree proposals may have changed an aspect-fit or anchor style.
                for entry in lineWidgetEntries { entry.measuredWidth = nil }
            }
            // A new gap can change the width proposed to an input. Bound the
            // feedback loop to three retries in the same frame, as in Rune.
            for _ in 0..<3 {
                var dirty = false
                for field in fields.reversed() {
                    let fieldSlot = flat[field.parentIndex].slot
                    let box = store.layout(fieldSlot)
                    let insets = box.border.left + box.padding.left + box.padding.right + box.border.right
                    let width = max(0, box.size.width - insets)
                    if field.measuredWidth == width { continue }
                    field.measuredWidth = width
                    var changed = false
                    for i in field.resolved.lineWidgets.indices {
                        let run = field.resolved.lineWidgets[i]
                        guard run.auto else { continue }
                        var height: Float = 0
                        if let child = field.childFlat[run.child] {
                            runStoreComputeLayout(detached: child, availableSpace: .init(
                                width: .definite(width), height: .maxContent
                            ))
                            let measured = store.layout(flat[child].slot).size.height
                            if measured.isFinite && measured > 0 { height = measured }
                        }
                        if abs(height - run.height) > 1e-4 {
                            field.resolved.lineWidgets[i].height = height
                            changed = true
                        }
                    }
                    if changed {
                        store.markDirtyAndAncestors(fieldSlot,
                            ancestors: ancestorSlots(of: field.parentIndex, through: rootIndex))
                        dirty = true
                    }
                }
                guard dirty else { break }
                solveStore(root: slot, availableSpace: room)
            }
        }

        if !trailingEntries.isEmpty {
            let intrinsicAvailable = RuneTaffy.Size<RuneTaffy.AvailableSpace>(
                width: .maxContent,
                height: .maxContent
            )
            for entry in trailingEntries.reversed() where entry.childFlatIndex >= 0 {
                let childSlot = flat[entry.childFlatIndex].slot
                runStoreComputeLayout(detached: entry.childFlatIndex, availableSpace: intrinsicAvailable)
                let box = store.layout(childSlot)
                trailingSizes.byParent[entry.parentIndex] = Vec2(max(0, box.size.width), max(0, box.size.height))
            }
        }

        runStoreComputeLayout()

        // Max-content discovers the natural width. At the cap a definite
        // second solve lets text wrap and contribute its full line height.
        if fitWidth, let cap = overlayLimits?.maxSize?.0, cap.isFinite, cap > 0,
           store.boxLayout(rootSlot).size.width >= cap - 0.5 {
            var fixed = store.style(rootSlot)
            indexForNextFrame?.intrinsicRoot = fixed
            fixed.size.width = .length(cap)
            store.setStyleAndMarkAncestors(rootSlot, style: fixed, ancestors: [])
            runStoreComputeLayout(availableSpace: .init(width: .definite(cap), height: available.height))
        }

        func ancestorSlots(of index: Int, through root: Int = 0) -> [SlotId] {
            var ancestors: [SlotId] = []
            var current = index
            while let offset = flat[current].parentOffset, current + offset >= root {
                current += offset
                ancestors.append(flat[current].slot)
            }
            return ancestors
        }

        if !aspectFits.isEmpty && lastIndexedTextSubtree == nil {
            for (idx, fit) in aspectFitOrder {
                let (ratio, raw) = aspectFits[fit]
                let roomLayout = store.boxLayout(flat[idx].slot)
                let fitted = TaffyBridge.fittedStyle(
                    ratio: ratio,
                    raw: raw,
                    room: RuneTaffy.Size(width: roomLayout.size.width, height: roomLayout.size.height)
                )
                if anchorStyles[idx] != nil { anchorStyles[idx] = fitted }
                store.setStyleAndMarkAncestors(flat[idx].slot, style: fitted, ancestors: ancestorSlots(of: idx))
            }
            runStoreComputeLayout()
        }

        // Flat nodes are in preorder. Walking them backwards leaves each node's solved
        // children at the top of the stack in their original painter/layout order.
        // A horizontal viewport is bounded by its direct child boxes. An
        // explicit nowrap code line can also paint outside a fixed-width
        // descendant. Propagate just these sparse text outsets to the nearest
        // unclipped viewport, using the same mirrored offsets as extraction.
        var nowrapEdges: [Int: Float] = [:]
        func includeWideLine(at index: Int, layout: TextLayoutBox, input: Bool) {
            var current = index
            var x: Float = 0
            while let offset = flat[current].parentOffset {
                let parent = current + offset
                let node = flat[parent]
                let viewport = store.layout(node.slot).size.width
                let child = store.layout(flat[current].slot)
                if let rect = trailingOverrideRects[current] {
                    x += rect.x
                } else if node.flow == .rtl && flat[current].pin == .flowing {
                    x += viewport - child.location.x - child.size.width
                } else {
                    x += child.location.x
                }
                if node.scrollsX {
                    let bounds = store.layout(flat[index].slot)
                    if let edge = layout.nowrapScrollEdge(
                        x: x, width: bounds.size.width, viewport: viewport,
                        left: bounds.padding.left + bounds.border.left,
                        right: bounds.padding.right + bounds.border.right,
                        rtl: node.flow == .rtl, input: input
                    ) {
                        nowrapEdges[parent] = max(nowrapEdges[parent] ?? 0, edge)
                    }
                    return
                }
                if node.clipsLinesX { return }
                current = parent
            }
        }
        func extract(reusingMemos: Bool = false) -> LayoutEngine.ResultNode {
            solved.removeAll(keepingCapacity: true)
            var placed = 0
            defer { work.placedNodes += placed }
            var remaining = flat.count
            var memoIndex = reusingMemos ? geometryRuns.count - 1 : -1
            var capture: MemoGeometry?
            while remaining > 0 {
                placed += 1
                if memoIndex >= 0, geometryRuns[memoIndex].range.upperBound == remaining {
                    let (range, cache) = geometryRuns[memoIndex]
                    let index = range.lowerBound
                    let box = store.layout(flat[index].slot)
                    if !slotsRemapped, var result = cache.result,
                       box.size == cache.rootBox.size, box.contentSize == cache.rootBox.contentSize,
                       box.padding == cache.rootBox.padding, box.border == cache.rootBox.border,
                       descendantsUnchanged(cache, root: box, node: flat[index]) {
                        cache.checkedGeneration = boxGeneration
                        cache.checkedKey = flat[index].storeKey
                        cache.checkedSlot = flat[index].slot
                        cache.rootBox = box
                        result.layout.localRect = MotionRect.fromXYWH(box.location.x, box.location.y,
                                                                     box.size.width, box.size.height)
                        solved.append((box, result))
                        remaining = index
                        memoIndex -= 1
                        continue
                    }
                    cache.rootBox = box
                    cache.descendantBoxes.removeAll(keepingCapacity: true)
                    cache.descendantBoxes.reserveCapacity(range.count - 1)
                    capture = cache
                }
                remaining -= 1
                let index = remaining
                let node = flat[index]
                let box = store.layout(node.slot)
                var content = TaffyBridge.ContentExtent(box)
                let cStart = Int(node.childOffsetStart)
                let cCount = Int(node.childOffsetCount)
                var children: [LayoutEngine.ResultNode] = []
                var horizontalEnd = box.size.width
                if cCount > 0 {
                    children.reserveCapacity(cCount)
                    for i in cStart..<(cStart + cCount) {
                        let offset = flatChildOffsets[i]
                        let childIdx = index + offset
                        let child = flat[childIdx]
                        let (childBox, result) = solved.removeLast()
                        var placed = result
                        if node.flow == .rtl && child.pin == .flowing && trailingOverrideRects[childIdx] == nil {
                            let rect = placed.layout.localRect
                            placed.layout.localRect = MotionRect.fromXYWH(
                                box.size.width - rect.x - rect.width, rect.y, rect.width, rect.height
                            )
                        }
                        children.append(placed)
                        if node.scrollsX {
                            let rect = placed.layout.localRect
                            let edge = node.flow == .rtl ? box.size.width - rect.left : rect.right
                            horizontalEnd = max(horizontalEnd, edge)
                        }
                        content.include(childBox, style: child.contentStyle, content: placed.layout.contentSize)
                    }
                }
                let localRect = trailingOverrideRects[index] ?? MotionRect.fromXYWH(box.location.x, box.location.y, box.size.width, box.size.height)
                let localSize = trailingOverrideRects[index].map { Vec2($0.width, $0.height) } ?? Vec2(box.size.width, box.size.height)
                var contentSize = content.size
                if node.scrollsX {
                    contentSize.x = max(horizontalEnd, nowrapEdges[index] ?? 0)
                }
                let layout = ComputedLayout(
                    localRect: localRect,
                    localSize: localSize, contentSize: contentSize,
                    firstBaseline: store.firstBaseline(node.slot)
                )
                let result = LayoutEngine.ResultNode(layout: layout, children: children)
                if let cache = capture {
                    if index == geometryRuns[memoIndex].range.lowerBound {
                        cache.result = result
                        cache.checkedGeneration = boxGeneration
                        cache.checkedKey = flat[index].storeKey
                        cache.checkedSlot = flat[index].slot
                        memoIndex -= 1
                        capture = nil
                    } else {
                        cache.descendantBoxes.append(box)
                    }
                }
                solved.append((box, result))
            }
            return solved.removeLast().1
        }

        if !anchorStyles.isEmpty && lastIndexedTextSubtree == nil {
            let preFitSolved = extract()
            let boundsToApply = AnchorLayoutHelper.collectFitBounds(
                rootEl: rootEl,
                solved: preFitSolved,
                viewport: viewport, windowBounds: anchorBounds
            )
            if !boundsToApply.isEmpty {
                for (idxPath, vertical, bound) in boundsToApply {
                    var targetIdx: Int? = rootRes.idx
                    for c in idxPath {
                        guard let cur = targetIdx, c >= 0, c < Int(flat[cur].childOffsetCount) else {
                            targetIdx = nil
                            break
                        }
                        targetIdx = cur + flatChildOffsets[Int(flat[cur].childOffsetStart) + c]
                    }
                    guard let idx = targetIdx, var style = anchorStyles[idx] else { continue }
                    // A definite CSS minimum wins over a maximum. Temporarily
                    // lower both for this placement, and preserve the first bound
                    // if a large menu overflows on the other axis too.
                    let limit = max(0, bound)
                    let dim: RuneTaffy.Dimension = .length(limit)
                    if vertical {
                        style.maxSize.height = dim
                        if let minimum = style.minSize.height.maybeResolve(nil), minimum > limit {
                            style.minSize.height = dim
                        }
                    } else {
                        style.maxSize.width = dim
                        if let minimum = style.minSize.width.maybeResolve(nil), minimum > limit {
                            style.minSize.width = dim
                        }
                    }
                    anchorStyles[idx] = style
                    store.setStyleAndMarkAncestors(flat[idx].slot, style: style, ancestors: ancestorSlots(of: idx))
                }
                runStoreComputeLayout()
            }
        }

        if let collector = textLayouts {
            // A successful subtree solve leaves all outer proposals,
            // typography and IDs intact. Keep those original layouts even
            // when they are no longer in the shared shape cache.
            let unchanged = lastIndexedTextSubtree
            if let unchanged, let previous = collector.mounted {
                for leaf in nonSecretLeaves where !unchanged.contains(leaf.index) {
                    collector.map[leaf.nodeId] = previous[leaf.nodeId]
                }
            }
            for leaf in overflowLeaves {
                if let unchanged, !unchanged.contains(leaf.index),
                   let old = collector.mounted?[leaf.id] {
                    collector.map[leaf.id] = old
                    continue
                }
                let bounds = store.layout(flat[leaf.index].slot)
                let width = max(0, bounds.contentBoxSize().width - bounds.scrollbarSize.width)
                if let box = textSystem.preparedOverflowLayout(
                    leaf.text, width: TextBoxGeometry.wrapWidth(width, scale: scale), scale: scale,
                    create: textSystem.isPreparingLayouts, forMeasurement: true
                ) {
                    collector.map[leaf.id] = TextLayoutRecord(box: box, isInput: false)
                }
            }
            for leaf in nonSecretLeaves {
                defer {
                    if leaf.shapeKey.style.hasNowrapLine, let layout = collector.map[leaf.nodeId]?.box {
                        includeWideLine(at: leaf.index, layout: layout, input: leaf.isInput)
                    }
                }
                if leaf.shapeKey.style.usesColumns {
                    // A flex/grid probe can precede the final width or height
                    // assignment. Keep the shaped stack and place its lines
                    // from the actual box (including percentage heights).
                    let bounds = store.layout(flat[leaf.index].slot)
                    let content = bounds.contentBoxSize()
                    let width = max(0, content.width - bounds.scrollbarSize.width)
                    var style = leaf.shapeKey.style
                    if style.textColumns.columnPolicy == .sequential, bounds.size.height > 0 {
                        style.columnHeight = max(0, content.height - bounds.scrollbarSize.height)
                    }
                    let current = collector.map[leaf.nodeId]?.box
                    if current?.maxWidth != width || current?.style != style || current?.spans != leaf.shapeKey.spans {
                        let box = textSystem.layoutKeyed(
                            retaining: leaf.shapeKey, intrinsicShapes: collector.intrinsicShapes,
                            text: leaf.text, spans: leaf.shapeKey.spans, pills: leaf.shapeKey.pills,
                            style: style, maxWidth: width, pixelScale: scale, emitGlyphs: false,
                            pretty: leaf.shapeKey.pretty, forMeasurement: true
                        )
                        collector.map[leaf.nodeId] = TextLayoutRecord(box: box, isInput: false)
                    }
                    continue
                }
                if let record = collector.map[leaf.nodeId] {
                    // An earlier probe may already have supplied this break with another palette.
                    if record.box.spans != leaf.shapeKey.spans, record.box.shapeKey == leaf.shapeKey {
                        collector.map[leaf.nodeId]?.box = textSystem.presentedLayout(record.box, spans: leaf.shapeKey.spans, forMeasurement: true)
                    }
                    continue
                }
                let bounds = store.layout(flat[leaf.index].slot)
                let contentWidth = max(0, bounds.contentBoxSize().width - bounds.scrollbarSize.width)
                let wrapWidth = leaf.shapeKey.style.wrap == .noWrap ? nil : leaf.shapeKey.style.layoutWrapWidth(contentWidth, scale: scale)
                if let request = leaf.paragraphs {
                    let box = textSystem.layoutInput(
                        text: leaf.text,
                        spans: leaf.shapeKey.spans,
                        pills: leaf.shapeKey.pills,
                        style: leaf.shapeKey.style,
                        maxWidth: wrapWidth,
                        pixelScale: scale,
                        emitGlyphs: false,
                        request: request, forMeasurement: true
                    )
                    collector.map[leaf.nodeId] = TextLayoutRecord(box: box, isInput: leaf.isInput)
                } else if let existing = textSystem.cachedLayoutBox(for: leaf.shapeKey, matchingWidth: wrapWidth, forMeasurement: true) {
                    collector.map[leaf.nodeId] = TextLayoutRecord(box: existing, isInput: leaf.isInput)
                } else {
                    let box = textSystem.layoutKeyed(
                        retaining: leaf.isInput ? nil : leaf.shapeKey, text: leaf.text,
                        spans: leaf.shapeKey.spans,
                        pills: leaf.shapeKey.pills,
                        style: leaf.shapeKey.style,
                        maxWidth: wrapWidth,
                        pixelScale: scale,
                        emitGlyphs: false,
                        keep: .cached,
                        countAsRebreak: true,
                        pretty: leaf.shapeKey.pretty, forMeasurement: true
                    )
                    collector.map[leaf.nodeId] = TextLayoutRecord(box: box, isInput: leaf.isInput)
                }
            }
        }

        if !trailingEntries.isEmpty {
            for entry in trailingEntries where entry.childFlatIndex >= 0 {
                let pBox = store.layout(flat[entry.parentIndex].slot)
                let x0 = pBox.padding.left + pBox.border.left
                let x1 = max(x0, pBox.size.width - pBox.padding.right - pBox.border.right)
                let y0 = pBox.padding.top + pBox.border.top
                let y1 = max(y0, pBox.size.height - pBox.padding.bottom - pBox.border.bottom)
                let containerW = max(0, x1 - x0)
                let childSlot = flat[entry.childFlatIndex].slot
                var cBox = store.layout(childSlot)
                if cBox.size.width > containerW + 0.5 && containerW > 0 {
                    let clampedAvailable = RuneTaffy.Size<RuneTaffy.AvailableSpace>(
                        width: .definite(containerW),
                        height: .maxContent
                    )
                    runStoreComputeLayout(detached: entry.childFlatIndex, availableSpace: clampedAvailable)
                    cBox = store.layout(childSlot)
                }
                let cw = max(0, cBox.size.width)
                let ch = max(0, cBox.size.height)
                let isClampedOrEllipsis = entry.resolved.style.wrap == .ellipsis || entry.resolved.style.maxLines > 0
                let wrapW: Float? = (entry.resolved.style.wrap == .noWrap && entry.resolved.style.maxLines == 0)
                    ? nil
                    : entry.resolved.style.layoutWrapWidth(containerW, scale: scale)
                let shaped: ShapedText
                if let record = textLayouts?.map[flat[entry.parentIndex].runtimeId],
                   !record.isInput,
                   record.box.maxWidth == wrapW {
                    shaped = record.box.shaped
                } else {
                    shaped = entry.resolved.shape(using: textSystem, maxWidth: wrapW, pixelScale: scale, emitGlyphs: false)
                }
                let textH = shaped.size.y
                let oy: Float
                switch entry.textAlignY {
                case .center:
                    oy = y0 + max(0, (y1 - y0) - textH) * 0.5
                case .end:
                    oy = y0 + max(0, (y1 - y0) - textH)
                case .start, nil:
                    oy = y0
                }
                let tp = TrailingLastLineLayout.compute(
                    shaped: shaped,
                    style: entry.resolved.style,
                    nodeFlow: entry.nodeFlow.textFlow,
                    content: isClampedOrEllipsis ? nil : entry.resolved.displayedText,
                    gap: entry.gap,
                    childSize: Vec2(cw, ch),
                    containerWidth: containerW,
                    scale: scale
                )
                let cy = tp.onLastLine ? (oy + tp.y) : (y0 + tp.y)
                trailingOverrideRects[entry.childFlatIndex] = MotionRect.fromXYWH(x0 + tp.x, cy, cw, ch)
            }
        }

        func placeInlineChildren() {
            for entry in inlineEntries {
                let parent = flat[entry.parentIndex]
                let box = store.layout(parent.slot)
                let x0 = box.padding.left + box.border.left
                let y0 = box.padding.top + box.border.top
                let w = max(0, box.size.width - box.padding.right - box.border.right - x0)
                let h = max(0, box.size.height - box.padding.bottom - box.border.bottom - y0)
                let style = entry.resolved.style
                let wrapW = style.wrap == .noWrap && style.maxLines == 0
                    ? nil : entry.resolved.style.layoutWrapWidth(w, scale: scale)
                let shaped: ShapedText
                if !entry.usesLiveContent, let record = textLayouts?.map[parent.runtimeId],
                   !record.isInput, record.box.maxWidth == wrapW {
                    shaped = record.box.shaped
                } else {
                    shaped = entry.resolved.shape(using: textSystem, maxWidth: wrapW, pixelScale: scale,
                        emitGlyphs: false, bypassCache: entry.usesLiveContent ? true : nil)
                }
                let originX = x0 + TextBoxGeometry.inlineOffset(align: entry.align, wrap: style.wrap,
                    shaped: shaped, innerWidth: w, pixelScale: scale)
                let slack = max(0, h - shaped.size.y)
                let originY = y0 + (entry.textAlignY == .end ? slack : entry.textAlignY == .center ? slack / 2 : 0)
                let byteCount = entry.resolved.displayedText.utf8.count
                var advances: [Int: Float] = [:]
                for (index, ordinal) in entry.ordinals.enumerated() {
                    guard let child = entry.childFlat[ordinal] else { continue }
                    guard style.inlineBoxSpacers.indices.contains(index) else {
                        trailingOverrideRects[child] = .zero
                        continue
                    }
                    var run = style.inlineBoxSpacers[index]
                    #if !canImport(CoreText)
                    let isTrailing = byteCount > 0 && run.offset == byteCount
                    #endif
                    if let cut = shaped.elided {
                        guard let at = cut.inlineOffset(run.offset, contentLength: byteCount) else {
                            trailingOverrideRects[child] = .zero
                            continue
                        }
                        run = InlineBoxRun(offset: at, box: run.box)
                    }
                    let slot = run.box
                    let caret = textSystem.caretRect(in: shaped, utf8Offset: run.offset, affinity: .downstream, pixelScale: scale)
                    let line = shaped.lineIndex(forUTF8Offset: run.offset, affinity: .downstream)
                    let baseline = shaped.lineBaselinesPx.indices.contains(line)
                        ? shaped.lineBaselinesPx[line] / max(0.0001, scale) : caret.y + style.size * 0.8
                    let top = slot.resolvedTopY(baseline: baseline, ascent: style.size * 0.8, descent: style.size * 0.2,
                        lineTop: caret.y, lineHeight: caret.w)
                    var x = caret.x
                    #if !canImport(CoreText)
                    // The terminal caret includes the spacer. Back up over the inline
                    // slots for LTR. For RTL the trailing edge is already on the left.
                    let cells = shaped.portableBidiCells[line]
                    if isTrailing {
                        let marker = cells?.first { $0.pillEdge == .trailing && $0.range.upperBound == run.offset }
                        if marker?.rtl != true {
                            for trailing in style.inlineBoxSpacers where trailing.offset == byteCount {
                                x -= trailing.box.width
                            }
                        }
                    } else if let marker = cells?.first(where: {
                        $0.pillEdge == .leading && $0.range.lowerBound == run.offset
                    }), marker.rtl {
                        x -= marker.width
                    }
                    #endif
                    x += advances[run.offset, default: 0]
                    advances[run.offset, default: 0] += slot.width
                    let room = RuneTaffy.Size<RuneTaffy.AvailableSpace>(
                        width: .definite(slot.width), height: .definite(slot.height))
                    runStoreComputeLayout(detached: child, availableSpace: room)
                    trailingOverrideRects[child] = MotionRect.fromXYWH(originX + x, originY + top, slot.width, slot.height)
                }
            }
        }
        if !inlineEntries.isEmpty { placeInlineChildren() }

        /// `commit/inline.rs::place_line_widgets`: each widget child fills the field's content width
        /// in the gap its layout opened below the anchor line; an unplaced child (invalid anchor)
        /// collapses to nothing.
        func placeLineWidgetChildren() {
            for entry in lineWidgetEntries {
                let pBox = store.layout(flat[entry.parentIndex].slot)
                let x0 = pBox.padding.left + pBox.border.left
                let x1 = max(x0, pBox.size.width - pBox.padding.right - pBox.border.right)
                let y0 = pBox.padding.top + pBox.border.top
                let contentW = max(0, x1 - x0)
                var placed: [Int: (y: Float, h: Float)] = [:]
                if !entry.resolved.lineWidgets.isEmpty {
                    let wrapW = TextBoxGeometry.wrapWidth(entry.resolved.measureWidth(contentW), scale: scale)
                    let shaped: ShapedText
                    if let record = textLayouts?.map[entry.nodeId], record.isInput, record.box.maxWidth == wrapW,
                       record.box.paragraphs == nil {
                        shaped = record.box.shaped
                    } else {
                        shaped = textSystem.layoutInput(
                            text: entry.resolved.renderedString.isEmpty ? " " : entry.resolved.renderedString,
                            spans: entry.resolved.spans,
                            pills: entry.resolved.pills,
                            style: entry.resolved.style,
                            maxWidth: wrapW,
                            pixelScale: scale,
                            emitGlyphs: false,
                            keep: entry.resolved.isSecure ? .secret : .cached,
                            request: nil, forMeasurement: true
                        ).shaped
                    }
                    for pw in shaped.withLineWidgetGaps(entry.resolved.lineWidgets, scale: scale).placed {
                        placed[pw.child] = (pw.y / max(scale, 0.0001), pw.height / max(scale, 0.0001))
                    }
                }
                for (ord, childIdx) in entry.childFlat {
                    let childSlot = flat[childIdx].slot
                    guard let slot = placed[ord] else {
                        trailingOverrideRects[childIdx] = MotionRect.fromXYWH(0, 0, 0, 0)
                        continue
                    }
                    let automatic = entry.resolved.lineWidgets.contains { $0.child == ord && $0.auto }
                    let room = RuneTaffy.Size<RuneTaffy.AvailableSpace>(
                        width: .definite(contentW), height: automatic ? .maxContent : .definite(max(0, slot.h))
                    )
                    runStoreComputeLayout(detached: childIdx, availableSpace: room)
                    let cBox = store.layout(childSlot)
                    let w = cBox.size.width > 0 || contentW == 0 ? cBox.size.width : contentW
                    let h = cBox.size.height > 0 || slot.h == 0 ? cBox.size.height : slot.h
                    trailingOverrideRects[childIdx] = MotionRect.fromXYWH(x0, y0 + slot.y, w, h)
                }
            }
        }
        if !lineWidgetEntries.isEmpty {
            placeLineWidgetChildren()
        }

        // Taffy did not change any node, child list, or measurement. The prior solved
        // tree is a value snapshot. Text and live node records above still belong to this
        // pass. RTL mirroring and post-solve fitting can alter geometry outside Taffy.
        boundary.rootSlot = rootSlot
        if let textLayouts { work.textVisitedNodes += textLayouts.map.count }
        let canRetainGeometry = !memoSpans.isEmpty && !hasMirroredFlow && anchorStyles.isEmpty && aspectFits.isEmpty && trailingEntries.isEmpty && inlineEntries.isEmpty && lineWidgetEntries.isEmpty
        if canRetainGeometry, !geometryChanged, let previous = lastMemoLayout {
            reusedMemoGeometry = true
            return previous
        }
        let result = extract(reusingMemos: canRetainGeometry)
        lastMemoLayout = canRetainGeometry ? result : nil
        return result
    }
}
