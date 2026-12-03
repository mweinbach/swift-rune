import Foundation
#if os(macOS) && canImport(AppKit)
import AppKit
#endif

// MARK: - macOS message dialogs (`crates/rune/src/message_dialog/macos.rs`)
//
// Pure style, text, key-equivalent, and modal-response mapping helpers compile everywhere for
// unit tests; the live `NSAlert` backend is `#if os(macOS)`.

internal enum MessageDialogMacOS {
    /// `NSAlertFirstButtonReturn` (`1000`).
    static let nsAlertFirstButtonReturn: Int = 1000

    /// `NSAlertStyleWarning` (`0`).
    static let nsAlertStyleWarning: UInt = 0
    /// `NSAlertStyleInformational` (`1`).
    static let nsAlertStyleInformational: UInt = 1
    /// `NSAlertStyleCritical` (`2`).
    static let nsAlertStyleCritical: UInt = 2

    /// Maps `MessageKind` to AppKit's raw `NSAlertStyle` value.
    static func alertStyleRaw(_ kind: MessageKind) -> UInt {
        switch kind {
        case .info: return nsAlertStyleInformational
        case .warning: return nsAlertStyleWarning
        case .error: return nsAlertStyleCritical
        }
    }

    /// Maps an `NSAlert.runModal()` response to a `MessageResult`. Buttons get sequential codes
    /// starting at `NSAlertFirstButtonReturn`; negative or out-of-range responses are `.dismissed`.
    static func mapModalResponse(_ response: Int, buttonCount: Int) -> MessageResult {
        if response < nsAlertFirstButtonReturn { return .dismissed }
        let offset = response - nsAlertFirstButtonReturn
        return offset < buttonCount ? .clicked(offset) : .dismissed
    }

    /// Resolves `NSAlert`'s `messageText` and `informativeText`; macOS alerts have no titlebar, so
    /// an empty message falls back to the title.
    static func resolveTexts(_ dialog: MessageDialog) -> (primary: String, informative: String) {
        let primary = dialog.messageText.isEmpty ? dialog.titleText : dialog.messageText
        return (primary, dialog.detailText ?? "")
    }

    /// The explicit AppKit `keyEquivalent` for button `index`, if any. AppKit gives button 0
    /// `"\r"` by default; when another button is the resolved default, button 0 is cleared (`""`)
    /// or given Escape (when it is the cancel button) so Return activates the intended button.
    static func buttonKeyEquivalent(index: Int, defaultIndex: Int?, cancelIndex: Int?) -> String? {
        if defaultIndex == index { return "\r" }
        if cancelIndex == index { return "\u{1b}" }
        if index == 0 && defaultIndex != nil { return "" }
        return nil
    }

    #if os(macOS) && canImport(AppKit)
    enum Live {
        static func isSupported() -> Bool {
            Thread.isMainThread
        }

        static func show(_ dialog: MessageDialog) -> MessageResult {
            guard Thread.isMainThread else { return .unsupported }
            return MainActor.assumeIsolated {
                autoreleasepool {
                    // Ensure the shared application exists so `runModal` works before `App.run`.
                    _ = NSApplication.shared

                    let alert = NSAlert()
                    alert.alertStyle = NSAlert.Style(rawValue: alertStyleRaw(dialog.messageKind)) ?? .informational

                    let texts = resolveTexts(dialog)
                    alert.messageText = texts.primary
                    if !texts.informative.isEmpty {
                        alert.informativeText = texts.informative
                    }

                    let buttons = dialog.effectiveButtons
                    let defaultIndex = MessageDialog.resolveDefaultButtonIndex(buttons)
                    let cancelIndex = MessageDialog.resolveCancelButtonIndex(buttons)

                    for (index, button) in buttons.enumerated() {
                        let nsButton = alert.addButton(withTitle: button.label)
                        if let key = buttonKeyEquivalent(index: index, defaultIndex: defaultIndex, cancelIndex: cancelIndex) {
                            nsButton.keyEquivalent = key
                        }
                        if button.role == .destructive {
                            nsButton.hasDestructiveAction = true
                        }
                    }

                    let response = alert.runModal()
                    return mapModalResponse(response.rawValue, buttonCount: buttons.count)
                }
            }
        }
    }
    #endif
}
