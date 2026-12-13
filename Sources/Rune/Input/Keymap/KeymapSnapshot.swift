// crates/rune/src/{el/tx,runtime/cx}/keymap.rs

/// Immutable for one view or transaction, including during nested action delivery.
final class KeymapSnapshot {
    let context: KeyContext
    let chain: [KeyContext]
    let available: Set<String>
    let pending: KeySequence?
    let keymap: Keymap?
    let platform: KeyPlatform

    init(
        context: KeyContext, chain: [KeyContext], available: Set<String>, pending: KeySequence?,
        keymap: Keymap?, platform: KeyPlatform
    ) {
        self.context = context
        self.chain = chain
        self.available = available
        self.pending = pending
        self.keymap = keymap
        self.platform = platform
    }

    func sameContext(as other: KeymapSnapshot) -> Bool {
        context == other.context && chain == other.chain && available == other.available
            && keymap == other.keymap && platform == other.platform
    }

    func shortcutLabel(_ id: String) -> String? {
        keymap?.shortcutLabel(id, context: context, rootToLeaf: chain, on: platform)
    }
}

enum KeymapOperation { case set(Keymap), clear }

extension Tx {
    public mutating func setKeymap(_ keymap: Keymap) { keymapOperation = .set(keymap) }
    public mutating func clearKeymap() { keymapOperation = .clear }
    public mutating func cancelPendingKeySequence() { cancelChordRequested = true }
    public mutating func dispatchAction(_ id: String) {
        if !id.isEmpty { dispatchedActions.append(id) }
    }

    public mutating func dispatchAction<A: Action>(_ action: A.Type) { dispatchAction(A.id) }
    public func isActionAvailable(_ id: String) -> Bool { keymapSnapshot?.available.contains(id) == true }
    public func canDispatchAction<A: Action>(_ action: A.Type) -> Bool { isActionAvailable(A.id) }
    public func pendingKeySequence() -> KeySequence? { keymapSnapshot?.pending }
    public func hasKeyContext(_ tag: String) -> Bool { keymapSnapshot?.context.hasTag(tag) == true }
    public func keyContextValue(_ key: String) -> String? { keymapSnapshot?.context.get(key) }
    public func activeKeyContext() -> KeyContext { keymapSnapshot?.context ?? KeyContext() }
    public func shortcutLabel(_ action: String) -> String? { keymapSnapshot?.shortcutLabel(action) }
    public func keyFallback() -> KeyFallback? { keyFallbackValue }
}

/// Cx tracks label/context changes separately from pending-stroke changes.
/// This also covers cached subtrees rebuilt independently of their parents.
final class KeymapReadSignal {
    var snapshot: KeymapSnapshot?
    let context = ViewReadDependency()
    let pending = ViewReadDependency()
}

extension Cx {
    private var activeKeymap: KeymapSnapshot? {
        envState.keymap?.context.record()
        return envState.keymap?.snapshot
    }

    public func isActionAvailable(_ id: String) -> Bool { activeKeymap?.available.contains(id) == true }
    public func canDispatchAction<A: Action>(_ action: A.Type) -> Bool { isActionAvailable(A.id) }

    public func pendingKeySequence() -> KeySequence? {
        envState.keymap?.pending.record()
        return envState.keymap?.snapshot?.pending
    }

    public func hasKeyContext(_ tag: String) -> Bool { activeKeymap?.context.hasTag(tag) == true }
    public func keyContextValue(_ key: String) -> String? { activeKeymap?.context.get(key) }
    public func activeKeyContext() -> KeyContext { activeKeymap?.context ?? KeyContext() }
    public func shortcutLabel(_ action: String) -> String? { activeKeymap?.shortcutLabel(action) }
}
