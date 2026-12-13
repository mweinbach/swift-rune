// crates/rune/src/{input/physical_input,runtime/input/physical,window/host/events/window/keys}.rs

/// The host operation awaiting the result of a logical key press.
public enum KeyFallback: Hashable, Sendable {
    case close, minimize, menu, windowMenu

    // AppKit selectors and Windows accelerators re-enter the keyboard
    // dispatcher synchronously. Each nested message restores the prior one.
    @TaskLocal static var native: Self?

    func fires(onRepeat repeating: Bool) -> Bool { !repeating || self == .menu }

    static func resolve(
        _ logical: KeyEvent?, on platform: KeyPlatform, closable: Bool, hasWindowMenu: Bool
    ) -> Self? {
        guard let logical else { return nil }
        let mods = logical.mods
        if platform == .windows, closable, logical.key == .f(4),
           mods.alt, !mods.ctrl, !mods.shift, !mods.cmd, !mods.logo { return .close }
        if hasWindowMenu && logical.isWindowMenuChordOn(platform) { return .windowMenu }
        return nil
    }
}

extension Runtime {
    /// Deliver a physical key and its logical fallback, including the same
    /// window action a native host would perform if the key were ignored.
    /// A simulated menu fallback consumes the press without calling a native menu.
    @discardableResult
    public func physicalKeyInputWithFallback(
        _ event: PhysicalInput, key: KeyEvent, base: Character? = nil, fallback: KeyFallback, at now: Double = 0
    ) -> Bool {
        let action: UnhandledKeyAction = switch fallback {
        case .close: .close
        case .minimize: .minimize
        case .windowMenu: .windowMenu
        case .menu: .menu {}
        }
        return physicalThen(event, fallbackKey: key, base: base, unhandled: action, at: now)
    }

    func withKeyFallback(_ pending: KeyFallback?, _ body: () -> Bool) -> Bool {
        let previous = keymapState.fallback
        keymapState.fallback = pending
        defer { keymapState.fallback = previous }
        return body()
    }
}
