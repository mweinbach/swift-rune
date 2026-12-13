import RuneMotion

/// An event sees one immutable hover result, even if a callback commits a
/// different tree or routes a second event before the first one returns.
final class HoverSnapshot: Sendable {
    let key: String?
    let paths: [String]
    let link: (path: String, id: String)?
    let chains: [[String]]

    init(key: String?, paths: [String], link: (String, String)?, chains: [[String]]) {
        self.key = key
        self.paths = paths
        self.link = link
        self.chains = chains
    }

    func contains(_ selector: String) -> Bool {
        chains.contains { matchesWithin($0, selector: selector) }
    }
}

struct HoverSnapshotCache {
    struct Position: Equatable {
        var x: UInt32
        var y: UInt32
    }
    struct Basis: Equatable {
        var commits: UInt64
        var nodes: UInt64
        var geometry: UInt64
        var built: Bool
        var position: Position
        var pressing: Bool
        var inside: Bool
        var secondary: Bool
        var captured: String?
        var held: Bool
        var modal: String?
    }

    var basis: Basis?
    var snapshot: HoverSnapshot?
    var lastBuilt: (Position, HoverSnapshot)?
    var recomputes: UInt64 = 0
}

extension Runtime {
    func hoverSnapshot() -> HoverSnapshot? {
        let p = pointerPosition
        guard !pointerHasLeft, !isTouchInput, !pressedByTouch,
              p.x >= 0, p.y >= 0, p.x < viewport.x, p.y < viewport.y else { return nil }
        if presentBridge?.hasActiveLayers == true { syncRetainedHitsForInput() }
        let position = HoverSnapshotCache.Position(x: p.x.bitPattern, y: p.y.bitPattern)
        let built = interactionFrame.tree == layoutCommitGen
        let held = hoverHold.held && !buttonHoldsPointer()
        let captured = (modifiedPress == nil ? pressedPath : nil) ?? longPress.active?.path ?? secondaryCapturedPath
        let basis = HoverSnapshotCache.Basis(
            commits: commitCount, nodes: layoutCommitGen, geometry: interactionFrame.hitGen,
            built: built, position: position, pressing: pressedPath != nil, inside: pressedPointerInside,
            secondary: inputMachines.secondaryCapture.isHeld, captured: captured, held: held, modal: activeModalPath)
        if hoverCache.basis == basis { return hoverCache.snapshot }
        let result: HoverSnapshot?
        if held || !built {
            let previous = hoverCache.lastBuilt.flatMap { $0.0 == position ? $0.1 : nil }
            result = liveHoverSnapshot(previous, allowAncestors: !built && !held)
        } else {
            result = computeHoverSnapshot(at: p, captured: captured)
            hoverCache.lastBuilt = result.map { (position, $0) }
        }
        hoverCache.basis = basis
        hoverCache.snapshot = result
        hoverCache.recomputes &+= 1
        return result
    }

    private func hoverNode(_ path: String) -> Int? {
        guard let i = hoverLive(path), !flatNodes[i].isHidden, a11yModalMember(path) != false else { return nil }
        return i
    }

    private func hoverContains(_ i: Int, at point: Vec2) -> Bool {
        let node = flatNodes[i]
        guard !node.isHidden, !node.effectiveInert, node.el._cold?.hoverPassesBelow != true,
              let geometry = hitGeometryByPath[node.path], geometry.contains(point),
              acceptsPointer(i, geometry: geometry, at: point) else { return false }
        return a11yModalMember(node.path) != false
    }

    private func hoveredLink(at i: Int, point: Vec2) -> (String, String)? {
        let node = flatNodes[i]
        guard !node.el.isSecure, !isNodeDisabled(i) else { return nil }
        if node.el.hasEditLens {
            guard let field = fieldLink(node, at: point) else { return nil }
            return (node.path, field.link.id)
        }
        guard let k = linkIndex(atPath: node.path, at: point), node.el.textLinks.indices.contains(k) else { return nil }
        return (node.path, node.el.textLinks[k].id)
    }

    /// Preserve paint order among overlapping leaves while removing
    /// ancestors reached through a second candidate.
    private func addHoverLeaf(_ path: String, to leaves: inout [String]) {
        guard !leaves.contains(where: { $0 == path || $0.hasPrefix(path + "/") }) else { return }
        leaves.removeAll { path.hasPrefix($0 + "/") }
        leaves.append(path)
    }

