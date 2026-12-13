import Foundation
#if os(Windows)
import WinSDK
#endif

private final class ActiveAccessKeys {
    var visible = false

    static var current: ActiveAccessKeys {
        runeExecutionLocal(forKey: "rune.menu.keyboard-cues", create: ActiveAccessKeys.init)
    }
}

/// True during a view build when menu access-key underlines should be visible.
public func keyboardCuesVisible() -> Bool { ActiveAccessKeys.current.visible }

internal func withKeyboardCues<R>(_ show: Bool, _ body: () throws -> R) rethrows -> R {
    let current = ActiveAccessKeys.current
    let saved = current.visible
    current.visible = show
    defer { current.visible = saved }
    return try body()
}

internal func systemKeyboardCues() -> Bool {
    #if os(Windows)
    var show: Int32 = 0
    return SystemParametersInfoW(UInt32(SPI_GETKEYBOARDCUES), 0, &show, 0) != 0 && show != 0
    #else
    return false
    #endif
}

private enum MenuReturnFocus { case save, restore, clear }

extension Tx {
    /// Latches access-key underlines independently of a held Alt key and
    /// the Windows "always underline access keys" accessibility setting.
    public mutating func setKeyboardCues(_ visible: Bool) {
        runtimeActions["menu.keyboard-cues"] = visible
    }

    /// True when this window keeps pointer presses off non-text inputs
    /// unless a control explicitly requests focus on press.
    public func keyboardFocusOnly() -> Bool {
        runtimeActions["keyboard-focus-only"] as? Bool == true
    }

    public func keyboardCuesLatched() -> Bool {
        runtimeActions["menu.keyboard-cues-at-event"] as? Bool == true
    }

    /// Remember the current control while focus travels through a menu.
    public mutating func saveMenuReturnFocus() {
        runtimeActions["menu.return-focus"] = MenuReturnFocus.save
    }

    public mutating func restoreMenuReturnFocus() {
        runtimeActions["menu.return-focus"] = MenuReturnFocus.restore
    }

    public mutating func clearMenuReturnFocus() {
        runtimeActions["menu.return-focus"] = MenuReturnFocus.clear
    }
}

extension El {
    /// Receives unmodified F10, a lone Alt release, or Alt plus an access
    /// letter. Registering this handler doesn't enable raw modifier events.
    public func onMenuBarKey(_ handler: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.menuBarKey = handler
        return copy
    }

    public func onMenuBarKeyHandler(_ handler: KeyHandler) -> Self {
        var copy = self
        copy.handlers.menuKeys[.activation] = handler
        return copy
    }
}

internal struct AccessKeyState {
    var alwaysShow = systemKeyboardCues()
    var altDown = false
    var armed = false
    var deferredRelease = false
    var latched = false
    var savedFocus: String?
    var visible: Bool { alwaysShow || altDown || latched }

    mutating func disarm() { armed = false }

    mutating func clearTransient() {
        altDown = false
        armed = false
        deferredRelease = false
        latched = false
        savedFocus = nil
    }
}

extension Runtime {
    /// Controls the system preference. A menu can still show cues transiently.
    public func setKeyboardCues(_ alwaysShow: Bool) {
        let before = accessKeys.visible
        accessKeys.alwaysShow = alwaysShow
        if accessKeys.visible != before { needsCommit = true }
    }

    public func keyboardCues() -> Bool { accessKeys.visible }

    internal func latchMenuFocus(_ tx: inout Tx) {
        if let requested = tx.runtimeActions["menu.keyboard-cues"] as? Bool {
            let before = accessKeys.visible
            accessKeys.latched = requested
            if accessKeys.visible != before { needsCommit = true }
        }
        switch tx.runtimeActions["menu.return-focus"] as? MenuReturnFocus {
        case .save: accessKeys.savedFocus = focusedKey
        case .clear: accessKeys.savedFocus = nil
        case .restore:
            guard !tx.blurFocusRequested, tx.requestedFocusKey == nil else { return }
            if let key = accessKeys.savedFocus {
                accessKeys.savedFocus = nil
                tx.returnFocus(key)
            } else if focusedPath != nil {
                tx.blur()
            }
        case nil: break
        }
    }

    /// Prefer the reachable bar containing focus and otherwise the last
    /// mounted one. Covered, disabled and exiting subtrees cannot intercept.
    private func activeMenuBar(_ route: MenuKeyRoute = .activation) -> Int? {
        var fallback: Int?
        for i in inputCandidates(\.menuKeys).reversed() {
            let node = flatNodes[i]
            guard node.el.handlers.menuKeys[route] != nil, !node.effectiveInert, hoverAllowed(i),
                  !subtreeExiting(i), focusPathEnabled(i) else { continue }
            if focusInsideLayer(i) { return i }
            if fallback == nil { fallback = i }
        }
        return fallback
    }

    private func dispatchMenuBar(_ ev: KeyEvent, physical: PhysicalKeyCode?,
                                 repeating: Bool, at now: Double) -> Bool {
        dispatchMenuKey(.activation, ev, physical: physical, repeating: repeating, at: now)
    }

