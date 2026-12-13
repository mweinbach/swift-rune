import RuneMotion

extension Runtime.FlatNode {
    @inline(__always) var isInSecureSubtree: Bool {
        element.withValuePointer { $0.pointee.isSecure || $0.pointee.inheritsSecureText }
    }
}

extension Runtime {
    var hasSecureNodes: Bool {
        if !exitingSnapshots.isEmpty, exitingSnapshots.values.contains(where: \.isInSecureSubtree) { return true }
        let nodes = inputCandidates(\.secureNodes)
        return nodes.stored == nil ? nodes.contains { flatNodes[$0].isInSecureSubtree } : !nodes.isEmpty
    }

    /// Exits retain their physical parent ID and a portal root retains its
    /// logical owner's path. Either can become secure after the snapshots
    /// detach. Index the dependencies once, then consume each edge once,
    /// independent of paint order or nesting depth.
    func propagateSecureExits(_ pass: MeasurePassResult? = nil) {
        guard !exitingSnapshots.isEmpty else { return }
        let mounted = pass?.nodes ?? flatNodes
        let mountedIDs = pass?.indexById ?? nodeIndexById
        let mountedPaths = pass?.byPath ?? nodeByPath
        var departedByPath: [String: NodeId]?
        var children: [NodeId: [NodeId]] = [:]
        var pending: [NodeId] = []

        func inherit(_ child: NodeId, from parent: NodeId) {
            if let live = mountedIDs[parent] {
                if mounted[live].isInSecureSubtree { pending.append(child) }
            } else if exitingSnapshots[parent] != nil {
                children[parent, default: []].append(child)
            }
        }
        for (id, node) in exitingSnapshots {
            if node.isInSecureSubtree {
                pending.append(id)
                continue
            }
            if let parent = exitingParents[id] { inherit(id, from: parent) }
            guard let owner = node.el.portalMeta?.ownerPath else { continue }
            if let live = mountedPaths[owner] {
                if mounted[live].isInSecureSubtree { pending.append(id) }
            } else {
                // A portal can outlive an owner that is also exiting. Only
                // these windows need a reverse lookup for detached paths.
                if departedByPath == nil {
                    var paths: [String: NodeId] = [:]
                    for (key, snapshot) in exitingSnapshots { paths[snapshot.path] = key }
                    departedByPath = paths
                }
                if let parent = departedByPath?[owner] { inherit(id, from: parent) }
            }
        }
        while let id = pending.popLast() {
            if exitingSnapshots[id]?.isInSecureSubtree == false {
                exitingSnapshots[id]?.el.inheritsSecureText = true
            }
            if let next = children.removeValue(forKey: id) { pending.append(contentsOf: next) }
        }
    }
}