    private func makeHoverSnapshot(paths: [String], link: (String, String)?, hit: Bool) -> HoverSnapshot? {
        guard !paths.isEmpty || link != nil else { return nil }
        func chain(_ path: String) -> [String] {
            var keys: [String] = []
            var node = nodeByPath[path]
            var remaining = flatNodes.count
            while let i = node, flatNodes.indices.contains(i), remaining > 0 {
                remaining -= 1
                if let key = flatNodes[i].key { keys.append(key) }
                node = flatNodes[i].parentIndex
            }
            return keys
        }
        var chains = paths.map(chain)
        if let link { chains.append([link.1] + chain(link.0)) }
        var key = link?.1 ?? chains.lazy.compactMap { $0.first }.first
        if key == nil, hit, let path = paths.first, let segment = path.split(separator: "/").last {
            key = segment.hasPrefix("#") ? String(segment) : "#" + segment
        }
        return HoverSnapshot(key: key, paths: paths, link: link, chains: chains)
    }

    private func computeHoverSnapshot(at point: Vec2, captured: String?) -> HoverSnapshot? {
        if scopedModalBlocksHit(at: point) { return nil }
        var leaves: [String] = []
        var target: Int?
        if let path = captured {
            guard let i = hoverNode(path) else { return nil }
            if pressedPath != nil ? pressedPointerInside : hoverContains(i, at: point) {
                target = i
            } else {
                var parent = flatNodes[i].parentIndex
                while let j = parent, flatNodes.indices.contains(j) {
                    if hoverContains(j, at: point) {
                        let ancestor = makeHoverSnapshot(paths: [flatNodes[j].path], link: nil, hit: false)
                        return ancestor?.key == nil ? nil : ancestor
                    }
                    parent = flatNodes[j].parentIndex
                }
                return nil
            }
        } else if let hit = topHoverHit(at: point) {
            target = hoverNode(hit.node.path)
        }
        let root = target.map { flatNodes[$0].path }
        let link = target.flatMap { hoveredLink(at: $0, point: point) }
        collectKeyedDescendants(of: target, at: point, into: &leaves)
        if let root, leaves.isEmpty { leaves.append(root) }
        return makeHoverSnapshot(paths: leaves, link: link, hit: target != nil)
    }

    /// Paint order can interleave sibling and descendant slots. Walk actual
    /// parents without assuming that slots are contiguous or in preorder.
    func collectKeyedDescendants(of root: Int?, at point: Vec2, into leaves: inout [String]) {
        if let root, !flatNodes.indices.contains(root) { return }
        func belongs(_ i: Int, to root: Int) -> Bool {
            guard i != root else { return false }
            var parent = flatNodes[i].parentIndex
            var remaining = flatNodes.count
            while let p = parent, flatNodes.indices.contains(p), remaining > 0 {
                if p == root { return true }
                remaining -= 1
                parent = flatNodes[p].parentIndex
            }
            return false
        }
        // Candidates already include raised portals in exact paint order.
        for path in paintCandidates(at: point).reversed() {
            guard let i = nodeByPath[path], flatNodes.indices.contains(i),
                  flatNodes[i].key != nil, hoverContains(i, at: point) else { continue }
            if let root, !belongs(i, to: root) { continue }
            addHoverLeaf(path, to: &leaves)
        }
    }

    private func liveHoverSnapshot(_ previous: HoverSnapshot?, allowAncestors: Bool) -> HoverSnapshot? {
        var leaves: [String] = []
        func keep(_ path: String) {
            if hoverNode(path) != nil {
                addHoverLeaf(path, to: &leaves)
            } else if allowAncestors {
                var parent = path[...]
                while let slash = parent.lastIndex(of: "/") {
                    parent = parent[..<slash]
                    if let i = hoverNode(String(parent)), flatNodes[i].key != nil {
                        addHoverLeaf(flatNodes[i].path, to: &leaves)
                        break
                    }
                }
            }
        }
        var link: (String, String)?
        if let previous {
            for path in previous.paths { keep(path) }
            if let l = previous.link, let i = hoverNode(l.path), !isNodeDisabled(i) { link = l }
        } else {
            if let path = hoveredPath { keep(path) }
            for path in hoverWithinPaths { keep(path) }
            if let l = sync2921.linkHover, let i = hoverNode(l.path), !isNodeDisabled(i) {
                link = (l.path, l.id)
            }
        }
        return makeHoverSnapshot(paths: leaves, link: link, hit: hoveredPath.flatMap(hoverNode) != nil)
    }
}
