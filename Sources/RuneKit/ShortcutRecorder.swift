import Foundation
import Rune

/// Keyboard modifiers captured by `ShortcutRecorderState`.
public struct ShortcutModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let command = ShortcutModifiers(rawValue: 1 << 0)
    public static let control = ShortcutModifiers(rawValue: 1 << 1)
    public static let option  = ShortcutModifiers(rawValue: 1 << 2)
    public static let shift   = ShortcutModifiers(rawValue: 1 << 3)

    public var keycaps: [String] {
        keycaps(on: .current)
    }

    public func keycaps(macOS: Bool) -> [String] {
        keycaps(on: macOS ? .mac : .linux)
    }

    public func keycaps(on platform: KeyPlatform) -> [String] {
        var caps: [String] = []
        if platform == .mac {
            if contains(.control) { caps.append("⌃") }
            if contains(.option)  { caps.append("⌥") }
            if contains(.shift)   { caps.append("⇧") }
            if contains(.command) { caps.append("⌘") }
        } else {
            if contains(.control) { caps.append("Ctrl") }
            if contains(.option)  { caps.append("Alt") }
            if contains(.shift)   { caps.append("Shift") }
            if contains(.command) { caps.append(platform == .windows ? "Win" : "Super") }
        }
        return caps
    }
}

/// A recorded physical key chord (`rune::Shortcut`).
public struct ShortcutChord: Sendable, Equatable, Hashable {
    public var key: String
    public var modifiers: ShortcutModifiers

    public init(key: String, modifiers: ShortcutModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    public var keycaps: [String] {
        keycaps(on: .current)
    }

    public func keycaps(macOS: Bool) -> [String] {
        keycaps(on: macOS ? .mac : .linux)
    }

    public func keycaps(on platform: KeyPlatform) -> [String] {
        if let media = MediaKey.parse(key), media.canonicalName == key.lowercased() {
            return modifiers.keycaps(on: platform) + [media.keycapLabel]
        }
        if let shortcut = try? parsedShortcut() {
            return shortcut.keycaps(on: platform)
        }
        return modifiers.keycaps(on: platform) + [key.uppercased()]
    }

    public var displayString: String {
        displayString(on: .current)
    }

    public func displayString(macOS: Bool) -> String {
        displayString(on: macOS ? .mac : .linux)
    }

    public func displayString(on platform: KeyPlatform) -> String {
        keycaps(on: platform).joined(separator: platform == .mac ? "" : "+")
    }

    /// The hardware accelerator accepted by `AppHandle.registerShortcut`.
    public func parsedShortcut() throws(ShortcutError) -> ParsedShortcut {
        let name: String = switch key {
        case "+": "plus"
        case " ": "space"
        default: key
        }
        guard var shortcut = try? ParsedShortcut.parseOn(name), shortcut.mods == 0 else {
            throw .invalidAccelerator(key)
        }
        if modifiers.contains(.control) { shortcut.mods |= ParsedShortcut.ctrlBit }
        if modifiers.contains(.option) { shortcut.mods |= ParsedShortcut.altBit }
        if modifiers.contains(.shift) { shortcut.mods |= ParsedShortcut.shiftBit }
        if modifiers.contains(.command) { shortcut.mods |= ParsedShortcut.superBit }
        return shortcut
    }

    public var hasPrimaryModifier: Bool {
        modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option)
    }

    public func requireModifier() -> Result<Void, ShortcutValidationError> {
        let upper = key.uppercased()
        let isFunctionKey = upper.hasPrefix("F") && Int(upper.dropFirst()).map { (1...24).contains($0) } == true
        let isPrintScreen = upper == "PRINTSCREEN" || upper == "PRINT_SCREEN" || upper == "PRINTSCR"
        if hasPrimaryModifier || isFunctionKey || isPrintScreen {
            return .success(())
        }
        return .failure(.missingModifier)
    }
}

/// Validation / registration error for `ShortcutRecorder` (`rune::ShortcutError`).
public enum ShortcutValidationError: Error, Sendable, Equatable {
    case missingModifier
    case invalidKey
    case conflict
    case unsupported
    case permissionDenied
    case custom(String)

    public func defaultMessage(for chord: ShortcutChord?) -> String {
        defaultMessage(for: chord, on: .current)
    }

