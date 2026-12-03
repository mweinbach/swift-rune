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

    /// Nearest enclosing ancestor with `El.directionalFocus(true)` for node `index`.
    internal func enclosingDirectionalFocusContainer(for index: Int) -> Int? {
        var cur: Int? = index
        while let i = cur, flatNodes.indices.contains(i) {
            if flatNodes[i].el._cold?.directionalFocus == true {
                return i
            }
            cur = flatNodes[i].parentIndex
        }
        return nil
    }

    /// Attempts 2D directional focus movement for an unhandled arrow key inside a `directionalFocus` container.
    @discardableResult
    internal func tryDirectionalFocus(event: KeyEvent, at now: Double) -> Bool {
        guard !event.mods.cmd && !event.mods.ctrl && !event.mods.alt && !event.mods.logo && !event.mods.shift else {
            return false
        }
        guard let dir = DirectionalFocusDirection(key: event.key) else { return false }
        guard let fp = focusedPath, let focusedIdx = nodeByPath[fp] else { return false }
        guard let containerIdx = enclosingDirectionalFocusContainer(for: focusedIdx), keyLayerAllows(containerIdx) else { return false }
        guard let originBox = directionalBox(for: focusedIdx) else { return false }

        var bestIdx: Int? = nil
        var bestScore: (primary: Float, mainCenterDist: Float) = (.greatestFiniteMagnitude, .greatestFiniteMagnitude)

        for i in flatNodes.indices where i != focusedIdx {
            guard isDescendant(i, of: containerIdx) else { continue }
            let node = flatNodes[i]
            guard !node.effectiveInert, !subtreeExiting(i), hoverAllowed(i) else { continue }
            guard nodeTakesFocus(node.el), !node.el.a11yDisabled else { continue }
            guard let candBox = directionalBox(for: i) else { continue }
            guard let score = DirectionalFocusGeometry.candidateScore(origin: originBox, candidate: candBox, direction: dir) else {
                continue
            }
            let better: Bool
            if bestIdx == nil {
                better = true
            } else if abs(score.primary - bestScore.primary) > 1e-4 {
                better = score.primary < bestScore.primary
            } else if abs(score.mainCenterDist - bestScore.mainCenterDist) > 1e-4 {
                better = score.mainCenterDist < bestScore.mainCenterDist
            } else {
                better = dir.isForward ? (i < bestIdx!) : (i > bestIdx!)
            }
            if better {
                bestIdx = i
                bestScore = score
            }
        }

        guard let winnerIdx = bestIdx else { return false }
        let winner = flatNodes[winnerIdx]
        let prevNode = flatNodes[focusedIdx]
        handleKitFocusTransition(prevNode: prevNode, newPath: winner.path, at: now)
        assignFocusPath(winner.path, keyboard: true)
        focusedKey = winner.key
        focusedLinkIndex = nil
        focusVisible = true
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }
}
