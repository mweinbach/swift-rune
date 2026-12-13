import RuneMotion

/// A departing child keeps its original place before its next surviving
/// sibling in the same paint layer. Store IDs because the mounted array is
/// rebuilt on each commit and following siblings can themselves start exits.
internal struct ExitPaintSlot {
    let parent: NodeId
    let before: NodeId?
    let ordinal: Int
}

private struct ExitSiblingRank: Hashable {
    let z: Int
    let sticky: Int
}

extension Runtime {
    internal func planExitPaintSlots(_ pass: MeasurePassResult, changedParents: Set<Int>) {
        guard !changedParents.isEmpty || !exitPaintSlots.isEmpty else { return }
        var affected = changedParents
        var previous: [NodeId: [(NodeId, Int)]] = [:]
        var tails: [NodeId: [(NodeId, Int)]] = [:]
        for (id, slot) in exitPaintSlots where exitingSnapshots[id] != nil {
            guard let parent = nodeIndexById[slot.parent], pass.indexById[slot.parent] != nil else { continue }
            affected.insert(parent)
            if let before = slot.before { previous[before, default: []].append((id, slot.ordinal)) }
            else { tails[slot.parent, default: []].append((id, slot.ordinal)) }
        }
        var children: [Int: [NodeId]] = [:]
        for node in flatNodes {
            guard let parent = node.parentIndex, affected.contains(parent) else { continue }
            if let earlier = previous[node.nodeId] {
                for (id, _) in earlier.sorted(by: { $0.1 < $1.1 }) {
                    children[parent, default: []].append(id)
                }
            }
            children[parent, default: []].append(node.nodeId)
        }
        let sticky = pass.nodes.contains { $0.isSticky }
        func rank(_ node: borrowing FlatNode) -> ExitSiblingRank {
            let place = !sticky ? 0 : node.paintTraits.contains(.anchoredOrModal) ? 2 : node.isSticky ? 1 : 0
            return ExitSiblingRank(z: node.zOrder, sticky: place)
        }
        var slots: [NodeId: ExitPaintSlot] = [:]
        for parent in affected {
            let owner = flatNodes[parent].nodeId
            guard let liveParent = pass.indexById[owner] else { continue }
            var group = children[parent] ?? []
            if let end = tails[owner] {
                group.append(contentsOf: end.sorted { $0.1 < $1.1 }.map { $0.0 })
            }
            var next: [ExitSiblingRank: NodeId] = [:]
            for ordinal in group.indices.reversed() {
                let id = group[ordinal]
                if let index = pass.indexById[id] {
                    if pass.nodes[index].parentIndex == liveParent {
                        next[rank(pass.nodes[index])] = id
                    }
                } else if let exiting = exitingSnapshots[id] {
                    slots[id] = ExitPaintSlot(parent: owner, before: next[rank(exiting)], ordinal: ordinal)
                }
            }
        }
        exitPaintSlots = slots
    }

    @inline(__always)
    internal func exitPaintRank(_ id: NodeId) -> (Int, Int) {
        guard let slot = exitPaintSlots[id] else { return (nodeIndexById[id] ?? Int.max, Int.max) }
        return (slot.before.flatMap { nodeIndexById[$0] } ?? Int.max, slot.ordinal)
    }
}
