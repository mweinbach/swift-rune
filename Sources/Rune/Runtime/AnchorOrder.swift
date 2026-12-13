import RuneMotion

/// Deferred placements are needed when a trigger is mounted after its overlay.
/// Keep the ordinary earlier-trigger case allocation-free in the paint pass.
struct AnchorPaintOrder {
    var lifted: [NodeId: Int] = [:]
    var targets: [NodeId: Int] = [:]
    // Reuse the exact placement lookup for pose dependencies. An overlay's
    // own descendants may have the same key as a valid, later boundary.
    var boundaries: [NodeId: Int] = [:]
    var suppressed: Set<NodeId> = []

    func rank(_ id: NodeId) -> Int { lifted[id] ?? 0 }
}

extension Runtime {
    /// Resolve each placement against the same mounted boundary at layout,
    /// reference paint, native paint and retained capture. Forward references
    /// can still use the previous presentation until their live rect is drawn.
    func resolvedBoundary(for overlay: NodeId, presented: (FlatNode) -> MotionRect?) -> MotionRect? {
        guard let index = anchorPaintOrder.boundaries[overlay] else { return nil }
        let boundary = flatNodes[index]
        return presented(boundary) ?? presentedRectByPath[boundary.path] ?? boundary.zoomedTargetRect
    }

