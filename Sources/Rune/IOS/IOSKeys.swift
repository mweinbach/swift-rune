import Foundation

// Pure UIKit hardware keyboard translation (`UIKey` -> Rune `PhysicalKeyCode`, `Key`, `Mods`) and the
// held-key auto-repeat state machine for the iOS host (`crates/rune/src/platform/ios/keys.rs`,
// upstream 23f463aa9). Compiled on every platform so USB HID usage mapping, `UIKeyInput*` fallbacks,
// Apple `⌘` shortcut routing, modifier state and key-repeat timing are verified off-device.

/// UIKit `UIKeyModifierFlags` / `UIKeyboardHIDUsage` constants and the `UIKey` mapping functions.
public enum IOSKeys {
    // ── UIKit `UIKeyModifierFlags` bitmask ──────────────────────────────────────────────────────
    /// `UIKeyModifierAlphaShift` (Caps Lock, `1 << 16`).
    public static let modifierAlphaShift = 1 << 16
    /// `UIKeyModifierShift` (`1 << 17`).
    public static let modifierShift = 1 << 17
    /// `UIKeyModifierControl` (`1 << 18`).
    public static let modifierControl = 1 << 18
    /// `UIKeyModifierAlternate` (Option / Alt, `1 << 19`).
    public static let modifierAlternate = 1 << 19
    /// `UIKeyModifierCommand` (`⌘`, `1 << 20`).
    public static let modifierCommand = 1 << 20
    /// `UIKeyModifierNumericPad` (`1 << 21`).
    public static let modifierNumericPad = 1 << 21

    // ── UIKit `UIKeyboardHIDUsage` (USB HID Usage Page 0x07: Keyboard/Keypad) ────────────────────
    public static let hidA = 0x04
    public static let hidZ = 0x1D
    public static let hid1 = 0x1E
    public static let hid9 = 0x26
    public static let hid0 = 0x27
    /// UIPress.PressType navigation fallback when UIKit supplies no UIKey.
    /// Play/Pause and unrelated system buttons remain available to UIKit.
    public static func rawUIKey(fromPressType type: Int) -> IOSRawUIKey? {
        let usage: Int
        switch type {
        case 0: usage = hidUpArrow
        case 1: usage = hidDownArrow
        case 2: usage = hidLeftArrow
        case 3: usage = hidRightArrow
        case 4: usage = hidReturnOrEnter
        case 5: usage = hidEscape
        case 30: usage = hidPageUp
        case 31: usage = hidPageDown
        default: return nil
        }
        return IOSRawUIKey(hidUsage: usage)
    }

    public static let hidReturnOrEnter = 0x28
    public static let hidEscape = 0x29
    public static let hidDeleteOrBackspace = 0x2A
    public static let hidTab = 0x2B
    public static let hidSpacebar = 0x2C
    public static let hidHyphen = 0x2D
    public static let hidEqualSign = 0x2E
    public static let hidOpenBracket = 0x2F
    public static let hidCloseBracket = 0x30
    public static let hidBackslash = 0x31
    public static let hidNonUSPound = 0x32
    public static let hidSemicolon = 0x33
    public static let hidQuote = 0x34
    public static let hidGraveAccent = 0x35
    public static let hidComma = 0x36
    public static let hidPeriod = 0x37
    public static let hidSlash = 0x38
    public static let hidCapsLock = 0x39
    public static let hidF1 = 0x3A
    public static let hidF12 = 0x45
    public static let hidPrintScreen = 0x46
    public static let hidScrollLock = 0x47
    public static let hidPause = 0x48
    public static let hidInsert = 0x49
    public static let hidHome = 0x4A
    public static let hidPageUp = 0x4B
    public static let hidDeleteForward = 0x4C
    public static let hidEnd = 0x4D
    public static let hidPageDown = 0x4E
    public static let hidRightArrow = 0x4F
    public static let hidLeftArrow = 0x50
    public static let hidDownArrow = 0x51
    public static let hidUpArrow = 0x52
    public static let hidKeypadNumLock = 0x53
    public static let hidKeypadSlash = 0x54
    public static let hidKeypadAsterisk = 0x55
    public static let hidKeypadHyphen = 0x56
    public static let hidKeypadPlus = 0x57
    public static let hidKeypadEnter = 0x58
    public static let hidKeypad1 = 0x59
    public static let hidKeypad9 = 0x61
    public static let hidKeypad0 = 0x62
    public static let hidKeypadPeriod = 0x63
    public static let hidNonUSBackslash = 0x64
    public static let hidApplication = 0x65
    public static let hidKeypadEqualSign = 0x67
    public static let hidF13 = 0x68
    public static let hidF24 = 0x73
    public static let hidKeypadComma = 0x85
    public static let hidInternational1 = 0x87
    public static let hidInternational2 = 0x88
    public static let hidInternational3 = 0x89
    public static let hidInternational4 = 0x8A
    public static let hidInternational5 = 0x8B
    public static let hidLang1 = 0x90
    public static let hidLang2 = 0x91
    public static let hidLeftControl = 0xE0
    public static let hidLeftShift = 0xE1
    public static let hidLeftAlt = 0xE2
    public static let hidLeftGUI = 0xE3
    public static let hidRightControl = 0xE4
    public static let hidRightShift = 0xE5
    public static let hidRightAlt = 0xE6
    public static let hidRightGUI = 0xE7

