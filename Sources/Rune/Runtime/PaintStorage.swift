import RuneMotion

// crates/rune/src/runtime/paint/reclip.rs, runtime/rest.rs

extension PaintKeep {
    /// Match active trims to the reserve policy. Quantize smaller buffers
    /// to 64 slots and keep large allocations in a stable power-of-two bucket.
    static func twinLimit(_ count: Int, floor: Int = 64, idle: Bool, stride: Int = 1) -> Int {
        let width = max(1, stride)
        let limit = Int.max / width
        guard !idle, count > 0 else { return min(floor, limit) }
        let margin = max(count >> 3, min(floor >> 2, 16))
        let raw = count + min(margin, Int.max - count)
        let rounded = raw > Int.max - 63 ? Int.max : (raw + 63) & ~63
        let tight = min(limit, raw <= floor ? floor : rounded)
        guard tight * width >= 128 * 1024 else { return tight }
        let bits = Int.bitWidth - (tight - 1).leadingZeroBitCount
        return bits < Int.bitWidth - 1 ? min(1 << bits, limit) : limit
    }

    static func reserveTwin<T>(_ buffer: inout [T], live: Int, floor: Int = 64) {
        guard live > 0 else { return }
        let margin = max(live >> 5, min(floor >> 2, 16))
        guard buffer.capacity < live + min(margin, Int.max - live) else { return }
        buffer.reserveCapacity(twinLimit(live, floor: floor, idle: false, stride: MemoryLayout<T>.stride))
    }

    static func trimLive<T>(_ buffer: inout [T], floor: Int = 64, idle: Bool = false) {
        let target = idle ? max(buffer.count, floor)
            : twinLimit(buffer.count, floor: floor, idle: false, stride: MemoryLayout<T>.stride)
        guard buffer.capacity > target else { return }
        var kept: [T] = []
        kept.reserveCapacity(target)
        kept.append(contentsOf: buffer)
        buffer = kept
    }

    static func trimSpare<T>(_ buffer: inout [T], live: Int, floor: Int = 64, idle: Bool) {
        let limit = twinLimit(live, floor: floor, idle: idle, stride: MemoryLayout<T>.stride)
        let shrink = buffer.capacity > limit
        buffer.removeAll(keepingCapacity: !shrink)
        if shrink && !idle && live > 0 { buffer.reserveCapacity(limit) }
    }

    static func trimSpare<K, V>(_ buffer: inout [K: V], live: Int, floor: Int = 64, idle: Bool) {
        // A Swift dictionary buckets its storage by powers of two. Allow a
        // bucket for the next frame's live count even at a rounding boundary.
        let limit = idle ? floor : max(floor, live * 2)
        buffer.removeAll(keepingCapacity: buffer.capacity <= limit)
    }

    static func bytes<T>(_ buffer: [T]) -> Int {
        buffer.capacity * MemoryLayout<T>.stride
    }

    static func bytes<K, V>(_ table: [K: V]) -> Int {
        table.capacity * (MemoryLayout<K>.stride + MemoryLayout<V>.stride)
    }

    public var retainedBytes: Int {
        var bytes = Self.bytes(recs) + Self.bytes(prev) + Self.bytes(shift) + Self.bytes(prevShift)
        for record in recs { bytes += record.extraBytes }
        for record in prev { bytes += record.extraBytes }
        return bytes
    }

    public mutating func trimUnused(liveNodes: Int, idleRest: Bool = false) {
        Self.trimLive(&recs, idle: idleRest)
        Self.trimLive(&shift, idle: idleRest)
        Self.trimSpare(&prev, live: max(recs.count, liveNodes), idle: idleRest)
        Self.trimSpare(&prevShift, live: max(shift.count, liveNodes), idle: idleRest)
    }
}

extension NativePaintCommands {
    var retainedBytes: Int {
        var bytes = boxes.retainedBytes + pixels.retainedBytes + shapes.retainedBytes
        bytes += rewindSlots?.retainedBytes ?? 0
        bytes += PaintKeep.bytes(opacity) + PaintKeep.bytes(scrolls) + PaintKeep.bytes(scrollPool)
        for slot in scrolls { bytes += PaintKeep.bytes(slot.reports) + PaintKeep.bytes(slot.commands) }
        for slot in scrollPool { bytes += PaintKeep.bytes(slot.reports) + PaintKeep.bytes(slot.commands) }
        bytes += PaintKeep.bytes(visibleLoops) + PaintKeep.bytes(slideAnchors)
        for slot in opacity { bytes += PaintKeep.bytes(slot.expected) + PaintKeep.bytes(slot.reports) }
        return bytes
    }

    func trimUnused() {
        boxes.trimUnused()
        pixels.trimUnused()
        shapes.trimUnused()
        rewindSlots?.trimUnused()
        PaintKeep.trimLive(&opacity)
        PaintKeep.trimLive(&scrolls)
        scrollPool.removeAll(keepingCapacity: false)
        PaintKeep.trimLive(&visibleLoops)
        PaintKeep.shrinkDict(&slideAnchors, maxCapacity: 64)
    }
}

extension Runtime.NativePaintTopology {
    var retainedBytes: Int {
        var bytes = PaintKeep.bytes(parentSlots) + PaintKeep.bytes(presentedIndexBySlot)
        bytes += PaintKeep.bytes(identity) + PaintKeep.bytes(order) + PaintKeep.bytes(roots)
        bytes += PaintKeep.bytes(childOffsets) + PaintKeep.bytes(childSlots)
        bytes += PaintKeep.bytes(exitingSlot) + PaintKeep.bytes(exits) + PaintKeep.bytes(dissolveIndices)
        return bytes
    }

