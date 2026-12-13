// crates/rune/src/runtime/motion/landed.rs
import Foundation
import RuneMotion

/// Only allocated while the runtime is collecting a trace. Authored motion
/// traits and the trace's property bits use separate numeric namespaces.
final class TraceLandings {
    static let presence = TraceIntent.transition | TraceIntent.opacity
    static let geometry = TraceIntent.position | TraceIntent.size

    var commit: String?
    var launches: [LaunchTraceRecord] = []
    private(set) var nodes: [NodeId: UInt32] = [:]
    private(set) var gone: [String: UInt32] = [:]
    private var pending: [NodeId] = []
    var unseen: Set<NodeId> = []
    struct Inherited {
        var declared: UInt32 = 0
        var landed: UInt32 = 0
    }

    func beginFrame() {
        nodes.removeAll(keepingCapacity: true)
        gone.removeAll(keepingCapacity: true)
    }

    func note(_ node: NodeId, _ intents: UInt32) {
        if intents != 0 { nodes[node, default: 0] |= intents }
    }

    func noteGone(_ path: String) { gone[path, default: 0] |= Self.presence }

    // Entrances landed by the previous paint become visible on this build.
    func nextBuild(_ id: NodeId) { pending.append(id) }
    func flushPending() {
        for id in pending { note(id, Self.presence) }
        pending.removeAll(keepingCapacity: true)
    }

    func noteCommit(_ kind: TxCommit) {
        switch kind {
        case .settleKeepScroll: commit = "settle-keep-scroll"
        case .settleAnimated: commit = "settle-animated"
        default: commit = kind.rawValue
        }
    }

    static func declared<State>(_ el: borrowing El<State>) -> UInt32 {
        guard let raw = el.runtimeExtra(MotionGateExtraKey.motionIntent) as? UInt16 else { return 0 }
        let intent = MotionIntent(rawValue: raw)
        var bits: UInt32 = 0
        if intent.contains(.step) { bits |= geometry }
        if intent.contains(.cut) { bits |= presence }
        return bits
    }
}

struct LaunchTraceRecord {
    var event: String
    var target: String
    var from: MotionRect?
    var clip: MotionRect?
    var start: MotionRect?
    var to: MotionRect?
    var reason: String?
}