    /// Standard iPadOS/macOS initial delay before a held hardware key begins repeating (400 ms).
    public static let repeatDelaySecs: Double = 0.4
    /// Standard iPadOS/macOS repeat interval while a hardware key remains held (50 ms, 20 keys/s).
    public static let repeatIntervalSecs: Double = 0.05
    /// Maximum simultaneously held hardware keys tracked per `RuneIOSView`.
    public static let maxHeldKeys = 16

    /// Maps UIKit `UIKeyModifierFlags` to Rune `Mods`.
    ///
    /// iOS hardware keyboards follow macOS conventions: `⌘` (`UIKeyModifierCommand`) is the primary
    /// shortcut modifier (`cmd = logo`), regardless of which host OS runs unit tests.
    public static func mods(flags: Int) -> Mods {
        let command = flags & modifierCommand != 0
        return Mods(
            shift: flags & modifierShift != 0,
            ctrl: flags & modifierControl != 0,
            alt: flags & modifierAlternate != 0,
            cmd: command,
            logo: command
        )
    }

    /// Extracts lock-key state (`CapsLock` from `UIKeyModifierAlphaShift`).
    public static func lockState(flags: Int) -> IOSKeyLockState {
        IOSKeyLockState(capsLock: flags & modifierAlphaShift != 0)
    }

    /// Whether `usage` is one of the 8 standalone USB HID modifier keys.
    public static func isModifierHID(_ usage: Int) -> Bool {
        usage >= hidLeftControl && usage <= hidRightGUI
    }

    /// The standalone Rune `ModifierKey` for a modifier HID usage (`0xE0..=0xE7`).
    public static func modifierKey(fromHID usage: Int) -> ModifierKey? {
        switch usage {
        case hidLeftControl: return .controlLeft
        case hidLeftShift: return .shiftLeft
        case hidLeftAlt: return .altLeft
        case hidLeftGUI: return .superLeft
        case hidRightControl: return .controlRight
        case hidRightShift: return .shiftRight
        case hidRightAlt: return .altRight
        case hidRightGUI: return .superRight
        default: return nil
        }
    }

    private static let letters: [PhysicalKeyCode] = [
        .keyA, .keyB, .keyC, .keyD, .keyE, .keyF, .keyG, .keyH, .keyI, .keyJ, .keyK, .keyL, .keyM,
        .keyN, .keyO, .keyP, .keyQ, .keyR, .keyS, .keyT, .keyU, .keyV, .keyW, .keyX, .keyY, .keyZ,
    ]
    private static let digits1To9: [PhysicalKeyCode] = [
        .digit1, .digit2, .digit3, .digit4, .digit5, .digit6, .digit7, .digit8, .digit9,
    ]
    private static let f1To12: [PhysicalKeyCode] = [.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12]
    private static let f13To24: [PhysicalKeyCode] = [
        .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20, .f21, .f22, .f23, .f24,
    ]
    private static let numpad1To9: [PhysicalKeyCode] = [
        .numpad1, .numpad2, .numpad3, .numpad4, .numpad5, .numpad6, .numpad7, .numpad8, .numpad9,
    ]

