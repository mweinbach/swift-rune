import RuneMotion
import RuneRef

/// Painting a shared builder in one window must never clear another
/// window's pending update. The last published revision therefore belongs
/// to the mounted node, independently of the builder's geometry cache.
final class VersionedShapeState {
    struct Receipt {
        var builder: ShapeBuilder
        var revision: UInt64?
    }

    struct Slot {
        var index: Int
        var range: Range<Int>
        var base: Range<Int>
        var context: ShapePaintContext?
        var brightness: Float
        var matrix: ColorMatrix?
        var mark: UInt32
        var overlaps: Bool
        var isolateSensitive: Bool
        var inLayer: Bool
        var independent: Bool

        mutating func shift(_ delta: Int) {
            range = (range.lowerBound + delta)..<(range.upperBound + delta)
            base = (base.lowerBound + delta)..<(base.upperBound + delta)
        }
    }

    var receipts: [NodeId: Receipt] = [:]
    var slots: [NodeId: Slot] = [:]
    var pixels: [UInt64: (Pixels, UInt64)] = [:]
    var recording = false
    var eligible = false
    var activeSplices: UInt64 = 0
    var inputs: [() -> Bool] = []
    var pointer = Vec2.zero
    var focus: String?
    var visibleFocus = false
    var pressed: String?
    var hovered: String?
    var textEpoch: UInt64 = 0
    var mode = PassiveShapeMode.live
    var output: RenderFrame?
    var layout: UInt64 = 0
    var commit: Int = -1
    var paint: UInt64 = 0
    var viewport = Vec2.zero
    var scale: Float = 0
    var clear: Color = .black
    var baseStreamRev: UInt64?
    var lastRepaintSpliced = false
    var allowsCycleSplice = false
    var cycleSerial: UInt64 = 0
    var cycleShapeSpliced = false
    // Keep reporting these spans until a fresh paint. A renderer may have
    // missed the drawable on the tick that first produced the change.
    var splicedRanges: [Range<Int>] = []

    var imagesCurrent: Bool {
        pixels.values.allSatisfy { $0.0.generation == $0.1 }
    }

    func watch(_ source: LiveSource) {
        let snapshot = source.readSnapshot()
        inputs.append {
            let current = source.readSnapshot()
            return current.seq == snapshot.seq && current.lanes == snapshot.lanes
        }
    }

    func watch(_ source: LiveText) {
        var seq: UInt64?
        _ = source.readMode(&seq)
        let revision = seq
        inputs.append { !source.isDirty(revision) }
    }

    func discardFoldedLayer(start: Int) {
        // The layer command may have been folded into its sole draw. Its
        // inherited opacity and offsets no longer match the captured span.
        guard !slots.isEmpty else { return }
        for (id, slot) in slots where slot.range.lowerBound > start {
            slots.removeValue(forKey: id)
        }
    }

    func remap(_ extraction: RetainedExtraction, shifts: CompositeShifts) {
        // A shape that contributed to a captured layer needs a fresh capture
        // on changes. Only plain, contiguous spans in the base are patchable.
        for (id, var slot) in slots {
            let count = slot.range.count
            guard let first = extraction.position(slot.range.lowerBound),
                  count > 0,
                  extraction.position(slot.range.upperBound - 1) == first + count - 1,
                  shifts.rangeIsContiguous(baseStart: first, baseEnd: first + count)
            else { slots.removeValue(forKey: id); continue }
            let offset = Int(shifts.offsetFor(UInt32(clamping: first)))
            slot.base = first..<(first + count)
            slot.range = offset..<(offset + count)
            slots[id] = slot
        }
    }
}

extension Runtime {
    var canHoldPassiveShapes: Bool {
        (idlePaint.frame != nil || !layoutObservers.versionedShapes.isEmpty) && !hasActiveRetainedLayers &&
            !hasPendingFrameCaptures && !hasPendingSubtreeCaptures && !hasPendingAfterPresented
    }

    /// Limit a speculative render to the requested revision policy, restoring
    /// the caller's policy even when a throwing render or nested peek exits.
    func withPassiveShapeMode<T>(_ mode: PassiveShapeMode, _ body: () throws -> T) rethrows -> T {
        let previous = passiveShapeMode
        passiveShapeMode = mode
        defer { passiveShapeMode = previous }
        return try body()
    }

    var lastRepaintSpliced: Bool { versionedShapeState?.lastRepaintSpliced == true }
    var activeShapeSplices: UInt64 { versionedShapeState?.activeSplices ?? 0 }
    var versionedShapeFrame: RenderFrame? { versionedShapeState?.output }

    func shapePaintedRev(_ id: NodeId) -> UInt64? { versionedShapeState?.receipts[id]?.revision }

