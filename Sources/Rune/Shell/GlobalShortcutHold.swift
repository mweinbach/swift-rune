// Press/release tracking for global shortcuts (hold-to-talk) (`shortcuts/hold.rs`, b95c7652a).
//
// Each phase-aware global shortcut moves through an explicit `ShortcutHoldState` machine so stray
// OS auto-repeats never emit duplicate `.pressed` events, orphan releases never emit unmatched
// `.released` events, and unregistering or losing a session while held synthesizes a single clean
// `.released` event.

/// Whether a global shortcut transition is a press or a release (`rune::ShortcutPhase`).
public enum ShortcutPhase: Sendable, Hashable {
    /// The chord was pressed, or the second press of a modifier double-press began.
    case pressed
    /// A held chord (or held second press of a modifier double-press) was released, or
    /// synthesized when a held registration was unregistered or cancelled.
    case released
}

/// Event delivered to a phase-aware global shortcut handler (`rune::GlobalShortcutEvent`).
public struct GlobalShortcutEvent: Sendable, Hashable {
    public var id: UInt32
    public var phase: ShortcutPhase

    public init(id: UInt32, phase: ShortcutPhase) {
        self.id = id
        self.phase = phase
    }
}

/// Whether a registered shortcut is currently held down (`hold.rs::HoldState`).
internal enum ShortcutHoldState: Sendable, Equatable {
    case idle
    case held
}

/// A transition reported for one registered shortcut (`hold.rs::HoldEvent`).
internal enum ShortcutHoldEvent: Sendable, Equatable {
    case press
    case release
    /// Unregistered, torn down, or session lost while possibly held.
    case cancel
}

/// What a transition asks its caller to deliver (`hold.rs::HoldEffect`).
internal enum ShortcutHoldEffect: Sendable, Equatable {
    case emit(ShortcutPhase)
}

/// Steps one shortcut's hold state and returns whether a phase should be emitted (`hold.rs::step`).
internal func stepShortcutHold(_ state: inout ShortcutHoldState, _ event: ShortcutHoldEvent) -> [ShortcutHoldEffect] {
    switch (state, event) {
    case (.idle, .press):
        state = .held
        return [.emit(.pressed)]
    case (.held, .press):
        return []
    case (.held, .release), (.held, .cancel):
        state = .idle
        return [.emit(.released)]
    case (.idle, .release), (.idle, .cancel):
        return []
    }
}

/// Tracks the held state of every active global shortcut on one host (`hold.rs::HoldTracker`).
/// Not thread-safe on its own; `ShortcutDelivery` guards it with a lock.
internal struct ShortcutHoldTracker: Sendable {
    private var states: [UInt32: ShortcutHoldState] = [:]

    init() {}

    /// Applies a backend phase transition for `id` and returns the phase to deliver, if any.
    mutating func transition(_ id: UInt32, _ phase: ShortcutPhase) -> ShortcutPhase? {
        apply(id, phase == .pressed ? .press : .release)
    }

    /// Cancels `id` (e.g. on unregister), returning `.released` iff it was held and removing its entry.
    mutating func cancel(_ id: UInt32) -> ShortcutPhase? {
        var state = states.removeValue(forKey: id) ?? .idle
        return Self.firstEmitted(stepShortcutHold(&state, .cancel))
    }

    /// True while `id` is held (test introspection).
    func isHeld(_ id: UInt32) -> Bool { states[id] == .held }

    private mutating func apply(_ id: UInt32, _ event: ShortcutHoldEvent) -> ShortcutPhase? {
        var state = states[id] ?? .idle
        let emitted = Self.firstEmitted(stepShortcutHold(&state, event))
        switch state {
        case .held: states[id] = state
        case .idle: states.removeValue(forKey: id)
        }
        return emitted
    }

    private static func firstEmitted(_ effects: [ShortcutHoldEffect]) -> ShortcutPhase? {
        guard case .emit(let phase)? = effects.first else { return nil }
        return phase
    }
}