    /// Maps a USB HID Keyboard/Keypad Page (0x07) usage (`UIKeyboardHIDUsage`) to Rune's
    /// `PhysicalKeyCode`.
    ///
    /// Swift `PhysicalKeyCode` has no NumLock / PrintScreen / ScrollLock / Pause / ContextMenu /
    /// Intl* / Lang* / NumpadEqual / NumpadComma / IntlBackslash members yet, so those HID usages
    /// return `nil` here (their logical keys still map where Swift `Key` has a counterpart).
    public static func physicalKey(fromHID usage: Int) -> PhysicalKeyCode? {
        if usage >= hidA && usage <= hidZ { return letters[usage - hidA] }
        if usage >= hid1 && usage <= hid9 { return digits1To9[usage - hid1] }
        if usage >= hidF1 && usage <= hidF12 { return f1To12[usage - hidF1] }
        if usage >= hidF13 && usage <= hidF24 { return f13To24[usage - hidF13] }
        if usage >= hidKeypad1 && usage <= hidKeypad9 { return numpad1To9[usage - hidKeypad1] }
        switch usage {
        case hid0: return .digit0
        case hidReturnOrEnter: return .enter
        case hidEscape: return .escape
        case hidDeleteOrBackspace: return .backspace
        case hidTab: return .tab
        case hidSpacebar: return .space
        case hidHyphen: return .minus
        case hidEqualSign: return .equal
        case hidOpenBracket: return .bracketLeft
        case hidCloseBracket: return .bracketRight
        case hidBackslash, hidNonUSPound: return .backslash
        case hidSemicolon: return .semicolon
        case hidQuote: return .quote
        case hidGraveAccent: return .backquote
        case hidComma: return .comma
        case hidPeriod: return .period
        case hidSlash: return .slash
        case hidCapsLock: return .capsLock
        case hidInsert: return .insert
        case hidHome: return .home
        case hidPageUp: return .pageUp
        case hidDeleteForward: return .delete
        case hidEnd: return .end
        case hidPageDown: return .pageDown
        case hidRightArrow: return .arrowRight
        case hidLeftArrow: return .arrowLeft
        case hidDownArrow: return .arrowDown
        case hidUpArrow: return .arrowUp
        case hidKeypadSlash: return .numpadDivide
        case hidKeypadAsterisk: return .numpadMultiply
        case hidKeypadHyphen: return .numpadSubtract
        case hidKeypadPlus: return .numpadAdd
        case hidKeypadEnter: return .numpadEnter
        case hidKeypad0: return .numpad0
        case hidKeypadPeriod: return .numpadDecimal
        case hidLeftControl: return .controlLeft
        case hidLeftShift: return .shiftLeft
        case hidLeftAlt: return .altLeft
        case hidLeftGUI: return .superLeft
        case hidRightControl: return .controlRight
        case hidRightShift: return .shiftRight
        case hidRightAlt: return .altRight
        case hidRightGUI: return .superRight
        default: return nil
        }
    }

    /// Named (non-character) key classes produced by HID usages and `UIKeyInput*` sentinels.
    internal enum Named: Equatable {
        case key(Key)
    }

    /// Maps a non-character USB HID usage to a named key.
    internal static func namedKey(fromHID usage: Int) -> Named? {
        if usage >= hidF1 && usage <= hidF12 { return .key(.f(UInt8(usage - hidF1 + 1))) }
        if usage >= hidF13 && usage <= hidF24 { return .key(.f(UInt8(usage - hidF13 + 13))) }
        switch usage {
        case hidReturnOrEnter, hidKeypadEnter: return .key(.enter)
        case hidEscape: return .key(.escape)
        case hidDeleteOrBackspace: return .key(.backspace)
        case hidTab: return .key(.tab)
        case hidCapsLock: return .key(.capsLock)
        case hidKeypadNumLock: return .key(.numLock)
        case hidPrintScreen: return .key(.printScreen)
        case hidScrollLock: return .key(.scrollLock)
        case hidPause: return .key(.pause)
        case hidInsert: return .key(.insert)
        case hidHome: return .key(.home)
        case hidPageUp: return .key(.pageUp)
        case hidDeleteForward: return .key(.delete)
        case hidEnd: return .key(.end)
        case hidPageDown: return .key(.pageDown)
        case hidRightArrow: return .key(.arrowRight)
        case hidLeftArrow: return .key(.arrowLeft)
        case hidDownArrow: return .key(.arrowDown)
        case hidUpArrow: return .key(.arrowUp)
        case hidApplication: return .key(.contextMenu)
        default: return nil
        }
    }

