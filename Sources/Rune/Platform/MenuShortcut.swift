// crates/rune/src/{shortcuts/keys,native_menu/mod}.rs

extension ParsedShortcut {
    /// Text for the shortcut column in a menu, following platform conventions.
    public func menuDisplay(on platform: KeyPlatform = .current) -> String {
        menuKeycaps(on: platform).joined(separator: platform.isMac ? "" : "+")
    }

    /// In-window key matching uses the physical key's US character even when
    /// the menu shows a translated keyboard label. Swift also permits direct
    /// construction from an unvalidated key name, which can fail conversion.
    public func toChord(on platform: KeyPlatform = .current) -> Chord? {
        guard physicalKey != nil, let key = ChordTable.chordKey(named: keyName) else { return nil }
        var modifiers: [ChordMod] = []
        if mods & Self.ctrlBit != 0 { modifiers.append(.ctrl) }
        if mods & Self.altBit != 0 { modifiers.append(.alt) }
        if mods & Self.shiftBit != 0 { modifiers.append(.shift) }
        if mods & Self.superBit != 0 { modifiers.append(.super) }
        return Chord(chordMods: modifiers, key: key, platform: platform)
    }
}

extension NativeMenuItem {
    public var keyEquivalentShortcut: Shortcut? {
        guard let keyEquivalent else { return nil }
        return try? ParsedShortcut.parseOn(keyEquivalent)
    }

    public func keyEquivalent(_ shortcut: Shortcut) -> Self {
        var copy = self
        copy.keyEquivalent = shortcut.description
        return copy
    }
}
