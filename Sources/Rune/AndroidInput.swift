import Foundation

// MARK: - Android Keycode, Modifier, Editor Action & InputConnection Routing (`platform/android/input.rs`)

/// Android `KeyEvent.META_*` modifier bitmasks and combining-accent constants.
public enum AndroidMetaMask {
    /// `KeyEvent.META_SHIFT_ON | META_SHIFT_LEFT_ON | META_SHIFT_RIGHT_ON`.
    public static let shift: Int32 = 0x01 | 0x40 | 0x80
    /// `KeyEvent.META_ALT_ON | META_ALT_LEFT_ON | META_ALT_RIGHT_ON`.
    public static let alt: Int32 = 0x02 | 0x10 | 0x20
    /// `KeyEvent.META_CTRL_ON | META_CTRL_LEFT_ON | META_CTRL_RIGHT_ON`.
    public static let ctrl: Int32 = 0x1000 | 0x2000 | 0x4000
    /// `KeyEvent.META_META_ON | META_META_LEFT_ON | META_META_RIGHT_ON`.
    public static let meta: Int32 = 0x10000 | 0x20000 | 0x40000
    /// `KeyCharacterMap.COMBINING_ACCENT` high bit marking a dead key.
    public static let combiningAccent: UInt32 = 0x8000_0000
    /// Upper bound on synthetic Backspace/Delete key events queued by one
    /// `InputConnection.deleteSurroundingText` call.
    public static let maxDeleteSurrounding: Int = 4096
}

/// Android `KeyEvent.KEYCODE_*` constants (identical to NDK `AKEYCODE_*`).
public enum AndroidKeyCode {
    public static let home: Int32 = 3
    public static let back: Int32 = 4
    public static let num0: Int32 = 7
    public static let num9: Int32 = 16
    public static let dpadUp: Int32 = 19
    public static let dpadDown: Int32 = 20
    public static let dpadLeft: Int32 = 21
    public static let dpadRight: Int32 = 22
    public static let dpadCenter: Int32 = 23
    public static let volumeUp: Int32 = 24
    public static let a: Int32 = 29
    public static let z: Int32 = 54
    public static let comma: Int32 = 55
    public static let period: Int32 = 56
    public static let altLeft: Int32 = 57
    public static let altRight: Int32 = 58
    public static let shiftLeft: Int32 = 59
    public static let shiftRight: Int32 = 60
    public static let tab: Int32 = 61
    public static let space: Int32 = 62
    public static let enter: Int32 = 66
    public static let del: Int32 = 67
    public static let grave: Int32 = 68
    public static let minus: Int32 = 69
    public static let equals: Int32 = 70
    public static let leftBracket: Int32 = 71
    public static let rightBracket: Int32 = 72
    public static let backslash: Int32 = 73
    public static let semicolon: Int32 = 74
    public static let apostrophe: Int32 = 75
    public static let slash: Int32 = 76
    public static let menu: Int32 = 82
    public static let mediaPlayPause: Int32 = 85
    public static let mediaStop: Int32 = 86
    public static let mediaNext: Int32 = 87
    public static let mediaPrevious: Int32 = 88
    public static let mediaRewind: Int32 = 89
    public static let mediaFastForward: Int32 = 90
    public static let pageUp: Int32 = 92
    public static let pageDown: Int32 = 93
    public static let escape: Int32 = 111
    public static let forwardDel: Int32 = 112
    public static let capsLock: Int32 = 115
    public static let scrollLock: Int32 = 116
    public static let sysrq: Int32 = 120
    public static let `break`: Int32 = 121
    public static let moveHome: Int32 = 122
    public static let moveEnd: Int32 = 123
    public static let insert: Int32 = 124
    public static let forward: Int32 = 125
    public static let mediaPlay: Int32 = 126
    public static let mediaPause: Int32 = 127
    public static let f1: Int32 = 131
    public static let f12: Int32 = 142
    public static let numLock: Int32 = 143
    public static let numpad0: Int32 = 144
    public static let numpad9: Int32 = 153
    public static let numpadDivide: Int32 = 154
    public static let numpadMultiply: Int32 = 155
    public static let numpadSubtract: Int32 = 156
    public static let numpadAdd: Int32 = 157
    public static let numpadDot: Int32 = 158
    public static let numpadComma: Int32 = 159
    public static let numpadEnter: Int32 = 160
    public static let numpadEquals: Int32 = 161
    public static let numpadLeftParen: Int32 = 162
    public static let numpadRightParen: Int32 = 163
}

