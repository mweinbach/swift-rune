import RuneMotion

/// Authored paint traits used when validating the sibling order and frame-wide paint prepasses.
struct NativePaintTraits: OptionSet {
    let rawValue: UInt8
    init(rawValue: UInt8) { self.rawValue = rawValue }

    static let sticky = Self(rawValue: 1 << 0)
    static let anchoredOrModal = Self(rawValue: 1 << 1)
    static let dissolve = Self(rawValue: 1 << 2)
    static let raised = Self(rawValue: 1 << 3)
    static let groupOpacity = Self(rawValue: 1 << 4)
    static let pressColor = Self(rawValue: 1 << 5)
    static let offscreenGeometry = Self(rawValue: 1 << 6)

    /// These boxes paint at most one borderless fill before their children.
    static let plainBox = Self(rawValue: 1 << 7)

    func hasSameTopology(as other: Self) -> Bool {
        subtracting([.offscreenGeometry, .plainBox]) == other.subtracting([.offscreenGeometry, .plainBox])
    }

    init<State>(_ el: borrowing El<State>, inScrollViewport: Bool = false) {
        var traits = Self()
        if el.stickyConfig?.edge != nil { traits.insert(.sticky) }
        if el.anchor != nil || el.isModal || el.portalMeta != nil { traits.insert(.anchoredOrModal) }
        if el.isDissolve { traits.insert(.dissolve) }
        if el.isRaised { traits.insert(.raised) }
        if el.groupOpacity != nil { traits.insert(.groupOpacity) }
        if el.pressColor != nil { traits.insert(.pressColor) }
        if inScrollViewport && el.allowsOffscreenGeometry {
            traits.insert(.offscreenGeometry)
            if el.plainText == nil, el.richSpans == nil, el.borderWidth == 0, el.borderSides == nil,
               el.focusHighlightColor == nil, el.focusFillColor == nil, el.focusRingColor == nil {
                traits.insert(.plainBox)
            }
        }
        self = traits
    }
}

extension El {
    /// These nodes have ordinary box or single-line ink. Input and accessibility
    /// modifiers are preserved in the painted record and do not expand its ink.
    fileprivate var allowsOffscreenGeometry: Bool {
        guard hasOnlyCulledPaintExtras, textPaintBleedPt == 0, !isRaised, !isModal, !isDissolve,
              anchor == nil, flightId == nil, !isolatedLayer,
              scale == Vec2(1, 1), rotate == 0, offset == .zero, blur == 0,
              layout.scrollAxes.isEmpty, !layout.clipOverflow, clipRadius == nil,
              clipCorners == nil, clipFade == nil, backdropBlur == 0,
              shadows.isEmpty, shapes.isEmpty, gradient == nil,
              !hasEditLens, role != .textInput, !isSecure, !focusable, a11yRange == nil,
              liveBindings.isEmpty, liveText == nil, loopingSpec == nil,
              groupOpacity == nil, pressScaleFactor == nil, virtualEstimate == nil,
              _cold?.groupScale == nil, _cold?.hoverScale == nil, !usesGroupPaint, _cold?.hoverRadius == nil,
              growthSpec == nil, foldGlideSpec == nil, layoutAnim?.travel != .screen,
              iconPayload == nil, imagePayload == nil, pixelsPayload == nil,
              terminalGridPayload == nil, surfacePayload == nil,
              textHighlights == nil, textLinks.isEmpty, spanRingsSpec.isEmpty,
              advanceInRun == nil, pillChips.isEmpty, focusWithinRing == nil
        else { return false }
        if let stickyConfig {
            guard stickyConfig.horizontal != nil, stickyConfig.vertical == nil, stickyConfig.shadows.isEmpty,
                  stickyConfig.fade == nil, stickyConfig.reveal == nil else { return false }
        }
        guard plainText != nil || richSpans != nil else { return true }
        guard children.isEmpty, focusRingColor == nil,
              isTruncateFadeEnabled || (textStyle.wrap != .wrap && textStyle.maxLines == 0),
              plainText.map(hasTextLineBreak) != true else { return false }
        return richSpans?.contains { span in
            span.pad > 0 || (span.size ?? 0) > textStyle.size || hasTextLineBreak(span.text)
        } != true
    }
}

