import Foundation

// MARK: - Android EditorInfo Mapping (`platform/android/editor.rs`)

/// Android `android.text.InputType` bit constants used by `EditorInfo.inputType`.
public enum AndroidInputType {
    public static let typeClassText: Int32 = 0x0000_0001
    public static let typeClassNumber: Int32 = 0x0000_0002
    public static let typeClassPhone: Int32 = 0x0000_0003
    public static let typeTextVariationUri: Int32 = 0x0000_0010
    public static let typeTextVariationEmailAddress: Int32 = 0x0000_0020
    public static let typeTextVariationPassword: Int32 = 0x0000_0080
    public static let typeTextFlagMultiLine: Int32 = 0x0002_0000
    public static let typeNumberVariationPassword: Int32 = 0x0000_0010
    public static let typeNumberFlagDecimal: Int32 = 0x0000_2000
}

/// Android `android.view.inputmethod.EditorInfo` bit constants used by `EditorInfo.imeOptions`.
public enum AndroidEditorInfo {
    public static let imeActionSearch: Int32 = 0x0000_0003
    public static let imeActionDone: Int32 = 0x0000_0006
    public static let imeFlagNoPersonalizedLearning: Int32 = 0x0100_0000
    public static let imeFlagNoFullscreen: Int32 = 0x0200_0000
    public static let imeFlagNoExtractUi: Int32 = 0x1000_0000
}

/// Android `EditorInfo` attributes for an active editable text field or `El.imeCursor` host
/// (`crates/rune/src/platform/android/editor.rs::EditorConfig`).
public struct AndroidEditorConfig: Sendable, Equatable, Hashable {
    public var inputType: Int32
    public var imeOptions: Int32

    public init(inputType: Int32, imeOptions: Int32) {
        self.inputType = inputType
        self.imeOptions = imeOptions
    }

    /// Default multi-line text keyboard configuration used by multi-line `InputMode.text`
    /// fields and app-owned `El.imeCursor` editors.
    public static let defaultMultiline = AndroidEditorConfig(
        inputType: AndroidInputType.typeClassText | AndroidInputType.typeTextFlagMultiLine,
        imeOptions: AndroidEditorInfo.imeFlagNoExtractUi | AndroidEditorInfo.imeFlagNoFullscreen
    )
}

/// Snapshot of Android soft-keyboard state sampled from a `Runtime` after a frame
/// (`crates/rune/src/platform/android/editor.rs::EditorSnapshot`).
public struct AndroidEditorSnapshot: Sendable, Equatable {
    /// Active soft-keyboard configuration, or `nil` when no editable field wants the keyboard.
    public var config: AndroidEditorConfig?
    /// Whether the runtime requested an input-method reset since the previous frame (focus moved
    /// between fields or composition was finished externally).
    public var reset: Bool
    /// Whether a finger tap landed on an editable text field since the previous frame, so the
    /// host can re-show a keyboard hidden by Back while the field kept focus.
    public var fieldTap: Bool

    public init(config: AndroidEditorConfig? = nil, reset: Bool = false, fieldTap: Bool = false) {
        self.config = config
        self.reset = reset
        self.fieldTap = fieldTap
    }
}

