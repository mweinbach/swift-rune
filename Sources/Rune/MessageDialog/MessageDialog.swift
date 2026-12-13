import Foundation

// MARK: - Native modal message dialogs (`crates/rune/src/message_dialog.rs`)

/// Zero represents an absent choice. Storing the one-based button index keeps the
/// optional response slots in the Zenity, KDialog and MessageBox plans at four bytes.
@propertyWrapper
internal struct DialogButtonIndex: Sendable, Equatable {
    private var encoded: UInt32 = 0

    init(wrappedValue: Int?) { self.wrappedValue = wrappedValue }

    var wrappedValue: Int? {
        get { encoded == 0 ? nil : Int(encoded - 1) }
        set {
            guard let newValue, let index = UInt32(exactly: newValue), index < .max else {
                encoded = 0
                return
            }
            encoded = index + 1
        }
    }
}

/// Severity and system icon shown by a `MessageDialog` (`message_dialog::MessageKind`).
public enum MessageKind: Sendable, Equatable, Hashable {
    /// Informational notice (default).
    case info
    /// Caution or confirmation before an important action.
    case warning
    /// Critical failure or error condition.
    case error
}

/// Semantic role of a `MessageButton` (`message_dialog::MessageButtonRole`).
public enum MessageButtonRole: Sendable, Equatable, Hashable {
    /// Standard action button.
    case normal
    /// Primary / default action button activated by Enter / Return.
    case `default`
    /// Cancel / dismiss button activated by Escape or closing the dialog.
    case cancel
    /// Destructive action button (styled as destructive on macOS 11+).
    case destructive
}

/// A button shown in a `MessageDialog` (`message_dialog::MessageButton`).
public struct MessageButton: Sendable, Equatable, Hashable, ExpressibleByStringLiteral {
    /// The button's visible text label.
    public let label: String
    /// The button's semantic role.
    public private(set) var role: MessageButtonRole

    /// Creates a standard action button with `label`.
    public init(_ label: String) {
        self.label = label
        self.role = .normal
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    private init(_ label: String, role: MessageButtonRole) {
        self.label = label
        self.role = role
    }

    /// Creates a primary / default action button activated by Enter / Return.
    public static func defaultAction(_ label: String) -> MessageButton { MessageButton(label, role: .default) }

    /// Creates a cancel button activated by Escape or dismissing the dialog.
    public static func cancel(_ label: String) -> MessageButton { MessageButton(label, role: .cancel) }

    /// Creates a destructive action button (for example `"Quit Anyway"` or `"Delete"`).
    public static func destructive(_ label: String) -> MessageButton { MessageButton(label, role: .destructive) }

    /// Overrides the button's semantic role.
    public func withRole(_ role: MessageButtonRole) -> MessageButton {
        var copy = self; copy.role = role; return copy
    }
}

/// Outcome of presenting a `MessageDialog` (`message_dialog::MessageResult`).
public enum MessageResult: Sendable, Equatable, Hashable {
    /// The user clicked the button at this 0-based index into `MessageDialog.effectiveButtons`.
    case clicked(Int)
    /// The dialog was shown and dismissed without selecting a button.
    case dismissed
    /// No native message dialog could be shown on this platform or environment (headless, Web,
    /// Android, iOS, off-main-thread macOS, or Linux without `zenity` / `kdialog`).
    case unsupported

    /// The clicked button index, or `nil` if dismissed or unsupported.
    public var clicked: Int? {
        if case .clicked(let index) = self { return index }
        return nil
    }

    /// Whether the dialog was dismissed without selecting a button.
    public var isDismissed: Bool { self == .dismissed }

    /// Whether a native dialog was presented (either clicked or dismissed).
    public var isSupported: Bool { self != .unsupported }
}

/// Builder for a blocking, platform-native modal message dialog (`message_dialog::MessageDialog`).
///
/// Unlike in-window overlays such as RuneKit's `Dialog`, `MessageDialog` talks directly to the
/// operating system so an app can present a blocking system-styled alert before `App.run` opens a
/// window, when startup fails early, or during `onClose` / `onQuit` confirmation:
///
/// - **macOS**: AppKit `NSAlert`. Must be invoked on the main thread; returns `.unsupported`
///   off the main thread.
/// - **Windows** uses `TaskDialogIndirect` for custom button labels and falls back to
///   `MessageBoxW` when Common Controls cannot present the dialog.
/// - **Linux**: `zenity` with `kdialog` fallback when a graphical session (`DISPLAY` or
///   `WAYLAND_DISPLAY`) is present; `.unsupported` when headless or neither helper is installed.
/// - **Web, Android, iOS, and headless runs**: `.unsupported` (`show()` returns `nil`).
///
/// When no buttons are configured, a single default `"OK"` button is presented.
public struct MessageDialog: Sendable, Equatable, Hashable {
    /// Configured window title (empty if unset).
    public private(set) var titleText: String = ""
    /// Configured primary message text.
    public private(set) var messageText: String
    /// Configured secondary detail text, if any.
    public private(set) var detailText: String?
    /// Configured severity kind.
    public private(set) var messageKind: MessageKind = .info
    /// Explicitly configured buttons (may be empty before `effectiveButtons` applies the default).
    public private(set) var buttonList: [MessageButton] = []

