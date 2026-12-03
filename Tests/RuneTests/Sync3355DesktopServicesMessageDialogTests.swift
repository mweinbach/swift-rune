import XCTest
import Foundation
#if os(macOS)
import AppKit
#endif
@testable import Rune

/// Ports `crates/rune/src/message_dialog/tests.rs` (upstream 7de971b0e): builder defaults, button
/// role resolution, headless handling, Windows `TASKDIALOGCONFIG` / `MessageBoxW` mapping, macOS
/// `NSAlert` response mapping, and Linux `zenity` / `kdialog` argument and exit-code parsing.
final class Sync3355DesktopServicesMessageDialogTests: XCTestCase {
    private typealias Mac = MessageDialogMacOS
    private typealias Linux = MessageDialogLinux
    private typealias Win = MessageDialogWindows

    func testBuilderDefaultsAndAccessors() {
        let plain = MessageDialog("Hello")
        XCTAssertEqual(plain.titleText, "")
        XCTAssertEqual(plain.messageText, "Hello")
        XCTAssertNil(plain.detailText)
        XCTAssertEqual(plain.messageKind, .info)
        XCTAssertTrue(plain.buttonList.isEmpty)
        XCTAssertEqual(plain.effectiveButtons, [.defaultAction("OK")])
        XCTAssertEqual(plain.defaultButtonIndex, 0)
        XCTAssertNil(plain.cancelButtonIndex)
        XCTAssertEqual(MessageDialog.info("x"), MessageDialog("x"))

        let warning = MessageDialog.warning("Quit with running tasks?")
            .title("Confirm Quit")
            .detail("Background uploads will be cancelled if you quit now.")
            .button(.destructive("Quit"))
            .button(.cancel("Cancel"))
        XCTAssertEqual(warning.messageKind, .warning)
        XCTAssertEqual(warning.titleText, "Confirm Quit")
        XCTAssertEqual(warning.detailText, "Background uploads will be cancelled if you quit now.")
        XCTAssertEqual(warning.buttonList.map(\.label), ["Quit", "Cancel"])
        XCTAssertEqual(warning.buttonList.map(\.role), [.destructive, .cancel])
        // Destructive is never the implicit default: falls back to Cancel.
        XCTAssertEqual(warning.defaultButtonIndex, 1)
        XCTAssertEqual(warning.cancelButtonIndex, 1)

        XCTAssertEqual(MessageDialog.error("boom").messageKind, .error)
        XCTAssertNil(MessageDialog("m").detail("").detailText, "empty detail clears")
        XCTAssertEqual(MessageDialog("a").message("b").messageText, "b")

        let ok = MessageDialog("Save?").okCancel("Save", "Cancel")
        XCTAssertEqual(ok.buttonList, [.defaultAction("Save"), .cancel("Cancel")])
        XCTAssertEqual(ok.defaultButtonIndex, 0)
        XCTAssertEqual(ok.cancelButtonIndex, 1)

        let fromLiterals = MessageDialog("Pick").buttons(["One", "Two"])
        XCTAssertEqual(fromLiterals.buttonList.map(\.role), [.normal, .normal])
        XCTAssertEqual(MessageButton("x").withRole(.cancel).role, .cancel)
    }

    func testDefaultAndCancelButtonResolution() {
        XCTAssertNil(MessageDialog.resolveDefaultButtonIndex([]))
        XCTAssertEqual(MessageDialog.resolveDefaultButtonIndex(["A", .defaultAction("B")]), 1)
        XCTAssertEqual(MessageDialog.resolveDefaultButtonIndex([.cancel("C"), "N"]), 1)
        XCTAssertEqual(MessageDialog.resolveDefaultButtonIndex([.destructive("D"), .cancel("C")]), 1)
        XCTAssertEqual(MessageDialog.resolveDefaultButtonIndex([.destructive("D")]), 0)
        XCTAssertEqual(MessageDialog.resolveCancelButtonIndex(["A", .cancel("B"), .cancel("C")]), 1)
        XCTAssertNil(MessageDialog.resolveCancelButtonIndex(["A"]))
    }