    public func defaultMessage(for chord: ShortcutChord?, macOS: Bool) -> String {
        defaultMessage(for: chord, on: macOS ? .mac : .linux)
    }

    public func defaultMessage(for chord: ShortcutChord?, on platform: KeyPlatform) -> String {
        guard let chord else {
            return self == .invalidKey ? "That key can't be part of a shortcut." : "The shortcut couldn't be cleared."
        }
        let label = chord.displayString(on: platform)
        switch self {
        case .missingModifier:
            switch platform {
            case .mac: return "Add ⌘, ⌃ or ⌥."
            case .windows: return "Add Ctrl, Alt or Win."
            case .linux: return "Add Ctrl, Alt or Super."
            }
        case .invalidKey: return "That key can't be part of a shortcut."
        case .conflict: return "\(label) is already in use."
        case .unsupported: return "This desktop doesn't support global shortcuts."
        case .permissionDenied: return "Permission to use \(label) was declined."
        case .custom(let msg): return msg
        }
    }
}

/// Input event fed to `ShortcutRecorderState`.
public enum ShortcutInputEvent: Sendable, Equatable {
    case focusLost
    case modifiersChanged(ShortcutModifiers)
    case keyDown(key: String, modifiers: ShortcutModifiers, isRepeat: Bool)
    case keyUp(String)
}

