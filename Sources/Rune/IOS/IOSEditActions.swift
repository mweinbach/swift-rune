import Foundation
#if canImport(UIKit) && os(iOS)
import UIKit
#endif

// UIKit standard editing responder actions for `RuneIOSView` (`crates/rune/src/platform/ios/
// edit_actions.rs` + `runtime/input/field_menu.rs::{can_perform_edit_action, perform_edit_action}`,
// upstream 7cc1a5736).
//
// Selector mapping and the availability table are pure; `IOSEditActions.canPerform(_:in:)` /
// `perform(_:in:at:)` query and drive a `Runtime` directly (same module), so
// `canPerformAction(_:withSender:)` and `copy:`/`cut:`/`paste:`/`selectAll:` are verified on macOS.

/// Standard host responder editing action (`EditAction`).
public enum IOSEditAction: String, Sendable, Hashable, CaseIterable {
    case copy
    case cut
    case paste
    case selectAll

    /// Maps a `UIResponderStandardEditActions` selector name (`"copy:"`, ...) to an action.
    /// Unrecognized selectors (undo/redo, delete, system actions) return `nil` so the view forwards
    /// them to `super.canPerformAction(_:withSender:)`.
    public static func fromSelector(_ name: String) -> IOSEditAction? {
        switch name {
        case "copy:": return .copy
        case "cut:": return .cut
        case "paste:": return .paste
        case "selectAll:": return .selectAll
        default: return nil
        }
    }

    public var selectorName: String { rawValue + ":" }

    /// The primary-command chord the runtime already routes for this action.
    public var keyEvent: KeyEvent {
        let ch: Character
        switch self {
        case .copy: ch = "c"
        case .cut: ch = "x"
        case .paste: ch = "v"
        case .selectAll: ch = "a"
        }
        #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
        return KeyEvent(key: .command(ch), mods: Mods(cmd: true))
        #else
        return KeyEvent(key: .command(ch), mods: Mods(ctrl: true, cmd: true))
        #endif
    }
}

/// Snapshot of the focus/selection facts that decide editing action availability.
public struct IOSEditContext: Sendable, Hashable {
    /// A text input holds focus (even if disabled).
    public var focusedInput: Bool
    /// The focused input is disabled (`focused_input_disabled`).
    public var disabled: Bool
    /// The focused input (or any ancestor) is secure.
    public var secure: Bool
    /// The focused input has a non-collapsed selection.
    public var hasSelection: Bool
    /// The focused input's text is non-empty.
    public var nonEmpty: Bool
    /// The focused input is read-only.
    public var readOnly: Bool
    /// A focused editable paste target exists (`paste_target`).
    public var hasPasteTarget: Bool
    /// The active modal or root has `onPaste`/`onPasteContent` (`app_paste_handler`).
    public var hasPasteHandler: Bool
    /// Page (selectable text) selection is non-empty (`has_nonempty_selection`).
    public var hasPageSelection: Bool
    /// `selectAll` has a mounted selectable target (`can_select_all_text`).
    public var canSelectAllText: Bool

    public init(focusedInput: Bool = false, disabled: Bool = false, secure: Bool = false, hasSelection: Bool = false,
                nonEmpty: Bool = false, readOnly: Bool = false, hasPasteTarget: Bool = false,
                hasPasteHandler: Bool = false, hasPageSelection: Bool = false, canSelectAllText: Bool = false) {
        self.focusedInput = focusedInput
        self.disabled = disabled
        self.secure = secure
        self.hasSelection = hasSelection
        self.nonEmpty = nonEmpty
        self.readOnly = readOnly
        self.hasPasteTarget = hasPasteTarget
        self.hasPasteHandler = hasPasteHandler
        self.hasPageSelection = hasPageSelection
        self.canSelectAllText = canSelectAllText
    }
}

public enum IOSEditActions {
    /// Availability table (`RuntimeCore::can_perform_edit_action`); never reads the OS clipboard.
    public static func canPerform(_ action: IOSEditAction, in ctx: IOSEditContext) -> Bool {
        let fieldUsable = ctx.focusedInput && !ctx.disabled
        switch action {
        case .copy:
            return ctx.focusedInput ? (fieldUsable && !ctx.secure && ctx.hasSelection) : ctx.hasPageSelection
        case .cut:
            return fieldUsable && !ctx.readOnly && !ctx.secure && ctx.hasSelection
        case .paste:
            return ctx.hasPasteTarget || ctx.hasPasteHandler
        case .selectAll:
            return ctx.focusedInput ? (fieldUsable && ctx.nonEmpty) : ctx.canSelectAllText
        }
    }

    /// Reads the live focus/selection facts from `runtime` (through the focused field's edit lens, so
    /// queries stay accurate right after out-of-frame edits such as `selectAll:` or `cut:`).
    @MainActor
    public static func context<S>(of runtime: Runtime<S>) -> IOSEditContext {
        var ctx = IOSEditContext()
        ctx.hasPasteHandler = runtime.hasAppPasteHandler
        ctx.hasPageSelection = runtime.copySelectionContent() != nil
        ctx.canSelectAllText = runtime.selectAllTarget() != nil
        guard let path = runtime.focusedPath, let el = runtime.focusedInputElement(at: path),
              el.handlers.editLens != nil || el.role == .textInput else {
            return ctx
        }
        ctx.focusedInput = true
        ctx.disabled = el.a11yDisabled
        ctx.readOnly = runtime.isReadOnlyField(el)
        ctx.secure = el.isSecure || runtime.elementIsSecure(path)
        if let lens = el.handlers.editLens {
            let edit = lens.get(runtime.state)
            ctx.secure = ctx.secure || edit.isSecure
            ctx.hasSelection = edit.hasSelection
            ctx.nonEmpty = !edit.text.isEmpty
        }
        ctx.hasPasteTarget = runtime.pasteTarget != nil && !ctx.readOnly && !ctx.disabled
        return ctx
    }

    /// `canPerformAction(_:withSender:)` for a recognized edit action.
    @MainActor
    public static func canPerform<S>(_ action: IOSEditAction, in runtime: Runtime<S>) -> Bool {
        canPerform(action, in: context(of: runtime))
    }

    /// Executes an editing action against the focused field or page selection
    /// (`RuntimeCore::perform_edit_action`) by routing the primary-command chord the runtime already
    /// handles (⌘C / ⌘X / ⌘V / ⌘A), after the same availability checks. Returns whether it ran; the
    /// host should wake its frame loop (and flush the clipboard) when it did.
    @MainActor
    @discardableResult
    public static func perform<S>(_ action: IOSEditAction, in runtime: Runtime<S>, at now: Double) -> Bool {
        let ctx = context(of: runtime)
        guard canPerform(action, in: ctx) else { return false }
        if action == .selectAll && !ctx.focusedInput {
            return runtime.selectAllKey()
        }
        return runtime.keyDown(action.keyEvent, at: now)
    }
}

#if canImport(UIKit) && os(iOS)
public extension IOSEditAction {
    /// Maps a responder selector (`#selector(UIResponderStandardEditActions.copy(_:))`, ...).
    static func from(_ selector: Selector) -> IOSEditAction? {
        fromSelector(NSStringFromSelector(selector))
    }
}
#endif