    internal func dispatchMenuKey(_ route: MenuKeyRoute, _ ev: KeyEvent, physical: PhysicalKeyCode?,
                                 repeating: Bool = false, at now: Double) -> Bool {
        guard let i = activeMenuBar(route), let handler = flatNodes[i].el.handlers.menuKeys[route] else { return false }
        var tx = makeKeyTx(at: now, physicalKey: physical, isRepeat: repeating, source: i)
        tx.keyDirectionValue = flatNodes[i].flow == .rtl ? .rtl : .ltr
        tx.byKeysAtEvent = true
        tx.runtimeActions["byKeys"] = true
        let took = Tx.took(invokeInputHandler(&tx, onFailure: true) { state, tx in
            handler.call(&state, ev, &tx)
        }, &tx)
        let name: String
        switch route {
        case .activation: name = "onMenuBarKey"
        case .eager: name = "onMenuShortcut"
        case .fallback: name = "onMenuShortcutFallback"
        }
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: took && !tx.liveOnlyRequested, liveOnlyLabel: name)
        return took
    }

    internal func handleMenuShortcut(_ ev: KeyEvent, physical: PhysicalKeyCode?,
                                     repeating: Bool, at now: Double) -> Bool {
        let m = ev.mods
        let extras = inputMachines.keyModifierState
        if ev.key == .f(10) && m == .none {
            if repeating { return activeMenuBar() != nil }
        } else {
            guard m.alt, !(m.ctrl || m.cmd || m.logo || m.shift),
                  !(extras.altGraph || extras.hyper || extras.xkbMeta) else { return false }
            if case .text(let text) = ev.key, !text.allSatisfy({ $0.isWhitespace }) {
                // A produced letter is sufficient, even without a physical key.
            } else if currentKeyBase == nil { return false }
        }
        return dispatchMenuBar(ev, physical: physical, repeating: repeating, at: now)
    }

    /// Process the Alt tap independently of ordinary modifier handling. A
    /// modifiers-changed event commonly precedes the actual key-up. Retain
    /// that final edge through the input batch, but never fire from an
    /// inferred release if no physical key-up arrives.
    @discardableResult
    internal func physicalAccessKeys(_ event: PhysicalInput, logical: ModifierKey?, consumed: Bool,
                                     at now: Double) -> Bool {
        let before = accessKeys.visible
        var ran = false
        let altGraph = inputMachines.keyModifierState.altGraph || logical == .altGraph
        switch event {
        case .focusLost:
            accessKeys.clearTransient()
        case .modifiers(let mods):
            if mods.ctrl || mods.shift || mods.logo || mods.cmd || altGraph { accessKeys.disarm() }
            if !mods.alt && accessKeys.altDown { accessKeys.deferredRelease = true }
        case .key(let code, let mods, let pressed, let repeating, _, _):
            let key = ModifierKeysState.modifier(for: code, logical: logical)
            if !altGraph, let key, key == .altLeft || key == .altRight {
                if !repeating {
                    ran = updateAccessKey(key, pressed: pressed, mods: mods, physical: code,
                                          consumed: consumed, at: now)
                }
            } else if pressed {
                accessKeys.disarm()
                if altGraph { accessKeys.altDown = false }
            }
        }
        if before != accessKeys.visible { needsCommit = true }
        return ran
    }

    internal func clearDeferredAccessKeys() {
        if accessKeys.deferredRelease {
            let before = accessKeys.visible
            accessKeys.deferredRelease = false
            accessKeys.altDown = false
            accessKeys.armed = false
            if before != accessKeys.visible { needsCommit = true }
        }
    }

    internal func logicalAccessKey(_ key: ModifierKey, pressed: Bool, mods: Mods,
                                   repeating: Bool, at now: Double) -> Bool {
        guard !repeating else { return false }
        let before = accessKeys.visible
        var ran = false
        if !inputMachines.keyModifierState.altGraph, key == .altLeft || key == .altRight {
            ran = updateAccessKey(key, pressed: pressed, mods: mods, physical: nil,
                                  consumed: inputMachines.activeKeyInferred, at: now)
        } else if pressed {
            accessKeys.disarm()
            if key == .altGraph { accessKeys.altDown = false }
        }
        if before != accessKeys.visible { needsCommit = true; return true }
        return ran
    }

    private func updateAccessKey(_ key: ModifierKey, pressed: Bool, mods: Mods,
                                 physical: PhysicalKeyCode?, consumed: Bool, at now: Double) -> Bool {
        accessKeys.deferredRelease = false
        if pressed {
            let clean = !consumed && !isAnyImeComposing && !mods.ctrl && !mods.shift && !mods.logo && !mods.cmd
            accessKeys.armed = clean && activeMenuBar() != nil
            if accessKeys.armed { accessKeys.altDown = true }
            return false
        }
        let activate = accessKeys.armed && !consumed && !isAnyImeComposing
        accessKeys.altDown = false
        accessKeys.disarm()
        guard activate else { return false }
        let event = KeyEvent(key: .modifier(key, pressed: false), mods: physical == nil ? mods : .none)
        return dispatchMenuBar(event, physical: physical, repeating: false, at: now)
    }
}