    func testMessageResultHelpers() {
        XCTAssertEqual(MessageResult.clicked(2).clicked, 2)
        XCTAssertNil(MessageResult.dismissed.clicked)
        XCTAssertNil(MessageResult.unsupported.clicked)
        XCTAssertTrue(MessageResult.dismissed.isDismissed)
        XCTAssertFalse(MessageResult.clicked(0).isDismissed)
        XCTAssertTrue(MessageResult.clicked(0).isSupported)
        XCTAssertTrue(MessageResult.dismissed.isSupported)
        XCTAssertFalse(MessageResult.unsupported.isSupported)
    }

    func testHeadlessNeverShowsNativeUI() {
        XCTAssertTrue(MessageDialog.headless())
        XCTAssertFalse(MessageDialog.isSupported)
        let dialog = MessageDialog.error("fatal").button("OK")
        XCTAssertEqual(dialog.tryShow(), .unsupported)
        XCTAssertNil(dialog.show())
    }

    func testCombinedBody() {
        XCTAssertEqual(MessageDialog.combinedBody("Main", "Detail"), "Main\n\nDetail")
        XCTAssertEqual(MessageDialog.combinedBody("Main", nil), "Main")
        XCTAssertEqual(MessageDialog.combinedBody("Main", ""), "Main")
        XCTAssertEqual(MessageDialog.combinedBody("", "Detail"), "Detail")
        XCTAssertEqual(MessageDialog.combinedBody("", nil), "")
    }

    func testMacOSAlertStyleTextsKeyEquivalentsAndModalResponses() {
        XCTAssertEqual(Mac.alertStyleRaw(.info), Mac.nsAlertStyleInformational)
        XCTAssertEqual(Mac.alertStyleRaw(.warning), Mac.nsAlertStyleWarning)
        XCTAssertEqual(Mac.alertStyleRaw(.error), Mac.nsAlertStyleCritical)

        XCTAssertEqual(Mac.mapModalResponse(1000, buttonCount: 2), .clicked(0))
        XCTAssertEqual(Mac.mapModalResponse(1001, buttonCount: 2), .clicked(1))
        XCTAssertEqual(Mac.mapModalResponse(1002, buttonCount: 2), .dismissed)
        XCTAssertEqual(Mac.mapModalResponse(-1000, buttonCount: 2), .dismissed)
        XCTAssertEqual(Mac.mapModalResponse(0, buttonCount: 1), .dismissed)

        let titled = MessageDialog("").title("Fallback Heading").detail("More")
        XCTAssertEqual(Mac.resolveTexts(titled).primary, "Fallback Heading")
        XCTAssertEqual(Mac.resolveTexts(titled).informative, "More")
        let both = MessageDialog("Primary").title("Ignored")
        XCTAssertEqual(Mac.resolveTexts(both).primary, "Primary")
        XCTAssertEqual(Mac.resolveTexts(both).informative, "")

        // Default at 1, cancel at 0: button 0 gets Escape, button 1 Return.
        XCTAssertEqual(Mac.buttonKeyEquivalent(index: 0, defaultIndex: 1, cancelIndex: 0), "\u{1b}")
        XCTAssertEqual(Mac.buttonKeyEquivalent(index: 1, defaultIndex: 1, cancelIndex: 0), "\r")
        // Default at 1, no cancel: button 0 cleared so Return does not hit it.
        XCTAssertEqual(Mac.buttonKeyEquivalent(index: 0, defaultIndex: 1, cancelIndex: nil), "")
        XCTAssertNil(Mac.buttonKeyEquivalent(index: 2, defaultIndex: 1, cancelIndex: nil))
        XCTAssertEqual(Mac.buttonKeyEquivalent(index: 0, defaultIndex: 0, cancelIndex: nil), "\r")

        #if os(macOS)
        XCTAssertEqual(NSAlert.Style.warning.rawValue, Mac.nsAlertStyleWarning)
        XCTAssertEqual(NSAlert.Style.informational.rawValue, Mac.nsAlertStyleInformational)
        XCTAssertEqual(NSAlert.Style.critical.rawValue, Mac.nsAlertStyleCritical)
        XCTAssertEqual(NSApplication.ModalResponse.alertFirstButtonReturn.rawValue, Mac.nsAlertFirstButtonReturn)
        #endif
    }