/// State machine for `ShortcutRecorder` (`rune_kit::shortcut_recorder::ShortcutRecorderState`).
public struct ShortcutRecorderState: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case idle
        case capturing(error: ShortcutValidationError?, refused: ShortcutChord?, finishing: String?)
        case swallowing(key: String)

        public var finishingKey: String? {
            switch self {
            case .capturing(_, _, let key): return key
            case .swallowing(let key): return key
            case .idle: return nil
            }
        }
    }

    public var shortcut: ShortcutChord?
    public var phase: Phase {
        didSet { refusal = nil }
    }
    // Retain the original system error or a policy message without changing
    // the Swift Phase.capturing payload used by existing pattern matches.
    private var refusal: ShortcutRejection?
    public var heldModifiers: ShortcutModifiers
    public var unregistered: Bool

    public init(shortcut: ShortcutChord? = nil) {
        self.shortcut = shortcut
        self.phase = .idle
        self.heldModifiers = []
        self.unregistered = false
    }

    public static func isModifierKey(_ key: String) -> Bool {
        switch key.lowercased() {
        case "shift", "shiftleft", "shiftright",
             "control", "controlleft", "controlright", "ctrl",
             "alt", "altleft", "altright", "option", "optionleft", "optionright",
             "super", "superleft", "superright", "command", "cmd", "meta", "logo",
             "fn", "fnlock":
            return true
        default:
            return false
        }
    }

    public var isRecording: Bool {
        if case .capturing = phase { return true }
        return false
    }

    public var isSwallowing: Bool {
        if case .swallowing = phase { return true }
        return false
    }

    public var error: ShortcutValidationError? {
        if case .capturing(let err, _, _) = phase { return err }
        return nil
    }

    public var rejection: ShortcutRejection? {
        guard isRecording else { return nil }
        return refusal ?? error.map { ShortcutRejection($0) }
    }

    public var shortcutError: ShortcutError? {
        if case .error(let error) = rejection { return error }
        return nil
    }

    public var refused: ShortcutChord? { refusedChord }

    public var refusedChord: ShortcutChord? {
        if case .capturing(_, let chord, _) = phase { return chord }
        return nil
    }

    public var keycaps: [String] {
        keycaps(on: .current)
    }

    public func keycaps(macOS: Bool) -> [String] {
        keycaps(on: macOS ? .mac : .linux)
    }

    public func keycaps(on platform: KeyPlatform) -> [String] {
        if let refused = refusedChord {
            return refused.keycaps(on: platform)
        }
        if isRecording {
            return heldModifiers.keycaps(on: platform)
        }
        return shortcut?.keycaps(on: platform) ?? []
    }

    public mutating func markUnregistered() {
        unregistered = true
    }

    public mutating func begin() {
        phase = .capturing(error: nil, refused: nil, finishing: nil)
    }

    /// Ends the capture, keeping any finishing key so its repeats and release remain swallowed.
    public mutating func cancel() {
        if let finishing = phase.finishingKey {
            phase = .swallowing(key: finishing)
        } else {
            phase = .idle
        }
        heldModifiers = []
    }

    /// Clears the stored shortcut directly when triggered via reset/clear button.
    @discardableResult
    public mutating func clear(onChange: ((ShortcutChord?) -> ShortcutValidationError?)? = nil) -> Bool {
        clearWithValidator { chord in onChange?(chord) }
    }

    /// Non-escaping validator variant for synchronous `inout State` closures.
    @discardableResult
    public mutating func clearWithValidator(_ validate: (ShortcutChord?) -> ShortcutValidationError?) -> Bool {
        if let err = validate(nil) {
            refuse(err, chord: nil)
            return false
        }
        shortcut = nil
        unregistered = false
        cancel()
        return true
    }

    public mutating func refuse(_ error: ShortcutValidationError, chord: ShortcutChord? = nil) {
        let existingFinishing = phase.finishingKey
        phase = .capturing(error: error, refused: chord, finishing: existingFinishing)
    }

    /// Pressing a newly added modifier starts a new chord and clears any previous refusal.
    private mutating func hold(_ mods: ShortcutModifiers) {
        let added = mods.subtracting(heldModifiers)
        if !added.isEmpty, case .capturing(_, _, let finishing) = phase {
            phase = .capturing(error: nil, refused: nil, finishing: finishing)
        }
        heldModifiers = mods
    }

    /// Processes a key or modifier event; returns `true` if handled.
    /// `onChange` returns `nil` on success or a `ShortcutValidationError` if rejected.
    @discardableResult
    public mutating func handle(
        _ event: ShortcutInputEvent,
        allowUnmodified: Bool = false,
        onChange: ((ShortcutChord?) -> ShortcutValidationError?)? = nil
    ) -> Bool {
        handleWithValidator(event, allowUnmodified: allowUnmodified) { chord in
            onChange?(chord)
        }
    }

    /// Non-escaping validator variant of `handle(_:...)` so callers can pass `inout State` closures safely.
    @discardableResult
    public mutating func handleWithValidator(
        _ event: ShortcutInputEvent,
        allowUnmodified: Bool = false,
        validate: (ShortcutChord?) -> ShortcutValidationError?
    ) -> Bool {
        switch stepLogical(event, allowUnmodified: allowUnmodified) {
        case .pass: return false
        case .consumed: return true
        case .propose(let next):
            if let error = validate(next) { refuse(error, chord: next) }
            else { finishValidation(next, result: .success(())) }
            return true
        }
    }

    /// Physical capture separates proposing a chord from calling a validator or
    /// changing a system registration. The caller can reacquire an optional
    /// editor after invoking either hook.
    public mutating func stepPhysical(
        _ event: PhysicalInput, disabled: Bool = false, allowUnmodified: Bool = false
    ) -> ShortcutStep {
        if disabled, event != .focusLost { return .pass }
        switch event {
        case .focusLost: return loseFocus()
        case .modifiers(let mods):
            hold(ShortcutModifiers(physical: mods))
            return isRecording ? .consumed : .pass
        case let .key(code, mods, pressed, repeated, _, _):
            hold(ShortcutModifiers(physical: mods))
            let name = code.rawValue
            if phase.finishingKey == name { return swallow(pressed: pressed) }
            guard isRecording else { return .pass }
            guard pressed && !repeated && !Self.isModifierKey(name) else { return .consumed }
            setFinishing(name)
            if mods == .none {
                if code == .escape { cancel(); return .consumed }
                if code == .backspace { return propose(nil, allowUnmodified: allowUnmodified) }
            }
            do {
                let shortcut = try ParsedShortcut.fromPhysicalKey(code, mods: mods)
                return propose(ShortcutChord(shortcut), allowUnmodified: allowUnmodified)
            } catch {
                let failure = error as? ShortcutError ?? .invalidAccelerator(name)
                reject(.error(failure), chord: nil)
                return .consumed
            }
        }
    }

    mutating func stepLogical(
        _ event: ShortcutInputEvent, allowUnmodified: Bool, keyDownOnly: Bool = false
    ) -> ShortcutStep {
        switch event {
        case .focusLost: return loseFocus()
        case .modifiersChanged(let mods):
            hold(mods)
            return isRecording ? .consumed : .pass
        case .keyUp(let key):
            if phase.finishingKey == key.lowercased() { return swallow(pressed: false) }
            return isRecording ? .consumed : .pass
        case let .keyDown(key, mods, repeated):
            let name = key.lowercased()
            hold(mods)
            // The Swift logical key fallback can receive key-down only. A new
            // non-repeat stroke then starts a fresh attempt without a key-up.
            if keyDownOnly && isRecording && !repeated { setFinishing(nil) }
            if phase.finishingKey == name { return .consumed }
            guard isRecording else { return .pass }
            guard !repeated && !Self.isModifierKey(name) else { return .consumed }
            setFinishing(name)
            if mods.isEmpty {
                if name == "escape" || name == "esc" { cancel(); return .consumed }
                // Swift's direct logical recorder has always accepted Delete
                // as an alias for the clear button. Physical Delete is bindable.
                if name == "backspace" || name == "delete" {
                    return propose(nil, allowUnmodified: allowUnmodified)
                }
            }
            return propose(ShortcutChord(key: key, modifiers: mods), allowUnmodified: allowUnmodified)
        }
    }

    private mutating func setFinishing(_ key: String?) {
        if case .capturing(let error, let refused, _) = phase {
            let previous = refusal
            phase = .capturing(error: error, refused: refused, finishing: key)
            refusal = previous
        }
    }

    private mutating func loseFocus() -> ShortcutStep {
        let active = isRecording || isSwallowing
        cancel()
        phase = .idle
        return active ? .consumed : .pass
    }

    private mutating func swallow(pressed: Bool) -> ShortcutStep {
        if !pressed {
            if isRecording { setFinishing(nil) }
            else { phase = .idle }
        }
        return .consumed
    }

    private mutating func propose(_ next: ShortcutChord?, allowUnmodified: Bool) -> ShortcutStep {
        if let next, !allowUnmodified, case .failure = next.requireModifier() {
            reject(.error(.invalidAccelerator(next.displayString)), chord: next)
            return .consumed
        }
        let sameKey: Bool
        if let a = try? shortcut?.parsedShortcut(), let b = try? next?.parsedShortcut() {
            sameKey = a == b
        } else {
            sameKey = next == shortcut
        }
        if sameKey && !unregistered {
            finishValidation(next, result: .success(()))
            return .consumed
        }
        return .propose(next)
    }

    private mutating func reject(_ value: ShortcutRejection, chord: ShortcutChord?) {
        guard isRecording else { return }
        phase = .capturing(error: value.legacyError(chord), refused: chord, finishing: phase.finishingKey)
        refusal = value
    }

    public mutating func finishChange(_ next: ShortcutChord?, result: Result<Void, ShortcutError>) {
        finishValidation(next, result: result.mapError(ShortcutRejection.error))
    }

    public mutating func finishValidation(_ next: ShortcutChord?, result: Result<Void, ShortcutRejection>) {
        switch result {
        case .success:
            shortcut = next
            unregistered = false
            cancel()
        case .failure(let rejection):
            reject(rejection, chord: next)
        }
    }
}

