import Foundation
import RuneMotion

// MARK: - 2D Spatial Arrow Focus Navigation (`crates/rune/src/runtime/input/directional_focus.rs`)

/// Cardinal direction for 2D spatial focus movement (`El.directionalFocus`).
public enum DirectionalFocusDirection: Sendable, Equatable {
    case up
    case down
    case left
    case right

    internal init?(key: Key) {
        switch key {
        case .arrowUp: self = .up
        case .arrowDown: self = .down
        case .arrowLeft: self = .left
        case .arrowRight: self = .right
        default: return nil
        }
    }

    internal var isForward: Bool {
        self == .down || self == .right
    }
}

/// Pure geometric scoring matching `crates/rune/src/runtime/input/directional_focus.rs`.
public enum DirectionalFocusGeometry {
    private static let edgeEps: Float = 0.5
    private static let crossWeight: Float = 3.0
    private static let overlapPenalty: Float = 2.0
    private static let centerTieScale: Float = 1.0

    /// Projects `[x0, y0, x1, y1]` into canonical `(main, cross)` intervals where `dir` points along `+main`.
    private static func project(_ r: [Float], _ dir: DirectionalFocusDirection) -> (main: (Float, Float), cross: (Float, Float)) {
        switch dir {
        case .right: return ((r[0], r[2]), (r[1], r[3]))
        case .left:  return ((-r[2], -r[0]), (r[1], r[3]))
        case .down:  return ((r[1], r[3]), (r[0], r[2]))
        case .up:    return ((-r[3], -r[1]), (r[0], r[2]))
        }
    }

    /// Geometric score `(primary, mainCenterDist)` for moving from `origin` to `candidate` (`[x0, y0, x1, y1]`)
    /// in `dir`, or `nil` if `candidate` does not lie in `dir`. Lower scores win.
    public static func candidateScore(
        origin: [Float],
        candidate: [Float],
        direction dir: DirectionalFocusDirection
    ) -> (primary: Float, mainCenterDist: Float)? {
        guard origin.count == 4, candidate.count == 4 else { return nil }
        let (om, oc) = project(origin, dir)
        let (cm, cc) = project(candidate, dir)
        guard om.1 > om.0, oc.1 > oc.0, cm.1 > cm.0, cc.1 > cc.0 else { return nil }

        let omMid = 0.5 * (om.0 + om.1)
        let cmMid = 0.5 * (cm.0 + cm.1)
        guard cm.1 > om.1 + edgeEps && cmMid > omMid + edgeEps else { return nil }

        let crossOverlap = max(0, min(oc.1, cc.1) - max(oc.0, cc.0))
        let crossGap: Float
        if cc.1 < oc.0 {
            crossGap = oc.0 - cc.1
        } else if cc.0 > oc.1 {
            crossGap = cc.0 - oc.1
        } else {
            crossGap = 0
        }

        let disjointAhead = cm.0 >= om.1 - edgeEps
        let partialAhead = cm.0 > om.0 + edgeEps && (crossOverlap > 0 || (cmMid - omMid) > crossGap)
        guard disjointAhead || partialAhead else { return nil }

        let mainDist = max(0, cm.0 - om.1)
        let mainCenterDist = max(0, cmMid - omMid)
        let ocMid = 0.5 * (oc.0 + oc.1)
        let ccMid = 0.5 * (cc.0 + cc.1)
        let crossCenterDist = abs(ccMid - ocMid)

        let primary = hypotf(mainDist, crossWeight * crossGap)
        let minCross = max(1e-3, min(oc.1 - oc.0, cc.1 - cc.0))
        let overlapRatio = (crossOverlap / minCross).clamped(to: 0...1)
        let overlapTerm = (1.0 - overlapRatio) * overlapPenalty
        let centerTerm = centerTieScale * (crossCenterDist / (crossCenterDist + 100.0))
        let score = primary + overlapTerm + centerTerm
        guard score.isFinite && mainCenterDist.isFinite else { return nil }
        return (score, mainCenterDist)
    }
}

extension Runtime {
    private func directionalBox(for index: Int) -> [Float]? {
        guard flatNodes.indices.contains(index) else { return nil }
        let node = flatNodes[index]
        if let rect = presentedRectByPath[node.path], rect.width > 0, rect.height > 0 {
            return [rect.left, rect.top, rect.right, rect.bottom]
        }
        let target = node.targetRect
        guard target.width > 0, target.height > 0 else { return nil }
        return [target.left, target.top, target.right, target.bottom]
    }

    private func isDescendant(_ candidate: Int, of ancestor: Int) -> Bool {
        var cur = flatNodes[candidate].parentIndex
        while let p = cur {
            if p == ancestor { return true }
            if p < ancestor { return false }
            cur = flatNodes[p].parentIndex
        }
        return false
    }