/// Android `EditorInfo.IME_ACTION_*` constants.
public enum AndroidImeAction {
    public static let unspecified: Int32 = 0
    public static let none: Int32 = 1
    public static let go: Int32 = 2
    public static let search: Int32 = 3
    public static let send: Int32 = 4
    public static let next: Int32 = 5
    public static let done: Int32 = 6
    public static let previous: Int32 = 7
}

/// Logical key translated from an Android `KeyEvent`, preserving hardware `MediaKey` and
/// `browserForward` variants alongside `Rune.Key` (since `Rune.Key` is frozen in Wave 1A).
public enum AndroidMappedKey: Sendable, Equatable, Hashable {
    case rune(Key)
    case media(MediaKey)
    case browserForward
}

/// Translated Android key event carrying logical key and Android-normalized `Mods`.
public struct AndroidMappedKeyEvent: Sendable, Equatable, Hashable {
    public var key: AndroidMappedKey
    public var mods: Mods
    public var physical: PhysicalKeyCode?
    public var base: Character?

    var logical: Key {
        switch key {
        case .rune(let key): return key
        case .media(let media): return .media(media)
        case .browserForward: return .browserForward
        }
    }

    @discardableResult
    func deliver<State>(to runtime: Runtime<State>, pressed: Bool, isRepeat: Bool, at time: Double) -> Bool {
        if case .media = logical, !runtime.mediaKeysEnabled { return false }
        let event = KeyEvent(key: logical, mods: mods)
        if let physical {
            let text: String?
            if pressed, case .text(let value) = logical { text = value } else { text = nil }
            let consumed = RawKeyEvent.consumedModifiers(windows: false, mods: mods, text: text,
                                                        unmodified: base.map(String.init))
            let edge = PhysicalInput.key(key: physical, mods: mods, pressed: pressed, repeat: pressed && isRepeat,
                                         text: text, consumedMods: consumed)
            return runtime.physicalKeyInput(edge, key: event, base: base, at: time)
        }
        if pressed { return runtime.keyDown(event, isRepeat: isRepeat, at: time) }
        return runtime.keyUp(event, at: time)
    }

    public init(key: AndroidMappedKey, mods: Mods = .none) {
        self.key = key
        self.mods = mods
    }

    public init(runeKey: Key, mods: Mods = .none) {
        self.key = .rune(runeKey)
        self.mods = mods
    }

    /// Underlying `Rune.KeyEvent` when representable in `Rune.Key`.
    public var runeKeyEvent: KeyEvent? {
        guard case .rune(let k) = key else { return nil }
        return KeyEvent(key: k, mods: mods)
    }

    /// Matches upstream `KeyEvent::is_command(ch)`.
    public func isCommand(_ ch: Character) -> Bool {
        guard mods.cmd else { return false }
        switch key {
        case .rune(.command(let c)):
            return c == ch
        case .rune(.text(let s)) where ch == " ":
            return s == " "
        case .rune(.space) where ch == " ":
            return true
        default:
            return false
        }
    }
}

/// Translated text or key action ready to apply to a Rune `Runtime`
/// (`crates/rune/src/platform/android/input.rs::TextInputAction`).
public enum AndroidTextInputAction: Sendable, Equatable {
    case ime(ImeEvent)
    case finishCompositionFromIme
    case deleteSurrounding(before: Int, after: Int)
    case keyDown(event: AndroidMappedKeyEvent, repeat: Bool)
}

