import RuneMotion
import RuneRef

struct PreparedShapePatch {
    var node: NodeId
    var builder: ShapeBuilder
    var slot: VersionedShapeState.Slot
    var revision: UInt64
    var instances: [RenderInstance]
    var overlaps: Bool
    var staged: Shape?

    func publish(in state: VersionedShapeState) {
        state.receipts[node]?.revision = revision
        if let staged, let context = slot.context {
            builder.commitStaged(size: context.size, scale: context.scale, revision: revision, shape: staged)
        } else {
            builder.markLivePaintedAt(revision)
        }
    }
}

private enum ShapeSplicePass {
    case promoteHeld, passiveFrame, activeFrame, cycle
}

extension Runtime {
    /// Repaint only a stable, complete scene. Versioned builders may be
    /// shared, so a retained node, a changed input or a missing receipt
    /// invalidates the entire batch before any previous pixels are changed.
    private func spliceFrameReady(_ state: VersionedShapeState, pass: ShapeSplicePass) -> Bool {
        let cycle = pass == .cycle
        if cycle {
            guard state.allowsCycleSplice, state.cycleSerial == cyclePaint.serial,
                  !cyclePaint.retainedConflict, !cyclePaint.mixed, activeDrag == nil, activeDragOut == nil,
                  hostDotCycles.isEmpty else { return false }
        } else if !state.eligible || animatedIconsShown { return false }
        guard !state.recording, state.paint == paintCount,
              state.layout == layoutCommitGen, state.commit == viewCommitCount,
              state.viewport == viewport, state.scale == pixelScale, state.clear == clearColor,
              state.output?.srgbBlend == srgbBlend, state.textEpoch == textSystem.textEpoch,
              !hasPendingCommit, !hasPostCompositeOverlays, activeTextFlights.isEmpty,
              !hasBusyRetainedLayers, !hasOtherPaintDeadline,
              state.imagesCurrent, state.inputs.allSatisfy({ $0() }),
              state.output?.imageRevision == imagePacker.revision,
              state.pointer == pointerPosition, state.focus == focusedPath, state.visibleFocus == focusVisible,
              state.pressed == pressedPath, state.hovered == hoveredPath else { return false }
        if pass == .activeFrame {
            guard liveVisible, !hasActiveRetainedLayers, !isAnimating, !scene.store.running,
                  !liveStore.isAnimating, !hasPendingInput, activeDrag == nil, activeDragOut == nil,
                  paintElementShaders.isEmpty, paintLayerFilters.isEmpty, frameMovedScrollPaths.isEmpty,
                  !frameHadCommitted, lastFrameOutput?.changed.isEmpty == true,
                  !hasPendingFrameCaptures, !hasPendingSubtreeCaptures,
                  !isTracing, traceChannels == nil, !RasterCheck.enabled else { return false }
        }
        if hasActiveRetainedLayers {
            guard let bridge = presentBridge, bridge.hasBaseStream,
                  state.baseStreamRev == bridge.baseStreamRev, bridge.pendingPosePlan == nil,
                  bridge.baseMarks?.count == bridge.baseInstances.count else { return false }
        } else if state.baseStreamRev != nil { return false }
        return true
    }

