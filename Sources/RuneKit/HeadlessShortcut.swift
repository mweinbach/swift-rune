import Rune

public let DEFAULT_PLACEHOLDER = "Record shortcut"
public let DEFAULT_RECORDING_PLACEHOLDER = "Press shortcut"
public let DEFAULT_RECORDING_DESCRIPTION = "Press a shortcut. Escape cancels; Backspace clears."

/// A system registration error or an application's validation message.
public enum ShortcutRejection: Error, Sendable, Equatable {
    case error(ShortcutError)
    case message(String)

    public init(_ error: ShortcutError) { self = .error(error) }

    init(_ legacy: ShortcutValidationError) {
        switch legacy {
        case .missingModifier: self = .error(.unmodifiedDisallowed)
        case .invalidKey: self = .error(.invalidAccelerator(""))
        case .unsupported: self = .error(.unsupported)
        case .permissionDenied: self = .error(.permissionDenied)
        case .conflict: self = .error(.alreadyInUse(owner: nil))
        case .custom(let message): self = .message(message)
        }
    }

    func legacyError(_ chord: ShortcutChord?) -> ShortcutValidationError? {
        guard case .error(let error) = self else { return nil }
        switch error {
        case .conflict, .alreadyInUse: return .conflict
        case .unsupported: return .unsupported
        case .permissionDenied: return .permissionDenied
        case .unmodifiedDisallowed: return .missingModifier
        case .invalidAccelerator:
            if let chord, case .failure = chord.requireModifier() { return .missingModifier }
            return .invalidKey
        default: return .custom(shortcutErrorMessage(error, chord))
        }
    }
}

public enum ShortcutStep: Sendable, Equatable {
    case pass, consumed, propose(ShortcutChord?)
}

public func shortcutErrorMessage(
    _ error: ShortcutError, _ shortcut: ShortcutChord?, on platform: KeyPlatform = .current
) -> String {
    guard let shortcut else {
        if case .invalidAccelerator = error { return "That key can't be part of a shortcut." }
        return "The shortcut couldn't be cleared."
    }
    let chord = shortcut.displayString(on: platform)
    switch error {
    case .invalidAccelerator, .unmodifiedDisallowed:
        if case .failure = shortcut.requireModifier() {
            return ShortcutValidationError.missingModifier.defaultMessage(for: shortcut, on: platform)
        }
    case .conflict, .alreadyInUse: return "\(chord) is already in use."
    case .unsupported: return "This desktop doesn't support global shortcuts."
    case .permissionDenied: return "Permission to use \(chord) was declined."
    default: break
    }
    return "\(chord) couldn't be registered."
}

public func shortcutRejectionMessage(
    _ rejection: ShortcutRejection, _ shortcut: ShortcutChord?, on platform: KeyPlatform = .current
) -> String {
    switch rejection {
    case .error(let error): return shortcutErrorMessage(error, shortcut, on: platform)
    case .message(let message):
        return kitNonblank(message) ?? shortcutErrorMessage(.invalidAccelerator(""), shortcut, on: platform)
    }
}

extension ShortcutModifiers {
    init(physical: Mods) {
        self.init()
        if physical.shift { insert(.shift) }
        if physical.alt { insert(.option) }
        if physical.ctrl || (KeyPlatform.current != .mac && physical.cmd) { insert(.control) }
        if physical.logo || (KeyPlatform.current == .mac && physical.cmd) { insert(.command) }
    }
}

public extension ShortcutChord {
    /// Use the platform's physical shortcut table while preserving Swift's
    /// familiar, case-sensitive key names for function keys and punctuation.
    init(_ shortcut: ParsedShortcut) {
        let name = shortcut.physicalKey.flatMap(ShortcutRecorder<Void>.mapPhysicalKeyCode) ?? shortcut.keyName
        var modifiers: ShortcutModifiers = []
        if shortcut.mods & ParsedShortcut.ctrlBit != 0 { modifiers.insert(.control) }
        if shortcut.mods & ParsedShortcut.altBit != 0 { modifiers.insert(.option) }
        if shortcut.mods & ParsedShortcut.shiftBit != 0 { modifiers.insert(.shift) }
        if shortcut.mods & ParsedShortcut.superBit != 0 { modifiers.insert(.command) }
        let candidate = Self(key: name, modifiers: modifiers)
        self = (try? candidate.parsedShortcut()) == shortcut ? candidate : Self(key: shortcut.keyName, modifiers: modifiers)
    }
}

/// Shared activation and physical input routes. Reads and writes are deliberately
/// separate so callbacks can remove an editor or replace the active binding.
struct ShortcutHooks {
    var begin: TxHandler?
    var cancel: TxHandler?
    var validate: Headless.ShortcutValidateHandler?
    var change: Headless.ShortcutChangeHandler?
    var legacy: EventHandler<ShortcutChord?, ShortcutValidationError?>?
}