    func testLinuxDisplayEnvAndZenitySingleButtonPlan() {
        XCTAssertTrue(Linux.hasDisplayEnv(display: ":0", waylandDisplay: nil))
        XCTAssertTrue(Linux.hasDisplayEnv(display: nil, waylandDisplay: "wayland-0"))
        XCTAssertFalse(Linux.hasDisplayEnv(display: "", waylandDisplay: ""))
        XCTAssertFalse(Linux.hasDisplayEnv(display: nil, waylandDisplay: nil))

        let plan = Linux.buildZenityPlan(MessageDialog.error("Disk <full> & failing").title("Oops").detail("Free space"))
        XCTAssertEqual(plan.args, ["--error", "--ok-label=OK", "--title=Oops", "--text=Disk <full> & failing\n\nFree space", "--no-markup"])
        XCTAssertEqual(plan.okIndex, 0)
        XCTAssertNil(plan.cancelIndex)
        XCTAssertTrue(plan.extraButtons.isEmpty)
        XCTAssertEqual(Linux.parseZenityOutput(exitCode: 0, stdout: "", plan: plan), .clicked(0))
        XCTAssertEqual(Linux.parseZenityOutput(exitCode: 1, stdout: "", plan: plan), .dismissed)
        XCTAssertEqual(Linux.parseZenityOutput(exitCode: nil, stdout: "", plan: plan), .dismissed)

        XCTAssertEqual(Linux.buildZenityPlan(MessageDialog("i")).args.first, "--info")
        XCTAssertEqual(Linux.buildZenityPlan(MessageDialog.warning("w")).args.first, "--warning")
    }

    func testLinuxZenityQuestionPlanWithExtrasAndParsing() {
        let dialog = MessageDialog.warning("Unsaved changes")
            .button(.defaultAction("Save"))
            .button(.destructive("Discard"))
            .button(.cancel("Cancel"))
        let plan = Linux.buildZenityPlan(dialog)
        XCTAssertEqual(plan.args, [
            "--question", "--ok-label=Save", "--cancel-label=Cancel", "--extra-button=Discard",
            "--text=Unsaved changes", "--no-markup",
        ])
        XCTAssertEqual(plan.okIndex, 0)
        XCTAssertEqual(plan.cancelIndex, 2)
        XCTAssertEqual(plan.extraButtons.map(\.label), ["Discard"])
        XCTAssertEqual(plan.extraButtons.map(\.index), [1])
        XCTAssertEqual(Linux.parseZenityOutput(exitCode: 0, stdout: "", plan: plan), .clicked(0))
        XCTAssertEqual(Linux.parseZenityOutput(exitCode: 1, stdout: "Discard\n", plan: plan), .clicked(1))
        XCTAssertEqual(Linux.parseZenityOutput(exitCode: 1, stdout: "", plan: plan), .clicked(2))
        XCTAssertEqual(Linux.parseZenityOutput(exitCode: 5, stdout: "", plan: plan), .dismissed)

        // Default is also the cancel button: OK goes to the first non-cancel button.
        let cancelOnly = Linux.buildZenityPlan(MessageDialog("q").button(.destructive("Delete")).button(.cancel("Keep")))
        XCTAssertEqual(cancelOnly.okIndex, 0)
        XCTAssertEqual(cancelOnly.cancelIndex, 1)
        XCTAssertEqual(Array(cancelOnly.args.prefix(3)), ["--question", "--ok-label=Delete", "--cancel-label=Keep"])

        // No cancel role: cancel label goes to the first button that is not OK.
        let noCancel = Linux.buildZenityPlan(MessageDialog("q").button("A").button(.defaultAction("B")))
        XCTAssertEqual(noCancel.okIndex, 1)
        XCTAssertEqual(noCancel.cancelIndex, 0)
        XCTAssertEqual(Array(noCancel.args.prefix(3)), ["--question", "--ok-label=B", "--cancel-label=A"])
    }

