import Foundation
#if os(Windows) && canImport(WinSDK)
import WinSDK
#endif

// MARK: - Windows message dialogs (`crates/rune/src/message_dialog/windows.rs`)
//
// Upstream drives `TaskDialogIndirect` (loaded from `comctl32.dll`) and falls back to
// `MessageBoxW`. The configuration, button-ID, UTF-16 encoding, and `MessageBoxW` mapping helpers
// are pure and compile everywhere for unit tests. The live Swift backend presents `MessageBoxW`
// (always available in `user32`), which is upstream's fallback path.

internal enum MessageDialogWindows {
    /// Base Win32 button ID for custom `TASKDIALOG_BUTTON` entries (clear of `IDOK`..`IDCONTINUE`).
    static let buttonIdBase: Int32 = 1000

    static let win32IDOK: Int32 = 1
    static let win32IDCANCEL: Int32 = 2
    static let win32IDYES: Int32 = 6
    static let win32IDNO: Int32 = 7

    static let mbOK: UInt32 = 0x0000_0000
    static let mbOKCANCEL: UInt32 = 0x0000_0001
    static let mbYESNOCANCEL: UInt32 = 0x0000_0003
    static let mbYESNO: UInt32 = 0x0000_0004
    static let mbICONERROR: UInt32 = 0x0000_0010
    static let mbICONWARNING: UInt32 = 0x0000_0030
    static let mbICONINFORMATION: UInt32 = 0x0000_0040
    static let mbDEFBUTTON1: UInt32 = 0x0000_0000
    static let mbDEFBUTTON2: UInt32 = 0x0000_0100
    static let mbDEFBUTTON3: UInt32 = 0x0000_0200

    /// Encodes `text` as a NUL-terminated UTF-16 buffer, stripping interior NULs.
    static func encodeWide(_ text: String) -> [UInt16] {
        var wide: [UInt16] = []
        for scalar in text.unicodeScalars where scalar != "\0" {
            wide.append(contentsOf: String(scalar).utf16)
        }
        wide.append(0)
        return wide
    }

    /// The custom `TASKDIALOG_BUTTON.nButtonID` for button `index`.
    static func buttonId(forIndex index: Int) -> Int32? {
        guard let i = Int32(exactly: index) else { return nil }
        let (sum, overflow) = i.addingReportingOverflow(buttonIdBase)
        return overflow ? nil : sum
    }

    /// Whether `TDF_ALLOW_DIALOG_CANCELLATION` should be enabled for this button set.
    static func allowCancellation(buttonCount: Int, cancelIndex: Int?) -> Bool {
        cancelIndex != nil || buttonCount <= 1
    }

    /// Maps the button ID returned by `TaskDialogIndirect` to a `MessageResult`.
    static func mapTaskDialogButton(pressedId: Int32, buttonCount: Int, cancelIndex: Int?) -> MessageResult {
        if pressedId >= buttonIdBase {
            let index = Int(pressedId - buttonIdBase)
            if index < buttonCount { return .clicked(index) }
        }
        if pressedId == win32IDCANCEL {
            return cancelIndex.map { .clicked($0) } ?? .dismissed
        }
        return .dismissed
    }

    /// Platform-neutral specification of a Win32 `TaskDialogIndirect` call.
    struct TaskDialogPlan: Sendable, Equatable {
        var windowTitle: String?
        var mainInstruction: String?
        var content: String?
        var kind: MessageKind
        var buttons: [ButtonSpec]
        var defaultButtonId: Int32
        var allowCancellation: Bool
        var cancelIndex: Int?

        struct ButtonSpec: Sendable, Equatable {
            var id: Int32
            var label: String
        }

        init(_ dialog: MessageDialog) {
            let effective = dialog.effectiveButtons
            let defaultIndex = MessageDialog.resolveDefaultButtonIndex(effective)
            let cancelIndex = MessageDialog.resolveCancelButtonIndex(effective)
            let buttons: [ButtonSpec] = effective.enumerated().compactMap { i, button in
                guard let id = MessageDialogWindows.buttonId(forIndex: i) else { return nil }
                return ButtonSpec(id: id, label: button.label)
            }
            self.windowTitle = dialog.titleText.isEmpty ? nil : dialog.titleText
            self.mainInstruction = dialog.messageText.isEmpty ? nil : dialog.messageText
            self.content = dialog.detailText.flatMap { $0.isEmpty ? nil : $0 }
            self.kind = dialog.messageKind
            self.allowCancellation = MessageDialogWindows.allowCancellation(buttonCount: buttons.count, cancelIndex: cancelIndex)
            self.buttons = buttons
            self.defaultButtonId = defaultIndex.flatMap(MessageDialogWindows.buttonId(forIndex:)) ?? MessageDialogWindows.buttonIdBase
            self.cancelIndex = cancelIndex
        }

