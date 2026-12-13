// crates/rune/src/platform/ime.rs and vendor/winit/src/platform_impl/macos_ime.rs

/// One view's interpretKeyEvents call. A key may produce a marked commit,
/// several substituted inserts, selectors, or a normal keyboard event.
struct MacOSKeyPass {
    let characters: String?
    let ignoringModifiers: String?
    let control: Bool
    let command: Bool
    let option: Bool
    let optionAsAlt: Bool
    let beganMarked: Bool
    var beganEnabled = true
    private(set) var sawMark = false

    private(set) var direct = ""
    private(set) var commands = KeyCommands()
    private(set) var committed = false
    private(set) var forward = false

    static func containsControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// AppKit and Rune each report ordinary typing. Only an IME substitution
    /// should replace the key event. Rust compares the original UTF-8 bytes.
    func substitutes(_ text: String, marked: Bool) -> Bool {
        guard !marked, !text.isEmpty, !Self.containsControl(text),
              !control, !command, !(option && optionAsAlt) else { return false }
        if let characters, text.utf8.elementsEqual(characters.utf8) { return false }
        if option, let ignoringModifiers, text.utf8.elementsEqual(ignoringModifiers.utf8) { return false }
        return true
    }

    /// Returns true for a commit that must be delivered immediately. A
    /// replacement range has to be interpreted against the current document.
    mutating func insert(_ text: String, marked: Bool, replacement: Bool = false) -> Bool {
        guard !Self.containsControl(text) else { return false }
        if marked || (replacement && !text.isEmpty) {
            committed = true
            return true
        }
        guard !text.isEmpty else { return false }
        // A Vietnamese IME can commit its word, clear the mark, then
        // supply a separate space. A candidate commit alone consumes it.
        if committed { forward = true }
        if substitutes(text, marked: false) { direct += text }
        return false
    }

    mutating func mark(_ text: String) {
        sawMark = true
        if !text.isEmpty { forward = false }
    }

    mutating func selector(_ name: String, field: Bool) {
        guard !committed || name != "noop:" else { return }
        forward = true
        if field { commands.appendMacosSelector(name) }
    }

    /// Even an empty first preedit enables the input method. It consumes
    /// that key unless a subsequent selector explicitly forwards it.
    func deliversInput(marked: Bool) -> Bool {
        forward || (!marked && !committed && !beganMarked && (beganEnabled || !sawMark))
    }

    func forwardsKey(marked: Bool) -> Bool {
        direct.isEmpty && deliversInput(marked: marked)
    }
}