    /// Resolve forward references after flattening. An overlay cannot anchor to
    /// itself or a descendant. Dependency cycles have no stable placement.
    func placeDeferredAnchors(
        _ indices: [Int], nodes: inout [FlatNode], specs: inout [NodeSpec]
    ) -> AnchorPaintOrder {
        var result = AnchorPaintOrder()
        guard !indices.isEmpty else { return result }

        // Restrict the key table to requested targets. Multiple byte-distinct
        // spellings can compare equal as Swift strings, so verify the UTF-8 key.
        var requested: Set<String> = []
        for i in indices {
            guard let a = nodes[i].el.anchor else { continue }
            requested.insert(a.key)
            if let key = a.boundaryKey { requested.insert(key) }
        }
        var keyed: [String: [Int]] = [:]
        for i in nodes.indices {
            if !nodes[i].isHidden, let key = nodes[i].key, requested.contains(key) {
                keyed[key, default: []].append(i)
            }
        }
        func target(_ key: String, for index: Int) -> Int? {
            keyed[key]?.first { candidate in
                guard candidate != index, matchesAuthoredKey(nodes[candidate].key, key) else { return false }
                if candidate < index { return true }
                var ancestor = nodes[candidate].parentIndex
                while let parent = ancestor, parent >= index {
                    if parent == index { return false }
                    ancestor = nodes[parent].parentIndex
                }
                return true
            }
        }

        var deferred = indices
        var pending = Set(indices)
        var sticky: [Int: Vec2] = [:]
        func suppress(_ i: Int) {
            var j = i
            while j < nodes.count && (j == i || (nodes[j].parentIndex ?? -1) >= i) {
                let id = nodes[j].nodeId
                result.suppressed.insert(id)
                nodes[j].effectiveInert = true
                nodes[j].authoredInert = true
                nodes[j].localRect = .zero
                nodes[j].place(target: .zero, unscrolled: .zero, committed: .zero, zoomed: .zero, bounds: .zero)
                nodes[j].localSize = .zero
                nodes[j].el.opacity = 0
                nodes[j].el.anchor = nil
                specs[j].rect = .zero
                specs[j].opacity = 0
                specs[j].offset = .zero
                specs[j].layoutAnim = .instant
                specs[j].transition = nil
                specs[j].snapMount = true
                j += 1
            }
        }
        func waitsForOverlay(_ index: Int?) -> Bool {
            var parent = index
            while let p = parent {
                if pending.contains(p) { return true }
                parent = nodes[p].parentIndex
            }
            return false
        }
        func dependsOnLift(_ index: Int?) -> Bool {
            var parent = index
            while let p = parent {
                if result.lifted[nodes[p].nodeId] != nil || nodes[p].el.isRaised { return true }
                parent = nodes[p].parentIndex
            }
            return false
        }

        // A successful pass resolves at least one dependency. Iteration rather
        // than recursion keeps even malformed deep chains off the UI stack.
        while !deferred.isEmpty {
            var next: [Int] = []
            for i in deferred {
                guard let a = nodes[i].el.anchor else { pending.remove(i); continue }
                guard let triggerIndex = target(a.key, for: i) else {
                    suppress(i)
                    pending.remove(i)
                    continue
                }
                let boundary = a.boundaryKey.flatMap { target($0, for: i) }
                if waitsForOverlay(triggerIndex) || waitsForOverlay(boundary) || waitsForOverlay(nodes[i].parentIndex) {
                    next.append(i)
                    continue
                }
                pending.remove(i)
                let trigger = nodes[triggerIndex]
                if result.suppressed.contains(trigger.nodeId) {
                    suppress(i)
                    continue
                }
                let id = nodes[i].nodeId
                result.targets[id] = triggerIndex
                if let boundary { result.boundaries[id] = boundary }
                let lifted = triggerIndex > i || dependsOnLift(triggerIndex)
                if lifted { result.lifted[id] = result.lifted.count + 1 }
                if !lifted && (boundary ?? -1) < i && !dependsOnLift(boundary) { continue }

                let shift = stickyShiftForAnchor(triggerIndex, in: nodes, cache: &sticky)
                let inherited = trigger.parentIndex.map { nodes[$0].inheritedScale } ?? 1
                let zoomed = trigger.zoomedTargetRect.offsetBy(Vec2(shift.x * inherited, shift.y * inherited))
                let targetBounds = boundary.map { nodes[$0].zoomedTargetRect }
                let size = nodes[i].localSize
                let scale = nodes[i].el.authoredScale
                let placement = AnchorLayoutHelper.zoomedPlacement(
                    anchor: a, triggerZoomed: zoomed, anchorScale: inherited, localSize: size,
                    overlayOwnScale: scale, hasScaleTrack: anchoredOverlayHasScaleTrack(nodes[i].el, nodeId: id),
                    viewport: viewport, windowBounds: anchorWindowBounds(), boundaryRect: targetBounds)
                let point = placement.unscaledOrigin
                let delta = Vec2(point.x - nodes[i].targetRect.x, point.y - nodes[i].targetRect.y)
                let oldScale = nodes[i].inheritedScale
                let factor = oldScale > 0 ? placement.zoom * scale.x / oldScale : 1
                if let key = nodes[i].key { cxSettings.lastCommittedAnchorPlacements[key] = (placement.side, placement.align) }
                if !a.backdrop { cxSettings.lastCommittedAnchorPlacements[a.key] = (placement.side, placement.align) }
                // Propagate placement through ordinary descendants only. An
                // anchored child has its own independent window coordinates.
                let unscrolledDelta = Vec2(point.x - nodes[i].unscrolledRect.x,
                                           point.y - nodes[i].unscrolledRect.y)
                nodes[i].localRect = nodes[i].localRect.offsetBy(unscrolledDelta)
                var j = i
                while j < nodes.count && (j == i || (nodes[j].parentIndex ?? -1) >= i) {
                    if j != i && nodes[j].el.anchor != nil {
                        let other = j
                        repeat { j += 1 } while j < nodes.count && (nodes[j].parentIndex ?? -1) >= other
                        continue
                    }
                    let oldRect = nodes[j].targetRect
                    let rect = oldRect.offsetBy(delta)
                    let relative = Vec2(rect.x - point.x, rect.y - point.y)
                    let zoomed = MotionRect.fromXYWH(
                        point.x + relative.x * factor, point.y + relative.y * factor,
                        rect.width * factor, rect.height * factor)
                    let natural = nodes[j].committedLayoutTarget.offsetBy(delta)
                    let unscrolled = nodes[j].unscrolledRect.offsetBy(unscrolledDelta)
                    nodes[j].place(target: rect, unscrolled: unscrolled, committed: natural,
                                   zoomed: zoomed, bounds: FlatNodeProjection.bounds(rect))
                    nodes[j].inheritedScale *= factor
                    specs[j].rect = rect
                    j += 1
                }
            }
            if next.count == deferred.count {
                for i in next { suppress(i) }
                break
            }
            deferred = next
        }
        return result
    }
}