/// Pure Android key-event, modifier, editor-action, and `InputConnection` translation
/// (`crates/rune/src/platform/android/input.rs`).
public enum AndroidInput {
    /// Maps Android `KeyEvent.getMetaState()` bits to Rune `Mods`.
    ///
    /// Android uses Ctrl as its primary shortcut modifier (`cmd = ctrl`), matching Rune's
    /// non-Apple convention regardless of which host OS runs unit tests.
    public static func mapMods(_ metaState: Int32) -> Mods {
        let shift = (metaState & AndroidMetaMask.shift) != 0
        let alt = (metaState & AndroidMetaMask.alt) != 0
        let ctrl = (metaState & AndroidMetaMask.ctrl) != 0
        let logo = (metaState & AndroidMetaMask.meta) != 0
        return Mods(shift: shift, ctrl: ctrl, alt: alt, cmd: ctrl, logo: logo)
    }

    private static func decodeUnicodeChar(_ code: Int32) -> UnicodeScalar? {
        guard code > 0 else { return nil }
        let raw = UInt32(bitPattern: code)
        guard (raw & AndroidMetaMask.combiningAccent) == 0 else { return nil }
        guard let scalar = UnicodeScalar(raw) else { return nil }
        // Match Rust `char::is_control`: C0 (0x00..=0x1F) and C1 (0x7F..=0x9F).
        let v = scalar.value
        if v <= 0x1F || (v >= 0x7F && v <= 0x9F) {
            return nil
        }
        return scalar
    }

    private static func namedKey(_ keyCode: Int32) -> AndroidMappedKey? {
        switch keyCode {
        case AndroidKeyCode.dpadUp: return .rune(.arrowUp)
        case AndroidKeyCode.dpadDown: return .rune(.arrowDown)
        case AndroidKeyCode.dpadLeft: return .rune(.arrowLeft)
        case AndroidKeyCode.dpadRight: return .rune(.arrowRight)
        case AndroidKeyCode.tab: return .rune(.tab)
        case AndroidKeyCode.dpadCenter, AndroidKeyCode.enter, AndroidKeyCode.numpadEnter: return .rune(.enter)
        case AndroidKeyCode.del: return .rune(.backspace)
        case AndroidKeyCode.forwardDel: return .rune(.delete)
        case AndroidKeyCode.menu: return .rune(.contextMenu)
        case AndroidKeyCode.mediaPlayPause: return .media(.playPause)
        case AndroidKeyCode.mediaPlay: return .media(.play)
        case AndroidKeyCode.mediaPause: return .media(.pause)
        case AndroidKeyCode.mediaNext: return .media(.next)
        case AndroidKeyCode.mediaPrevious: return .media(.previous)
        case AndroidKeyCode.mediaStop: return .media(.stop)
        case AndroidKeyCode.mediaFastForward: return .media(.fastForward)
        case AndroidKeyCode.mediaRewind: return .media(.rewind)
        case AndroidKeyCode.pageUp: return .rune(.pageUp)
        case AndroidKeyCode.pageDown: return .rune(.pageDown)
        case AndroidKeyCode.escape: return .rune(.escape)
        case AndroidKeyCode.capsLock: return .rune(.capsLock)
        case AndroidKeyCode.numLock: return .rune(.numLock)
        case AndroidKeyCode.scrollLock: return .rune(.scrollLock)
        case AndroidKeyCode.sysrq: return .rune(.printScreen)
        case AndroidKeyCode.break: return .rune(.pause)
        case AndroidKeyCode.moveHome: return .rune(.home)
        case AndroidKeyCode.moveEnd: return .rune(.end)
        case AndroidKeyCode.insert: return .rune(.insert)
        case AndroidKeyCode.forward: return .browserForward
        case AndroidKeyCode.f1...AndroidKeyCode.f12:
            return .rune(.f(UInt8(keyCode - AndroidKeyCode.f1 + 1)))
        default:
            return nil
        }
    }