    /// Fallback mapping for UIKit's `UIKeyInput*` sentinel strings when `hidUsage` is unknown (`0`).
    public static func namedKey(fromUIKitString s: String) -> Key? {
        switch s {
        case "UIKeyInputUpArrow": return .arrowUp
        case "UIKeyInputDownArrow": return .arrowDown
        case "UIKeyInputLeftArrow": return .arrowLeft
        case "UIKeyInputRightArrow": return .arrowRight
        case "UIKeyInputEscape": return .escape
        case "UIKeyInputPageUp": return .pageUp
        case "UIKeyInputPageDown": return .pageDown
        case "UIKeyInputHome": return .home
        case "UIKeyInputEnd": return .end
        case "UIKeyInputDelete": return .delete
        default:
            guard s.hasPrefix("UIKeyInputF"), let n = UInt8(s.dropFirst("UIKeyInputF".count)), (1...12).contains(n) else {
                return nil
            }
            return .f(n)
        }
    }

    /// Printable character fallback for numeric keypad HID usages.
    internal static func numpadChar(fromHID usage: Int) -> Character? {
        if usage >= hidKeypad1 && usage <= hidKeypad9 {
            return Character(UnicodeScalar(UInt8(ascii: "1") + UInt8(usage - hidKeypad1)))
        }
        switch usage {
        case hidKeypad0: return "0"
        case hidKeypadSlash: return "/"
        case hidKeypadAsterisk: return "*"
        case hidKeypadHyphen: return "-"
        case hidKeypadPlus: return "+"
        case hidKeypadPeriod: return "."
        case hidKeypadEqualSign: return "="
        case hidKeypadComma: return ","
        default: return nil
        }
    }

    /// The character a physical key types on a US layout (`shortcuts::us_char`).
    public static func usChar(_ code: PhysicalKeyCode) -> Character? {
        if let idx = letters.firstIndex(of: code) {
            return Character(UnicodeScalar(UInt8(ascii: "a") + UInt8(idx)))
        }
        if let idx = digits1To9.firstIndex(of: code) {
            return Character(UnicodeScalar(UInt8(ascii: "1") + UInt8(idx)))
        }
        switch code {
        case .digit0: return "0"
        case .minus: return "-"
        case .equal: return "="
        case .bracketLeft: return "["
        case .bracketRight: return "]"
        case .backslash: return "\\"
        case .semicolon: return ";"
        case .quote: return "'"
        case .backquote: return "`"
        case .comma: return ","
        case .period: return "."
        case .slash: return "/"
        default: return nil
        }
    }

    /// Single-character lowercase (`input::chord::lower`): keeps `c` if lowercasing expands.
    internal static func lower(_ c: Character) -> Character {
        let l = c.lowercased()
        return l.count == 1 ? Character(l) : c
    }

