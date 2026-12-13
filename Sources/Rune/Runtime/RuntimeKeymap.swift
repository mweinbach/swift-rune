// crates/rune/src/{app/keymap,runtime/api/keymap,runtime/input/keymap}.rs

extension App {
    /// Bind shortcuts after capture, active key layers and preview handlers,
    /// and before regular key handlers or default text editing.
    public func keymap(_ map: Keymap) -> Self {
        var copy = self
        copy.initialKeymap = map
        return copy
    }
}

extension AppWindowSpec {
    public func keymap(_ map: Keymap) -> Self {
        var copy = self
        copy.initialKeymap = map
        return copy
    }
}

extension SharedWindowSpec {
    public func keymap(_ map: Keymap) -> Self {
        var copy = self
        copy.initialKeymap = map
        return copy
    }
}

/// Commands share the sendKey queue. This keeps the key-before-command
/// order within a transaction and FIFO order across separate transactions.
internal enum QueuedRuntimeKey {
    case key(KeyEvent)
    case command(String)
}

/// Identifies a handler that declined one physical event. The same action
/// may still be handled higher in the chain, including in another scope.
struct KeymapAttempt: Hashable {
    let node: NodeId
    let action: String
}

final class KeymapRuntime {
    let signal = KeymapReadSignal()
    var map: Keymap?
    var machine = ChordMachine()
    var hasWindowFallback = false
    var pendingDispatch: ActionScope = .focusLocal
    var pendingFirstTried = Set<KeymapAttempt>()
    var treeHasKeymap = false
    var focusGeneration: UInt64 = 0
    var fallback: KeyFallback?

    var engaged: Bool { map != nil || treeHasKeymap || machine.isPending }
    var routing: Bool { map?.isEmpty == false || machine.isPending }
}

extension Runtime {
    @discardableResult
    public func withKeymap(_ map: Keymap) -> Self {
        setKeymap(map)
        return self
    }

    public func setKeymap(_ map: Keymap) { replaceKeymap(map) }
    public func clearKeymap() { replaceKeymap(nil) }
    public func keymap() -> Keymap? { keymapState.map }
    public func pendingKeySequence() -> KeySequence? { keymapState.machine.pendingSequence }

    private func replaceKeymap(_ map: Keymap?) {
        cancelPendingKeySequence()
        guard map != keymapState.map else { return }
        keymapState.map = map
        keymapState.hasWindowFallback = map?.hasWindowFallback ?? false
        refreshKeymapSnapshot()
    }

    @discardableResult
    public func cancelPendingKeySequence() -> Bool {
        guard keymapState.machine.isPending else { return false }
        _ = advanceChord(.cancel)
        return true
    }

    public func activeKeyContext() -> KeyContext {
        guard keymapState.treeHasKeymap else { return KeyContext() }
        return resolvedKeyContexts(keymapFocusChain()).resolved
    }

    public func isActionAvailable(_ id: String) -> Bool {
        guard !id.isEmpty, keymapState.treeHasKeymap else { return false }
        return keymapFocusChain().contains { index in
            let el = flatNodes[index].el
            return !isNodeDisabled(index) && el.handlers.keymap?.handler(for: id) != nil
        }
    }

    public func canDispatchAction<A: Action>(_ action: A.Type) -> Bool { isActionAvailable(A.id) }

    func activeKeymapLayer() -> Int? {
        guard let layer = activeKeyLayer(), focusInsideLayer(layer) else { return nil }
        return layer
    }

    /// The focused leaf first. An unmounted virtual text field still inherits
    /// context from the nearest mounted ancestor of its saved path.
    func keymapFocusChain(_ scope: ActionScope = .focusLocal) -> [Int] {
        guard !flatNodes.isEmpty else { return [] }
        let layer = activeKeymapLayer()
        var current: Int?
        if let path = focusedPath, let index = currentNodeIndex(path) {
            current = index
        } else if let path = focusedPath, virtualInputs[path] != nil {
            var ancestor = path[...]
            while let slash = ancestor.lastIndex(of: "/") {
                ancestor = ancestor[..<slash]
                if let index = currentNodeIndex(String(ancestor)) {
                    current = index
                    break
                }
            }
        } else {
            current = activeModalPath.flatMap(currentNodeIndex) ?? playgroundAppRootNodeIndex()
        }

        var chain: [Int] = []
        if scope == .windowFallback {
            // Modal blocking marks a parent effectively inert. Authored
            // inertness and an exiting subtree still stop window dispatch.
            let root = playgroundAppRootNodeIndex()
            while let index = current, flatNodes.indices.contains(index),
                  !flatNodes[index].el.isInert, !subtreeExiting(index), !chain.contains(index) {
                chain.append(index)
                if index == root { break }
                current = flatNodes[index].parentIndex
            }
            if flatNodes.indices.contains(root), !flatNodes[root].el.isInert,
               !subtreeExiting(root), !chain.contains(root) { chain.append(root) }
            return chain
        }
        while let index = current, flatNodes.indices.contains(index),
              hoverAllowed(index), !subtreeExiting(index),
              layer.map({ nodeInsideLayer(index, $0) }) ?? true, !chain.contains(index) {
            chain.append(index)
            current = flatNodes[index].parentIndex
        }
        return chain
    }

