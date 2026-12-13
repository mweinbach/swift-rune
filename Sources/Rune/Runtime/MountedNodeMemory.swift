import RuneMotion

/// Estimates the heap buffers owned by the mounted tree. Snapshot arrays
/// contain pointers to their siblings, so adding an entire child array for
/// every node would charge a row of n siblings n times. Sealed memo child
/// arrays have a separate lease. A detached live write owns its new array.
private struct MountedNodeMemory {
    var bytes = 0
    private var arrays = Set<UInt>()
    private var memoChildren = Set<UInt>()
    private var coldBoxes = Set<ObjectIdentifier>()
    var handlers = HandlerHeap()

    mutating func include<State>(_ node: borrowing Runtime<State>.FlatNode) {
        bytes += node.cold.capacity * MemoryLayout<FlatNodeCold>.stride
        bytes += node.projectionStorageBytes
        if let tail = node.cold.first {
            bytes += tail.activeClipFades.capacity * MemoryLayout<EdgeFadeSpec>.stride
        }
        // Small strings are already inline in the node arena.
        if node.path.utf8.count >= MemoryLayout<String>.size { bytes += node.path.utf8.count }
        let siblings = node.element.siblingStorage
        let ownsElements = !memoChildren.contains(siblings.address)
        if ownsElements && arrays.insert(siblings.address).inserted {
            bytes += siblings.capacity * MemoryLayout<El<State>>.stride
        }
        node.element.withValuePointer { element in
            if !element.pointee.children.isEmpty {
                if !ownsElements || element.pointee.memoLayoutChildren?.matches(element.pointee.children) == true {
                    _ = element.pointee.children.withUnsafeBufferPointer {
                        memoChildren.insert(UInt(bitPattern: $0.baseAddress))
                    }
                }
            }
            guard ownsElements else { return }
            let includeCold: Bool
            if let box = element.pointee._cold {
                includeCold = coldBoxes.insert(ObjectIdentifier(box)).inserted
            } else {
                includeCold = false
            }
            var footprint = MemoFootprint()
            footprint.charge(element.pointee, includeCold: includeCold)
            bytes += footprint.own + footprint.handlerBytes
            if includeCold, let data = element.pointee._cold, data.memoInspection == nil {
                handlers.include(data)
            }
        }
    }
}

extension Runtime.LayoutObservers {
    var retainedBytes: Int {
        var indices = laidOut.capacity + drawn.capacity + drawnRect.capacity + visible.capacity
        indices += visibleRows.capacity + scrollReports.capacity + scrollAnchors.capacity + bottomViewports.capacity
        indices += liveSources.capacity + liveSamples.capacity + focusRequests.capacity + focusSelected.capacity
        indices += revealSelected.capacity + focusReturns.capacity + focusFollowsSelection.capacity + autofocus.capacity
        indices += selectionChanges.capacity + hoverTracks.capacity + pressColors.capacity + pressScales.capacity
        indices += interactionScales.capacity + interactionNodes.capacity + windowDragNodes.capacity + groupMotions.capacity
        indices += pressOffsets.capacity + hoverGroups.capacity + hoverChanges.capacity + kitHoverDelays.capacity
        indices += inputPills.capacity + editors.capacity + groupOpacity.capacity + matchedFlights.capacity
        indices += heldLandingWidths.capacity + wordReveals.capacity + filterContainers.capacity + growthStacks.capacity
        indices += extraCommitColors.capacity + nativeViews.capacity + versionedShapes.capacity + portalRoots.capacity
        indices += retainedHosts.capacity + sticky.capacity + mounts.capacity + countedLoops.capacity
        for children in bottomChildren.values { indices += children.capacity }
        indices += registered.capacity
        var total = indices * MemoryLayout<Int>.stride + input.retainedBytes
        total += modelFocusRequests.capacity * MemoryLayout<EditorFocusRequest>.stride
        total += bottomChildren.capacity * (MemoryLayout<(Int, [Int])>.stride + 1)
        total += rideTrailing.capacity * (MemoryLayout<NodeId>.stride + 1)
        total += authored.capacity * MemoryLayout<LayoutObserverTraits>.stride
        return total
    }
}

extension Runtime {
    /// Used only on the commit gauge cadence, rest and hidden trim. No
    /// memory census or mutations are needed on an ordinary paint pass.
    var nodesEstimatedBytes: Int {
        var arena = MountedNodeMemory()
        arena.bytes += (flatNodes.capacity + spareFlatNodes.capacity) * MemoryLayout<FlatNode>.stride
        arena.bytes += builtHoverIds.capacity * MemoryLayout<NodeId>.stride
        arena.bytes += nodeByPath.capacity * (MemoryLayout<(String, Int)>.stride + 1)
        arena.bytes += nodeIndexById.capacity * (MemoryLayout<(NodeId, Int)>.stride + 1)
        arena.bytes += exitingSnapshots.capacity * (MemoryLayout<(NodeId, FlatNode)>.stride + 1)
        arena.bytes += exitingParents.capacity * (MemoryLayout<(NodeId, NodeId)>.stride + 1)
        arena.bytes += exitPaintSlots.capacity * (MemoryLayout<(NodeId, ExitPaintSlot)>.stride + 1)
        arena.bytes += layoutObservers.retainedBytes + spareLayoutObservers.retainedBytes + layoutKeyIndexBytes
        let anchors = anchorPaintOrder.targets.capacity + anchorPaintOrder.boundaries.capacity
            + anchorPaintOrder.lifted.capacity
        arena.bytes += anchors * (MemoryLayout<(NodeId, Int)>.stride + 1)
        arena.bytes += anchorPaintOrder.suppressed.capacity * (MemoryLayout<NodeId>.stride + 1)
        let histories = nearTopStates.capacity + atBottomStates.capacity + farFromBottomStates.capacity
        arena.bytes += histories * (MemoryLayout<(NodeId, Bool)>.stride + 1)
        arena.bytes += PaintKeep.bytes(pendingScrollThresholds)
        arena.bytes += previousRangeScratch.capacity * MemoryLayout<Range<Int>>.stride
        arena.bytes += flatMemoPaths.capacity * (MemoryLayout<(NodeId, FlatMemoPaths<State>)>.stride + 1)
        for cache in flatMemoPaths.values {
            arena.bytes += cache.retainedBytes + (cache.alternate?.retainedBytes ?? 0)
        }
        flatNodes.withUnsafeBufferPointer { nodes in
            for i in nodes.indices { arena.include(nodes[i]) }
        }
        for node in exitingSnapshots.values { arena.include(node) }
        return arena.bytes + arena.handlers.bytes
    }
}
