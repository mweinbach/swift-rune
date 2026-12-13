import RuneMotion

/// Geometry belongs to a hit publication. A new commit can change which
/// nodes are inert or reassign a portal before replacing its hit geometry.
struct ModalHitKey: Hashable {
    var root: Int
    var host: Bool
    var commit: UInt64
    var rootCovered: Bool
}

struct ModalOverflow {
    var indices: [Int] = []
    var bounds: MotionRect = .zero

    mutating func include(_ index: Int, bounds next: MotionRect) {
        guard next.left < next.right, next.top < next.bottom else { return }
        if indices.isEmpty {
            bounds = next
        } else {
            bounds = MotionRect(left: min(bounds.left, next.left), top: min(bounds.top, next.top),
                                right: max(bounds.right, next.right), bottom: max(bounds.bottom, next.bottom))
        }
        indices.append(index)
    }
}

extension Runtime {
    /// The first sample of a fade can have zero effective opacity. The
    /// authored surface still owns its area, unless hidden by an ancestor.
    private func modalOpaque(_ index: Int) -> Bool {
        var next: Int? = index
        var remaining = flatNodes.count
        while let i = next {
            guard remaining > 0 else { return false }
            remaining -= 1
            guard flatNodes.indices.contains(i), !flatNodes[i].isHidden, flatNodes[i].el.opacity > 0.001 else { return false }
            next = flatNodes[i].parentIndex
        }
        return true
    }

    private func modalFallbackRect(_ index: Int) -> MotionRect {
        let node = flatNodes[index]
        return intersectRects(node.clipRect, presentedRectByPath[node.path] ?? node.targetRect)
    }

    private func modalContains(_ index: Int, _ point: Vec2) -> Bool {
        if let hit = hitGeometryByPath[flatNodes[index].path] {
            // Never retry a missed inverse, slant or clip test against its
            // enclosing rectangle. That would admit a clipped corner.
            return !hit.isExiting && hit.contains(point)
        }
        return halfOpenContains(modalFallbackRect(index), point)
    }

    private func modalHitBounds(_ index: Int) -> (rect: MotionRect, exact: Bool) {
        if let hit = hitGeometryByPath[flatNodes[index].path] {
            return (hit.indexedBounds(), hit.turn == nil && hit.slant == 0)
        }
        return (modalFallbackRect(index), true)
    }

    func admitsNodeHit(_ node: borrowing FlatNode) -> Bool {
        let el = node.el
        if el.explicitHit || el.hasPointerHandlers || el.focusable || el.isWindowDrag ||
            el.role == .textInput || el._cold?.imageMenu != nil || el.isSelectable || hasActiveTextLinks(el) ||
            isLineWidgetChild(node) || el.isModal || el.appDragSource != nil || el.attachedDragOutItem != nil { return true }
        guard el.hasAuthoredHandlers else { return false }
        let h = el.handlers
        return h.onSecondaryClick != nil || h.systemContextMenu != nil || h.onBackgroundPress != nil || h.onPointerMove != nil ||
            h.pointerLockHandler != nil || h.dragOut != nil || h.onMiddlePress != nil ||
            h.onHoverChange != nil || h.controlClickPresses || h.onButton != nil ||
            h.onWheel != nil || h.onMagnify != nil || h.onRotate != nil || h.onSmartMagnify != nil
    }

    /// The root covers most children. Only real overflow (including
    /// popovers and portals) has to be checked after a root miss.
    func pointInModalSurface(root: String, members: Set<String>, host: Bool, at point: Vec2) -> Bool {
        guard let i = currentNodeIndex(root) else { return false }
        let rootOwned = host || (members.contains(root) && !flatNodes[i].effectiveInert)
        let rootOK = rootOwned && !subtreeExiting(i) && modalOpaque(i)
        if rootOK && modalContains(i, point) { return true }
        if members.isEmpty || (members.count == 1 && members.contains(root)) { return false }

        let key = ModalHitKey(root: i, host: host, commit: commitCount, rootCovered: rootOK)
        let overflow: ModalOverflow
        if let cached = pickCandidates.modalOverflow(key) {
            overflow = cached
        } else {
            let coverage = rootOK ? modalHitBounds(i) : nil
            var outside = ModalOverflow()
            for path in members where path != root {
                guard let j = currentNodeIndex(path) else { continue }
                if host {
                    if flatNodes[j].el.anchor?.backdrop == true { continue }
                } else if !contributesToModalSurface(path, modal: root) {
                    continue
                }
                guard !subtreeExiting(j), modalOpaque(j) else { continue }
                let r = modalHitBounds(j).rect
                if let covered = coverage, covered.exact,
                   covered.rect.left <= r.left, covered.rect.top <= r.top,
                   covered.rect.right >= r.right, covered.rect.bottom >= r.bottom { continue }
                outside.include(j, bounds: r)
            }
            pickCandidates.installModalOverflow(outside, for: key)
            overflow = outside
        }
        guard !overflow.indices.isEmpty, halfOpenContains(overflow.bounds, point) else { return false }
        return overflow.indices.contains { j in
            guard flatNodes.indices.contains(j), host || !flatNodes[j].effectiveInert,
                  !subtreeExiting(j), modalOpaque(j) else { return false }
            return modalContains(j, point)
        }
    }
}