    mutating func trimUnused() {
        PaintKeep.trimLive(&parentSlots)
        PaintKeep.trimLive(&presentedIndexBySlot)
        PaintKeep.trimLive(&identity)
        PaintKeep.trimLive(&order)
        PaintKeep.trimLive(&roots)
        PaintKeep.trimLive(&childOffsets)
        PaintKeep.trimLive(&childSlots)
        PaintKeep.shrinkDict(&exitingSlot, maxCapacity: 16)
        PaintKeep.trimLive(&exits, floor: 16)
        PaintKeep.trimLive(&dissolveIndices, floor: 16)
    }
}

extension RetainedPaintState {
    /// Captured sinks and hits belong to the runtime, separate from the
    /// immutable instance stream held by the presentation bridge.
    var retainedBytes: Int {
        var bytes = PaintKeep.bytes(pending) + seenIDs.capacity * MemoryLayout<RetainedLayerId>.stride
        bytes += PaintKeep.bytes(hitGroups) + PaintKeep.bytes(keptLayerByNode)
        bytes += PaintKeep.bytes(baseElidedSlots) + PaintKeep.bytes(baseCycleSlots)
        bytes += PaintKeep.bytes(drawnRectGroups) + PaintKeep.bytes(drawnRectEntries)
        for group in hitGroups { bytes += PaintKeep.bytes(group.entries) }
        return bytes
    }

    func trimUnused() {
        PaintKeep.trimLive(&pending, floor: 16)
        PaintKeep.shrinkSet(&seenIDs, maxCapacity: 16)
        PaintKeep.shrinkDict(&keptLayerByNode, maxCapacity: 16)
        PaintKeep.trimLive(&hitGroups, floor: 16)
        PaintKeep.trimLive(&drawnRectGroups, floor: 16)
        PaintKeep.trimLive(&drawnRectEntries)
        PaintKeep.trimLive(&baseElidedSlots)
        PaintKeep.trimLive(&baseCycleSlots)
    }
}

extension Runtime {
    /// Heap capacities owned by the paint walk. Source images, the text
    /// atlas and the presentation bridge account for their own storage.
    internal var paintStorageBytes: Int {
        var bytes = (paintCommands?.retainedBytes ?? 0) + paintMasks.dissolve.heapBytes + paintMasks.exits.heapBytes
        bytes += presentedScales.retainedBytes
        bytes += nativePaintTopology?.retainedBytes ?? 0
        bytes += retainedPaint?.retainedBytes ?? 0
        bytes += alternatePaintTopology?.retainedBytes ?? 0
        bytes += PaintKeep.bytes(paintHitScopes) + PaintKeep.bytes(paintGlyphFixups)
        bytes += PaintKeep.bytes(spareElementReports) + PaintKeep.bytes(retainedShapes)
        bytes += PaintKeep.bytes(dotPaint.kept) + PaintKeep.bytes(dotPaint.slots)
        for retained in retainedShapes.values { bytes += PaintKeep.bytes(retained.commands) }
        return bytes
    }

    /// Each draw entry charges its occupied slot. The two dictionaries
    /// retain extra buckets as well, including the reusable spare table.
    internal func syncTextQuadGauge(drawBytes: Int? = nil) {
        let used = drawBytes ?? labelDraws.values.reduce(0) { $0 + $1.bufferBytes }
        let unused = labelDraws.capacity - labelDraws.count + spareLabelDraws.capacity
        let total = used + unused * RetainedLabelDraws.slotBytes + (paragraphDraws?.retainedBytes ?? 0)
        commitGauges.textQuads.set(Int64(total))
    }

    internal func syncPaintGauge() {
        commitGauges.paint.set(Int64(paintStorageBytes))
        syncTextQuadGauge()
    }

    /// Periodic trims retain mounted scrolled text. At idle only visible
    /// reports stay warm, including the most recently used paragraph band.
    internal func trimTextQuads(idle: Bool) {
        guard idle, !labelDraws.isEmpty || (paragraphDraws?.count ?? 0) > 0 else {
            paragraphDraws?.trim(idle: idle) { nodeIndexById[$0] != nil }
            return
        }
        var visible = Set<NodeId>()
        if let reports = nativeElementReports {
            for item in reports.painted where !item.exiting && item.opacity > 0
                && item.visible.width > 0 && item.visible.height > 0 && reports.mounted.indices.contains(item.slot) {
                visible.insert(reports.mounted[item.slot].nodeId)
            }
        } else {
            for item in lastElements where !item.exiting && item.opacity > 0 {
                let frame = item.visible
                guard frame.count >= 4, frame[2] > 0, frame[3] > 0,
                      let i = nodeByPath[item.path], flatNodes.indices.contains(i) else { continue }
                visible.insert(flatNodes[i].nodeId)
            }
        }
        var budget = RetainedLabelDraws.Budget(idle: true)
        var labels: [NodeId: RetainedLabelDraws] = [:]
        for (node, var label) in labelDraws where visible.contains(node) && nodeIndexById[node] != nil {
            if label.draws.capacity > label.draws.count { label.draws = label.draws.map { $0 } }
            budget.keep(label, for: node, in: &labels)
        }
        labelDraws = labels
        paragraphDraws?.trim(idle: true) { visible.contains($0) && nodeIndexById[$0] != nil }
        paragraphDraws?.shareBudget(with: budget, idle: true)
    }
}