    /// US-layout base ASCII character for an Android key code, used for Ctrl chords
    /// (including non-ASCII hardware layouts) and synthetic `KeyEvent`s with `unicodeChar == 0`.
    private static func usBaseChar(_ keyCode: Int32) -> Character? {
        switch keyCode {
        case AndroidKeyCode.num0...AndroidKeyCode.num9:
            return Character(UnicodeScalar(UInt32(0x30 + (keyCode - AndroidKeyCode.num0)))!)
        case AndroidKeyCode.a...AndroidKeyCode.z:
            return Character(UnicodeScalar(UInt32(0x61 + (keyCode - AndroidKeyCode.a)))!)
        case AndroidKeyCode.comma: return ","
        case AndroidKeyCode.period: return "."
        case AndroidKeyCode.grave: return "`"
        case AndroidKeyCode.minus: return "-"
        case AndroidKeyCode.equals: return "="
        case AndroidKeyCode.leftBracket: return "["
        case AndroidKeyCode.rightBracket: return "]"
        case AndroidKeyCode.backslash: return "\\"
        case AndroidKeyCode.semicolon: return ";"
        case AndroidKeyCode.apostrophe: return "'"
        case AndroidKeyCode.slash: return "/"
        case AndroidKeyCode.numpad0...AndroidKeyCode.numpad9:
            return Character(UnicodeScalar(UInt32(0x30 + (keyCode - AndroidKeyCode.numpad0)))!)
        case AndroidKeyCode.numpadDivide: return "/"
        case AndroidKeyCode.numpadMultiply: return "*"
        case AndroidKeyCode.numpadSubtract: return "-"
        case AndroidKeyCode.numpadAdd: return "+"
        case AndroidKeyCode.numpadDot: return "."
        case AndroidKeyCode.numpadComma: return ","
        case AndroidKeyCode.numpadEquals: return "="
        case AndroidKeyCode.numpadLeftParen: return "("
        case AndroidKeyCode.numpadRightParen: return ")"
        default:
            return nil
        }
    }

    private static func usShiftedChar(_ keyCode: Int32) -> Character? {
        guard let base = usBaseChar(keyCode) else { return nil }
        switch keyCode {
        case AndroidKeyCode.a...AndroidKeyCode.z:
            return Character(String(base).uppercased())
        case AndroidKeyCode.num0: return ")"
        case 8: return "!"
        case 9: return "@"
        case 10: return "#"
        case 11: return "$"
        case 12: return "%"
        case 13: return "^"
        case 14: return "&"
        case 15: return "*"
        case AndroidKeyCode.num9: return "("
        case AndroidKeyCode.comma: return "<"
        case AndroidKeyCode.period: return ">"
        case AndroidKeyCode.grave: return "~"
        case AndroidKeyCode.minus: return "_"
        case AndroidKeyCode.equals: return "+"
        case AndroidKeyCode.leftBracket: return "{"
        case AndroidKeyCode.rightBracket: return "}"
        case AndroidKeyCode.backslash: return "|"
        case AndroidKeyCode.semicolon: return ":"
        case AndroidKeyCode.apostrophe: return "\""
        case AndroidKeyCode.slash: return "?"
        default:
            return base
        }
    }

