import Foundation

// MARK: - Pending Dead-Key / Compose Cancellation State Machine (`crates/rune/src/input/dead_key.rs`)

/// Pending dead-key / compose cancellation phase for one host window or overlay.
public enum DeadKeyState: Sendable, Equatable {
    /// No dead-key sequence is pending.
    case idle
    /// A dead key (or Compose / Multi_key) is pending and awaiting a follow-up key.
    case pending
    /// An Escape press cancelled a pending dead key; swallow its auto-repeats and matching release.
    case swallowingEscape
}

/// Classified keyboard or lifecycle input for `DeadKeyMachine.step`.
public enum DeadKeyEvent: Sendable, Equatable {
    case deadKeyPress
    case modifierPress
    case escapePress(repeat: Bool)
    case escapeRelease
    case otherPress(repeat: Bool)
    case otherRelease
    case reset
}

/// Decision emitted by `DeadKeyMachine.step`.
public enum DeadKeyEffect: Sendable, Equatable {
    case swallowEscape
}

/// Deterministic state machine mirroring `crates/rune/src/input/dead_key.rs` (#2843 / #2920):
/// swallows an `Escape` press (plus auto-repeats and matching release) that cancels a pending
/// dead-key / XKB compose sequence so no orphan Escape reaches app key handlers.
public struct DeadKeyMachine: Sendable, Equatable {
    public private(set) var state: DeadKeyState = .idle

    public init(state: DeadKeyState = .idle) {
        self.state = state
    }

    /// Advances the machine and returns `.swallowEscape` when the Escape event should be suppressed.
    @discardableResult
    public mutating func step(_ event: DeadKeyEvent) -> DeadKeyEffect? {
        switch (state, event) {
        case (_, .reset):
            state = .idle
            return nil
        case (.idle, .deadKeyPress):
            state = .pending
            return nil
        case (.idle, _):
            return nil
        case (.pending, .deadKeyPress), (.pending, .modifierPress), (.pending, .otherRelease), (.pending, .escapeRelease):
            return nil
        case (.pending, .escapePress):
            state = .swallowingEscape
            return .swallowEscape
        case (.pending, .otherPress(let isRepeat)):
            if !isRepeat {
                state = .idle
            }
            return nil
        case (.swallowingEscape, .escapePress(repeat: true)):
            return .swallowEscape
        case (.swallowingEscape, .escapeRelease):
            state = .idle
            return .swallowEscape
        case (.swallowingEscape, .deadKeyPress):
            state = .pending
            return nil
        case (.swallowingEscape, .modifierPress), (.swallowingEscape, .otherRelease):
            return nil
        case (.swallowingEscape, .escapePress(repeat: false)), (.swallowingEscape, .otherPress):
            state = .idle
            return nil
        }
    }
}