struct NativePaintIdentity {
    var id: NodeId
    var parent: NodeId?
    var zOrder: Int
    var traits: NativePaintTraits
}

extension Runtime {
    /// Indices into the current committed nodes. A transient tree can also refer
    /// to exiting snapshots, which retain their presented parent after removal.
    struct NativePaintTopology {
        var currentCommit = true
        var parentSlots: [Int] = []
        var presentedIndexBySlot: [Int] = []
        var identity: [NativePaintIdentity] = []
        var order: [Int] = []
        var roots: [Int] = []
        var childOffsets: [Int] = []
        var childSlots: [Int] = []
        var exitingSlot: [NodeId: Int] = [:]

        func children(of node: borrowing FlatNode) -> ArraySlice<Int> {
            let slot = exitingSlot.isEmpty ? node.index : (exitingSlot[node.nodeId] ?? node.index)
            return childSlots[childOffsets[slot]..<childOffsets[slot + 1]]
        }

        @inline(__always)
        func children(at slot: Int) -> ArraySlice<Int> {
            if slot >= 0 {
                return childSlots[childOffsets[slot]..<childOffsets[slot + 1]]
            }
            let exitNode = exits[~slot]
            let idx = exitingSlot[exitNode.nodeId] ?? exitNode.index
            return childSlots[childOffsets[idx]..<childOffsets[idx + 1]]
        }
        var exits: [FlatNode] = []
        var dissolveIndices: [Int] = []
        var hasSticky = false
        var hasStickyNodes = false
        var hasHolds = false
        var hasRaised = false
        var hasGroupOpacity = false
        var hasPressColor = false
        var hasAnchors = false
        var hasTraceNamespace = false
        var hasFlightId = false
        var hasGroupColor = false

        /// Remounts may change every row ID while leaving the slot permutation and edges intact.
        /// Compare scene order and parent IDs at the old slots without indexing by ID again.
        func matchesRemount(_ presented: [Presented], mounted: [FlatNode], holds: Bool) -> Bool {
            guard hasHolds == holds, !parentSlots.isEmpty, parentSlots.count == presented.count,
                  parentSlots.count == mounted.count else { return false }
            return mounted.withUnsafeBufferPointer { nodes in
                identity.withUnsafeBufferPointer { prior in
                    presented.withUnsafeBufferPointer { poses in
                        for i in parentSlots.indices {
                            let slot = order[i], parent = parentSlots[i]
                            guard poses[i].id == nodes[slot].nodeId,
                                  poses[i].parent == (parent < 0 ? nil : nodes[parent].nodeId),
                                  nodes[slot].zOrder == prior[i].zOrder,
                                  nodes[slot].paintTraits.hasSameTopology(as: prior[i].traits) else { return false }
                        }
                        return true
                    }
                }
            }
        }

        func matches(_ presented: [Presented], holds: Bool) -> Bool {
            guard hasHolds == holds, identity.count == presented.count else { return false }
            for i in identity.indices {
                if presented[i].id != identity[i].id || presented[i].parent != identity[i].parent { return false }
            }
            return true
        }
    }

