/// AppKit selectors emitted by DefaultKeyBinding.dict. Keep the native event for application
/// handlers and use these editing equivalents only at the focused TextEdit fallback.
enum MacOSKeyBindings {
    static func key(for selector: String) -> KeyEvent? {
        EditCmd.fromMacosSelector(selector).flatMap(legacyKey)
    }

    /// Older Swift hosts pass the editing equivalents alongside the physical key.
    /// Only project the selectors supported by that API.
    static func legacyKey(_ command: EditCmd) -> KeyEvent? {
        let extend = command.moveExtend == true
        func move(_ key: Key, word: Bool = false, edge: Bool = false) -> KeyEvent {
            KeyEvent(key: key, mods: Mods(shift: extend, alt: word, cmd: edge))
        }
        switch command {
        case .moveForward, .moveRight: return move(.arrowRight)
        case .moveBackward, .moveLeft: return move(.arrowLeft)
        case .moveUp: return move(.arrowUp)
        case .moveDown: return move(.arrowDown)
        case .moveWordForward, .moveWordRight: return move(.arrowRight, word: true)
        case .moveWordBackward, .moveWordLeft: return move(.arrowLeft, word: true)
        case .moveToBeginningOfLine, .moveToLeftEndOfLine: return move(.arrowLeft, edge: true)
        case .moveToEndOfLine, .moveToRightEndOfLine: return move(.arrowRight, edge: true)
        case .moveToBeginningOfDocument: return move(.arrowUp, edge: true)
        case .moveToEndOfDocument: return move(.arrowDown, edge: true)
        case .deleteBackward: return move(.backspace)
        case .deleteForward: return move(.delete)
        case .deleteWordBackward: return move(.backspace, word: true)
        case .deleteWordForward: return move(.delete, word: true)
        case .deleteToBeginningOfLine, .deleteToBeginningOfParagraph: return move(.backspace, edge: true)
        case .deleteToEndOfLine, .deleteToEndOfParagraph: return move(.delete, edge: true)
        case .selectAll: return KeyEvent(key: .command("a"), mods: Mods(cmd: true))
        default: return nil
        }
    }
}

extension TextEdit {
    /// Apply a binding's actions together and report at most one edit to the host. A layout
    /// from before a mutation must not be used for subsequent caret moves in the same macro.
    mutating func applyMacOSCommands(_ keys: [KeyEvent], layout: ShapedText?, textSystem: TextSystem?,
                                    pixelScale: Float, readOnly: Bool) -> EditOutcome {
        var result: EditOutcome = .ignored
        for key in keys {
            let outcome = handleKeyInner(key, layout: result == .modified ? nil : layout,
                                         textSystem: textSystem, pixelScale: pixelScale, readOnly: readOnly)
            if outcome == .modified || (outcome == .navigation && result == .ignored) { result = outcome }
        }
        return result
    }
}