/// Fluent builder for an interactive shortcut recorder (`rune_kit::shortcut_recorder::ShortcutRecorder`).
public struct ShortcutRecorder<State> {
    public var key: String
    public var stateKeyPath: WritableKeyPath<State, ShortcutRecorderState>
    public var label: String?
    public var width: Float
    public var disabled: Bool
    public var allowUnmodified: Bool
    public var errorFormatter: ((ShortcutValidationError, ShortcutChord?) -> String)?
    public var onChange: ((inout State, ShortcutChord?) -> ShortcutValidationError?)?
    private var hooks = ShortcutHooks()

    public init(
        key: String = "shortcut-recorder",
        _ stateKeyPath: WritableKeyPath<State, ShortcutRecorderState>,
        label: String? = nil,
        width: Float = 240
    ) {
        self.key = key
        self.stateKeyPath = stateKeyPath
        self.label = label
        self.width = width
        self.disabled = false
        self.allowUnmodified = false
    }

    public func label(_ value: String?) -> Self {
        var copy = self; copy.label = value; return copy
    }

    public func width(_ value: Float) -> Self {
        var copy = self; copy.width = value; return copy
    }

    public func disabled(_ value: Bool = true) -> Self {
        var copy = self; copy.disabled = value; return copy
    }

    public func allowUnmodified(_ value: Bool = true) -> Self {
        var copy = self; copy.allowUnmodified = value; return copy
    }