    internal static func isControl(_ c: Character) -> Bool {
        c.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// Non-empty printable text (no control characters and not a `UIKeyInput*` sentinel).
    internal static func printable(_ s: String) -> String? {
        (!s.isEmpty && !s.hasPrefix("UIKeyInput") && !s.contains(where: isControl)) ? s : nil
    }

    /// Extracts a single non-control character from `s`.
    internal static func singlePrintableChar(_ s: String) -> Character? {
        guard let p = printable(s), p.unicodeScalars.count == 1 else { return nil }
        return p.first
    }

    /// Modifiers consumed to produce `text` (`window::consumed_from`, non-Windows branch).
    public static func consumedMods(_ mods: Mods, text: String?, unmodified: String?) -> Mods {
        RawKeyEvent.consumedModifiers(windows: false, mods: mods, text: text, unmodified: unmodified)
    }

    /// Whether a named logical key auto-repeats while held on an iOS hardware keyboard.
    internal static func keyRepeats(_ key: Key) -> Bool {
        switch key {
        case .capsLock, .numLock, .scrollLock, .printScreen, .pause, .contextMenu: return false
        default: return true
        }
    }

    /// Translates a UIKit `UIKey` snapshot into Rune's physical key, logical `KeyEvent`, unmodified
    /// base character, text, consumed modifiers and repeat eligibility (`keys::map_ui_key`).
    ///
    /// Returns `nil` only when `raw` carries neither a recognized HID usage nor a usable key/text.
    public static func map(_ raw: IOSRawUIKey, pressed: Bool) -> IOSMappedKey? {
        let mods = mods(flags: raw.modifierFlags)
        let lock = lockState(flags: raw.modifierFlags)
        let physical = physicalKey(fromHID: raw.hidUsage)

        // 1. Standalone modifier key (Left/Right Shift, Control, Option, Command).
        if isModifierHID(raw.hidUsage) {
            return IOSMappedKey(physical: physical, logical: nil, base: nil, mods: mods, lockState: lock,
                                text: nil, consumedMods: .none, repeats: false, isModifier: true,
                                modifierKey: modifierKey(fromHID: raw.hidUsage))
        }

        // 2. Named non-character keys (arrows, Escape, Tab, Return, Backspace, Delete, Home/End,
        //    PageUp/PageDown, function keys, locks, ...).
        let named = namedKey(fromHID: raw.hidUsage)
            ?? namedKey(fromUIKitString: raw.characters).map(Named.key)
            ?? namedKey(fromUIKitString: raw.charactersIgnoringModifiers).map(Named.key)
        if let named {
            let key: Key
            switch named { case .key(let k): key = k }
            var text: String? = nil
            if pressed {
                if key == .enter { text = "\r" } else if key == .tab { text = "\t" }
            }
            return IOSMappedKey(physical: physical, logical: KeyEvent(key: key, mods: mods), base: nil, mods: mods,
                                lockState: lock, text: text, consumedMods: .none, repeats: keyRepeats(key),
                                isModifier: false)
        }

        // 3. Spacebar: `.text(" ")` (including ⌘Space, matching macOS) or layout-composed text such as
        //    Option+Space -> NBSP.
        if raw.hidUsage == hidSpacebar {
            let typed = (mods.cmd || mods.ctrl) ? " " : (printable(raw.characters) ?? " ")
            let text = pressed ? typed : nil
            return IOSMappedKey(physical: physical, logical: KeyEvent(key: .text(typed), mods: mods), base: " ",
                                mods: mods, lockState: lock, text: text,
                                consumedMods: consumedMods(mods, text: text, unmodified: " "),
                                repeats: true, isModifier: false)
        }

        // 4. Character / Command keys (letters, digits, punctuation, numpad).
        let usFallback = physical.flatMap(usChar) ?? numpadChar(fromHID: raw.hidUsage)
        let rawBase = singlePrintableChar(raw.charactersIgnoringModifiers).map { $0.isLetter ? lower($0) : $0 }
        let base = rawBase ?? usFallback
        let unmodified = rawBase.map { String($0) } ?? printable(raw.charactersIgnoringModifiers)
        let charsPrintable = printable(raw.characters)
        let basePrintable = printable(raw.charactersIgnoringModifiers)

        var logical: KeyEvent? = nil
        var text: String? = nil
        if mods.cmd {
            // ⌘ shortcut routed like macOS: emit `.command(c)` (Space stays `.text(" ")`).
            guard let c = rawBase ?? singlePrintableChar(raw.characters).map(lower) ?? usFallback else {
                guard let physical else { return nil }
                return IOSMappedKey(physical: physical, logical: nil, base: base, mods: mods, lockState: lock,
                                    text: nil, consumedMods: .none, repeats: false, isModifier: false)
            }
            if c == " " {
                logical = KeyEvent(key: .text(" "), mods: mods)
                text = pressed ? " " : nil
            } else {
                // Non-ASCII layouts (Cyrillic, Greek, Arabic, Hebrew) fall back to the US physical
                // character so ⌘A/⌘C/⌘V/⌘Z work across layouts while `base` keeps the native char.
                let cmdChar: Character = c.isASCII ? lower(c) : (usFallback ?? lower(c))
                logical = KeyEvent(key: .command(cmdChar), mods: mods)
                text = pressed ? (basePrintable ?? String(cmdChar)) : nil
            }
        } else if mods.ctrl {
            // Control chords often report ASCII control bytes in `characters`; prefer the unmodified
            // character so Emacs bindings (Ctrl+A/E/K) and `ctrl+...` chords match cleanly.
            let s = charsPrintable ?? basePrintable ?? usFallback.map { String($0) }
            logical = s.map { KeyEvent(key: .text($0), mods: mods) }
            text = pressed ? s : nil
        } else if let typed = charsPrintable {
            logical = KeyEvent(key: .text(typed), mods: mods)
            text = pressed ? typed : nil
        } else if !mods.alt {
            // Synthetic or control-only events without Option fall back to unmodified/US text.
            let s = basePrintable ?? usFallback.map { String($0) }
            logical = s.map { KeyEvent(key: .text($0), mods: mods) }
            text = pressed ? s : nil
        }
        // else: Option dead key (empty `characters` while Option is held): physical key only.

        if physical == nil && logical == nil { return nil }
        let consumed = mods.cmd ? Mods.none : consumedMods(mods, text: text, unmodified: unmodified)
        return IOSMappedKey(physical: physical, logical: logical, base: base, mods: mods, lockState: lock,
                            text: text, consumedMods: consumed, repeats: logical != nil, isModifier: false)
    }
}

/// Lock-key state reported with a `UIKey` (`rune::KeyModifierState`; Swift has no runtime type yet).
public struct IOSKeyLockState: Sendable, Hashable {
    public var capsLock: Bool