    func prepareNativePaintTopology(_ frame: FrameOutput, byID: FramePoseIndex, holds: Bool,
                                    fromMountedScene: Bool = false) -> NativePaintTopology {
        // Synthetic frames may override parents in their keyed poses while keeping the
        // same ordered samples as the mounted scene. Their adjacency is frame-local.
        if fromMountedScene, var topology = nativePaintTopology {
            if topology.currentCommit {
                if topology.matches(frame.nodes, holds: holds) { return topology }
            } else if topology.matchesRemount(frame.nodes, mounted: flatNodes, holds: holds) {
                topology.currentCommit = true
                for i in topology.identity.indices {
                    topology.identity[i].id = frame.nodes[i].id
                    topology.identity[i].parent = frame.nodes[i].parent
                }
                var remountAnchors = false
                var remountTraceNs = false
                var remountFlightId = false
                var remountGroupColor = false
                flatNodes.withUnsafeBufferPointer { mounted in
                    guard let base = mounted.baseAddress else { return }
                    for i in 0..<mounted.count {
                        (base + i).pointee.element.withValuePointer { elPtr in
                            if elPtr.pointee.anchor != nil { remountAnchors = true }
                            if elPtr.pointee.traceNamespaceValue != nil { remountTraceNs = true }
                            if elPtr.pointee.flightId != nil { remountFlightId = true }
                            if elPtr.pointee.groupColor != nil { remountGroupColor = true }
                        }
                    }
                }
                topology.hasAnchors = remountAnchors
                topology.hasTraceNamespace = remountTraceNs
                topology.hasFlightId = remountFlightId
                topology.hasGroupColor = remountGroupColor
                nativePaintTopology = topology
                return topology
            }
        }

        var tree = NativePaintTopology()
        tree.hasHolds = holds
        tree.hasStickyNodes = flatNodes.withUnsafeBufferPointer { nodes in
            nodes.indices.contains { nodes[$0].paintTraits.contains(.sticky) }
        }
        tree.hasSticky = holds || tree.hasStickyNodes
        tree.order.reserveCapacity(frame.nodes.count)
        tree.identity.reserveCapacity(frame.nodes.count)
        // A public, synthetic frame can override the ordered samples through its keyed poses.
        // The motion scene's own snapshot already contains those exact poses in order.
        var keyedParents: [NodeId?] = []
        if !fromMountedScene { keyedParents.reserveCapacity(frame.nodes.count) }
        var hasZOrder = false
        flatNodes.withUnsafeBufferPointer { mounted in
            for p in frame.nodes {
                let slot: Int, z: Int, traits: NativePaintTraits
                if let index = nodeIndexById[p.id] {
                    slot = mounted[index].index
                    z = mounted[index].zOrder
                    traits = mounted[index].paintTraits
                    if let base = mounted.baseAddress {
                        (base + index).pointee.element.withValuePointer { elPtr in
                            if elPtr.pointee.anchor != nil { tree.hasAnchors = true }
                            if elPtr.pointee.traceNamespaceValue != nil { tree.hasTraceNamespace = true }
                            if elPtr.pointee.flightId != nil { tree.hasFlightId = true }
                            if elPtr.pointee.groupColor != nil { tree.hasGroupColor = true }
                        }
                    }
                } else if let exiting = exitingSnapshots[p.id] {
                    slot = ~tree.exits.count
                    tree.exitingSlot[p.id] = mounted.count + tree.exits.count
                    tree.exits.append(exiting)
                    z = exiting.zOrder
                    traits = exiting.paintTraits
                    if exiting.el.anchor != nil { tree.hasAnchors = true }
                    if exiting.el.traceNamespaceValue != nil { tree.hasTraceNamespace = true }
                    if exiting.el.flightId != nil { tree.hasFlightId = true }
                    if exiting.el.groupColor != nil { tree.hasGroupColor = true }
                } else {
                    continue
                }
                if traits.contains(.dissolve) { tree.dissolveIndices.append(tree.order.count) }
                tree.hasRaised = tree.hasRaised || traits.contains(.raised)
                tree.hasGroupOpacity = tree.hasGroupOpacity || traits.contains(.groupOpacity)
                tree.hasPressColor = tree.hasPressColor || traits.contains(.pressColor)
                hasZOrder = hasZOrder || z != 0
                tree.order.append(slot)
                tree.identity.append(.init(id: p.id, parent: p.parent, zOrder: z, traits: traits))
                if !fromMountedScene { keyedParents.append(byID[p.id]?.parent) }
            }
        }

        // A flat adjacency buffer avoids allocating a separate array for every row and cell.
        // Links use the presented parent: an exiting or reparented node can become a scene root.
        // Sort compact presentation indices before converting them to mounted or exit slots.
        let hasExitSlots = !tree.exits.isEmpty && !exitPaintSlots.isEmpty
        let needsSort = tree.hasSticky || hasZOrder || hasExitSlots
        let slotCount = flatNodes.count + tree.exits.count
        var offsets = [Int](repeating: 0, count: slotCount + 1)
        let coversMountedTree = fromMountedScene && tree.exits.isEmpty && tree.order.count == flatNodes.count
        var parents = [Int](repeating: -1, count: tree.order.count)
        for index in tree.order.indices {
            let slot = tree.order[index]
            let parentId = fromMountedScene ? tree.identity[index].parent : keyedParents[index]
            guard let parent = parentId, coversMountedTree || byID[parent] != nil else {
                tree.roots.append(needsSort ? index : slot)
                continue
            }
            let owner: Int?
            if slot >= 0, let expected = flatNodes[slot].parentIndex, flatNodes[expected].nodeId == parent {
                owner = expected
            } else {
                owner = nodeIndexById[parent] ?? tree.exitingSlot[parent]
            }
            if let owner {
                parents[index] = owner
                offsets[owner + 1] += 1
            } else if coversMountedTree {
                tree.roots.append(needsSort ? index : slot)
            }
        }
        for i in 0..<slotCount { offsets[i + 1] += offsets[i] }
        tree.childOffsets = offsets
        tree.childSlots = [Int](repeating: 0, count: offsets[slotCount])
        for index in tree.order.indices where parents[index] >= 0 {
            let parent = parents[index]
            tree.childSlots[offsets[parent]] = needsSort ? index : tree.order[index]
            offsets[parent] += 1
        }

        if needsSort {
            let identities = tree.identity
            let sticky = tree.hasSticky
            func rank(_ traits: NativePaintTraits) -> Int {
                traits.contains(.anchoredOrModal) ? 2 : (traits.contains(.sticky) ? 1 : 0)
            }
            func before(_ a: Int, _ b: Int) -> Bool {
                let lhs = identities[a], rhs = identities[b]
                if lhs.zOrder != rhs.zOrder { return lhs.zOrder < rhs.zOrder }
                if sticky && rank(lhs.traits) != rank(rhs.traits) {
                    return rank(lhs.traits) < rank(rhs.traits)
                }
                return hasExitSlots && exitPaintRank(lhs.id) < exitPaintRank(rhs.id)
            }
            tree.roots.sort(by: before)
            for parent in 0..<slotCount {
                let start = tree.childOffsets[parent]
                let end = tree.childOffsets[parent + 1]
                if end - start > 1 && (start + 1..<end).contains(where: {
                    before(tree.childSlots[$0], tree.childSlots[$0 - 1])
                }) {
                    tree.childSlots[start..<end].sort(by: before)
                }
            }
            for i in tree.roots.indices { tree.roots[i] = tree.order[tree.roots[i]] }
            for i in tree.childSlots.indices { tree.childSlots[i] = tree.order[tree.childSlots[i]] }
        }

        // Exiting snapshots and synthetic partial frames follow the scene's current ancestry.
        // A committed mounted tree can reuse links while live text and scroll rectangles change.
        if fromMountedScene && tree.exits.isEmpty && tree.order.count == frame.nodes.count && tree.order.count == flatNodes.count {
            // The parent slots were already resolved while building childOffsets. Retaining
            // this buffer also avoids another flat-node walk on shapes that change every frame.
            tree.parentSlots = parents
            if !tree.childSlots.isEmpty {
                // The scatter cursors are spent. Reuse their storage for lookup during paint.
                offsets.removeLast() // The adjacency end sentinel has no corresponding node.
                for i in tree.order.indices { offsets[tree.order[i]] = i }
                tree.presentedIndexBySlot = offsets
            }
            nativePaintTopology = tree
        }
        return tree
    }
}