    public func errorMessage(_ formatter: @escaping (ShortcutValidationError, ShortcutChord?) -> String) -> Self {
        var copy = self; copy.errorFormatter = formatter; return copy
    }

    public func onChange(_ handler: @escaping (inout State, ShortcutChord?) -> ShortcutValidationError?) -> Self {
        var copy = self
        copy.onChange = handler
        copy.hooks.change = nil
        return copy
    }

    public func onChange(_ f: @escaping Headless.ShortcutChange<State>) -> Self {
        var copy = self
        copy.onChange = nil
        copy.hooks.change = .init(f)
        return copy
    }

    public func onValidate(_ f: @escaping Headless.ShortcutValidate<State>) -> Self {
        var copy = self
        copy.hooks.validate = .init(f)
        return copy
    }

    public func onBegin(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.hooks.begin = TxHandler(f)
        return copy
    }

    public func onCancel(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.hooks.cancel = TxHandler(f)
        return copy
    }

    public func build(using kit: Kit, in state: State) -> El<State> {
        let rec = state[keyPath: stateKeyPath]
        let errorText = rec.rejection.map { rejection in
            if let formatter = errorFormatter, let legacy = rec.error {
                return formatter(legacy, rec.refused)
            }
            return shortcutRejectionMessage(rejection, rec.refused)
        }
        var hooks = hooks
        if let onChange {
            hooks.legacy = .init { (state: inout State, next, _) in onChange(&state, next) }
        }
        let binding = ShortcutBinding(lens: .init(stateKeyPath), hooks: hooks,
            disabled: disabled, allowUnmodified: allowUnmodified)
        return kit.recorderField(
            key: key, state: rec, label: label, width: width, disabled: disabled, errorText: errorText,
            onBegin: nil,
            onClearTx: { state, tx in
                StateAccess.one(&state) { binding.apply(nil, access: &$0, tx: &tx, fromClearButton: true) }
            },
            controlTransform: { control in
                var result = binding.wire(control)
                if !disabled {
                    result = result.onKey { state, event, tx in
                        guard let input = Self.mapKeyEvent(event) else { return false }
                        return StateAccess.one(&state) { access in
                            binding.route(&access, tx: &tx) { recorder in
                                recorder.stepLogical(input, allowUnmodified: allowUnmodified, keyDownOnly: true)
                            }
                        }
                    }
                }
                return result
            }
        )
    }

    static func mapModifiers(_ mods: Mods) -> ShortcutModifiers {
        var out: ShortcutModifiers = []
        if mods.cmd || mods.logo { out.insert(.command) }
        if mods.ctrl { out.insert(.control) }
        if mods.alt { out.insert(.option) }
        if mods.shift { out.insert(.shift) }
        return out
    }

    static func mapPhysicalInput(_ ev: PhysicalInput) -> ShortcutInputEvent? {
        switch ev {
        case .focusLost:
            return .focusLost
        case .modifiers(let mods):
            return .modifiersChanged(mapModifiers(mods))
        case let .key(code, mods, pressed, isRepeat, _, _):
            guard let name = mapPhysicalKeyCode(code) else { return nil }
            if pressed {
                return .keyDown(key: name, modifiers: mapModifiers(mods), isRepeat: isRepeat)
            }
            return .keyUp(name)
        }
    }