    func testLinuxKdialogPlansAndParsing() {
        let single = Linux.buildKdialogPlan(MessageDialog.warning("Heads up").title("T"))
        XCTAssertEqual(single.args, ["--title", "T", "--sorry", "Heads up", "--ok-label", "OK"])
        XCTAssertEqual(Linux.parseKdialogOutput(exitCode: 0, plan: single), .clicked(0))
        XCTAssertEqual(Linux.parseKdialogOutput(exitCode: 1, plan: single), .dismissed)
        XCTAssertEqual(Linux.buildKdialogPlan(MessageDialog("i")).args.first, "--msgbox")
        XCTAssertEqual(Linux.buildKdialogPlan(MessageDialog.error("e")).args.first, "--error")

        let two = Linux.buildKdialogPlan(MessageDialog("Proceed?").button("Yes").button(.cancel("No")))
        XCTAssertEqual(two.args, ["--yesno", "Proceed?", "--yes-label", "Yes", "--no-label", "No"])
        XCTAssertEqual(Linux.parseKdialogOutput(exitCode: 0, plan: two), .clicked(0))
        XCTAssertEqual(Linux.parseKdialogOutput(exitCode: 1, plan: two), .clicked(1))
        XCTAssertEqual(Linux.parseKdialogOutput(exitCode: 2, plan: two), .dismissed)
        XCTAssertEqual(Linux.buildKdialogPlan(MessageDialog.error("x").button("a").button("b")).args.first, "--warningyesno")

        let three = Linux.buildKdialogPlan(MessageDialog.warning("Unsaved").button(.cancel("Cancel")).button("Save").button(.destructive("Discard")))
        XCTAssertEqual(three.args, [
            "--warningyesnocancel", "Unsaved", "--yes-label", "Save", "--no-label", "Discard", "--cancel-label", "Cancel",
        ])
        XCTAssertEqual(three.yesIndex, 1)
        XCTAssertEqual(three.noIndex, 2)
        XCTAssertEqual(three.cancelIndex, 0)
        XCTAssertEqual(Linux.parseKdialogOutput(exitCode: 2, plan: three), .clicked(0))
        XCTAssertEqual(Linux.parseKdialogOutput(exitCode: 1, plan: three), .clicked(2))
        XCTAssertEqual(Linux.parseKdialogOutput(exitCode: 0, plan: three), .clicked(1))
        XCTAssertEqual(Linux.parseKdialogOutput(exitCode: nil, plan: three), .dismissed)
        XCTAssertEqual(Linux.buildKdialogPlan(MessageDialog("i").buttons(["a", "b", "c"])).args.first, "--yesnocancel")
    }

    func testWindowsWideEncodingButtonIdsAndTaskDialogMapping() {
        XCTAssertEqual(Win.encodeWide("Hi"), [0x48, 0x69, 0])
        XCTAssertEqual(Win.encodeWide("a\0b"), [0x61, 0x62, 0])
        XCTAssertEqual(Win.encodeWide("😀"), [0xD83D, 0xDE00, 0])
        XCTAssertEqual(Win.buttonId(forIndex: 0), 1000)
        XCTAssertEqual(Win.buttonId(forIndex: 3), 1003)
        XCTAssertNil(Win.buttonId(forIndex: Int(Int32.max)))

        XCTAssertTrue(Win.allowCancellation(buttonCount: 1, cancelIndex: nil))
        XCTAssertTrue(Win.allowCancellation(buttonCount: 3, cancelIndex: 2))
        XCTAssertFalse(Win.allowCancellation(buttonCount: 2, cancelIndex: nil))

        XCTAssertEqual(Win.mapTaskDialogButton(pressedId: 1001, buttonCount: 2, cancelIndex: nil), .clicked(1))
        XCTAssertEqual(Win.mapTaskDialogButton(pressedId: 1005, buttonCount: 2, cancelIndex: nil), .dismissed)
        XCTAssertEqual(Win.mapTaskDialogButton(pressedId: Win.win32IDCANCEL, buttonCount: 2, cancelIndex: 1), .clicked(1))
        XCTAssertEqual(Win.mapTaskDialogButton(pressedId: Win.win32IDCANCEL, buttonCount: 2, cancelIndex: nil), .dismissed)
        XCTAssertEqual(Win.mapTaskDialogButton(pressedId: Win.win32IDOK, buttonCount: 2, cancelIndex: nil), .dismissed)

        let plan = Win.TaskDialogPlan(
            MessageDialog.warning("Quit?").title("App").detail("Unsaved work")
                .button(.destructive("Quit")).button(.cancel("Cancel"))
        )
        XCTAssertEqual(plan.windowTitle, "App")
        XCTAssertEqual(plan.mainInstruction, "Quit?")
        XCTAssertEqual(plan.content, "Unsaved work")
        XCTAssertEqual(plan.kind, .warning)
        XCTAssertEqual(plan.buttons, [.init(id: 1000, label: "Quit"), .init(id: 1001, label: "Cancel")])
        XCTAssertEqual(plan.defaultButtonId, 1001)
        XCTAssertTrue(plan.allowCancellation)
        XCTAssertEqual(plan.cancelIndex, 1)
        XCTAssertEqual(plan.mapPressed(1000), .clicked(0))

        let bare = Win.TaskDialogPlan(MessageDialog(""))
        XCTAssertNil(bare.windowTitle)
        XCTAssertNil(bare.mainInstruction)
        XCTAssertNil(bare.content)
        XCTAssertEqual(bare.buttons, [.init(id: 1000, label: "OK")])
        XCTAssertEqual(bare.defaultButtonId, 1000)
        XCTAssertTrue(bare.allowCancellation)
    }