    private func prepareShapePatches(_ state: VersionedShapeState, pass: ShapeSplicePass,
                                     mode: PassiveShapeMode) -> [PreparedShapePatch]? {
        guard let frame = state.output, frame.marks.count == frame.instances.count else { return nil }
        let activeOnly = pass == .activeFrame
        var patches: [PreparedShapePatch] = []
        for i in layoutObservers.versionedShapes {
            guard flatNodes.indices.contains(i) else { return nil }
            let node = flatNodes[i]
            let id = node.nodeId
            guard let builder = node.el._cold?.shapeBuilder,
                  let receipt = state.receipts[id], builder === receipt.builder else { return nil }
            if pass == .cycle && mode != .live && !builder.isActive { continue }
            if activeOnly && !builder.isActive {
                if mode == .live && receipt.revision != builder.currentRev { return nil }
                continue
            }
            let snapped = builder.frameRev ?? builder.currentRev
            if receipt.revision == snapped { continue }
            // An active producer may have published between the quiet-frame
            // check and beginPaintFrame. Do not consume its update here.
            if pass == .passiveFrame && builder.isActive { return nil }
            // A dynamic descendant can suppress layer allocation for this
            // frame. Its owning cache still requires a new signature.
            var ancestor = node.parentIndex
            while let index = ancestor {
                guard flatNodes.indices.contains(index), index < i,
                      flatNodes[index].el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool != true
                else { return nil }
                ancestor = flatNodes[index].parentIndex
            }
            guard var slot = state.slots[id], slot.index == i, !activeOnly || slot.independent,
                  let presented = lastFrameOutput?.poseIndex[id] else { return nil }
            guard let context = slot.context else {
                if pass == .cycle { return nil }
                patches.append(.init(node: id, builder: builder, slot: slot, revision: snapped,
                                     instances: [], overlaps: false))
                continue
            }

            if hasActiveRetainedLayers {
                guard let bridge = presentBridge, !slot.base.isEmpty,
                      slot.base.upperBound <= bridge.baseInstances.count,
                      bridge.shifts.rangeIsContiguous(baseStart: slot.base.lowerBound,
                                                      baseEnd: slot.base.upperBound) else { return nil }
                let start = Int(bridge.shifts.offsetFor(UInt32(clamping: slot.base.lowerBound)))
                slot.range = start..<(start + slot.base.count)
            }
            let old = slot.range
            guard old.lowerBound >= 0, old.upperBound <= frame.instances.count,
                  context.drawFrac == presented.draw.clamped(to: 0...1) else { return nil }
            let wrapped = old.lowerBound > 0 && old.upperBound < frame.instances.count &&
                frame.instances[old.lowerBound - 1].params.y == KIND_LAYER &&
                frame.instances[old.upperBound].params.y == KIND_LAYER_END
            if activeOnly && wrapped { return nil }
            if pass == .cycle {
                guard slot.independent, !slot.isolateSensitive, !(wrapped && old.count == 1),
                      !shapeConflictsWithCycle(id, index: i, range: old) else { return nil }
            }
            let (revision, shape) = builder.resolveStaged(size: context.size, scale: context.scale, mode: mode)
            // An outline upload cannot be rolled back if a later patch fails.
            guard !shape.hasDiagramPath else { return nil }
            let overlaps = shape.overlaps
            guard !slot.isolateSensitive || overlaps == slot.overlaps else { return nil }
            var instances: [RenderInstance] = []
            instances.reserveCapacity(old.count)
            var marks: [UInt32] = []
            emitShape(shape, context: context, instances: &instances, marks: &marks)
            if instances.count != old.count {
                if activeOnly || pass == .cycle { return nil }
                if (slot.inLayer || wrapped) && min(instances.count, old.count) <= 1 { return nil }
                // There is no ordering information for an empty span at an
                // insertion boundary shared with a surface or effect command.
                if old.isEmpty && (hasActiveRetainedLayers || !frame.surfaces.isEmpty ||
                    !frame.elementShaders.isEmpty || !frame.filters.isEmpty) { return nil }
            }
            if abs(slot.brightness - 1) > 1e-6 {
                applyInstancesBrightness(&instances, from: 0, brightness: slot.brightness, srgb: srgbBlend)
            }
            if let matrix = slot.matrix {
                applyInstancesColorMatrix(&instances, from: 0, matrix: matrix, srgb: srgbBlend)
            }
            patches.append(.init(node: id, builder: builder, slot: slot, revision: revision,
                                 instances: instances, overlaps: overlaps, staged: shape))
        }
        return patches
    }