struct ShortcutBinding {
    private let read: (inout StateAccess) -> ShortcutRecorderState?
    private let write: (inout StateAccess, ShortcutRecorderState) -> Void
    private var hooks = ShortcutHooks()
    private var disabled = false
    private var allowUnmodified = false

    init(lens: Headless.Lens<ShortcutRecorderState>, hooks: ShortcutHooks, disabled: Bool, allowUnmodified: Bool) {
        self.read = { lens.call(&$0) }
        self.write = { access, value in lens.call(&access) { $0 = value } }
        self.hooks = hooks
        self.disabled = disabled
        self.allowUnmodified = allowUnmodified
    }

    init(optional: Headless.OptionalLens<ShortcutRecorderState>, hooks: ShortcutHooks, disabled: Bool, allowUnmodified: Bool) {
        self.read = { optional.call(&$0) }
        self.write = { access, value in optional.call(&access) { if $0 != nil { $0 = value } } }
        self.hooks = hooks
        self.disabled = disabled
        self.allowUnmodified = allowUnmodified
    }

    func wire<State>(_ visual: El<State>) -> El<State> {
        var control = visual
        if !disabled {
            control = control.onPress(.fromErased { access, tx in
                guard var recorder = read(&access) else { return }
                let entered = !recorder.isRecording
                recorder.begin()
                write(&access, recorder)
                if entered { hooks.begin?.call(&access, &tx) }
            })
        }
        return control.onPhysicalInputHandler(.fromErased { access, event, tx in
            route(&access, tx: &tx) { state in
                state.stepPhysical(event, disabled: disabled, allowUnmodified: allowUnmodified)
            }
        })
    }

    func route(
        _ access: inout StateAccess, tx: inout Tx, _ step: (inout ShortcutRecorderState) -> ShortcutStep
    ) -> Bool {
        guard var recorder = read(&access) else { return false }
        let previous = recorder
        let action = step(&recorder)
        if previous != recorder { write(&access, recorder) }
        switch action {
        case .pass: return false
        case .consumed:
            if previous.isRecording && !recorder.isRecording { hooks.cancel?.call(&access, &tx) }
        case .propose(let next):
            apply(next, access: &access, tx: &tx)
        }
        return true
    }

    func apply(_ next: ShortcutChord?, access: inout StateAccess, tx: inout Tx, fromClearButton: Bool = false) {
        var result = hooks.validate?.call(&access, next, &tx) ?? .success(())
        var legacyError: ShortcutValidationError?
        if case .success = result {
            if let change = hooks.change {
                result = change.call(&access, next, &tx).mapError(ShortcutRejection.error)
            } else {
                legacyError = hooks.legacy?.call(&access, next, &tx)
            }
        }
        guard var recorder = read(&access) else { return }
        if let legacyError {
            recorder.refuse(legacyError, chord: next)
        } else {
            if fromClearButton, case .failure = result, !recorder.isRecording { recorder.begin() }
            recorder.finishValidation(next, result: result)
        }
        write(&access, recorder)
    }
}

public extension Headless {
    typealias ShortcutRecorderState = RuneKit.ShortcutRecorderState
    typealias ShortcutStep = RuneKit.ShortcutStep
    typealias ShortcutRejection = RuneKit.ShortcutRejection
    typealias ShortcutAccess<State> = WritableKeyPath<State, ShortcutRecorderState>
    typealias ShortcutChange<State> = (inout State, ShortcutChord?, inout Tx) -> Result<Void, ShortcutError>
    typealias ShortcutValidate<State> = (inout State, ShortcutChord?, inout Tx) -> Result<Void, ShortcutRejection>
    typealias ShortcutChangeHandler = EventHandler<ShortcutChord?, Result<Void, ShortcutError>>
    typealias ShortcutValidateHandler = EventHandler<ShortcutChord?, Result<Void, ShortcutRejection>>
    typealias ErasedShortcutRecorder<State> = ShortcutRecorder<State>

    static func decorateControl<State>(
        _ content: El<State>, key: String, state: ShortcutRecorderState, label: String? = nil,
        placeholders: (String, String) = (DEFAULT_PLACEHOLDER, DEFAULT_RECORDING_PLACEHOLDER),
        recordingDescription: String = DEFAULT_RECORDING_DESCRIPTION, disabled: Bool = false
    ) -> El<State> {
        let labels = state.keycaps
        let keys = labels.isEmpty ? (state.isRecording ? placeholders.1 : placeholders.0) : labels.joined(separator: " ")
        var control = content.key(key).role(.button).focusable(!disabled).disabled(disabled)
        if let label { control = control.label(label).a11yValue(keys) }
        else { control = control.label(keys) }
        if state.isRecording && !recordingDescription.isEmpty { control = control.description(recordingDescription) }
        return control
    }

