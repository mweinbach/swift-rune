/// Input callbacks observe keyboard state as it was at arrival. A paste,
/// deferred command or blocked file dispatch may outlive several changes.
struct QueuedModifiers: Equatable, Sendable {
    var held: Mods
    var extended: KeyModifierState
}

extension RuntimeInputMachines {
    var queuedModifiers: QueuedModifiers {
        get { QueuedModifiers(held: currentMods, extended: keyModifierState) }
        set {
            currentMods = newValue.held
            keyModifierState = newValue.extended
        }
    }

    /// Advance the live query now even when a paste barrier delays the
    /// corresponding handler. Replay temporarily restores the prior sample.
    mutating func recordBufferedPhysical(_ event: PhysicalInput) {
        switch event {
        case .key(_, let mods, _, _, _, _), .modifiers(let mods): currentMods = mods
        case .focusLost:
            currentMods = .none
            keyModifierState = keyModifierState.clearingHeld()
        }
    }
}
