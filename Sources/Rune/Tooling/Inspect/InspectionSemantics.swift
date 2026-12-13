#if !os(WASI)
import Foundation

private extension Runecap.SemanticNode {
    var wireObject: InspectionObject {
        var metadata: InspectionObject = ["b": flags.bits.rawValue]
        metadata["exp"] = flags.expanded
        metadata["lvl"] = flags.level
        var row: InspectionObject = [
            "id": id, "role": role, "o": opacityQ, "f": metadata,
            "r": [rectQ.x, rectQ.y, rectQ.z, rectQ.w],
        ]
        row["p"] = parent
        row["name"] = staticName
        return row
    }

    var estimatedBytes: Int {
        MemoryLayout<Self>.stride + role.utf8.count + (staticName?.utf8.count ?? 0)
    }
}

private extension Runecap.PrivacyPolicy {
    var estimatedBytes: Int {
        guard case .allowlist(let keys) = self else { return MemoryLayout<Self>.stride }
        return keys.reduce(MemoryLayout<Self>.stride) { $0 + MemoryLayout<String>.stride + $1.utf8.count }
    }
}

/// Per-window history, owned by the UI thread. Raw NodeIds stay local.
/// Two independently bounded queues share a memory cap and retain at least
/// the newest snapshot so a connected client can always resolve its ids.
final class InspectionSemantics {
    typealias Policy = Runecap.PrivacyPolicy
    typealias Snapshot = Runecap.SemanticSnapshot
    typealias Delta = Runecap.SemanticDelta
    static let maxSnapshots = 32
    static let maxDeltas = 32
    static let maxBytes = 2 * 1024 * 1024

    private struct Entry<Value> {
        let value: Value
        let policy: Policy
        let bytes: Int
    }
    private var history: [Entry<Snapshot>] = []
    private var deltas: [Entry<Delta>] = []
    private var nodeIDs: [UInt32: UInt64] = [:]
    private var revision: UInt64?
    private(set) var ids = CaptureIDTable()
    private(set) var historyBytes = 0
    var historyCount: Int { history.count }
    var retainedBytes: Int {
        historyBytes + nodeIDs.capacity * (MemoryLayout<(UInt32, UInt64)>.stride + 4) + ids.approximateBytes
    }

    @discardableResult
    func observe<State>(_ runtime: Runtime<State>, policy: Policy) -> Snapshot {
        let snapshot = Runecap.snapshotSemantic(runtime, ids: &ids, policy: policy).snapshot
        revision = snapshot.revision
        nodeIDs.removeAll(keepingCapacity: true)
        for (node, element) in zip(snapshot.nodes, runtime.elements()) {
            if let index = runtime.captureNodeIndex(element.path) {
                nodeIDs[node.id] = runtime.flatNodes[index].nodeId.rawValue
            }
        }
        var bytes = MemoryLayout<Entry<Snapshot>>.stride + policy.estimatedBytes
        for node in snapshot.nodes { bytes += node.estimatedBytes }
        let next = Entry(value: snapshot, policy: policy, bytes: bytes)
        if let last = history.last, last.value.revision == snapshot.revision, last.policy == policy {
            historyBytes -= history.removeLast().bytes
        } else if let previous = history.last(where: {
            $0.value.revision != snapshot.revision && $0.policy == policy
        }) {
            let delta = previous.value.diff(to: snapshot)
            if !delta.added.isEmpty || !delta.updated.isEmpty || !delta.removed.isEmpty {
                var size = MemoryLayout<Entry<Delta>>.stride + policy.estimatedBytes
                size += delta.removed.count * MemoryLayout<UInt32>.stride
                for node in delta.added { size += node.estimatedBytes }
                for update in delta.updated {
                    size += update.node.estimatedBytes
                    for field in update.changedFields { size += MemoryLayout<String>.stride + field.utf8.count }
                }
                historyBytes += size
                deltas.append(.init(value: delta, policy: policy, bytes: size))
            }
        }
        history.append(next)
        historyBytes += bytes
        enforceLimits()
        return snapshot
    }

    private func enforceLimits() {
        var evicted = false
        while deltas.count > Self.maxDeltas { historyBytes -= deltas.removeFirst().bytes; evicted = true }
        while history.count > Self.maxSnapshots { historyBytes -= history.removeFirst().bytes; evicted = true }
        while historyBytes > Self.maxBytes {
            if !deltas.isEmpty { historyBytes -= deltas.removeFirst().bytes }
            else if history.count > 1 { historyBytes -= history.removeFirst().bytes }
            else { break }
            evicted = true
        }
        if evicted { prune() }
    }

    private func prune() {
        var keep = Set(nodeIDs.keys)
        for item in history { keep.formUnion(item.value.nodes.lazy.map(\.id)) }
        for item in deltas {
            keep.formUnion(item.value.added.lazy.map(\.id))
            keep.formUnion(item.value.updated.lazy.map(\.node.id))
            keep.formUnion(item.value.removed)
        }
        ids.retainIDs(keep)
    }

    func trimIdle() {
        history = history.last.map { [$0] } ?? []
        historyBytes = history.last?.bytes ?? 0
        deltas.removeAll()
        if nodeIDs.capacity > 256 && nodeIDs.count * 4 <= nodeIDs.capacity {
            nodeIDs = Dictionary(uniqueKeysWithValues: nodeIDs.map { ($0.key, $0.value) })
        }
        prune()
    }

