// crates/rune/src/runtime/scroll/sticky.rs (capture_fold_sections).
import RuneMotion

internal struct StickyFoldSection: Hashable {
    let row: NodeId
    let section: NodeId
}

extension Runtime {
    /// Keep the portion of an old section which is still on screen while a fold
    /// closes. A new commit can shrink a different section or restore some of
    /// this one. Using the whole row's travel would eject or revive the wrong
    /// header. Natural targets are unchanged by the growth layout's clamps.
    internal func captureFoldSections(in nodes: [FlatNode]) {
        guard !growthRows.isEmpty, growthRows.values.contains(where: { $0.track.isShuttingFold }) else {
            if !slice2State.foldSections.isEmpty { slice2State.foldSections.removeAll() }
            return
        }
        var live: [StickyFoldSection: Float] = [:]
        for index in nodes.indices where nodes[index].isSticky {
            guard case .top = nodes[index].el.stickyConfig?.vertical,
                  let parent = nodes[index].parentIndex else { continue }
            let section = nodes[parent]
            var next: Int? = parent
            while let row = next, row != nodes[index].enclosingVScrollIndex {
                let owner = nodes[row]
                // A stack or virtual section already owns its content boundary.
                if owner.el.growthSpec != nil || owner.el.virtualEstimate != nil { break }
                let key = owner.el.foldGlideSpec != nil ? "fold:" : "growth:"
                if let entry = growthRows[key + owner.path] {
                    guard entry.track.isShuttingFold else { break }
                    let id = StickyFoldSection(row: owner.nodeId, section: section.nodeId)
                    guard live[id] == nil else { break }
                    let previous = nodeIndexById[section.nodeId].map { flatNodes[$0].committedLayoutTarget.height }
                        ?? section.committedLayoutTarget.height
                    let carried = slice2State.foldSections[id] ?? 0
                    let lost = previous + carried - section.committedLayoutTarget.height
                    let remaining = max(0, entry.track.h - entry.track.target)
                    if lost > 0.5 { live[id] = min(lost, remaining) }
                    break
                }
                next = owner.parentIndex
            }
        }
        slice2State.foldSections = live
    }
}