    static func mapPhysicalKeyCode(_ code: PhysicalKeyCode) -> String? {
        switch code {
        case .keyA: "a"
        case .keyB: "b"
        case .keyC: "c"
        case .keyD: "d"
        case .keyE: "e"
        case .keyF: "f"
        case .keyG: "g"
        case .keyH: "h"
        case .keyI: "i"
        case .keyJ: "j"
        case .keyK: "k"
        case .keyL: "l"
        case .keyM: "m"
        case .keyN: "n"
        case .keyO: "o"
        case .keyP: "p"
        case .keyQ: "q"
        case .keyR: "r"
        case .keyS: "s"
        case .keyT: "t"
        case .keyU: "u"
        case .keyV: "v"
        case .keyW: "w"
        case .keyX: "x"
        case .keyY: "y"
        case .keyZ: "z"
        case .digit0: "0"
        case .digit1: "1"
        case .digit2: "2"
        case .digit3: "3"
        case .digit4: "4"
        case .digit5: "5"
        case .digit6: "6"
        case .digit7: "7"
        case .digit8: "8"
        case .digit9: "9"
        case .escape: "escape"
        case .enter, .numpadEnter: "return"
        case .tab: "tab"
        case .backspace: "backspace"
        case .delete: "delete"
        case .space: "space"
        case .insert: "insert"
        case .minus: "-"
        case .equal: "="
        case .bracketLeft: "["
        case .bracketRight: "]"
        case .backslash: "\\"
        case .semicolon: ";"
        case .quote: "'"
        case .backquote: "`"
        case .comma: ","
        case .period: "."
        case .slash: "/"
        case .capsLock: "capslock"
        case .shiftLeft, .shiftRight: "shift"
        case .controlLeft, .controlRight: "control"
        case .altLeft, .altRight: "option"
        case .superLeft, .superRight: "command"
        case .fn: "fn"
        case .hyper: "hyper"
        case .arrowLeft: "left"
        case .arrowRight: "right"
        case .arrowUp: "up"
        case .arrowDown: "down"
        case .home: "home"
        case .end: "end"
        case .pageUp: "pageUp"
        case .pageDown: "pageDown"
        case .f1: "F1"
        case .f2: "F2"
        case .f3: "F3"
        case .f4: "F4"
        case .f5: "F5"
        case .f6: "F6"
        case .f7: "F7"
        case .f8: "F8"
        case .f9: "F9"
        case .f10: "F10"
        case .f11: "F11"
        case .f12: "F12"
        case .f13: "F13"
        case .f14: "F14"
        case .f15: "F15"
        case .f16: "F16"
        case .f17: "F17"
        case .f18: "F18"
        case .f19: "F19"
        case .f20: "F20"
        case .f21: "F21"
        case .f22: "F22"
        case .f23: "F23"
        case .f24: "F24"
        case .numpad0: "0"
        case .numpad1: "1"
        case .numpad2: "2"
        case .numpad3: "3"
        case .numpad4: "4"
        case .numpad5: "5"
        case .numpad6: "6"
        case .numpad7: "7"
        case .numpad8: "8"
        case .numpad9: "9"
        case .numpadAdd: "+"
        case .numpadSubtract: "-"
        case .numpadMultiply: "*"
        case .numpadDivide: "/"
        case .numpadDecimal: "."
        case .meta: "meta"
        default: domCode(code)?.lowercased()
        }
    }

    static func mapKeyEvent(_ ev: KeyEvent) -> ShortcutInputEvent? {
        let mods = mapModifiers(ev.mods)

        let keyName: String
        switch ev.key {
        case .escape: keyName = "escape"
        case .backspace: keyName = "backspace"
        case .delete: keyName = "delete"
        case .insert: keyName = "insert"
        case .enter: keyName = "return"
        case .tab: keyName = "tab"
        case .space: keyName = "space"
        case .arrowLeft: keyName = "left"
        case .arrowRight: keyName = "right"
        case .arrowUp: keyName = "up"
        case .arrowDown: keyName = "down"
        case .home: keyName = "home"
        case .end: keyName = "end"
        case .pageUp: keyName = "pageUp"
        case .pageDown: keyName = "pageDown"
        case .f(let n): keyName = "F\(n)"
        case .contextMenu: keyName = "contextMenu"
        case .printScreen: keyName = "printScreen"
        case .capsLock: keyName = "capsLock"
        case .numLock: keyName = "numLock"
        case .scrollLock: keyName = "scrollLock"
        case .modeChange: keyName = "modeChange"
        case .groupNext: keyName = "groupNext"
        case .pause: keyName = "pause"
        case .media(let key): keyName = key.canonicalName
        case .browserBack: keyName = "browserback"
        case .browserForward: keyName = "browserforward"
        case .modifier: return .modifiersChanged(mods)
        case .text(let s):
            if s.isEmpty { return nil }
            keyName = s
        case .command(let ch):
            keyName = String(ch)
        }
        return .keyDown(key: keyName, modifiers: mods, isRepeat: false)
    }
}

