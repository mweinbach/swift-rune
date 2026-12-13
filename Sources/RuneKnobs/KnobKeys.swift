import Rune

public extension RuneKnobs {
    private static func binding(_ key: Character, mac: [ChordMod]) -> Keybind<Void> {
        let other: [ChordMod] = [.primary, .alt, .shift]
        return Keybind<Void>()
            .onChords(.mac, [Chord(chordMods: mac, key: .char(key), platform: .mac)])
            .onChords(.windows, [Chord(chordMods: other, key: .char(key), platform: .windows)])
            .onChords(.linux, [Chord(chordMods: other, key: .char(key), platform: .linux)])
    }

    private static let toggleBinding = binding("k", mac: [.ctrl, .alt, .primary])
    private static let previousBinding = binding("[", mac: [.ctrl, .alt])
    private static let nextBinding = binding("]", mac: [.ctrl, .alt])

    /// Control-Option-Command-K on macOS and Control-Alt-Shift-K on other hosts.
    static func keybind() -> Keybind<Void> { toggleBinding }
    static func prevGroupKeybind() -> Keybind<Void> { previousBinding }
    static func nextGroupKeybind() -> Keybind<Void> { nextBinding }

    internal static func groupStepChord(_ event: KeyEvent, tx: Tx? = nil) -> Bool? {
        if let tx {
            guard !tx.keyModifierState().altGraph else { return nil }
            if previousBinding.matchesTx(event, tx) { return true }
            if nextBinding.matchesTx(event, tx) { return false }
        } else {
            if previousBinding.matches(event) { return true }
            if nextBinding.matches(event) { return false }
        }
        return nil
    }

    /// Retain the Swift primary-shift-K shortcut for existing applications.
    private static func swiftToggle(_ event: KeyEvent) -> Bool {
        guard event.mods.shift, !event.mods.alt else { return false }
        switch event.key {
        case .command(let key): return key == "k" || key == "K"
        case .text(let text): return (text == "k" || text == "K") && event.mods.primaryCommand
        default: return false
        }
    }

    private static func plainEscape(_ event: KeyEvent) -> Bool {
        event.key == .escape && !event.mods.cmd && !event.mods.alt && !event.mods.ctrl && !event.mods.shift
    }

    @discardableResult
    static func key(_ knobs: inout Knobs, event: KeyEvent) -> Bool {
        if toggleBinding.matches(event) || swiftToggle(event) {
            knobs.toggle()
            return true
        }
        if plainEscape(event), knobs.open, !knobs.isComposing {
            if knobs.menuOpen { knobs.closeMenu() } else { knobs.close() }
            return true
        }
        return false
    }

    /// Global handler, including group stepping while a host control retains focus.
    @discardableResult
    static func keyGroups(_ knobs: inout Knobs, groups: [KnobGroup], event: KeyEvent, tx: inout Tx) -> Bool {
        if !tx.keyModifierState().altGraph && (toggleBinding.matchesTx(event, tx) || swiftToggle(event)) {
            knobs.toggle()
            tx.motion(knobs.slide())
            return true
        }
        guard knobs.open, !knobs.isComposing else { return false }
        if plainEscape(event) {
            if knobs.menuOpen {
                knobs.closeMenu()
                tx.instant()
            } else {
                knobs.close()
                tx.motion(knobs.slide())
            }
            return true
        }
        if groups.count > 1, let back = groupStepChord(event, tx: tx), knobs.stepGroup(groups, back: back) {
            tx.instant()
            return true
        }
        return false
    }

    /// The host owns Tab, Escape and number shortcuts outside an open menu.
    static func sideKey<S>(
        groups: [KnobGroup],
        keyPath: WritableKeyPath<S, Knobs>
    ) -> (inout S, KeyEvent, inout Tx) -> Bool {
        { state, event, tx in
            state[keyPath: keyPath].pruneMenu(groups, allowGroups: groups.count > 1)
            if state[keyPath: keyPath].menuOpen {
                return state[keyPath: keyPath].handleMenuKey(groups, event: event, tx: &tx)
            }
            if event.key == .escape || event.key == .tab { return false }
            if !event.mods.cmd && !event.mods.alt && !event.mods.ctrl,
               case let .text(digit) = event.key, Knobs.optionNumber(digit) != nil { return false }
            let taken = state[keyPath: keyPath].panelKeyWithFocus(groups: groups, event: event, tx: &tx)
            if taken { tx.instant() }
            return taken
        }
    }
}

extension Knobs {
    static func optionNumber(_ text: String) -> Int? {
        guard text.utf8.count == 1, let b = text.utf8.first, (49...57).contains(b) else { return nil }
        return Int(b) - 49
    }

    @discardableResult
    public mutating func stepGroup(_ groups: [KnobGroup], back: Bool) -> Bool {
        guard let first = groups.first else { return false }
        if groups.count == 1 {
            guard picking || group != first.name else { return false }
            pick(first.name)
            return true
        }
        let index = groups.firstIndex { $0.name == group } ?? 0
        let next = (index + (back ? -1 : 1) + groups.count) % groups.count
        pick(groups[next].name)
        return true
    }

    @discardableResult
    public mutating func panelKey(groups: [KnobGroup], event: KeyEvent) -> Bool {
        var tx = Tx()
        return panelKeyWithFocus(groups: groups, event: event, tx: &tx)
    }

    mutating func panelKeyWithFocus(groups: [KnobGroup], event: KeyEvent, tx: inout Tx) -> Bool {
        pruneMenu(groups, allowGroups: groups.count > 1)
        if filtering && !edit.focused { filtering = false }
        if groups.count > 1, !filtering, !isComposing, let back = RuneKnobs.groupStepChord(event, tx: tx) {
            return stepGroup(groups, back: back)
        }
        if menuOpen { return handleMenuKey(groups, event: event, tx: &tx) }
        guard !event.mods.cmd, !event.mods.ctrl, !event.mods.alt, !filtering else { return false }
        if event.key == .escape {
            close()
            return true
        }
        if event.key == .text("/"), groups.count > 1 {
            openGroups(groups, returnTo: tx.textFocused() ? nil : tx.focused())
            tx.focus("knobs-group-input")
            return true
        }
        guard let selected = current(in: groups) ?? groups.first else { return false }
        let n = selected.knobs.count
        let at = min(max(0, cursor), n - 1)
        switch event.key {
        case .arrowDown, .arrowUp:
            guard n > 0 else { return false }
            cursor = (at + (event.key == .arrowDown ? 1 : -1) + n) % n
        case .arrowLeft, .arrowRight:
            guard n > 0 else { return false }
            step(selected.knobs[at], up: event.key == .arrowRight, big: event.mods.shift)
        case .enter, .text(" "):
            guard !event.mods.shift, n > 0, !selected.knobs[at].labels.isEmpty else { return false }
            toggleChoice(group: selected.name, knob: selected.knobs[at])
        case .tab:
            stepGroup(groups, back: event.mods.shift)
        case .text("["):
            stepGroup(groups, back: true)
        case .text("]"):
            stepGroup(groups, back: false)
        case .text(let digit):
            guard let option = Self.optionNumber(digit), n > 0 else { return false }
            let knob = selected.knobs[at]
            guard !knob.labels.isEmpty else { return false }
            if option < knob.labels.count { change(knob, Float(option)) }
        default: return false
        }
        kbd = true
        return true
    }
}