    /// A modal and the active key layer each bound the search, including
    /// when the very first input on an Android TV is a D-pad press.
    private func directionalScopeAllows(_ index: Int) -> Bool {
        keyLayerAllows(index) && hoverAllowed(index) && !subtreeExiting(index)
    }

    private func directionalBoundary(_ index: Int) -> Bool {
        let path = flatNodes[index].path
        return path == activeModalPath || isScopedModalPath(path)
    }

    private func inDirectionalScope(_ candidate: Int) -> Bool {
        var parent = flatNodes[candidate].parentIndex
        while let index = parent, flatNodes.indices.contains(index) {
            guard directionalScopeAllows(index) else { return false }
            if flatNodes[index].el._cold?.directionalFocus == true { return true }
            if directionalBoundary(index) { break }
            parent = flatNodes[index].parentIndex
        }
        return false
    }

    private func directionalFocusable(_ index: Int) -> Bool {
        canFocusIndex(index) && directionalScopeAllows(index)
    }

    private func directionalFocusEnterUnfocused(_ dir: DirectionalFocusDirection) -> Int? {
        // An editable virtual row may own focus while its nodes are unmounted.
        guard focusedPath == nil else { return nil }
        let trap = modalScopeTabTrap
        var target: Int?
        for index in flatNodes.indices {
            guard directionalFocusable(index),
                  trap?.ownPaths.contains(flatNodes[index].path) != false,
                  directionalBox(for: index) != nil, inDirectionalScope(index) else { continue }
            if flatNodes[index].el.autofocus { return index }
            if target == nil || !dir.isForward { target = index }
        }
        return target
    }

    private func directionalCandidate(
        in scope: Int, from origin: Int, originBox: [Float], direction dir: DirectionalFocusDirection
    ) -> Int? {
        var best: Int?
        var bestScore: (primary: Float, mainCenterDist: Float) = (.infinity, .infinity)
        for candidate in (scope + 1)..<flatNodes.count {
            guard isDescendant(candidate, of: scope) else { break }
            guard candidate != origin, directionalFocusable(candidate),
                  !isDescendant(candidate, of: origin), !isDescendant(origin, of: candidate),
                  let box = directionalBox(for: candidate),
                  let score = DirectionalFocusGeometry.candidateScore(
                    origin: originBox, candidate: box, direction: dir) else { continue }
            // Equal scores retain the first candidate in tree order in both directions.
            if score.primary < bestScore.primary ||
                (score.primary == bestScore.primary && score.mainCenterDist < bestScore.mainCenterDist) {
                best = candidate
                bestScore = score
            }
        }
        return best
    }

    private func directionalFocusTarget(from origin: Int, direction dir: DirectionalFocusDirection) -> Int? {
        guard directionalFocusable(origin) else { return nil }
        if let originBox = directionalBox(for: origin) {
            var ancestor = flatNodes[origin].parentIndex
            while let scope = ancestor, flatNodes.indices.contains(scope) {
                guard directionalScopeAllows(scope) else { break }
                if flatNodes[scope].el._cold?.directionalFocus == true,
                   let target = directionalCandidate(in: scope, from: origin, originBox: originBox, direction: dir) {
                    return target
                }
                if directionalBoundary(scope) { break }
                ancestor = flatNodes[scope].parentIndex
            }
        }
        // A focused directional container can hand off to its first/last
        // child when none of its enclosing scopes offers a destination.
        guard flatNodes[origin].el._cold?.directionalFocus == true else { return nil }
        var target: Int?
        for index in (origin + 1)..<flatNodes.count {
            guard isDescendant(index, of: origin) else { break }
            guard directionalFocusable(index), directionalBox(for: index) != nil else { continue }
            if dir.isForward { return index }
            target = index
        }
        return target
    }

    /// Unhandled unmodified arrows move to the nearest reachable neighbour.
    @discardableResult
    internal func tryDirectionalFocus(event: KeyEvent, at now: Double) -> Bool {
        guard event.mods == .none, let dir = DirectionalFocusDirection(key: event.key) else { return false }
        syncRetainedHitsForInput()
        let target: Int?
        if let origin = focusedPath.flatMap(currentNodeIndex) {
            target = directionalFocusTarget(from: origin, direction: dir)
        } else {
            target = directionalFocusEnterUnfocused(dir)
        }
        guard let target else { return false }
        // Use the same callbacks, reveal request, native entry direction
        // and first/last link selection as keyboard Tab navigation.
        focusTabStop(target, backward: !dir.isForward)
        hoveredHighlightActive = false
        focusVisible = true
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }
}
