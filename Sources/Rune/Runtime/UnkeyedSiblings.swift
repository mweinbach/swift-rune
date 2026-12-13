import Foundation
import RuneMotion

/// Unkeyed children take their identity from their position in a sibling list.
/// Reassigning an absolute child's identity can make an unchanged target
/// unreachable while another child's FRAME spring crosses its resting box.
final class UnkeyedSiblings {
    private struct Parent {
        var before: UInt32 = 0
        var after: UInt32 = 0
        var ordinal: UInt32 = 0
        var warned = false
        var changed: Bool { before != after && before > 0 && after > 0 }
    }

    private var counts: [Parent] = []
    private var touched: [Int] = []
    private var absolute: [Int] = []

    #if DEBUG
    private static let lock = NSLock()
    private nonisolated(unsafe) static var emitted: Set<String> = []
    private static func diagnose(_ path: String, message: String) {
        if lock.withLock({ emitted.insert(path).inserted }) {
            RuneStandardIO.error("rune: \(message) (debug builds only)\n")
        }
    }
    #endif

    /// Swift memo projections can hold a forest of sibling subtrees, unlike
    /// a single Rust span. Walk up from the last leaf to find every root
    /// whose own parent lies outside the projection. Skip just the interiors.
    static func interiors<State>(
        _ reused: [(current: Range<Int>, previous: Range<Int>)],
        old: [Runtime<State>.FlatNode], new: [Runtime<State>.FlatNode]
    ) -> (before: [Range<Int>], after: [Range<Int>]) {
        var before: [Range<Int>] = []
        var after: [Range<Int>] = []
        for (current, previous) in reused {
            guard current.count > 1, current.count == previous.count,
                  previous.lowerBound >= 0, previous.upperBound <= old.count,
                  current.lowerBound >= 0, current.upperBound <= new.count else { continue }
            var end = current.upperBound
            while end > current.lowerBound {
                var root = end - 1
                while let parent = new[root].ancestorIndex, parent >= current.lowerBound {
                    root = parent
                }
                let oldRoot = previous.lowerBound + (root - current.lowerBound)
                if end > root + 1, old[oldRoot].nodeId == new[root].nodeId,
                   old[oldRoot].path == new[root].path {
                    before.append((oldRoot + 1)..<(oldRoot + (end - root)))
                    after.append((root + 1)..<end)
                }
                end = root
            }
        }
        before.sort { $0.lowerBound < $1.lowerBound }
        after.sort { $0.lowerBound < $1.lowerBound }
        return (before, after)
    }

    @inline(__always)
    private func walk(_ length: Int, skipping interiors: [Range<Int>], _ visit: (Int) -> Void) {
        var i = 0
        for range in interiors {
            while i < range.lowerBound { visit(i); i += 1 }
            i = max(i, range.upperBound)
        }
        while i < length { visit(i); i += 1 }
    }

    private static func inputMask<State>(_ node: borrowing Runtime<State>.FlatNode) -> UInt32 {
        guard !node.effectiveInert, !node.isHidden else { return 0 }
        let handlers = node.el.handlers
        var mask: UInt32 = 0
        if node.el.hasEditLens { mask |= 1 << 0 }
        if node.el.focusable { mask |= 1 << 1 }
        if handlers.onPress != nil || handlers.onClickPress != nil || handlers.onBackgroundPress != nil {
            mask |= 1 << 2
        }
        if handlers.onDoubleClick != nil { mask |= 1 << 3 }
        if handlers.onSecondaryClick != nil { mask |= 1 << 4 }
        if handlers.systemContextMenu != nil { mask |= 1 << 25 }
        if handlers.onMiddlePress != nil { mask |= 1 << 5 }
        if handlers.onHover != nil { mask |= 1 << 6 }
        if handlers.onHoverChange != nil { mask |= 1 << 7 }
        if handlers.onPointerMove != nil { mask |= 1 << 8 }
        if handlers.pointerLockHandler != nil { mask |= 1 << 9 }
        if handlers.onDrag != nil || handlers.mutableDrag != nil { mask |= 1 << 10 }
        if handlers.dragOut != nil || node.el.attachedDragOutItem != nil { mask |= 1 << 11 }
        if node.el.appDragSource != nil { mask |= 1 << 12 }
        if !handlers.edgeDrags.isEmpty { mask |= 1 << 13 }
        if handlers.drop != nil || handlers.dropFileHandles != nil { mask |= 1 << 14 }
        if node.el.appDropTarget != nil { mask |= 1 << 15 }
        if node.el.isModal { mask |= 1 << 16 }
        if handlers.onTouch != nil || handlers.onWheel != nil || handlers.onMagnify != nil ||
            handlers.onRotate != nil || handlers.onSmartMagnify != nil || handlers.onGestureArena != nil {
            mask |= 1 << 17
        }
        if !handlers.onA11yActions.isEmpty { mask |= 1 << 18 }
        if handlers.keyLayer != nil || handlers.keyLayerUp != nil ||
            handlers.onEscape != nil || handlers.onBackGesture != nil || !handlers.menuKeys.isEmpty {
            mask |= 1 << 19
        }
        if handlers.hasLongPress { mask |= 1 << 20 }
        if handlers.keymap != nil { mask |= 1 << 21 }
        if handlers.onPointerDown != nil || handlers.onPointerUp != nil || handlers.onButton != nil {
            mask |= 1 << 22
        }
        if !handlers.modifiedPresses.isEmpty { mask |= 1 << 23 }
        if handlers.onMagicTap != nil { mask |= 1 << 24 }
        return mask
    }