    @discardableResult
    private func spliceVersionedShapes(_ pass: ShapeSplicePass, mode: PassiveShapeMode) -> Bool {
        let activeOnly = pass == .activeFrame
        guard mode != .peek, let state = versionedShapeState, !layoutObservers.versionedShapes.isEmpty else { return false }
        // A held draw beside a running animation has slots for that exact
        // paint. Promote only in place, preserving all animation indices.
        let plan: ShapeSplicePass = pass == .promoteHeld && !state.eligible ? .cycle : pass
        guard spliceFrameReady(state, pass: plan) else { return false }
        for item in state.receipts.values { item.builder.beginPaintFrame(mode) }
        defer { for item in state.receipts.values { item.builder.clearFrameRev() } }
        guard var patches = prepareShapePatches(state, pass: plan, mode: mode),
              !patches.isEmpty, spliceFrameReady(state, pass: plan),
              var frame = state.output.take() else { return false }

        // Work from the end of the command stream. Equal starts are resolved
        // by reverse tree order so initially empty sibling canvases preserve
        // their authored z order when both grow in one pass.
        patches.sort { $0.slot.index > $1.slot.index }
        var shifted = false
        for patch in patches {
            var slot = patch.slot
            if slot.context != nil {
                let old = slot.range
                let next = patch.instances.count
                let delta = next - old.count
                frame.instances.replaceSubrange(old, with: patch.instances)
                frame.marks.replaceSubrange(old, with: repeatElement(slot.mark, count: next))
                if hasActiveRetainedLayers {
                    presentBridge?.spliceBaseInstances(baseStart: slot.base.lowerBound,
                        baseEnd: slot.base.upperBound, newSlice: patch.instances, mark: slot.mark)
                }
                if delta != 0 {
                    shifted = true
                    frame.shiftShapeReferences(at: old.upperBound, by: delta)
                    for (id, later) in state.slots where later.index > slot.index && later.context != nil {
                        state.slots[id]?.shift(delta)
                    }
                }
                slot.range = old.lowerBound..<(old.lowerBound + next)
                slot.base = slot.base.lowerBound..<(slot.base.lowerBound + next)
                slot.overlaps = patch.overlaps
                state.slots[patch.node] = slot
            }
            patch.publish(in: state)
            if plan == .cycle { state.recordSplice(slot.range) }
        }
        if shifted {
            frame.elementShaders = ElementShaderDraw.remap(frame.elementShaders, to: frame.instances)
            frame.filters.remap(to: frame.instances)
            frame.refreshStickyMarkerHashes()
            surfaces = frame.surfaces
            paintElementShaders = frame.elementShaders
            paintLayerFilters = frame.filters
        }
        if hasActiveRetainedLayers, let bridge = presentBridge {
            _ = bridge.invalidatePose(.unrelatedDirtyOrCommit)
            bridge.baseStreamRev &+= 1
            state.baseStreamRev = bridge.baseStreamRev
        }
        if plan != .cycle { cyclePaint.begin(generation: viewCommitCount) }
        let touched = patches.lazy.filter { $0.slot.context != nil }.map { $0.slot.range }
        uploadPrefixTracker.finish(&frame, paint: paintCount, scale: pixelScale, viewport: SIMD2(viewport.x, viewport.y),
            textEmitKey: textSystem.emitKey(), glyphResets: textSystem.glyphAtlas.resets,
            eligible: !hasActiveRetainedLayers, strict: paintKeepStrict,
            prefixLimit: touched.map(\.lowerBound).min() ?? .max,
            suffixFloor: shifted ? .max : touched.map(\.upperBound).max() ?? 0,
            retained: true)
        frame.clearColor = nativeClear(frame.instances.first, width: frame.width, height: frame.height,
                                       publishing: true)
        state.clear = clearColor
        lastPaintInstanceCount = frame.instances.count
        if hasActiveRetainedLayers { retainedFrame = frame }
        state.output = frame
        if idlePaint.frame != nil { idlePaint.frame = frame }
        state.lastRepaintSpliced = true
        if activeOnly { state.activeSplices &+= 1 }
        if pass != .promoteHeld {
            paintKeepLastMisses = min(flatNodes.count, patches.count)
            paintKeepLastKept = flatNodes.count - paintKeepLastMisses
        }
        if hasDirtyActiveShape() { notifyActiveShape() }
        return true
    }