    func tree<State>(_ runtime: Runtime<State>, window: String, frame: UInt64, idle: Bool, time: Double) -> InspectionObject {
        let current = observe(runtime, policy: .strict)
        // Match the --tree metadata without running application export hooks
        // while servicing an inspector request.
        var tree = runtime.enrichedTreeJSON(realTime: time, applyHook: false)
        if var elements = tree["elements"] as? [InspectionObject] {
            for index in elements.indices {
                let path = elements[index]["path"] as? String ?? ""
                if elements[index]["secure"] as? Bool == true || runtime.elementIsSecure(path) {
                    for key in ["text", "label", "help", "selected", "a11yValue", "description", "selection",
                                "value", "caret", "textSize", "baseline", "textCut"] {
                        elements[index][key] = nil
                    }
                }
            }
            tree["elements"] = elements
        }
        return ["frame": frame, "revision": current.revision, "window": window, "idle": idle, "tree": tree]
    }

    func diff<State>(_ runtime: Runtime<State>, window: String, frame: UInt64, idle: Bool,
                     since: UInt64?, allowKeys: [String]) -> InspectionObject {
        let policy: Policy = allowKeys.isEmpty ? .strict : .allowlist(keys: allowKeys)
        let base = since.flatMap { rev in
            history.last { $0.value.revision == rev && $0.policy == policy }?.value
        }
        let current = observe(runtime, policy: policy)
        var object: InspectionObject = [
            "window": window, "frame": frame, "idle": idle, "privacyMode": policy.mode,
            "baseRevision": since as Any, "revision": current.revision, "full": base == nil,
        ]
        if let base {
            let delta = base.diff(to: current)
            object["added"] = delta.added.map(\.wireObject)
            object["removed"] = delta.removed
            object["updated"] = delta.updated.map { update -> InspectionObject in
                ["node": update.node.wireObject, "changedFields": update.changedFields]
            }
        } else {
            object["reason"] = since == nil ? "no_base_requested" : "base_evicted_or_unknown"
            object["nodes"] = current.nodes.map(\.wireObject)
            for key in ["added", "updated", "removed"] { object[key] = [InspectionObject]() }
        }
        return object
    }

    func capture<State>(_ runtime: Runtime<State>, window: String, frame: UInt64, options: Runecap.Options,
                        surface: Runecap.SurfaceCounts?) -> Runecap {
        var options = options
        options.windowLabel = options.privacy.isStrict ? nil : window
        let scrubbed = deltas.map { $0.value.sanitized(from: $0.policy, to: options.privacy, secure: []) }
        return Runecap.prepare(runtime, clip: runtime.rewindRecorder?.snapshotClip(), recorder: nil, seedIDs: ids,
                               extraDeltas: scrubbed, surfaceCounts: surface, presentedFrame: frame, options: options)
    }

    func dispatch<State>(_ action: InspectionAction, to runtime: Runtime<State>, at time: Double) throws {
        let current = runtime.commitCount
        guard current == action.revision else {
            throw InspectionFailure("stale tree revision: action requested revision \(action.revision), current revision is \(current)",
                                    code: .staleRevision)
        }
        guard !runtime.hasPendingCommit && !runtime.hasPendingActions else {
            throw InspectionFailure("stale tree revision: pending changes at revision \(current), await the next frame and query the tree",
                                    code: .staleRevision)
        }
        let path: String
        switch action.target {
        case .nodeID(let id):
            guard revision == current, let nodeID = nodeIDs[id] else {
                throw InspectionFailure("capture nodeId \(id) is not present at revision \(current), query tree or tree.diff first",
                                        code: .actionRejected)
            }
            guard let node = runtime.flatNodes.first(where: { $0.nodeId.rawValue == nodeID }),
                  let index = runtime.captureNodeIndex(node.path),
                  runtime.flatNodes[index].nodeId == node.nodeId else {
                throw InspectionFailure("capture nodeId \(id) is no longer mounted", code: .actionRejected)
            }
            path = node.path
        case .key(let key):
            guard let element = runtime.element(byKey: key), !element.exiting,
                  runtime.captureNodeIndex(element.path) != nil else {
                throw InspectionFailure("live element key \(key.debugDescription) not found at revision \(current)", code: .actionRejected)
            }
            path = element.path
        }

        let accepted: Bool
        switch action.kind {
        case .custom:
            guard let id = action.customID, !id.isEmpty else {
                throw InspectionFailure("custom action requires a non-empty customId", code: .actionRejected)
            }
            accepted = runtime.accessibilityCustomAction(path, name: id, at: time)
        default:
            let native: AccessibilityAction
            switch action.kind {
            case .click: native = .press
            case .focus: native = .focus
            case .expand: native = .expand
            case .collapse: native = .collapse
            case .increment: native = .increment
            case .decrement: native = .decrement
            case .scrollIntoView: native = .scrollIntoView
            case .contextMenu: native = .showContextMenu
            case .custom: return
            }
            accepted = runtime.accessibilityAction(path, native, at: time)
        }
        if !accepted {
            throw InspectionFailure("target declined action \(action.kind.rawValue) at revision \(current)", code: .actionRejected)
        }
    }
}
#endif