    /// Android's key codes have a stable physical position even when a
    /// non-US layout supplies a different unmodified character.
    private static let positions: [Int32: PhysicalKeyCode] = {
        var map: [Int32: PhysicalKeyCode] = [
            AndroidKeyCode.dpadUp: .arrowUp, AndroidKeyCode.dpadDown: .arrowDown,
            AndroidKeyCode.dpadLeft: .arrowLeft, AndroidKeyCode.dpadRight: .arrowRight,
            AndroidKeyCode.dpadCenter: .enter, AndroidKeyCode.enter: .enter, AndroidKeyCode.del: .backspace,
            AndroidKeyCode.comma: .comma, AndroidKeyCode.period: .period, AndroidKeyCode.tab: .tab,
            AndroidKeyCode.space: .space, AndroidKeyCode.grave: .backquote, AndroidKeyCode.minus: .minus,
            AndroidKeyCode.equals: .equal, AndroidKeyCode.leftBracket: .bracketLeft,
            AndroidKeyCode.rightBracket: .bracketRight, AndroidKeyCode.backslash: .backslash,
            AndroidKeyCode.semicolon: .semicolon, AndroidKeyCode.apostrophe: .quote, AndroidKeyCode.slash: .slash,
            AndroidKeyCode.menu: .contextMenu, AndroidKeyCode.mediaPlayPause: .mediaPlayPause,
            AndroidKeyCode.mediaStop: .mediaStop, AndroidKeyCode.mediaNext: .mediaTrackNext,
            AndroidKeyCode.mediaPrevious: .mediaTrackPrevious, AndroidKeyCode.pageUp: .pageUp,
            AndroidKeyCode.pageDown: .pageDown, AndroidKeyCode.escape: .escape, AndroidKeyCode.forwardDel: .delete,
            AndroidKeyCode.capsLock: .capsLock, AndroidKeyCode.scrollLock: .scrollLock,
            AndroidKeyCode.sysrq: .printScreen, AndroidKeyCode.break: .pause, AndroidKeyCode.moveHome: .home,
            AndroidKeyCode.moveEnd: .end, AndroidKeyCode.insert: .insert, AndroidKeyCode.forward: .browserForward,
            AndroidKeyCode.numLock: .numLock, AndroidKeyCode.numpadDivide: .numpadDivide,
            AndroidKeyCode.numpadMultiply: .numpadMultiply, AndroidKeyCode.numpadSubtract: .numpadSubtract,
            AndroidKeyCode.numpadAdd: .numpadAdd, AndroidKeyCode.numpadDot: .numpadDecimal,
            AndroidKeyCode.numpadComma: .numpadComma, AndroidKeyCode.numpadEnter: .numpadEnter,
            AndroidKeyCode.numpadEquals: .numpadEqual, AndroidKeyCode.numpadLeftParen: .numpadParenLeft,
            AndroidKeyCode.numpadRightParen: .numpadParenRight,
        ]
        func row(_ first: Int32, _ keys: [PhysicalKeyCode]) {
            for (i, code) in keys.enumerated() { map[first + Int32(i)] = code }
        }
        row(AndroidKeyCode.num0, [.digit0, .digit1, .digit2, .digit3, .digit4,
                                  .digit5, .digit6, .digit7, .digit8, .digit9])
        row(AndroidKeyCode.a, [.keyA, .keyB, .keyC, .keyD, .keyE, .keyF, .keyG, .keyH, .keyI,
                               .keyJ, .keyK, .keyL, .keyM, .keyN, .keyO, .keyP, .keyQ, .keyR,
                               .keyS, .keyT, .keyU, .keyV, .keyW, .keyX, .keyY, .keyZ])
        row(AndroidKeyCode.numpad0, [.numpad0, .numpad1, .numpad2, .numpad3, .numpad4,
                                     .numpad5, .numpad6, .numpad7, .numpad8, .numpad9])
        row(AndroidKeyCode.f1, [.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12])
        return map
    }()

    public static func physicalKeyCode(_ code: Int32) -> PhysicalKeyCode? { positions[code] }

    static func keyBase(_ code: Int32, unmodified: Int32) -> Character? {
        if namedKey(code) != nil { return nil }
        if code == AndroidKeyCode.space { return " " }
        guard let scalar = decodeUnicodeChar(unmodified) else { return usBaseChar(code) }
        return Character(String(scalar).lowercased())
    }

