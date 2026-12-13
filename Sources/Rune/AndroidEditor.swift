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
    public var autofill: Autofill?
    public var acceptsContent: Bool

    public init(inputType: Int32, imeOptions: Int32, autofill: Autofill? = nil, acceptsContent: Bool = false) {
        self.acceptsContent = acceptsContent
        self.inputType = inputType
        self.imeOptions = imeOptions
        self.autofill = autofill
    }

    /// Android Autofill Framework hints. Unsupported hints keep the platform
    /// default, whereas an explicit `off` opts the view out.
    public var autofillHint: String? {
        switch autofill {
        case .username: "username"
        case .email: "emailAddress"
        case .currentPassword: "password"
        case .newPassword: "newPassword"
        case .oneTimeCode: "smsOTPCode"
        case .name: "personName"
        case .givenName: "personGivenName"
        case .familyName: "personFamilyName"
        case .tel: "phoneNumber"
        case .streetAddress: "streetAddress"
        case .postalCode: "postalCode"
        case .country: "addressCountry"
        case .off, .organization, .url, nil: nil
        }
    }

    public var autofillOff: Bool { autofill == .off }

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
    /// The focused editor's left, top, right and bottom in view-local pixels.
    public var boundsPx: SIMD4<Int32>?

    public init(config: AndroidEditorConfig? = nil, reset: Bool = false, fieldTap: Bool = false,
                boundsPx: SIMD4<Int32>? = nil) {
        self.config = config
        self.boundsPx = boundsPx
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
        secure: Bool,
        autofill: Autofill? = nil,
        acceptsContent: Bool = false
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

        return AndroidEditorConfig(inputType: inputType, imeOptions: imeOptions, autofill: autofill,
                                   acceptsContent: !secure && acceptsContent)
    }

    /// Inspects `runtime` for a focused editable input field's `(mode, singleLine, secure)`.
    public static func focusedEditableInput<State>(
        in runtime: Runtime<State>
    ) -> (mode: InputMode, singleLine: Bool, secure: Bool)? {
        guard let field = runtime.mobileEditableField() else { return nil }
        return (field.mode, !field.edit.multiline, field.secure)
    }

    private static func bounds<State>(of field: Runtime<State>.MobileField, in runtime: Runtime<State>) -> SIMD4<Int32>? {
        let box = runtime.presentedRectByPath[field.path] ?? runtime.flatNodes[field.index].targetRect
        let scale = runtime.pixelScale.isFinite && runtime.pixelScale > 0 ? runtime.pixelScale : 1
        let px = SIMD4(box.x, box.y, box.x + box.width, box.y + box.height) * scale
        guard px.x.isFinite, px.y.isFinite, px.z.isFinite, px.w.isFinite else { return nil }
        func coordinate(_ value: Float) -> Int32 {
            Int32(max(Double(Int32.min), min(Double(Int32.max), Double(value.rounded()))))
        }
        let r = SIMD4(coordinate(px.x), coordinate(px.y), coordinate(px.z), coordinate(px.w))
        return r.z > r.x && r.w > r.y ? r : nil
    }

    private static func activeConfig<State>(for runtime: Runtime<State>, field: Runtime<State>.MobileField?) -> AndroidEditorConfig? {
        if let field {
            return config(mode: field.mode, singleLine: !field.edit.multiline, secure: field.secure,
                          autofill: field.autofill, acceptsContent: runtime.acceptsCommitContent())
        }
        guard let app = runtime.mobileAppEditor() else { return nil }
        if runtime.flatNodes[app].el.imePurposeValue == .password {
            return config(mode: .text, singleLine: false, secure: true)
        }
        var config = AndroidEditorConfig.defaultMultiline
        config.acceptsContent = runtime.acceptsCommitContent()
        return config
    }

    /// A writable Rune field or app-owned caret can request the software keyboard.
    public static func activeConfig<State>(for runtime: Runtime<State>) -> AndroidEditorConfig? {
        activeConfig(for: runtime, field: runtime.mobileEditableField())
    }

    /// Samples the current Android soft-keyboard configuration and consumes `imeReset` from `runtime`.
    /// `fieldTapped` carries whether the host observed a finger tap landing on an already-focused
    /// editable field since the previous frame.
    public static func sample<State>(
        from runtime: Runtime<State>,
        fieldTapped: Bool = false
    ) -> AndroidEditorSnapshot {
        let reset = runtime.consumeImeReset()
        let tapped = runtime.takeFieldTap() || fieldTapped
        let field = runtime.mobileEditableField()
        let active = activeConfig(for: runtime, field: field)
        return AndroidEditorSnapshot(
            config: active,
            reset: reset,
            fieldTap: tapped && active != nil,
            boundsPx: active == nil ? nil : field.flatMap { bounds(of: $0, in: runtime) }
        )
    }
}