extension Runtime {
    /// Called before the scene consumes a new layout. Compare the old animated
    /// values, including an interrupted spring, with this commit's local goals.
    func noteTraceLandings(
        _ trace: TraceLandings,
        specs: [NodeSpec], instantAncestors: [Bool], previous: [FlatNode],
        previousIndex: [NodeId: Int], unseenRemovals: [NodeId]
    ) {
        guard !previous.isEmpty else { return }
        var instant = [Bool](repeating: false, count: previous.count)
        var declared = [Bool](repeating: false, count: previous.count)
        let unseen = Set(unseenRemovals)
        for node in previous {
            let parent = node.ancestorIndex
            let inherited = !node.el.hasAnimatedChanges && (parent.map { instant[$0] } ?? false)
            instant[node.index] = inherited || node.el.hasInstantChanges
            declared[node.index] = TraceLandings.declared(node.el) & TraceIntent.transition != 0 ||
                (parent.map { declared[$0] } ?? false)
            if nodeIndexById[node.nodeId] == nil &&
                (inherited || declared[node.index] || unseen.contains(node.nodeId)) {
                trace.noteGone(node.path)
            }
        }

        for node in flatNodes {
            let i = node.index, id = node.nodeId
            let carried = instantAncestors.indices.contains(i) && instantAncestors[i]
            let snap = node.el.hasInstantChanges || carried
            let unseen = trace.unseen.contains(id)
            if previousIndex[id] == nil || scene.isExiting(id) {
                if unseen || (carried && node.el._cold?.enterInInstant != true) {
                    trace.note(id, TraceLandings.presence)
                }
                continue
            }
            guard (snap || unseen), specs.indices.contains(i), specs[i].id == id else { continue }
            let spec = specs[i]
            var bits: UInt32 = 0
            func changed(_ from: Float, _ to: Float) -> Bool { abs(from - to) > 1e-4 }
            if let frame = scene.get(id, Props.FRAME) {
                let parent = node.ancestorIndex.map { specs[$0].rect.origin } ?? .zero
                let snapX = spec.layoutAnim?.x == .instant || spec.layoutAnim == nil
                let snapY = spec.layoutAnim?.y == .instant || spec.layoutAnim == nil
                if (snapX && changed(frame.x, spec.rect.x - parent.x)) ||
                    (snapY && changed(frame.y, spec.rect.y - parent.y)) {
                    bits |= TraceIntent.position
                }
                if (snapX && changed(frame.width, spec.rect.width)) ||
                    (snapY && changed(frame.height, spec.rect.height)) {
                    bits |= TraceIntent.size
                }
            }
            let bindings = node.el.liveBindings
            if let radius = scene.get(id, Props.CORNERS),
               zip(radius.array, spec.corners.array).contains(where: { changed($0, $1) }) {
                bits |= TraceIntent.shape
            }
            if let opacity = scene.get(id, Props.OPACITY), changed(opacity, spec.opacity),
               !bindings.contains(where: { if case .opacity = $0.target { true } else { false } }) {
                bits |= TraceIntent.opacity
            }
            if snap {
                let scale = scene.get(id, Props.SCALE) ?? Vec2(1, 1)
                if changed(scale.x, spec.scale.x) || changed(scale.y, spec.scale.y) {
                    bits |= TraceLandings.geometry
                }
                if node.el.loopingSpec == nil {
                    let offset = scene.get(id, Props.OFFSET) ?? .zero
                    if (changed(offset.x, spec.offset.x) || changed(offset.y, spec.offset.y)) &&
                        !bindings.contains(where: { if case .offset = $0.target { true } else { false } }) {
                        bits |= TraceIntent.position
                    }
                    if changed(scene.get(id, Props.ROTATE) ?? 0, spec.rotate) &&
                        !bindings.contains(where: { if case .rotation = $0.target { true } else { false } }) {
                        bits |= TraceLandings.geometry
                    }
                }
                if changed(scene.get(id, Props.ROTATE_Y) ?? 0, spec.rotateY) &&
                    !bindings.contains(where: { if case .rotateY = $0.target { true } else { false } }) {
                    bits |= TraceLandings.geometry
                }
                if changed(scene.get(id, Props.ROTATE_X) ?? 0, spec.rotateX) &&
                    !bindings.contains(where: { if case .rotateX = $0.target { true } else { false } }) {
                    bits |= TraceLandings.geometry
                }
            }
            trace.note(id, bits)
        }
    }

    /// Propagate authored cuts through the tree. A parent's movement carries
    /// its descendants, while a landed size or radius only affects that node.
    func traceCutIntents() -> [String: UInt32] {
        guard !flatNodes.isEmpty else { return [:] }
        let landed = traceLandings?.nodes ?? [:]
        var inherited = [TraceLandings.Inherited](repeating: .init(), count: flatNodes.count)
        var result: [String: UInt32] = [:]
        for node in flatNodes {
            var ancestors = node.ancestorIndex.map { inherited[$0] } ?? .init()
            ancestors.declared |= TraceLandings.declared(node.el)
            let current = landed[node.nodeId] ?? 0
            var bits = current | ancestors.declared | (ancestors.landed & TraceIntent.position)
            if scene.phase(node.nodeId) != .entering {
                bits |= ancestors.landed & TraceLandings.presence
            }
            if !landed.isEmpty, let key = node.el.anchor?.key {
                var next = flatNodes.firstIndex { selectsElementSelector(key, path: $0.path, key: $0.key) }
                var remaining = flatNodes.count
                while let i = next, remaining > 0 {
                    let owner = flatNodes[i]
                    bits |= (landed[owner.nodeId] ?? 0) & TraceIntent.position
                    if let anchor = owner.el.anchor?.key {
                        next = flatNodes.firstIndex { selectsElementSelector(anchor, path: $0.path, key: $0.key) }
                    } else { next = owner.ancestorIndex }
                    remaining -= 1
                }
            }
            ancestors.landed |= current
            inherited[node.index] = ancestors
            if bits != 0 { result[node.path, default: 0] |= bits }
        }
        return result
    }
}