    func trySpliceActiveShapes() -> Bool {
        guard hasDirtyActiveShape() else { return false }
        return spliceVersionedShapes(.activeFrame, mode: passiveShapeMode)
    }

    func trySplicePassiveFrame() -> Bool {
        guard passiveShapeMode == .live, !hasDirtyActiveShape() else { return false }
        return spliceVersionedShapes(.passiveFrame, mode: .live)
    }

    /// A quiet timer discovered a visible change. Promote the held passive
    /// revision at the same scene time and keep the original input and motion
    /// step. Fall back to a single ordinary paint for unpatchable leaves.
    @discardableResult
    func repaintDirtyVersionedShapes() -> Bool {
        let painting = FrameStageEmitter.begin(.paint)
        defer { painting.end() }
        versionedShapeState?.lastRepaintSpliced = false
        guard hasDirtyVersionedShape(), let frameOut = lastFrameOutput else { return false }
        return RuntimeIdScope.$current.withValue(runtimeId) {
            Theme.withBlend(srgbBlend) {
                if spliceVersionedShapes(.promoteHeld, mode: .live) { return true }
                _ = withPassiveShapeMode(.live) {
                    buildRenderFrame(frameOut: frameOut, now: lastScaledAnimNow,
                                     publishHitGeometry: true, fromMountedScene: true)
                }
                return true
            }
        }
    }
}

private extension RenderFrame {
    mutating func shiftShapeReferences(at end: Int, by delta: Int) {
        func moved(_ i: UInt32) -> UInt32 {
            Int(i) >= end ? UInt32(clamping: Int(i) + delta) : i
        }
        for i in surfaces.indices { surfaces[i].beforeInstance = moved(surfaces[i].beforeInstance) }
        for i in elidedLayers.indices where elidedLayers[i].index >= end { elidedLayers[i].index += delta }
        for i in filters.layerDropShadows.indices {
            filters.layerDropShadows[i].layerInstance = moved(filters.layerDropShadows[i].layerInstance)
        }
        for i in filters.layerScrollFadeBlurs.indices {
            let marker = moved(filters.layerScrollFadeBlurs[i].layerInstance)
            filters.layerScrollFadeBlurs[i].layerInstance = marker
            for j in filters.layerScrollFadeBlurs[i].exemptRanges.indices {
                var entry = filters.layerScrollFadeBlurs[i].exemptRanges[j]
                entry.start = moved(entry.start)
                entry.end = moved(entry.end)
                filters.layerScrollFadeBlurs[i].exemptRanges[j] = entry
            }
            if instances.indices.contains(Int(marker)), !filters.layerScrollFadeBlurs[i].exemptRanges.isEmpty {
                instances[Int(marker)].uv = packU64ToFloat4(filters.layerScrollFadeBlurs[i].stateHash)
            }
        }
    }
}

private extension VersionedShapeState {
    func recordSplice(_ range: Range<Int>) {
        if !range.isEmpty && !splicedRanges.contains(range) { splicedRanges.append(range) }
    }
}

extension Runtime {
    private func shapeConflictsWithCycle(_ node: NodeId, index: Int, range: Range<Int>) -> Bool {
        if cyclePaint.slots.contains(where: { slot in
            let end = slot.index + (slot.patch?.updates ?? 1)
            return slot.node == node || range.overlaps(slot.index..<end)
        }) || dotPaint.slots.contains(where: { range.overlaps($0.span) }) { return true }
        if cyclePaint.caretPulse?.nodeID == node ||
            cyclePaint.rotations.contains(where: { $0.node == node || range.contains($0.index) }) ||
            cyclePaint.iconSlots.contains(where: { range.contains($0.index) }) { return true }
        if cyclePaint.slides.contains(where: {
            ($0.patch.root..<$0.patch.end).contains(index) || range.overlaps($0.instances)
        }) { return true }
        if let commands = paintCommands {
            if commands.scrolls.contains(where: { $0.start < range.upperBound && range.lowerBound < $0.end }) ||
                commands.opacity.contains(where: { $0.node == node || range.overlaps($0.range) }) { return true }
        }
        return false
    }