    public init(capsLock: Bool = false) {
        self.capsLock = capsLock
    }

    public var isEmpty: Bool { !capsLock }

    /// The runtime's extended lock state (`map_key_modifier_state`; UIKit reports only Caps Lock).
    public var runtimeState: KeyModifierState { KeyModifierState().withCapsLock(capsLock) }
}

/// Pure snapshot of a UIKit `UIKey` passed from `pressesBegan`/`Changed`/`Ended`/`Cancelled`.
public struct IOSRawUIKey: Sendable, Hashable {
    /// `UIKey.keyCode` (`UIKeyboardHIDUsage`).
    public var hidUsage: Int
    /// `UIKey.modifierFlags` (`UIKeyModifierFlags` raw bitmask).
    public var modifierFlags: Int
    /// `UIKey.characters`.
    public var characters: String
    /// `UIKey.charactersIgnoringModifiers`.
    public var charactersIgnoringModifiers: String

    public init(hidUsage: Int, modifierFlags: Int = 0, characters: String = "", charactersIgnoringModifiers: String = "") {
        self.hidUsage = hidUsage
        self.modifierFlags = modifierFlags
        self.characters = characters
        self.charactersIgnoringModifiers = charactersIgnoringModifiers
    }
}

/// Translated Rune hardware key input derived from one `IOSRawUIKey` (`keys::MappedKey`).
public struct IOSMappedKey: Sendable, Hashable {
    public var physical: PhysicalKeyCode?
    public var logical: KeyEvent?
    public var base: Character?
    public var mods: Mods
    public var lockState: IOSKeyLockState
    public var text: String?
    public var consumedMods: Mods
    /// Whether holding this key should trigger auto-repeat on iOS.
    public var repeats: Bool
    /// Whether this press is a standalone modifier key (`0xE0...0xE7`).
    public var isModifier: Bool
    /// Swift-only: standalone `ModifierKey` for `Key.modifier(_, pressed:)` delivery like the macOS host.
    public var modifierKey: ModifierKey?

    public init(physical: PhysicalKeyCode?, logical: KeyEvent?, base: Character?, mods: Mods,
                lockState: IOSKeyLockState = IOSKeyLockState(), text: String?, consumedMods: Mods,
                repeats: Bool, isModifier: Bool, modifierKey: ModifierKey? = nil) {
        self.physical = physical
        self.logical = logical
        self.base = base
        self.mods = mods
        self.lockState = lockState
        self.text = text
        self.consumedMods = consumedMods
        self.repeats = repeats
        self.isModifier = isModifier
        self.modifierKey = modifierKey
    }

