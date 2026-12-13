// Modifier chords and passive press observers (rune-edit/src/keys.rs and rune/src/el).

public extension Mods {
    static let shift = Mods(shift: true)
    static let cmd = Mods(cmd: true)
    static let alt = Mods(alt: true)
    static let ctrl = Mods(ctrl: true)
    static let logo = Mods(logo: true)

    var isEmpty: Bool { self == .none }

    func union(_ other: Self) -> Self {
        Self(shift: shift || other.shift, ctrl: ctrl || other.ctrl, alt: alt || other.alt,
             cmd: cmd || other.cmd, logo: logo || other.logo)
    }

    static func | (lhs: Self, rhs: Self) -> Self { lhs.union(rhs) }
    static func |= (lhs: inout Self, rhs: Self) { lhs = lhs.union(rhs) }

    /// An authored chord can require both Command and physical Control on Mac.
    /// An event, by contrast, can mirror a single physical modifier in `cmd`.
    internal func chordBits(on platform: KeyPlatform) -> UInt8 {
        var bits: UInt8 = cmd ? ChordBits.primary : 0
        if ctrl { bits |= ChordBits.ctrl }
        if logo { bits |= ChordBits.super }
        if shift { bits |= ChordBits.shift }
        if alt { bits |= ChordBits.alt }
        return ChordBits.fold(bits, platform: platform)
    }
}

struct ModifiedPress {
    let mods: Mods
    let handler: TxHandler
}

extension ElementHandlers {
    func matchingModifiedPress(_ mods: Mods, on platform: KeyPlatform) -> TxHandler? {
        guard !modifiedPresses.isEmpty else { return nil }
        let bits = ChordBits.held(mods, platform: platform)
        guard bits != 0 else { return nil }
        return modifiedPresses.last { $0.mods.chordBits(on: platform) == bits }?.handler
    }
}

public extension El {
    /// Run on a primary release inside the control if the exact modifier chord
    /// was held at pointer down. The last matching registration wins, including
    /// platform aliases such as Command and Control on Linux.
    ///
    /// This pointer-only gesture leaves the role, keyboard focus and pressed
    /// appearance alone. Pass a nonempty chord. For plain clicks use `onPress`.
    consuming func onPressWith(_ mods: Mods, _ handler: TxHandler) -> Self {
        guard !mods.isEmpty else { return self }
        var copy = self
        copy.handlers.modifiedPresses.removeAll { $0.mods == mods }
        copy.handlers.modifiedPresses.append(ModifiedPress(mods: mods, handler: handler))
        return copy
    }

    consuming func onPressWith(_ mods: Mods, _ handler: @escaping (inout State) -> Void) -> Self {
        onPressWith(mods, TxHandler(handler))
    }

    consuming func onPressWith(_ mods: Mods, _ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        onPressWith(mods, TxHandler(handler))
    }

    /// Observe ownership of an ordinary primary press, including a transfer to
    /// an ancestor drag. Leaving the bounds while held keeps ownership. Release,
    /// cancellation, disabling or unmounting the owner ends the observation.
    /// This observer alone never turns a view into a hit target.
    consuming func onPressingChange(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onPressingChange = handler
        return copy
    }

    consuming func onPressingChangeAny(_ handler: @escaping (Bool, inout Tx) -> Void) -> Self {
        onPressingChange { _, pressing, tx in handler(pressing, &tx) }
    }
}
