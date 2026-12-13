extension PresentBridge {
    /// Preserve the unspliced scene for later samples. Offsets are stored in
    /// base coordinates so every recomposition starts from the original stream.
    public func saveBaseAndComposite(_ frame: PresentedFrame, instances: inout [RenderInstance],
                                    marks: inout [UInt32], overlayHits: inout [SIMD4<Float>], trackMarks: Bool,
                                    surfaceOffsets: [UInt32] = [], shaderOffsets: [UInt32] = [],
                                    maskOffsets: [UInt32] = []) {
        swap(&baseInstances, &instances)
        swap(&baseOverlayHits, &overlayHits)
        hasBaseStream = true
        if trackMarks {
            if baseMarks == nil { baseMarks = [] }
            swap(&baseMarks!, &marks)
        } else {
            baseMarks = nil
        }
        baseSurfaceOffsets = surfaceOffsets
        baseShaderOffsets = shaderOffsets
        baseMaskOffsets = maskOffsets
        compositeAndSplice(frame, instances: &instances, marks: &marks, overlayHits: &overlayHits,
                           trackMarks: trackMarks)
        baseStreamRev &+= 1
        noteRearmCommitAdvanced()
        updateGauge()
    }

    @discardableResult
    public func recompositeFromBase(_ frame: PresentedFrame, instances: inout [RenderInstance],
                                    marks: inout [UInt32], overlayHits: inout [SIMD4<Float>],
                                    trackMarks: Bool) -> Bool {
        guard hasBaseStream else { return false }
        for content in contents where content.paintedCoverage.fixedViewportBox {
            if let sample = frame.layer(content.layerId),
               sample.snappedTranslation != .zero || sample.compositing != .direct { return false }
        }
        compositeAndSplice(frame, instances: &instances, marks: &marks, overlayHits: &overlayHits,
                           trackMarks: trackMarks)
        return true
    }

    private func compositeAndSplice(_ frame: PresentedFrame, instances: inout [RenderInstance],
                                    marks: inout [UInt32], overlayHits: inout [SIMD4<Float>], trackMarks: Bool) {
        var tracked: [UInt32]?
        if trackMarks { tracked = marks; marks = [] }
        var spans: [PresenterCaptureSpan]? = splicedCaptures
        splicedCaptures = []
        compositePresentedInstancesWithCaptures(
            baseInstances, baseMarks: baseMarks, frame: frame, contents: contents,
            outInstances: &instances, outMarks: &tracked, shifts: &shifts, splicedCaptures: &spans
        )
        splicedCaptures = spans ?? []
        if let tracked { marks = tracked }
        splicePresentedOverlayHits(baseOverlayHits, frame: frame, contents: contents, outOverlayHits: &overlayHits)
        lastCompositedFrameId = frame.frameId
    }

    public func compositedOffsetForCapture(_ baseIndex: Int, retainedSlot: Int) -> Int {
        var offset = baseIndex
        for span in splicedCaptures {
            if span.slot > baseIndex { break }
            if span.slot < baseIndex || span.content < retainedSlot { offset += span.inserted }
        }
        return offset
    }

    /// A patched instance in retained content has no base-stream counterpart.
    /// Abandon reuse until the following commit rebuilds both streams.
    public func syncBaseInstancesFromComposited(_ composited: [RenderInstance], patched: [UInt32]) -> Bool {
        guard hasBaseStream else { return true }
        for index in patched {
            let i = Int(index)
            guard composited.indices.contains(i), let base = shifts.baseIndexFor(i),
                  baseInstances.indices.contains(base) else {
                hasBaseStream = false
                return false
            }
            baseInstances[base] = composited[i]
        }
        return true
    }

    private func shiftOffsets(start: Int, delta: Int) {
        func shift(_ values: inout [UInt32]) {
            for i in values.indices where Int(values[i]) >= start {
                values[i] = UInt32(clamping: Int64(values[i]) + Int64(delta))
            }
        }
        shift(&baseSurfaceOffsets)
        shift(&baseShaderOffsets)
        shift(&baseMaskOffsets)
    }

    public func spliceBaseInstances(baseStart: Int, baseEnd: Int, newSlice: [RenderInstance], mark: UInt32? = nil) {
        guard hasBaseStream, baseStart >= 0, baseStart <= baseEnd, baseEnd <= baseInstances.count else { return }
        let range = baseStart..<baseEnd
        let delta = newSlice.count - range.count
        baseInstances.replaceSubrange(range, with: newSlice)
        if let mark, let count = baseMarks?.count, baseEnd <= count {
            baseMarks?.replaceSubrange(range, with: repeatElement(mark, count: newSlice.count))
        }
        guard delta != 0 else { return }
        for i in contents.indices {
            if contents[i].zSlot >= baseEnd { contents[i].zSlot += delta }
            // A scroll bar can follow an earlier capture in the base stream.
            // Its own slot, independently of the capture, determines the shift.
            if let slot = contents[i].scrollChrome?.baseThumbSlot, Int(slot) >= baseEnd {
                contents[i].scrollChrome?.baseThumbSlot = UInt32(clamping: Int64(slot) + Int64(delta))
            }
        }
        for i in splicedCaptures.indices where splicedCaptures[i].slot >= baseEnd {
            splicedCaptures[i].slot += delta
        }
        for i in shifts.entries.indices where shifts.entries[i].zSlot >= baseEnd {
            shifts.entries[i].zSlot += delta
        }
        shiftOffsets(start: baseEnd, delta: delta)
        resetPoseToFullQuiet()
        updateGauge()
    }

    /// Unlike a normal splice, a new base item can fall between two captures
    /// at the same base index. Rebuild the merged shift map at this boundary.
    public func insertBaseInstancesAtCapture(baseAt: Int, retainedSlot: Int, newSlice: [RenderInstance],
                                             mark: UInt32? = nil) {
        let count = newSlice.count
        guard hasBaseStream, count > 0, baseAt >= 0, baseAt <= baseInstances.count else { return }
        baseInstances.insert(contentsOf: newSlice, at: baseAt)
        if let mark, let length = baseMarks?.count {
            if length < baseAt { baseMarks?.append(contentsOf: repeatElement(0, count: baseAt - length)) }
            baseMarks?.insert(contentsOf: repeatElement(mark, count: count), at: baseAt)
        }
        for i in contents.indices {
            let slot = contents[i].zSlot
            if slot > baseAt || (slot == baseAt && i >= retainedSlot) { contents[i].zSlot += count }
        }
        shifts.clear()
        for i in splicedCaptures.indices {
            let span = splicedCaptures[i]
            if span.slot > baseAt || (span.slot == baseAt && span.content >= retainedSlot) {
                splicedCaptures[i].slot += count
            }
            let slot = splicedCaptures[i].slot
            if let last = shifts.entries.last, last.zSlot == slot, last.surfaceSlot == span.surface {
                shifts.entries[shifts.entries.count - 1].inserted += span.inserted
            } else {
                shifts.entries.append(CompositeShift(zSlot: slot, surfaceSlot: span.surface, inserted: span.inserted))
            }
        }
        shiftOffsets(start: baseAt, delta: count)
        updateGauge()
    }
}