    func resolvedKeyContexts(_ indices: [Int]) -> (resolved: KeyContext, rootToLeaf: [KeyContext]) {
        let contexts = indices.compactMap { flatNodes[$0].el.handlers.keymap?.context }.filter { !$0.isEmpty }
        return (KeyContext.resolve(contexts), Array(contexts.reversed()))
    }

    func currentKeymapScope(_ context: KeyContext) -> PendingScope {
        PendingScope(focusGeneration: keymapState.focusGeneration, focusPath: focusedPath,
                     layerPath: activeKeymapLayer().map { flatNodes[$0].path },
                     modalTop: activeModalPath, context: context)
    }

    func currentKeymapSnapshot() -> KeymapSnapshot? {
        guard keymapState.engaged else { return nil }
        let chain = keymapFocusChain()
        let (context, layers) = resolvedKeyContexts(chain)
        var available: Set<String> = []
        for index in chain {
            let el = flatNodes[index].el
            guard !isNodeDisabled(index), let spec = el.handlers.keymap else { continue }
            for action in spec.actions { available.insert(action.id) }
        }
        return KeymapSnapshot(context: context, chain: layers, available: available,
                              pending: pendingKeySequence(), keymap: keymapState.map, platform: keyPlatform)
    }

    func keymapFocusChanged() {
        keymapState.focusGeneration &+= 1
        cancelPendingKeySequence()
        if keymapState.engaged && keymapState.signal.context.observed(in: memo) {
            refreshKeymapSnapshot()
        }
    }

    /// Installing actions during the first view can change that view's own
    /// shortcut labels. Only readers need the follow-up measurement.
    @discardableResult
    func refreshKeymapSnapshot(afterCommit: Bool = false) -> Bool {
        if afterCommit {
            keymapState.treeHasKeymap = layoutObservers.hasTreeKeymap
        }
        let signal = keymapState.signal
        let previous = signal.snapshot
        let next = currentKeymapSnapshot()
        signal.snapshot = next
        let sameContext: Bool
        switch (previous, next) {
        case (nil, nil): return false
        case (let a?, let b?): sameContext = a.sameContext(as: b)
        default: sameContext = false
        }
        let contextChanged = !sameContext && signal.context.changed(in: memo)
        let pendingChanged = previous?.pending != next?.pending && signal.pending.changed(in: memo)
        if !afterCommit && (contextChanged || pendingChanged) { markNeedsCommit() }
        return contextChanged || pendingChanged
    }

    func latchKeymap(_ tx: Tx) {
        switch tx.keymapOperation {
        case .set(let map): setKeymap(map)
        case .clear: clearKeymap()
        case nil: break
        }
        if tx.cancelChordRequested { cancelPendingKeySequence() }
        for action in tx.dispatchedActions {
            pendingSentKeys.append((.command(action), inputMachines.queuedModifiers))
            queuedInputArrivals.sentKeys.append(InputTime.arrival())
        }
    }

    func fireKeymapTimeout(at now: Double) {
        guard let due = keymapState.machine.pendingDeadline, now >= due,
              let attempt = keymapState.machine.pendingAttempt else { return }
        let dispatch = keymapState.pendingDispatch
        let firstTried = keymapState.pendingFirstTried
        let context = resolvedKeyContexts(keymapFocusChain(dispatch)).resolved
        let matches = keymapState.machine.pendingScope == currentKeymapScope(context)
        if let flush = advanceChord(.due(attempt: attempt, now: now, scopeMatches: matches)) {
            _ = replayKeymap(flush.keys, exact: flush.exact, scope: dispatch, firstTried: firstTried, at: now)
        }
    }

    @discardableResult
    func advanceChord(_ event: ChordEvent) -> (keys: [BufferedKey], exact: Int?)? {
        var replay: (keys: [BufferedKey], exact: Int?)?
        for effect in keymapState.machine.step(event) {
            switch effect {
            case .wakeAt: break // The host reads the current deadline from the machine.
            case .pendingChanged: refreshKeymapSnapshot()
            case .flush(let keys, let length): replay = (keys, length)
            }
        }
        if !keymapState.machine.isPending {
            keymapState.pendingDispatch = .focusLocal
            keymapState.pendingFirstTried = []
        }
        return replay
    }
}