        func mapPressed(_ pressedId: Int32) -> MessageResult {
            MessageDialogWindows.mapTaskDialogButton(pressedId: pressedId, buttonCount: buttons.count, cancelIndex: cancelIndex)
        }
    }

    /// Fallback configuration and return-code mapping for Win32 `MessageBoxW`.
    struct MessageBoxPlan: Sendable, Equatable {
        var title: String
        var body: String
        var flags: UInt32
        var okIndex: Int?
        var yesIndex: Int?
        var noIndex: Int?
        var cancelIndex: Int?

        init(_ dialog: MessageDialog) {
            let effective = dialog.effectiveButtons
            let defaultIndex = MessageDialog.resolveDefaultButtonIndex(effective) ?? 0
            let cancelIndex = MessageDialog.resolveCancelButtonIndex(effective)
            let icon: UInt32
            switch dialog.messageKind {
            case .info: icon = MessageDialogWindows.mbICONINFORMATION
            case .warning: icon = MessageDialogWindows.mbICONWARNING
            case .error: icon = MessageDialogWindows.mbICONERROR
            }
            let planned = MessageDialogWindows.planMessageBoxButtons(effective, defaultIndex: defaultIndex, cancelIndex: cancelIndex)
            self.title = dialog.titleText
            self.body = MessageDialog.combinedBody(dialog.messageText, dialog.detailText)
            self.flags = planned.buttonFlags | icon | planned.defaultFlags
            self.okIndex = planned.ok
            self.yesIndex = planned.yes
            self.noIndex = planned.no
            self.cancelIndex = planned.cancel
        }

        func mapResponse(_ ret: Int32) -> MessageResult {
            func clicked(_ index: Int?) -> MessageResult { index.map { .clicked($0) } ?? .dismissed }
            switch ret {
            case MessageDialogWindows.win32IDOK: return clicked(okIndex)
            case MessageDialogWindows.win32IDYES: return clicked(yesIndex)
            case MessageDialogWindows.win32IDNO: return clicked(noIndex)
            case MessageDialogWindows.win32IDCANCEL: return clicked(cancelIndex)
            default: return .dismissed
            }
        }
    }

    static func planMessageBoxButtons(
        _ buttons: [MessageButton],
        defaultIndex: Int,
        cancelIndex: Int?
    ) -> (buttonFlags: UInt32, defaultFlags: UInt32, ok: Int?, yes: Int?, no: Int?, cancel: Int?) {
        switch buttons.count {
        case 0, 1:
            return (mbOK, mbDEFBUTTON1, 0, nil, nil, cancelIndex)
        case 2:
            if let c = cancelIndex {
                let primary = c == 0 ? 1 : 0
                let def = defaultIndex == c ? mbDEFBUTTON2 : mbDEFBUTTON1
                return (mbOKCANCEL, def, primary, nil, nil, c)
            }
            let def = defaultIndex == 1 ? mbDEFBUTTON2 : mbDEFBUTTON1
            return (mbYESNO, def, nil, 0, 1, nil)
        default:
            let c = cancelIndex ?? 2
            let nonCancel = (0..<buttons.count).filter { $0 != c }
            let yes = nonCancel.first ?? 0
            let no = nonCancel.count > 1 ? nonCancel[1] : 1
            let def: UInt32
            if defaultIndex == no {
                def = mbDEFBUTTON2
            } else if defaultIndex == c {
                def = mbDEFBUTTON3
            } else {
                def = mbDEFBUTTON1
            }
            return (mbYESNOCANCEL, def, nil, yes, no, c)
        }
    }

    #if os(Windows) && canImport(WinSDK)
    enum Live {
        static func show(_ dialog: MessageDialog) -> MessageResult {
            let plan = MessageBoxPlan(dialog)
            let title = encodeWide(plan.title)
            let body = encodeWide(plan.body)
            let parent = GetActiveWindow()
            let ret: Int32 = body.withUnsafeBufferPointer { bodyPtr in
                title.withUnsafeBufferPointer { titlePtr in
                    MessageBoxW(parent, bodyPtr.baseAddress, plan.title.isEmpty ? nil : titlePtr.baseAddress, UINT(plan.flags))
                }
            }
            if ret == 0 { return .unsupported }
            return plan.mapResponse(ret)
        }
    }
    #endif
}
