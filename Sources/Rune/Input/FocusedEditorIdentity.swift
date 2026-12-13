/// An immutable stamp shared by copies of a focused value. It has no reference
/// to the document, its history or the caller's state. A new request after a
/// blur gets a fresh stamp, even when its path and contents are unchanged.
internal final class EditorFocusIdentity: Sendable {}

internal struct EditorFocusRequest {
    let index: Int
    let identity: EditorFocusIdentity
}

/// Remember only editors which disappeared while focused. Accessing the old
/// binding here could read an array element that no longer exists. Weak
/// references allow an application to drop outstanding editors immediately.
internal struct EditorFocusMemory {
    private struct Detached {
        weak var identity: EditorFocusIdentity?
        var seen = false
    }

    weak var active: EditorFocusIdentity?
    private var detached: [Detached] = []

    var hasDetached: Bool { !detached.isEmpty }

    mutating func recordUnmount() {
        guard let active, !detached.contains(where: { $0.identity === active }) else { return }
        detached.append(Detached(identity: active))
    }

    mutating func isReturning(_ identity: EditorFocusIdentity) -> Bool {
        guard let index = detached.firstIndex(where: { $0.identity === identity }) else {
            return active === identity
        }
        // Wait for the end of the pass before pruning. Several views can
        // present the same editor, including a row in a virtual list.
        detached[index].seen = true
        return true
    }

    mutating func finish() {
        guard !detached.isEmpty else { return }
        detached.removeAll { $0.seen || $0.identity == nil }
    }
}
