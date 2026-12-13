import Foundation
#if os(Windows) && canImport(WinSDK)
import WinSDK
#if canImport(CRuneWin32)
import CRuneWin32
#endif
#endif

// MARK: - Windows message dialogs (`crates/rune/src/message_dialog/windows.rs`)
//
// Resolve TaskDialogIndirect at run time so custom labels work where Common Controls
// supports them. Keep the stock MessageBoxW mapping for older or unavailable controls.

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
        @DialogButtonIndex var okIndex: Int?
        @DialogButtonIndex var yesIndex: Int?
        @DialogButtonIndex var noIndex: Int?
        @DialogButtonIndex var cancelIndex: Int?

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

    /// Owns every pointer passed to TaskDialogIndirect for the duration of its modal loop.
    struct PreparedTaskDialog {
        let plan: TaskDialogPlan
        let text: [UInt16]
        let fields: UInt32
        let buttonIds: [Int32]
        let icon: Int32

        init(_ dialog: MessageDialog) {
            let plan = TaskDialogPlan(dialog)
            var text: [UInt16] = []
            var fields: UInt32 = 0
            for (index, field) in [plan.windowTitle, plan.mainInstruction, plan.content].enumerated() {
                guard let field else { continue }
                fields |= 1 << index
                text.append(contentsOf: encodeWide(field))
            }
            for button in plan.buttons {
                text.append(contentsOf: encodeWide(button.label))
            }
            self.plan = plan
            self.text = text
            self.fields = fields
            self.buttonIds = plan.buttons.map(\.id)
            self.icon = switch plan.kind {
            case .info: 0
            case .warning: 1
            case .error: 2
            }
        }

        /// A failed call can use MessageBoxW. A successful dismissal must never show a second dialog.
        func present(_ show: (
            UnsafePointer<UInt16>, UInt32, UInt32, UnsafePointer<Int32>, UInt32,
            Int32, Int32, Int32, UnsafeMutablePointer<Int32>
        ) -> Int32) -> MessageResult? {
            guard let length = UInt32(exactly: text.count),
                  let count = UInt32(exactly: buttonIds.count) else { return nil }
            return text.withUnsafeBufferPointer { words in
                buttonIds.withUnsafeBufferPointer { ids in
                    guard let words = words.baseAddress, let ids = ids.baseAddress else { return nil }
                    var pressed: Int32 = 0
                    guard show(words, length, fields, ids, count, plan.defaultButtonId,
                               icon, plan.allowCancellation ? 1 : 0, &pressed) != 0
                    else { return nil }
                    return plan.mapPressed(pressed)
                }
            }
        }
    }

    #if os(Windows) && canImport(WinSDK)
    enum Live {
        static func show(_ dialog: MessageDialog) -> MessageResult {
            #if canImport(CRuneWin32)
            let prepared = PreparedTaskDialog(dialog)
            if let result = prepared.present(rune_win_task_dialog) { return result }
            #endif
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