    /// Whether two mapped keys refer to the same physical (or else logical) key.
    public func sameKey(_ other: IOSMappedKey) -> Bool {
        if let a = physical, let b = other.physical { return a == b }
        return logical?.key == other.logical?.key
    }
}

// ── Key-repeat state machine & active held-key tracker ──────────────────────────────────────────

/// Explicit state machine for iOS hardware key auto-repeat (`keys::RepeatState`).
///
/// UIKit's `pressesBegan:withEvent:` does not synthesize repeat events while a hardware key stays
/// held; this machine arms an initial delay, then emits repeated presses every interval, fenced by
/// a monotonic `AttemptToken` so stale timers after release, focus loss or backgrounding are ignored.
public enum IOSKeyRepeatState: Sendable, Hashable {
    case idle
    case holding(key: IOSMappedKey, attempt: AttemptToken)
}

/// Input events for `IOSKeyRepeat.step`.
public enum IOSKeyRepeatEvent: Sendable, Hashable {
    case press(IOSMappedKey)
    case release(IOSMappedKey)
    case modifiersChanged(Mods)
    case timer(AttemptToken)
    case cancel
}

/// Declarative effects produced by `IOSKeyRepeat.step`.
public enum IOSKeyRepeatEffect: Sendable, Hashable {
    /// Deliver a repeated key press to the runtime (`repeat: true`).
    case emitRepeat(IOSMappedKey)
    /// Arm a one-shot main-queue timer for `attempt` after `secs`.
    case schedule(attempt: AttemptToken, secs: Double)
}

public enum IOSKeyRepeat {
    /// Advances the hardware key-repeat machine by one event (`keys::step_repeat`).
    public static func step(_ seq: inout Seq, _ state: inout IOSKeyRepeatState, _ event: IOSKeyRepeatEvent) -> [IOSKeyRepeatEffect] {
        switch event {
        case .press(let key):
            guard key.repeats else { return [] }
            let attempt = seq.nextAttempt()
            state = .holding(key: key, attempt: attempt)
            return [.schedule(attempt: attempt, secs: IOSKeys.repeatDelaySecs)]
        case .release(let released):
            if case .holding(let key, _) = state, released.isModifier || key.sameKey(released) {
                state = .idle
            }
            return []
        case .modifiersChanged(let next):
            if case .holding(let key, _) = state, key.mods != next {
                state = .idle
            }
            return []
        case .timer(let attempt):
            guard case .holding(let key, let armed) = state, armed == attempt else { return [] }
            let next = seq.nextAttempt()
            state = .holding(key: key, attempt: next)
            return [.emitRepeat(key), .schedule(attempt: next, secs: IOSKeys.repeatIntervalSecs)]
        case .cancel:
            state = .idle
            return []
        }
    }
}

/// Tracks pressed hardware keys (by HID usage) so backgrounding, detaching or destroying a view
/// emits `keysLost` only when hardware keys or modifiers are actually held (`keys::HeldKeys`).
public struct IOSHeldKeys: Sendable, Hashable {
    public private(set) var usages: [Int] = []
    public private(set) var hadMods = false

    public init() {}

    public mutating func press(_ hidUsage: Int, mods: Mods) {
        if mods != .none { hadMods = true }
        if hidUsage != 0, !usages.contains(hidUsage), usages.count < IOSKeys.maxHeldKeys {
            usages.append(hidUsage)
        }
    }

    public mutating func release(_ hidUsage: Int, mods: Mods) {
        if let pos = usages.firstIndex(of: hidUsage) {
            usages.swapAt(pos, usages.count - 1)
            usages.removeLast()
        }
        hadMods = mods != .none
    }

    public mutating func noteMods(_ mods: Mods) {
        hadMods = mods != .none
    }

    /// Clears all tracked keys and returns `true` if any key or modifier was held.
    public mutating func clearAny() -> Bool {
        let had = !usages.isEmpty || hadMods
        usages.removeAll()
        hadMods = false
        return had
    }
}