/// Maps Rune's `InputMode`, `singleLine`, and `El.secure` state to Android's `EditorInfo`
/// and samples active editor state from `Runtime<State>`.
public enum AndroidEditor {
    /// Maps `(mode, singleLine, secure)` to Android's `EditorInfo.inputType` and `imeOptions`.
    ///
    /// Returns `nil` for `InputMode.none` so no soft keyboard is raised while hardware keyboard
    /// events continue to arrive through `RuneView.onKeyDown`.
    public static func config(
        mode: InputMode,
        singleLine: Bool,
        secure: Bool
    ) -> AndroidEditorConfig? {
        if mode == .none {
            return nil
        }

        let inputType: Int32
        if secure {
            switch mode {
            case .numeric:
                inputType = AndroidInputType.typeClassNumber | AndroidInputType.typeNumberVariationPassword
            case .decimal:
                inputType = AndroidInputType.typeClassNumber
                    | AndroidInputType.typeNumberVariationPassword
                    | AndroidInputType.typeNumberFlagDecimal
            case .text, .email, .url, .search, .tel:
                let base = AndroidInputType.typeClassText | AndroidInputType.typeTextVariationPassword
                if singleLine || mode == .search {
                    inputType = base
                } else {
                    inputType = base | AndroidInputType.typeTextFlagMultiLine
                }
            case .none:
                return nil
            }
        } else {
            switch mode {
            case .text:
                inputType = singleLine
                    ? AndroidInputType.typeClassText
                    : (AndroidInputType.typeClassText | AndroidInputType.typeTextFlagMultiLine)
            case .email:
                inputType = AndroidInputType.typeClassText | AndroidInputType.typeTextVariationEmailAddress
            case .url:
                inputType = AndroidInputType.typeClassText | AndroidInputType.typeTextVariationUri
            case .search:
                inputType = AndroidInputType.typeClassText
            case .numeric:
                inputType = AndroidInputType.typeClassNumber
            case .decimal:
                inputType = AndroidInputType.typeClassNumber | AndroidInputType.typeNumberFlagDecimal
            case .tel:
                inputType = AndroidInputType.typeClassPhone
            case .none:
                return nil
            }
        }

        var imeOptions = AndroidEditorInfo.imeFlagNoExtractUi | AndroidEditorInfo.imeFlagNoFullscreen
        if secure {
            imeOptions |= AndroidEditorInfo.imeFlagNoPersonalizedLearning
        }
        if mode == .search {
            imeOptions |= AndroidEditorInfo.imeActionSearch
        } else if singleLine {
            imeOptions |= AndroidEditorInfo.imeActionDone
        }

        return AndroidEditorConfig(inputType: inputType, imeOptions: imeOptions)
    }

    /// Inspects `runtime` for a focused editable input field's `(mode, singleLine, secure)`.
    public static func focusedEditableInput<State>(
        in runtime: Runtime<State>
    ) -> (mode: InputMode, singleLine: Bool, secure: Bool)? {
        guard let fp = runtime.focusedPath,
              let el = runtime.focusedInputElement(at: fp),
              el.hasEditAccess,
              !el.a11yReadOnly,
              let editLens = el.handlers.editLens else {
            return nil
        }
        let edit = editLens.get(runtime.state)
        let mode = el._cold?.inputMode ?? .text
        let secure = el.isSecure || edit.isSecure
        let singleLine = el.isSingleLineInput
        return (mode, singleLine, secure)
    }

    /// Returns the active Android `AndroidEditorConfig` for `runtime`, if an editable text field
    /// (including a secure password/PIN field) or an app-owned `El.imeCursor` wants a soft keyboard.
    public static func activeConfig<State>(for runtime: Runtime<State>) -> AndroidEditorConfig? {
        if let info = focusedEditableInput(in: runtime) {
            return config(mode: info.mode, singleLine: info.singleLine, secure: info.secure)
        }
        if runtime.imeArea != nil || runtime.imeCursorArea != nil {
            return .defaultMultiline
        }
        return nil
    }

    /// Samples the current Android soft-keyboard configuration and consumes `imeReset` from `runtime`.
    /// `fieldTapped` carries whether the host observed a finger tap landing on an already-focused
    /// editable field since the previous frame.
    public static func sample<State>(
        from runtime: Runtime<State>,
        fieldTapped: Bool = false
    ) -> AndroidEditorSnapshot {
        let reset = runtime.consumeImeReset()
        let active = activeConfig(for: runtime)
        return AndroidEditorSnapshot(
            config: active,
            reset: reset,
            fieldTap: fieldTapped && active != nil
        )
    }
}