    private static func subtreeTakesInput<State>(_ nodes: [Runtime<State>.FlatNode], _ root: Int) -> Bool {
        var child = root + 1
        while child < nodes.count, let parent = nodes[child].ancestorIndex, parent >= root {
            if inputMask(nodes[child]) != 0 { return true }
            child += 1
        }
        return false
    }

    private static func moved(_ old: MotionRect, _ new: MotionRect) -> Bool {
        let epsilon: Float = 1 / 64
        return abs(old.x - new.x) > epsilon || abs(old.y - new.y) > epsilon ||
            abs(old.width - new.width) > epsilon || abs(old.height - new.height) > epsilon
    }

    func apply<State>(
        old: [Runtime<State>.FlatNode], byID: [NodeId: Int],
        to pass: Runtime<State>.MeasurePassResult, collecting: Bool
    ) {
        changes(old: old, byID: byID, nodes: pass.nodes, currentByID: pass.indexById,
                reused: pass.reusedFlatRanges, checking: collecting || _isDebugAssertConfiguration()) { i in
            // Only placement is discontinuous. Preserve style and presence.
            pass.specs[i].layoutAnim = .instant
        } warn: { path, message in
            if collecting { pass.warnings.append(message) }
            #if DEBUG
            Self.diagnose(path, message: message)
            #endif
        }
    }

    func changes<State>(
        old: [Runtime<State>.FlatNode], byID: [NodeId: Int],
        nodes: [Runtime<State>.FlatNode], currentByID: [NodeId: Int],
        reused: [(current: Range<Int>, previous: Range<Int>)], checking: Bool,
        snap: (Int) -> Void, warn: (String, String) -> Void
    ) {
        guard !old.isEmpty, !nodes.isEmpty else { return }
        if nodes.count > counts.count {
            counts.append(contentsOf: repeatElement(Parent(), count: nodes.count - counts.count))
        }
        defer {
            for parent in touched { counts[parent] = Parent() }
            touched.removeAll(keepingCapacity: true)
            absolute.removeAll(keepingCapacity: absolute.capacity <= 128)
        }
        let skip = Self.interiors(reused, old: old, new: nodes)
        walk(old.count, skipping: skip.before) { i in
            guard old[i].key == nil, let before = old[i].ancestorIndex,
                  let parent = currentByID[old[before].nodeId] else { return }
            if counts[parent].before == 0 { touched.append(parent) }
            counts[parent].before += 1
        }
        walk(nodes.count, skipping: skip.after) { i in
            guard nodes[i].key == nil, let parent = nodes[i].ancestorIndex else { return }
            if counts[parent].before == 0 && counts[parent].after == 0 { touched.append(parent) }
            counts[parent].after += 1
            if !checking && nodes[i].el.layout.isAbsolute { absolute.append(i) }
        }
        // Only absolute children can require a snap. Avoid another walk
        // over every in-flow sibling when diagnostics are disabled.
        if !checking {
            for i in absolute {
                guard let parent = nodes[i].ancestorIndex, counts[parent].changed,
                      let o = byID[nodes[i].nodeId], old[o].key == nil,
                      let op = old[o].ancestorIndex, old[op].nodeId == nodes[parent].nodeId,
                      old[o].localRect != nodes[i].localRect else { continue }
                snap(i)
            }
            return
        }
        guard touched.contains(where: { counts[$0].changed }) else { return }
        walk(nodes.count, skipping: skip.after) { i in
            guard nodes[i].key == nil, let parent = nodes[i].ancestorIndex, counts[parent].changed else { return }
            let group = counts[parent]
            counts[parent].ordinal += 1
            guard let o = byID[nodes[i].nodeId], old[o].key == nil,
                  let op = old[o].ancestorIndex, old[op].nodeId == nodes[parent].nodeId else { return }
            if nodes[i].el.layout.isAbsolute, old[o].localRect != nodes[i].localRect {
                snap(i)
            }
            guard !group.warned,
                  group.ordinal < min(group.before, group.after) else { return }
            let oldMask = Self.inputMask(old[o])
            let mask = Self.inputMask(nodes[i])
            guard Self.moved(old[o].localRect, nodes[i].localRect) ||
                    oldMask != mask || old[o].el.role != nodes[i].el.role,
                  oldMask != 0 || mask != 0 || Self.subtreeTakesInput(nodes, i) ||
                    Self.subtreeTakesInput(old, o) else { return }
            counts[parent].warned = true
            let path = nodes[parent].path
            let message = "unkeyed sibling shift under \(String(reflecting: path)) " +
                "(\(group.before) -> \(group.after) unkeyed children, reused \(String(reflecting: nodes[i].path))). " +
                "Inserting or removing earlier unkeyed siblings reassigns their identity. " +
                "Give dynamic siblings .key(...)."
            warn(path, message)
        }
    }
}
