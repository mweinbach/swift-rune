// crates/rune/src/input/press_activation.rs and el/tx/press.rs

/// Whether the mouse button that started a gesture also brought its window forward.
public enum PressActivation: Equatable, Sendable {
    case ordinary
    case activating
    /// Focus just arrived and the platform could not identify its cause.
    case unknown
}

enum WindowFocusActivation: Equatable {
    case unfocused, justFocused, focused

    mutating func onFocus(_ focused: Bool) {
        if !focused { self = .unfocused }
        else if self == .unfocused { self = .justFocused }
    }

    mutating func onMousePress(_ platform: PressActivation) -> PressActivation {
        switch self {
        case .unfocused: return .activating
        case .justFocused:
            self = .focused
            return platform
        case .focused: return platform == .activating ? .activating : .ordinary
        }
    }
}

struct PressActivations {
    @TaskLocal static var platform: PressActivation = .unknown
    var focus = WindowFocusActivation.unfocused
    private var held: [PointerButton: PressActivation] = [:]

    mutating func begin(_ button: PointerButton, mouse: Bool, nonactivating: Bool) {
        guard mouse else {
            held.removeValue(forKey: button)
            return
        }
        held[button] = nonactivating ? .ordinary : focus.onMousePress(Self.platform)
    }

    func held(_ button: PointerButton) -> PressActivation? { held[button] }
    mutating func end(_ button: PointerButton) { held.removeValue(forKey: button) }
    mutating func cancel() { held.removeAll(keepingCapacity: true) }
}

extension Tx {
    /// Available throughout a mouse press, including a drag's repeats and
    /// cancellation. Non-mouse input, background updates and timers return nil.
    public func pressActivation() -> PressActivation? { pressActivationValue }
}

extension Runtime {
    /// Only press-generated handlers inherit the classification. Other handlers
    /// can run synchronously while a button is held and must never see it.
    func makePressTx(
        at now: Double, button: PointerButton, mods: Mods? = nil, source: Int? = nil
    ) -> Tx {
        var tx = makeTx(at: now, button: button, mods: mods, source: source)
        tx.pressActivationValue = pressActivations.held(button)
        return tx
    }
}

extension El {
    /// Handle additional mouse buttons when no press, drag or link owns them.
    /// Return false to keep bubbling through the hit element's ancestors.
    public func onButton(_ handler: @escaping (inout State, PointerButton, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onButton = handler
        return copy
    }
}