    struct ShortcutRecorder<State> {
        private let key: String
        private let state: ShortcutRecorderState
        private let content: El<State>
        private let binding: (ShortcutHooks, Bool, Bool) -> ShortcutBinding
        private var hooks = ShortcutHooks()
        private var name: String?
        private var idle = DEFAULT_PLACEHOLDER
        private var recording = DEFAULT_RECORDING_PLACEHOLDER
        private var details = DEFAULT_RECORDING_DESCRIPTION
        private var isDisabled = false
        private var unmodified = false

        private init(
            _ key: String, _ state: ShortcutRecorderState, _ content: El<State>,
            _ binding: @escaping (ShortcutHooks, Bool, Bool) -> ShortcutBinding
        ) {
            self.key = key
            self.state = state
            self.content = content
            self.binding = binding
        }

        public init(_ key: String, _ state: ShortcutRecorderState, _ content: El<State>, _ path: ShortcutAccess<State>) {
            self.init(key, state, content, Lens(path))
        }

        public init(_ key: String, _ state: ShortcutRecorderState, _ content: El<State>, _ lens: Lens<ShortcutRecorderState>) {
            self.init(key, state, content) { ShortcutBinding(lens: lens, hooks: $0, disabled: $1, allowUnmodified: $2) }
        }

        public static func withOptionalLens(
            _ key: String, _ state: ShortcutRecorderState, _ content: El<State>, _ lens: OptionalLens<ShortcutRecorderState>
        ) -> Self {
            Self(key, state, content) { ShortcutBinding(optional: lens, hooks: $0, disabled: $1, allowUnmodified: $2) }
        }

        public static func withOptionalLens(
            _ key: String, _ state: ShortcutRecorderState, _ content: El<State>, _ path: WritableKeyPath<State, ShortcutRecorderState?>
        ) -> Self {
            withOptionalLens(key, state, content, .init(ifPresent: path))
        }

        public func intoErased() -> ErasedShortcutRecorder<State> { self }

        private func with(_ edit: (inout Self) -> Void) -> Self {
            var copy = self
            edit(&copy)
            return copy
        }

        public func label(_ label: String) -> Self { labelOpt(label) }
        public func labelOpt(_ label: String?) -> Self { with { $0.name = label } }
        public func placeholders(_ idle: String, _ recording: String) -> Self {
            with { $0.idle = idle; $0.recording = recording }
        }
        public func recordingDescription(_ value: String) -> Self { with { $0.details = value } }
        public func allowUnmodified(_ allow: Bool = true) -> Self { with { $0.unmodified = allow } }
        public func disabled(_ flag: Bool = true) -> Self { with { $0.isDisabled = flag } }
        public func onBeginHandlerOpt(_ f: TxHandler?) -> Self { with { $0.hooks.begin = f } }
        public func onCancelHandlerOpt(_ f: TxHandler?) -> Self { with { $0.hooks.cancel = f } }
        public func onChangeHandlerOpt(_ f: ShortcutChangeHandler?) -> Self { with { $0.hooks.change = f } }
        public func onValidateHandlerOpt(_ f: ShortcutValidateHandler?) -> Self { with { $0.hooks.validate = f } }
        public func onBeginHandler(_ f: TxHandler) -> Self { onBeginHandlerOpt(f) }
        public func onCancelHandler(_ f: TxHandler) -> Self { onCancelHandlerOpt(f) }
        public func onChangeHandler(_ f: ShortcutChangeHandler) -> Self { onChangeHandlerOpt(f) }
        public func onValidateHandler(_ f: ShortcutValidateHandler) -> Self { onValidateHandlerOpt(f) }
        public func onBegin(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onBeginHandler(TxHandler(f)) }
        public func onCancel(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onCancelHandler(TxHandler(f)) }
        public func onChange(_ f: @escaping ShortcutChange<State>) -> Self { onChangeHandler(.init(f)) }
        public func onValidate(_ f: @escaping ShortcutValidate<State>) -> Self { onValidateHandler(.init(f)) }
        public func onChangeRc(_ f: ShortcutChange<State>?) -> Self { onChangeHandlerOpt(f.map(ShortcutChangeHandler.init)) }
        public func onValidateRc(_ f: ShortcutValidate<State>?) -> Self { onValidateHandlerOpt(f.map(ShortcutValidateHandler.init)) }

        public static func errorAlert(_ content: El<State>) -> El<State> { content.key("error").role(.alert) }

        public func build() -> El<State> {
            let control = Headless.decorateControl(content, key: key, state: state, label: name,
                placeholders: (idle, recording), recordingDescription: details, disabled: isDisabled)
            return binding(hooks, isDisabled, unmodified).wire(control)
        }
    }
}