    /// These ranges are sent again until the renderer has a new baseline.
    /// An old frame supplied between steps must not overwrite their pixels,
    /// even when the producer hasn't published a newer revision.
    func holdsSplicedShapes(_ frame: borrowing RenderFrame) -> Bool {
        guard let state = versionedShapeState, state.cycleSerial == cyclePaint.serial,
              !state.splicedRanges.isEmpty else { return true }
        guard let old = state.output,
              old.instances.count == frame.instances.count, old.marks.count == frame.marks.count else { return false }
        let sameInstances = frame.instances.withUnsafeBufferPointer { current in
            old.instances.withUnsafeBufferPointer { $0.baseAddress == current.baseAddress }
        }
        let sameMarks = frame.marks.withUnsafeBufferPointer { current in
            old.marks.withUnsafeBufferPointer { $0.baseAddress == current.baseAddress }
        }
        if sameInstances && sameMarks { return true }
        for range in state.splicedRanges {
            guard range.upperBound <= frame.instances.count, range.upperBound <= frame.marks.count,
                  sameInstances || frame.instances[range].elementsEqual(old.instances[range]),
                  sameMarks || frame.marks[range].elementsEqual(old.marks[range]) else { return false }
        }
        return true
    }

    /// Plan every update before advancing either clock. The caller owns a
    /// frame value and can pass a stale copy, so validate its affected bytes.
    func planLoopShapeSplices(in frame: borrowing RenderFrame) throws(LoopStepRefusal) -> [PreparedShapePatch] {
        let refusal = LoopStepRefusal("versioned shape changed")
        guard let state = versionedShapeState, let old = state.output,
              old.instances.count == frame.instances.count, old.marks.count == frame.marks.count,
              spliceFrameReady(state, pass: .cycle) else { throw refusal }
        let mode = passiveShapeMode
        for item in state.receipts.values { item.builder.beginPaintFrame(mode) }
        defer { for item in state.receipts.values { item.builder.clearFrameRev() } }
        let patches = RuntimeIdScope.$current.withValue(runtimeId) {
            Theme.withBlend(srgbBlend) { prepareShapePatches(state, pass: .cycle, mode: mode) }
        }
        guard let patches, !patches.isEmpty, spliceFrameReady(state, pass: .cycle) else { throw refusal }
        for patch in patches {
            let range = patch.slot.range
            guard frame.instances[range].elementsEqual(old.instances[range]),
                  frame.marks[range].elementsEqual(old.marks[range]) else { throw refusal }
        }
        return patches
    }

    func applyLoopShapeSplices(_ patches: [PreparedShapePatch], frame: inout RenderFrame,
                               patched: inout [UInt32], predicting: Bool = false) {
        guard let state = versionedShapeState, state.cycleSerial == cyclePaint.serial else { return }
        for patch in patches {
            let range = patch.slot.range
            frame.instances.replaceSubrange(range, with: patch.instances)
            if predicting { continue }
            frame.marks.replaceSubrange(range, with: repeatElement(patch.slot.mark, count: range.count))
            state.recordSplice(range)
            state.slots[patch.node]?.overlaps = patch.overlaps
            patch.publish(in: state)
        }
        if predicting { return }
        state.cycleShapeSpliced = !patches.isEmpty
        if !patches.isEmpty {
            idlePaint.invalidate()
            if hasDirtyActiveShape() { notifyActiveShape() }
        }
        for range in state.splicedRanges {
            for index in range { patched.append(UInt32(index)) }
        }
    }
}