    private static func command(_ code: Int32, shift: Bool, typed: Int32, unmodified: Int32) -> Character? {
        func ascii(_ scalar: UnicodeScalar?) -> Character? {
            guard let scalar, scalar.isASCII, scalar != " " else { return nil }
            return Character(String(scalar))
        }
        let actual = decodeUnicodeChar(typed)
        let raw = ascii(actual)
        let plain = ascii(decodeUnicodeChar(unmodified))
        let result: Character?
        if !shift {
            result = plain ?? raw ?? usBaseChar(code)
        } else if let raw {
            result = raw
        } else if let plain {
            // Ctrl can suppress getUnicodeChar. Use a US shift pair only
            // when the unmodified character identifies the same US key.
            result = actual == nil && plain == usBaseChar(code) ? usShiftedChar(code) : plain
        } else {
            result = usShiftedChar(code)
        }
        return result.flatMap { $0.lowercased().first }
    }

    /// Translates an Android `KeyEvent`'s fields into an `AndroidMappedKeyEvent`.
    ///
    /// Returns `nil` for system keys Rune does not intercept (Back, Home, Volume, Power),
    /// standalone modifier presses, and dead keys (`COMBINING_ACCENT`).
    public static func mapKeyEvent(
        keyCode: Int32,
        metaState: Int32,
        unicodeChar: Int32,
        unmodifiedChar: Int32
    ) -> AndroidMappedKeyEvent? {
        guard var event = logicalKeyEvent(keyCode: keyCode, metaState: metaState,
                                          unicodeChar: unicodeChar, unmodifiedChar: unmodifiedChar) else { return nil }
        event.physical = physicalKeyCode(keyCode)
        event.base = keyBase(keyCode, unmodified: unmodifiedChar)
        return event
    }

    private static func logicalKeyEvent(keyCode: Int32, metaState: Int32, unicodeChar: Int32,
                                        unmodifiedChar: Int32) -> AndroidMappedKeyEvent? {
        let mods = mapMods(metaState)

        if let key = namedKey(keyCode) {
            return AndroidMappedKeyEvent(key: key, mods: mods)
        }

        if keyCode == AndroidKeyCode.space {
            let ch: String
            if !mods.cmd && !mods.alt && !mods.logo, let scalar = decodeUnicodeChar(unicodeChar) {
                ch = String(scalar)
            } else {
                ch = " "
            }
            return AndroidMappedKeyEvent(runeKey: .text(ch), mods: mods)
        }

        if mods.cmd {
            guard let ch = command(keyCode, shift: mods.shift, typed: unicodeChar, unmodified: unmodifiedChar)
                else { return nil }
            return AndroidMappedKeyEvent(runeKey: .command(ch), mods: mods)
        }

        // Combining accent (dead key): wait for the composed character instead of emitting text.
        if (UInt32(bitPattern: unicodeChar) & AndroidMetaMask.combiningAccent) != 0 {
            return nil
        }

        if let scalar = decodeUnicodeChar(unicodeChar) {
            return AndroidMappedKeyEvent(runeKey: .text(String(scalar)), mods: mods)
        }

        if let scalar = decodeUnicodeChar(unmodifiedChar) {
            return AndroidMappedKeyEvent(runeKey: .text(String(scalar)), mods: mods)
        }

        let fallback = mods.shift ? usShiftedChar(keyCode) : usBaseChar(keyCode)
        guard let ch = fallback else { return nil }
        return AndroidMappedKeyEvent(runeKey: .text(String(ch)), mods: mods)
    }

    /// Maps an Android `EditorInfo.IME_ACTION_*` code from `InputConnection.performEditorAction`
    /// to an `AndroidMappedKeyEvent`.
    public static func mapEditorAction(_ actionCode: Int32) -> AndroidMappedKeyEvent? {
        switch actionCode {
        case AndroidImeAction.none:
            return nil
        case AndroidImeAction.unspecified,
             AndroidImeAction.go,
             AndroidImeAction.search,
             AndroidImeAction.send,
             AndroidImeAction.done:
            return AndroidMappedKeyEvent(runeKey: .enter)
        case AndroidImeAction.next:
            return AndroidMappedKeyEvent(runeKey: .tab)
        case AndroidImeAction.previous:
            return AndroidMappedKeyEvent(runeKey: .tab, mods: Mods(shift: true))
        default:
            return nil
        }
    }