    /// Creates an informational dialog with the primary `message`.
    public init(_ message: String = "") {
        self.messageText = message
    }

    /// Creates an informational dialog (`.info`).
    public static func info(_ message: String) -> MessageDialog { MessageDialog(message) }

    /// Creates a warning dialog (`.warning`).
    public static func warning(_ message: String) -> MessageDialog { MessageDialog(message).kind(.warning) }

    /// Creates an error dialog (`.error`).
    public static func error(_ message: String) -> MessageDialog { MessageDialog(message).kind(.error) }

    /// Sets the dialog window title (titlebar on Windows and Linux; fallback heading on macOS if
    /// `message` is empty).
    public func title(_ title: String) -> MessageDialog {
        var copy = self; copy.titleText = title; return copy
    }

    /// Sets the primary message heading.
    public func message(_ message: String) -> MessageDialog {
        var copy = self; copy.messageText = message; return copy
    }

    /// Sets optional secondary explanatory text shown below the primary message.
    public func detail(_ detail: String) -> MessageDialog {
        var copy = self; copy.detailText = detail.isEmpty ? nil : detail; return copy
    }

    /// Sets the dialog severity.
    public func kind(_ kind: MessageKind) -> MessageDialog {
        var copy = self; copy.messageKind = kind; return copy
    }

    /// Appends one button to the dialog.
    public func button(_ button: MessageButton) -> MessageDialog {
        var copy = self; copy.buttonList.append(button); return copy
    }

    /// Appends multiple buttons to the dialog.
    public func buttons<S: Sequence>(_ buttons: S) -> MessageDialog where S.Element == MessageButton {
        var copy = self; copy.buttonList.append(contentsOf: buttons); return copy
    }

    /// Convenience helper that appends a primary default button and a cancel button.
    public func okCancel(_ okLabel: String, _ cancelLabel: String) -> MessageDialog {
        button(.defaultAction(okLabel)).button(.cancel(cancelLabel))
    }

    /// The buttons that will be presented, defaulting to a single `"OK"` default button.
    public var effectiveButtons: [MessageButton] {
        buttonList.isEmpty ? [.defaultAction("OK")] : buttonList
    }

    /// The 0-based index of the default button in `effectiveButtons`: the first `.default`, else
    /// the first `.normal`, else the first `.cancel` (never an unmarked destructive button), else 0.
    public var defaultButtonIndex: Int? {
        MessageDialog.resolveDefaultButtonIndex(effectiveButtons)
    }

    /// The 0-based index of the first `.cancel` button in `effectiveButtons`, if any.
    public var cancelButtonIndex: Int? {
        MessageDialog.resolveCancelButtonIndex(effectiveButtons)
    }

    /// Whether native message dialogs are available in the current environment. Always `false`
    /// in headless/test runs and on Web, Android, and iOS.
    public static var isSupported: Bool {
        if headless() { return false }
        return MessageDialogSystem.isSupported()
    }

    /// Presents the native modal dialog and returns the full `MessageResult`. Headless runs and
    /// tests never spawn OS UI and return `.unsupported`.
    public func tryShow() -> MessageResult {
        if OffscreenScope.dialogsSuppressed || MessageDialog.headless() { return .unsupported }
        return MessageDialogSystem.show(self)
    }

    /// Presents the native modal dialog and returns the clicked button index, or `nil` if
    /// dismissed or unsupported.
    @discardableResult
    public func show() -> Int? {
        tryShow().clicked
    }

    // MARK: Shared helpers

    internal static func resolveDefaultButtonIndex(_ buttons: [MessageButton]) -> Int? {
        if buttons.isEmpty { return nil }
        return buttons.firstIndex { $0.role == .default }
            ?? buttons.firstIndex { $0.role == .normal }
            ?? buttons.firstIndex { $0.role == .cancel }
            ?? 0
    }

    internal static func resolveCancelButtonIndex(_ buttons: [MessageButton]) -> Int? {
        buttons.firstIndex { $0.role == .cancel }
    }

    internal static func combinedBody(_ message: String, _ detail: String?) -> String {
        let detail = detail.flatMap { $0.isEmpty ? nil : $0 }
        switch (message.isEmpty, detail) {
        case (false, .some(let d)): return "\(message)\n\n\(d)"
        case (false, .none): return message
        case (true, .some(let d)): return d
        case (true, .none): return ""
        }
    }

    internal static func headless() -> Bool {
        DesktopServicesHeadless.isHeadless(memoryEnv: nil)
    }
}

// MARK: - Platform dispatch

internal enum MessageDialogSystem {
    static func isSupported() -> Bool {
        #if os(macOS) && canImport(AppKit)
        return MessageDialogMacOS.Live.isSupported()
        #elseif os(Windows) && canImport(WinSDK)
        return true
        #elseif os(Linux)
        return MessageDialogLinux.Live.isSupported()
        #else
        return false
        #endif
    }

    static func show(_ dialog: MessageDialog) -> MessageResult {
        #if os(macOS) && canImport(AppKit)
        return MessageDialogMacOS.Live.show(dialog)
        #elseif os(Windows) && canImport(WinSDK)
        return MessageDialogWindows.Live.show(dialog)
        #elseif os(Linux)
        return MessageDialogLinux.Live.show(dialog)
        #else
        return .unsupported
        #endif
    }
}