    private func dirtyShape(active: Bool?) -> Bool {
        for i in layoutObservers.versionedShapes where flatNodes.indices.contains(i) {
            let node = flatNodes[i]
            guard let builder = node.el._cold?.shapeBuilder, builder.isVersioned,
                  active == nil || builder.isActive == active else { continue }
            guard let receipt = versionedShapeState?.receipts[node.nodeId],
                  builder.sameRevisionSource(as: receipt.builder),
                  receipt.revision == builder.currentRev else { return true }
        }
        return false
    }

    func hasDirtyVersionedShape() -> Bool { dirtyShape(active: nil) }
    func hasDirtyActiveShape() -> Bool { dirtyShape(active: true) }
    func hasDirtyPassiveShape() -> Bool { dirtyShape(active: false) }
    func hasDirtyShapeForMode() -> Bool {
        switch passiveShapeMode {
        case .live: hasDirtyVersionedShape()
        case .hold: hasDirtyActiveShape()
        case .peek: false
        }
    }

    func beginVersionedShapeFrame() -> VersionedShapeState? {
        if passiveShapeMode == .peek { return nil }
        guard !layoutObservers.versionedShapes.isEmpty else {
            versionedShapeState = nil
            return nil
        }
        let state = versionedShapeState ?? VersionedShapeState()
        versionedShapeState = state
        state.output = nil
        state.slots.removeAll(keepingCapacity: true)
        state.pixels.removeAll(keepingCapacity: true)
        state.inputs.removeAll(keepingCapacity: true)
        for i in layoutObservers.liveSources where flatNodes.indices.contains(i) {
            let el = flatNodes[i].el
            for binding in el.liveBindings { state.watch(binding.source) }
            if let text = el.liveText { state.watch(text) }
            if let shader = el.elementShader, shader.hasLive {
                for source in shader.liveSources { state.watch(source) }
            }
            if let live = el._cold?.liveRotationBinding { state.watch(live.live.source) }
            if let live = el._cold?.liveRangeValueBinding { state.watch(live.live.source) }
        }
        state.lastRepaintSpliced = false
        state.cycleShapeSpliced = false
        state.splicedRanges.removeAll(keepingCapacity: true)
        state.recording = true
        state.mode = passiveShapeMode
        var next = Dictionary<NodeId, VersionedShapeState.Receipt>(minimumCapacity: layoutObservers.versionedShapes.count)
        for i in layoutObservers.versionedShapes where flatNodes.indices.contains(i) {
            let node = flatNodes[i]
            guard let builder = node.el._cold?.shapeBuilder else { continue }
            let previous = state.receipts[node.nodeId]
            var rev: UInt64?
            if let previous, builder.sameRevisionSource(as: previous.builder) {
                builder.carryLastPaintedFrom(previous.builder)
                rev = previous.revision
            }
            next[node.nodeId] = .init(builder: builder, revision: rev)
            builder.beginPaintFrame(state.mode)
        }
        state.receipts = next
        return state
    }

    func finishVersionedShapeFrame(_ state: VersionedShapeState?, output: RenderFrame?, eligible: Bool) {
        guard let state else { return }
        state.recording = false
        // Read every node's snapshot before clearing *any* shared builder.
        // Hold keeps an absent passive receipt absent, even after another
        // window renders the same builder on screen.
        for (id, item) in state.receipts {
            if let revision = item.builder.paintedRevInFrame(state.mode) {
                state.receipts[id]?.revision = revision
            }
        }
        for item in state.receipts.values { item.builder.markLivePaintedInFrame(state.mode) }
        state.commit = viewCommitCount
        state.layout = layoutCommitGen
        state.paint = paintCount
        state.viewport = viewport
        state.scale = pixelScale
        state.clear = clearColor
        state.pointer = pointerPosition
        state.focus = focusedPath
        state.visibleFocus = focusVisible
        state.pressed = pressedPath
        state.hovered = hoveredPath
        state.textEpoch = textSystem.textEpoch
        state.baseStreamRev = hasActiveRetainedLayers ? presentBridge?.baseStreamRev : nil
        state.output = output
        state.cycleSerial = cyclePaint.serial
        state.allowsCycleSplice = eligible && !state.slots.isEmpty
        state.eligible = state.allowsCycleSplice && !animatedIconsShown && !activePaintedLoopsAnimating &&
            activePaintedLoopWake == nil && hostDotCycles.isEmpty && dotPaint.slots.isEmpty &&
            cyclePaint.caretPulse == nil && cyclePaint.slots.isEmpty && cyclePaint.slides.isEmpty && cyclePaint.rotations.isEmpty
        if hasDirtyActiveShape() { notifyActiveShape() }
    }

    func notifyActiveShape() {
        liveLane.waker.notify()
        if !liveVisible { liveLane.set() }
    }
}
