// crates/rune/src/runtime/types/tree_state/gauges.rs
//
// Only sampled during a commit census or a trim. These are reservations,
// including unused slots, rather than per-event allocation totals.
enum InteractionHeap {
    static func table<Key, Value>(_ values: borrowing [Key: Value]) -> Int {
        values.capacity * (MemoryLayout<(Key, Value)>.stride + 1)
    }

    static func set<Key>(_ values: borrowing Set<Key>) -> Int {
        values.capacity * (MemoryLayout<Key>.stride + 1)
    }
}

extension HoverSnapshot {
    fileprivate var interactionBytes: Int {
        var bytes = PaintKeep.bytes(paths) + PaintKeep.bytes(chains)
        for chain in chains { bytes += PaintKeep.bytes(chain) }
        return bytes
    }
}

extension Runtime {
    /// Hit lists share the mounted path map and retained reports. Only their
    /// own geometry, query grids, and auxiliary pick storage count here.
    var hitStorageBytes: Int {
        var bytes = presentedRectByPath.interactionBytes + hitGeometryByPath.interactionBytes
        bytes += pickCandidates.interactionBytes + PaintKeep.bytes(retainedOverlayHits)
        bytes += InteractionHeap.table(elSliceRenderState.pressRestingHitByPath)
        bytes += hoverCache.snapshot?.interactionBytes ?? 0
        if let previous = hoverCache.lastBuilt?.1, previous !== hoverCache.snapshot {
            bytes += previous.interactionBytes
        }
        return bytes
    }

    /// Per-window motion bookkeeping. Scene owns its pose tracks and charges
    /// them separately. A shared Rewind tape reports its own allocations.
    var motionStorageBytes: Int {
        var bytes = liveStore.estimatedBytes
        bytes += InteractionHeap.table(loopRuntime.entries)
        bytes += InteractionHeap.table(loopRuntime.timesEntries)
        bytes += InteractionHeap.table(loopRuntime.tracks)
        bytes += InteractionHeap.table(shadowTrackCounts) + InteractionHeap.table(retreatingShadows)
        for list in retreatingShadows.values { bytes += PaintKeep.bytes(list) }

        bytes += InteractionHeap.set(activeFlightIds) + InteractionHeap.set(launchedFlightIds)
        bytes += InteractionHeap.set(unclippedMatchedFlightIds) + InteractionHeap.set(frameLandingHoldIds)
        bytes += InteractionHeap.table(launchScrollById) + (flightLaunches?.interactionBytes ?? 0)
        bytes += InteractionHeap.table(seenMatchedByFlightId)
        bytes += InteractionHeap.table(committedMatchedByFlightId)
        bytes += PaintKeep.bytes(activeTextFlights)
        bytes += PaintKeep.bytes(sync2921.lastMatchedHandovers) + PaintKeep.bytes(sync2921.pendingRawHandovers)
        for handover in sync2921.lastMatchedHandovers {
            bytes += PaintKeep.bytes(handover.fromRect) + PaintKeep.bytes(handover.toRect)
            if handover.from.utf8.count >= MemoryLayout<String>.size { bytes += handover.from.utf8.count }
            if handover.to.utf8.count >= MemoryLayout<String>.size { bytes += handover.to.utf8.count }
        }

        bytes += wordRevealStore.interactionBytes
        bytes += InteractionHeap.table(growthRows) + InteractionHeap.table(growthStacks)
        bytes += InteractionHeap.table(foldHeaders)
        for value in foldHeaders.values where value.utf8.count >= MemoryLayout<String>.size {
            bytes += value.utf8.count
        }
        for stack in growthStacks.values {
            bytes += PaintKeep.bytes(stack.order) + PaintKeep.bytes(stack.runs)
            bytes += InteractionHeap.table(stack.closing) + InteractionHeap.table(stack.pendingHeights)
            for case let .formed(rows, extents, targets, _) in stack.runs {
                bytes += PaintKeep.bytes(rows) + PaintKeep.bytes(extents) + PaintKeep.bytes(targets)
            }
        }
        bytes += InteractionHeap.table(slice2State.joinedRowSeams)
        for seams in slice2State.joinedRowSeams.values { bytes += PaintKeep.bytes(seams) }
        bytes += InteractionHeap.table(slice2State.growthStackOrders)
        for rows in slice2State.growthStackOrders.values { bytes += PaintKeep.bytes(rows) }
        bytes += InteractionHeap.table(slice2State.growthRowReorder)
        bytes += InteractionHeap.table(slice2State.frameGrowthSnapOffsetsY)
        return bytes
    }

    /// ScrollState's values live in parallel, independently retained tables
    /// in Swift. Virtual row caches and observer indices have their own leases.
    var scrollStorageBytes: Int {
        var bytes = scrollStore.estimatedBytes
        bytes += InteractionHeap.table(stuckShiftsByPath) + stickySnap.interactionBytes
        bytes += InteractionHeap.table(slice2State.foldSections)
        bytes += InteractionHeap.table(scrollOffsets) + InteractionHeap.table(scrollMaxExtents)
        bytes += InteractionHeap.table(scrollViewportSizes) + InteractionHeap.table(scrollContentSizes)
        bytes += InteractionHeap.table(scrollNudges) + InteractionHeap.table(scrollHands)
        bytes += InteractionHeap.table(scrollOffsetAims)
        bytes += InteractionHeap.table(wheelCurvesX) + InteractionHeap.table(wheelCurvesY)
        bytes += InteractionHeap.table(slice2State.scrollModes) + InteractionHeap.table(slice2State.scrollSlacks)
        bytes += InteractionHeap.table(slice2State.scrollHeldByPath)
        bytes += InteractionHeap.table(slice2State.scrollExtraYByPath)
        bytes += InteractionHeap.table(slice2State.scrollHorizontalVelocities)
        bytes += InteractionHeap.table(slice2State.touchOverscrollX)
        bytes += InteractionHeap.table(slice2State.touchOverscrollY)
        bytes += InteractionHeap.table(slice2State.unclampedBottomByPath)
        bytes += InteractionHeap.set(scrollGlidingPaths) + InteractionHeap.set(directScrolledPaths)
        bytes += InteractionHeap.set(scrollMovedByHand) + InteractionHeap.set(frameMovedScrollPaths)
        bytes += InteractionHeap.set(pendingScrollJumpPaths)
        bytes += PaintKeep.bytes(scrollPhaseScratch.rows) + PaintKeep.bytes(scrollPhaseScratch.matches)
        bytes += InteractionHeap.table(scrollPhaseScratch.priorIndex)
        return bytes
    }

    var interactionEstimatedBytes: Int {
        hitStorageBytes + motionStorageBytes + scrollStorageBytes + interactionScratchBytes
    }

    func syncInteractionGauge() {
        commitGauges.interaction.set(Int64(interactionEstimatedBytes))
    }
}