extension PresentBridge {
    /// Repair saved draw streams after a change of atlas coordinates. Skip
    /// unaffected retained arrays to preserve sharing with published frames.
    @discardableResult
    public func remapSavedInstances(
        needsRemap: ([RenderInstance]) -> Bool,
        remap: (inout [RenderInstance]) -> Bool
    ) -> Bool {
        var changed = hasBaseStream && remap(&baseInstances)
        func update(_ content: inout RetainedLayerContent) -> Bool {
            guard needsRemap(content.instances), remap(&content.instances) else { return false }
            content.contentHash = hashRetainedContent(
                dpiScale: content.dpiScale, baseBounds: content.baseBounds, baseClip: content.baseClip,
                baseScrollOffset: content.baseScrollOffset, instances: content.instances
            )
            return true
        }
        for index in contents.indices where update(&contents[index]) {
            let content = contents[index]
            committed[content.layerId]?.contentHash = content.contentHash
            changed = true
        }
        for key in Array(previousContents.keys) {
            guard var content = previousContents[key], update(&content) else { continue }
            previousContents[key] = content
            changed = true
        }
        if changed {
            baseStreamRev &+= 1
            clearLazyPoseArm()
            resetPoseToFullQuiet()
            updateGauge()
        }
        return changed
    }
}
