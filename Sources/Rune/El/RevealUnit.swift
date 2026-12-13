import RuneMotion

/// The unit scheduled by a streaming text reveal. Words are the default.
public enum RevealUnit: UInt8, Sendable, Hashable {
    case word
    case grapheme
}

extension El {
    /// Changes the reveal unit without changing the configured fade time.
    public func revealUnit(_ unit: RevealUnit) -> Self {
        guard isTextElement, unit != revealUnitValue else { return self }
        var result = self
        if unit == .word { result.runtimeExtras.removeValue(forKey: ShellElExtrasKey.revealUnit) }
        else { result.runtimeExtras[ShellElExtrasKey.revealUnit] = unit }
        return result
    }

    public var revealUnitValue: RevealUnit {
        runtimeExtra(ShellElExtrasKey.revealUnit) as? RevealUnit ?? .word
    }

    /// Schedules an opacity fade for each non-whitespace extended grapheme
    /// cluster. Appending to an existing cluster continues its original fade.
    public func revealGraphemes(_ fade: Float) -> Self {
        reveal(fade).revealUnit(.grapheme)
    }

    /// Publishes the trailing visible caret as [x, y, width, height] in window
    /// points on each paint, without requesting another view commit.
    public func revealCaretInto(_ rect: Live<SIMD4<Float>>) -> Self {
        var result = self
        result.runtimeExtras[ShellElExtrasKey.revealCaret] = rect
        return result
    }

    public func revealCaretInto(_ rect: Live<MotionRect>) -> Self {
        var result = self
        result.runtimeExtras[ShellElExtrasKey.revealCaret] = rect
        return result
    }
}
