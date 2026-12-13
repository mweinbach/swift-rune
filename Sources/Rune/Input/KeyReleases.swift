import Foundation

/// Tracks where key releases go (`crates/rune/src/runtime/input/key_releases.rs`).
/// Releases belonging to an IME composition are eaten unheard; others route to the focus
/// where their key went down, even after focus moves away before key-up.
public struct KeyReleases: Sendable {
    public enum Eat: Equatable, Sendable {
        case none
        /// The release of the key that confirmed or cancelled a composition.
        case one
        /// This many non-repeat keys went down while a composition was open.
        case keys(UInt32)
    }

    public struct Held: Equatable, Sendable {
        public var keys: UInt32
        public var focus: String?
    }

    public private(set) var eat: Eat = .none
    public private(set) var held: Held? = nil

    public init() {}

    struct PressModal: Sendable, Equatable {
        let path: String
        let blockedHost: String?
        let confined: Bool
    }

    private struct PressKey: Sendable {
        var physical: PhysicalKeyCode?
        var logical: Key?

        func matches(_ physical: PhysicalKeyCode?, _ logical: Key?) -> Bool {
            if let code = self.physical, let physical { return code == physical }
            return self.logical != nil && self.logical == logical
        }
    }

    private struct HeldKey: Sendable {
        var key: PressKey
        var focus: String?
        var modals: [PressModal]
    }

    private var imeKeys: [PressKey] = []
    private var imeUnkeyed = false
    private var heldKeys: [HeldKey] = []
    var heldCount: Int { heldKeys.count }

    /// Distinguish overlapping releases even when modifiers changed before key-up.
    /// Hardware key codes take priority, with logical keys for synthetic events.
    public mutating func down(
        composing: Bool, imeConsumed: Bool, repeat isRepeat: Bool,
        physical: PhysicalKeyCode?, logical: Key?, focus: () -> String?
    ) {
        down(composing: composing, imeConsumed: imeConsumed, repeat: isRepeat,
             physical: physical, logical: logical, focus: focus, modals: { [] })
    }

    mutating func down(
        composing: Bool, imeConsumed: Bool, repeat isRepeat: Bool,
        physical: PhysicalKeyCode?, logical: Key?, focus: () -> String?, modals: () -> [PressModal]
    ) {
        let key = PressKey(physical: physical, logical: logical)
        if imeConsumed {
            heldKeys.removeAll { $0.key.matches(physical, logical) }
            imeUnkeyed = false
            if let i = imeKeys.firstIndex(where: { $0.matches(physical, logical) }) {
                if imeKeys[i].physical == nil { imeKeys[i].physical = physical }
                if imeKeys[i].logical == nil { imeKeys[i].logical = logical }
            } else if physical != nil || logical != nil {
                imeKeys.append(key)
            } else {
                imeUnkeyed = true
            }
            return
        }
        guard logical != nil, !isRepeat else { return }
        if composing {
            imeKeys.removeAll { $0.matches(physical, logical) }
        } else {
            clearImeEat()
        }
        if let i = heldKeys.firstIndex(where: { $0.key.matches(physical, logical) }) {
            if heldKeys[i].key.physical == nil { heldKeys[i].key.physical = physical }
            heldKeys[i].key.logical = logical
            heldKeys[i].focus = focus()
            heldKeys[i].modals = modals()
        } else {
            heldKeys.append(HeldKey(key: key, focus: focus(), modals: modals()))
        }
    }

    public mutating func clearImeEat() {
        imeKeys.removeAll(keepingCapacity: true)
        imeUnkeyed = false
        eat = .none
    }

    /// A physical handler or platform consumed this release before logical routing.
    public mutating func releaseUnrouted(composing: Bool, physical: PhysicalKeyCode?, logical: Key?) {
        if let i = imeKeys.lastIndex(where: { $0.matches(physical, logical) }) {
            imeKeys.remove(at: i)
        } else if let i = heldKeys.lastIndex(where: { $0.key.matches(physical, logical) }) {
            heldKeys.remove(at: i)
        } else if composing || imeUnkeyed {
            imeUnkeyed = false
        }
    }

    public mutating func eat(composing: Bool, physical: PhysicalKeyCode?, logical: Key?) -> Bool {
        if let i = imeKeys.lastIndex(where: { $0.matches(physical, logical) }) {
            imeKeys.remove(at: i)
            return true
        }
        if heldKeys.contains(where: { $0.key.matches(physical, logical) }) { return false }
        if composing || imeUnkeyed {
            imeUnkeyed = false
            return true
        }
        return false
    }

    public mutating func route(physical: PhysicalKeyCode?, logical: Key?) -> String? {
        routeOrigin(physical: physical, logical: logical)?.focus
    }

    mutating func routeOrigin(physical: PhysicalKeyCode?, logical: Key?) -> (focus: String?, modals: [PressModal])? {
        guard let index = heldKeys.lastIndex(where: { $0.key.matches(physical, logical) }) else { return nil }
        let entry = heldKeys.remove(at: index)
        return (entry.focus, entry.modals)
    }

    // The original anonymous press API remains available for hosts without key identity.

    /// A non-modifier key went down while composing or not; `focus` provides the current focus path.
    public mutating func down(composing: Bool, repeat isRepeat: Bool, focus: () -> String?) {
        if composing {
            switch (eat, isRepeat) {
            case (.keys(let n), false):
                eat = .keys(n &+ 1)
            case (_, false):
                eat = .keys(1)
            case (.none, true):
                eat = .one
            case (_, true):
                break
            }
        } else if !isRepeat {
            eat = .none
            let nextKeys: UInt32 = (held?.keys ?? 0) &+ 1
            held = Held(keys: nextKeys, focus: focus())
        }
    }

    /// An IME consumed a key event: its upcoming release should come back unheard once.
    public mutating func imeTookKey() {
        if imeKeys.isEmpty { imeUnkeyed = true }
        if eat == .none {
            eat = .one
        }
    }

    /// A key came up while composing with no logical release to dispatch.
    /// Keeps `.one` reserved for the key that eventually ends the composition.
    public mutating func composingRelease() {
        if case .keys(let n) = eat {
            eat = n > 1 ? .keys(n - 1) : .one
        }
    }

    /// Returns `true` if the input method consumes this release.
    public mutating func eat(composing: Bool) -> Bool {
        if composing {
            composingRelease()
            return true
        }
        switch eat {
        case .keys(let n):
            eat = n > 1 ? .keys(n - 1) : .none
            return true
        case .one:
            eat = .none
            return true
        case .none:
            return false
        }
    }

    /// Returns the focus path where the matching press occurred, decrementing the held counter.
    public mutating func route() -> String? {
        guard var current = held else { return nil }
        let path = current.focus
        if current.keys > 1 {
            current.keys -= 1
            held = current
        } else {
            held = nil
        }
        return path
    }

    /// Window lost keyboard focus: forgets all held keys and composition release guards.
    public mutating func lost() {
        self = KeyReleases()
    }
}

extension Runtime {
    internal var isAnyImeComposing: Bool {
        if inputMachines.appIme.isComposing {
            return true
        }
        if let fp = focusedPath,
           let idx = currentNodeIndex(fp),
           let lens = flatNodes[idx].el.handlers.activeEditLens(in: state) {
            return lens.get(state).preedit != nil
        }
        return false
    }
}
