import Foundation
#if canImport(UIKit) && os(iOS)
import UIKit
#endif

// UIKit standard editing responder actions for `RuneIOSView` (`crates/rune/src/platform/ios/
// edit_actions.rs` + `runtime/input/field_menu.rs::{can_perform_edit_action, perform_edit_action}`,
// including history commands exposed through the native edit menu).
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
    case undo
    case redo

    /// Maps a `UIResponderStandardEditActions` selector name (`"copy:"`, ...) to an action.
    /// Unrecognized selectors (delete and other system actions) return `nil` so the view forwards
    /// them to `super.canPerformAction(_:withSender:)`.
    public static func fromSelector(_ name: String) -> IOSEditAction? {
        switch name {
        case "copy:": return .copy
        case "cut:": return .cut
        case "paste:": return .paste
        case "selectAll:": return .selectAll
        case "undo:": return .undo
        case "redo:": return .redo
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
        case .undo, .redo: ch = "z"
        }
        #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
        return KeyEvent(key: .command(ch), mods: Mods(shift: self == .redo, cmd: true))
        #else
        return KeyEvent(key: .command(ch), mods: Mods(shift: self == .redo, ctrl: true, cmd: true))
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
    public var canUndo: Bool
    public var canRedo: Bool

    public init(focusedInput: Bool = false, disabled: Bool = false, secure: Bool = false, hasSelection: Bool = false,
                nonEmpty: Bool = false, readOnly: Bool = false, hasPasteTarget: Bool = false,
                hasPasteHandler: Bool = false, hasPageSelection: Bool = false, canSelectAllText: Bool = false,
                canUndo: Bool = false, canRedo: Bool = false) {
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
        self.canUndo = canUndo
        self.canRedo = canRedo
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
        case .undo, .redo:
            return fieldUsable && !ctx.readOnly && !ctx.secure && (action == .undo ? ctx.canUndo : ctx.canRedo)
        }
    }

    /// Reads the live focus/selection facts from `runtime` (through the focused field's edit lens, so
    /// queries stay accurate right after out-of-frame edits such as `selectAll:` or `cut:`).
    @MainActor
    public static func context<S>(of runtime: Runtime<S>) -> IOSEditContext {
        runtime.focusedEditContext()
    }

    /// `canPerformAction(_:withSender:)` for a recognized edit action.
    @MainActor
    public static func canPerform<S>(_ action: IOSEditAction, in runtime: Runtime<S>) -> Bool {
        runtime.canPerformEditAction(action)
    }

    /// Execute the focused responder command and latch any clipboard
    /// requests in the same turn, before the host flushes its client.
    @MainActor
    @discardableResult
    public static func perform<S>(_ action: IOSEditAction, in runtime: Runtime<S>, at now: Double) -> Bool {
        runtime.performEditAction(action, at: now)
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