    func testWindowsMessageBoxFallbackPlans() {
        let single = Win.MessageBoxPlan(MessageDialog.error("Fatal").title("App").detail("Details"))
        XCTAssertEqual(single.title, "App")
        XCTAssertEqual(single.body, "Fatal\n\nDetails")
        XCTAssertEqual(single.flags, Win.mbOK | Win.mbICONERROR | Win.mbDEFBUTTON1)
        XCTAssertEqual(single.mapResponse(Win.win32IDOK), .clicked(0))
        XCTAssertEqual(single.mapResponse(Win.win32IDCANCEL), .dismissed)

        let okCancel = Win.MessageBoxPlan(MessageDialog.warning("Proceed?").button(.cancel("Cancel")).button("Go"))
        XCTAssertEqual(okCancel.flags, Win.mbOKCANCEL | Win.mbICONWARNING | Win.mbDEFBUTTON1)
        XCTAssertEqual(okCancel.okIndex, 1)
        XCTAssertEqual(okCancel.cancelIndex, 0)
        XCTAssertEqual(okCancel.mapResponse(Win.win32IDOK), .clicked(1))
        XCTAssertEqual(okCancel.mapResponse(Win.win32IDCANCEL), .clicked(0))

        let cancelDefault = Win.MessageBoxPlan(MessageDialog("q").button(.destructive("Delete")).button(.cancel("Keep")))
        XCTAssertEqual(cancelDefault.flags, Win.mbOKCANCEL | Win.mbICONINFORMATION | Win.mbDEFBUTTON2)

        let yesNo = Win.MessageBoxPlan(MessageDialog("Pick").button("A").button(.defaultAction("B")))
        XCTAssertEqual(yesNo.flags, Win.mbYESNO | Win.mbICONINFORMATION | Win.mbDEFBUTTON2)
        XCTAssertEqual(yesNo.mapResponse(Win.win32IDYES), .clicked(0))
        XCTAssertEqual(yesNo.mapResponse(Win.win32IDNO), .clicked(1))
        XCTAssertEqual(yesNo.mapResponse(Win.win32IDCANCEL), .dismissed)

        let three = Win.MessageBoxPlan(MessageDialog("Unsaved").button("Save").button("Discard").button(.cancel("Cancel")))
        XCTAssertEqual(three.flags, Win.mbYESNOCANCEL | Win.mbICONINFORMATION | Win.mbDEFBUTTON1)
        XCTAssertEqual(three.yesIndex, 0)
        XCTAssertEqual(three.noIndex, 1)
        XCTAssertEqual(three.cancelIndex, 2)
        XCTAssertEqual(three.mapResponse(Win.win32IDCANCEL), .clicked(2))
        XCTAssertEqual(three.mapResponse(42), .dismissed)

        let threeNoDefault = Win.MessageBoxPlan(MessageDialog("x").button(.cancel("C")).button(.destructive("D1")).button(.destructive("D2")))
        // Default falls back to Cancel (index 0) -> MB_DEFBUTTON3.
        XCTAssertEqual(threeNoDefault.flags & 0x0F00, Win.mbDEFBUTTON3)
        XCTAssertEqual(threeNoDefault.yesIndex, 1)
        XCTAssertEqual(threeNoDefault.noIndex, 2)
    }
}