    /// Converts `InputConnection.setComposingText(text, newCursorPosition)` into a Rune `ImeEvent.preedit`.
    ///
    /// Android defines `newCursorPosition <= 0` as relative to the start of the composing text and
    /// `> 0` as relative to the end of the text minus one (so `1` places the caret after the full text).
    public static func composingTextEvent(text: String, newCursorPosition: Int32) -> ImeEvent {
        if text.isEmpty {
            return .preedit("", cursorUTF8: nil, clauses: [])
        }
        let pos = newCursorPosition <= 0 ? 0 : text.utf8.count
        return .preedit(text, cursorUTF8: pos..<pos, clauses: [])
    }

    /// Converts `InputConnection.commitText(text, newCursorPosition)` into a Rune `ImeEvent.commit`.
    public static func commitTextEvent(text: String) -> ImeEvent {
        .commit(text)
    }

    /// Clamps a `deleteSurroundingText` character count to a safe non-negative bound.
    public static func clampDeleteCount(_ count: Int32) -> Int {
        Int(min(max(count, 0), Int32(AndroidMetaMask.maxDeleteSurrounding)))
    }

    /// Applies one translated Android text or key action to `runtime`, returning whether the
    /// runtime accepted work and needs a frame.
    @discardableResult
    public static func applyTextInput<State>(
        _ action: AndroidTextInputAction,
        to runtime: Runtime<State>,
        mediaKeysEnabled: Bool = false,
        onMediaKey: ((MediaKey, Mods) -> Bool)? = nil,
        at now: Double? = nil
    ) -> Bool {
        let t = now ?? runtime.currentTime
        switch action {
        case .ime(let ev):
            if runtime.hasSecureFocus {
                if case .commit(let text) = ev {
                    return runtime.commitSecureText(text, at: t)
                }
                return false
            }
            _ = runtime.dispatchImeEvent(ev, at: t)
            return true

        case .finishCompositionFromIme:
            if runtime.hasSecureFocus {
                return false
            }
            // IME-initiated `finishComposingText()` commits active preedit WITHOUT requesting
            // `restartInput` (`imeReset`), matching upstream `RuntimeCore::finish_composition_from_ime`.
            _ = runtime.finishComposition(resetIME: false, at: t)
            return true

        case .deleteSurrounding(let before, let after):
            guard before > 0 || after > 0 else { return false }
            for _ in 0..<before {
                _ = runtime.keyDown(KeyEvent(key: .backspace), isRepeat: false, at: t)
            }
            for _ in 0..<after {
                _ = runtime.keyDown(KeyEvent(key: .delete), isRepeat: false, at: t)
            }
            return true

        case .keyDown(let mapped, let isRepeat):
            switch mapped.key {
            case .media(let mediaKey):
                guard mediaKeysEnabled || runtime.mediaKeysEnabled else { return false }
                if let onMediaKey { return onMediaKey(mediaKey, mapped.mods) }
                if runtime.mediaKeysEnabled {
                    if mapped.physical != nil {
                        return mapped.deliver(to: runtime, pressed: true, isRepeat: isRepeat, at: t)
                    }
                    return runtime.dispatchMediaKey(.init(key: mediaKey, pressed: true, isRepeat: isRepeat),
                                                    mods: mapped.mods, at: t)
                }
                return true
            case .browserForward, .rune:
                let handled = mapped.deliver(to: runtime, pressed: true, isRepeat: isRepeat, at: t)
                if mapped.physical != nil { return handled }
                return true
            }
        }
    }
}
