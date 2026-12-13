public extension El {
    /// Keep updates from this subtree local to the active window. Passing false
    /// opts back into shared invalidation under a local-only parent.
    func localOnly(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.runtimeExtras["windowLocalOnly"] = enabled
        return copy
    }

    internal var localOnlyOverride: Bool? { runtimeExtras["windowLocalOnly"] as? Bool }
}

/// The transaction owns this record. The peer holds a weak reference so a
/// discarded transaction cannot affect subsequent direct app-state mutations.
internal final class SharedMutation<State> {
    weak var peer: SharedStatePeer<State>?
    private weak var previous: SharedMutation?
    private let nodeLocal: Bool
    var wroteState = false
    var sharedRead = false

    init(_ peer: SharedStatePeer<State>, nodeLocal: Bool) {
        self.peer = peer
        self.previous = peer.currentMutation
        self.nodeLocal = nodeLocal
        peer.currentMutation = self
    }

    func finish(changed: Bool, staysLocal: Bool) {
        guard let peer else { return }
        self.peer = nil
        if peer.currentMutation === self { peer.currentMutation = previous }
        if sharedRead || (wroteState && changed && !nodeLocal && !staysLocal) {
            // Window hooks temporarily swap model fields. Wait until the leave
            // hook publishes the restored value before running sibling selectors.
            if let runtime = peer.runtime, runtime.webRedraw != nil,
               runtime.turnHooks != nil, runtime.turnDepth > 0 {
                runtime.turnNeedsNotification = true
            } else {
                peer.shared.notifyOthers(from: peer)
            }
        }
    }
}

extension Runtime {
    /// Resolve the nearest explicit override, including false. The path variant
    /// can also identify an input in an unmounted virtual row.
    internal func isNodeLocalOnly(_ index: Int?) -> Bool {
        var current = index
        while let i = current, flatNodes.indices.contains(i) {
            let node = flatNodes[i]
            if let value = node.el.localOnlyOverride { return value }
            current = node.parentIndex
        }
        return false
    }

    internal func pathLocalOnly(_ path: String?) -> Bool {
        guard let path else { return false }
        if let index = nodeByPath[path] { return isNodeLocalOnly(index) }
        if let local = virtualInputs[path]?.el.localOnlyOverride { return local }
        // Find the live owner of an unmounted row. Use a full segment match
        // so sibling prefixes cannot accidentally inherit one another.
        var owner = path[...]
        while let cut = owner.lastIndex(of: "/") {
            owner = owner[..<cut]
            if let index = nodeByPath[String(owner)] { return isNodeLocalOnly(index) }
        }
        return false
    }

    internal func attachSharedMutation(_ tx: inout Tx, source: Int?, sourcePath: String?) {
        guard let peer = sharedStateLink as? SharedStatePeer<State> else { return }
        let local = source == nil ? pathLocalOnly(sourcePath) : isNodeLocalOnly(source)
        tx.runtimeActions["sharedMutation"] = SharedMutation(peer, nodeLocal: local)
    }

    internal func sharedMutation(_ tx: Tx) -> SharedMutation<State>? {
        tx.runtimeActions["sharedMutation"] as? SharedMutation<State>
    }

    /// Field navigation and edits can write through a lens before creating
    /// their notification transaction. Keep those writes scoped as well.
    internal func writeEdit(
        _ edit: TextEdit, through lens: ElementHandlers<State>.EditLens,
        source: Int? = nil, path: String? = nil
    ) {
        guard let peer = sharedStateLink as? SharedStatePeer<State>,
              (source != nil ? isNodeLocalOnly(source) : pathLocalOnly(path ?? focusedPath)) else {
            lens.set(&turnState, edit)
            return
        }
        let saved = peer.localWrite
        peer.localWrite = true
        defer { peer.localWrite = saved }
        lens.set(&turnState, edit)
    }
}
