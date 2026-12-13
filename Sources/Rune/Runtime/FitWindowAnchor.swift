// crates/rune/src/runtime/window_requests.rs and runtime/commit/apply/scan.rs
import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

extension Runtime {
    func setFitResizeAnchor(_ anchor: ResizeAnchor) {
        guard fitWindowState.anchor != anchor else { return }
        fitWindowState.anchor = anchor
        guard fitHeight, !nativeOverlay, !isPageMode else { return }
        needsCommit = true
        commitWhyPending |= CommitWhy.relayout
    }

    /// View-space placement of a content-sized root while the host springs
    /// toward its natural height. Page mode owns the origin on the web.
    @inline(__always)
    func fitAnchorOffset(for height: Float) -> Float {
        guard fitHeight, !nativeOverlay, !isPageMode else { return 0 }
        let fraction = fitWindowState.anchor.verticalFraction
        guard fraction != 0 else { return 0 }
        let scale = max(pixelScale, 0.001)
        let fitted = max(1, ceil(height * scale) / scale)
        let delta = ((viewport.y - fitted) * fraction * scale).rounded() / scale
        return delta == 0 ? 0 : delta
    }

    /// Existing children must be riding before a parent target changes, so
    /// rebasing its tracks moves all attached descendants by the same amount.
    /// Virtual and growth stacks have their own vertical placement policy.
    func prepareFitRides(_ nodes: borrowing [FlatNode]) -> [Float] {
        // Compare against the anchor actually applied last commit. Turning
        // fitting off or transferring placement to a page/overlay must clear
        // existing rides even when the requested anchor has not changed.
        let anchor = fitHeight && !nativeOverlay && !isPageMode ? fitWindowState.anchor : .topLeft
        let fraction = anchor.verticalFraction
        let previous = fitWindowState.committedAnchor.verticalFraction
        fitWindowState.committedAnchor = anchor
        guard fraction != 0 || previous != 0 else { return [] }
        var rides = [Float](repeating: 0, count: nodes.count)
        for index in nodes.indices {
            let node = nodes[index]
            guard let p = node.ancestorIndex else { continue }
            if fraction != 0, (p == 0 || rides[p] != 0), node.el.anchor == nil,
               nodes[p].el.growthSpec == nil, nodes[p].el.virtualEstimate == nil,
               virtualLists.isEmpty || virtualLists[nodes[p].path] == nil {
                rides[node.index] = fraction
            }
            scene.setRideVertical(node.nodeId, rides[node.index])
        }
        return rides
    }

    /// New children get their ride factor after insertion, with the same
    /// local target geometry as their surviving siblings.
    func finishFitRides(_ nodes: borrowing [FlatNode], rides: borrowing [Float]) {
        guard !rides.isEmpty else { return }
        for index in nodes.indices where rides[index] != 0 {
            scene.setRideVertical(nodes[index].nodeId, rides[index])
        }
    }
}