extension Kit {
    /// Interactive shortcut recorder using a `ShortcutRecorder<State>` binding builder.
    public func shortcutRecorder<State>(
        key: String = "shortcut-recorder",
        _ stateKeyPath: WritableKeyPath<State, ShortcutRecorderState>,
        in state: State,
        label: String? = nil,
        width: Float = 240,
        disabled: Bool = false,
        allowUnmodified: Bool = false,
        errorMessage: ((ShortcutValidationError, ShortcutChord?) -> String)? = nil,
        onChange: ((inout State, ShortcutChord?) -> ShortcutValidationError?)? = nil
    ) -> El<State> {
        var builder = ShortcutRecorder<State>(key: key, stateKeyPath, label: label, width: width)
            .disabled(disabled)
            .allowUnmodified(allowUnmodified)
        if let errorMessage {
            builder = builder.errorMessage(errorMessage)
        }
        if let onChange {
            builder = builder.onChange(onChange)
        }
        return builder.build(using: self, in: state)
    }

    /// Interactive shortcut recorder capturing key chords with conflict/error badge and clear/escape handling.
    public func shortcutRecorder<State>(
        key: String = "shortcut-recorder",
        state: ShortcutRecorderState,
        label: String? = nil,
        width: Float = 240,
        disabled: Bool = false,
        errorText: String? = nil,
        onBegin: @escaping (inout State) -> Void,
        onClear: ((inout State) -> Void)? = nil,
        controlTransform: ((El<State>) -> El<State>)? = nil
    ) -> El<State> {
        recorderField(
            key: key, state: state, label: label, width: width, disabled: disabled,
            errorText: errorText, onBegin: onBegin, onClearTx: onClear.map { clear in
                { state, _ in clear(&state) }
            }, controlTransform: controlTransform
        )
    }

    fileprivate func recorderField<State>(
        key: String, state: ShortcutRecorderState, label: String?, width: Float, disabled: Bool,
        errorText: String?, onBegin: ((inout State) -> Void)?,
        onClearTx: ((inout State, inout Tx) -> Void)?,
        controlTransform: ((El<State>) -> El<State>)?
    ) -> El<State> {
        let caps = state.keycaps
        let placeholder = state.isRecording ? DEFAULT_RECORDING_PLACEHOLDER : DEFAULT_PLACEHOLDER
        let borderColor: Color = if state.rejection != nil {
            c.danger.border
        } else if state.isRecording {
            c.borderFocus
        } else {
            c.borderBase
        }

        let contentEl: El<State> = if caps.isEmpty {
            Rune.text(placeholder).font(ty.uiCompact).color(fieldPlaceholderColor()).a11yHidden()
        } else {
            keybind(caps).a11yHidden()
        }

        let displayValue = caps.isEmpty ? placeholder : caps.joined(separator: " ")

        var control: El<State> = row()
            .key(key)
            .role(.button)
            .disabled(disabled)
            .a11yValue(displayValue)
            .w(width)
            .h(textSize(32))
            .px(8)
            .itemsCenter()
            .justifyBetween()
            .rounded(radius.md)
            .bg(c.bgBase)
            .border(1.0, borderColor)
            .focusable(!disabled)
            .child(contentEl)

        if let label {
            control = control.label(label)
        } else {
            control = control.label(displayValue)
        }
        if state.isRecording {
            control = control
                .description("Press a shortcut, or Escape to cancel")
                .help(DEFAULT_RECORDING_DESCRIPTION)
        }

        if let onClearTx, state.shortcut != nil, !disabled {
            control = control.child(
                iconButton(key: "\(key)-clear", svg: KitIcons.close, label: "Clear", size: .sm, variant: .ghost) { s, tx in
                    onClearTx(&s, &tx)
                }
            )
        }

        if disabled {
            control = control.opacity(0.5)
        } else {
            control = focusRing(control, 2, 2)
            if let onBegin { control = control.onClick(onBegin) }
        }

        if let controlTransform {
            control = controlTransform(control)
        }

        var root: El<State> = col().key("\(key)-field").w(width).gap(4).child(control)
        if let rejection = state.rejection {
            let resolvedMessage = errorText ?? shortcutRejectionMessage(rejection, state.refused)
            root = root.child(
                Rune.text(resolvedMessage)
                    .key("\(key)-error")
                    .role(.alert)
                    .font(ty.smallMedium)
                    .color(c.danger.fg)
                    .wrapText()
                    .wFull()
            )
        }
        return root
    }
}
