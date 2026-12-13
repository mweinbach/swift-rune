import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Android touch selection and floating toolbar")
struct AndroidSelectionHostTests {
    private struct Editor {
        var text = TextEdit("alpha beta gamma")
        var secure = false
    }

    private func page(_ id: String, secure: Bool = false) -> AppWindowSpec<Editor> {
        let app = App(title: id, size: Vec2(320, 120), state: Editor(secure: secure)) { state, _ in
            let field: El<Editor> = textInput(key: "field", \Editor.text).size(300, 42)
            return state.secure ? field.secure() : field
        }
        return .fromApp(id, app)
    }

    private func prepare(secure: Bool = false) throws -> (AndroidHostCoordinator, Runtime<Editor>) {
        let host = AndroidHostCoordinator()
        host.pages.setInitial([page("root", secure: secure).boxed()])
        host.handle(.surfaceCreated(widthPx: 640, heightPx: 240, scale: 2, dark: false))
        host.handle(.resumed)
        host.handle(.frame)
        let runtime = try #require((host.pages.topPage as? AndroidTypedPage<Editor>)?.underlyingRuntime)
        #expect(runtime.textMenus)
        runtime.update { state, tx in
            state.text.setSelection(anchor: 6, focus: 10)
            tx.focus("field")
        }
        host.handle(.frame)
        #expect(runtime.openSelectionTextMenu())
        host.handle(.frame)
        return (host, runtime)
    }

    @Test func screenCoordinatesAndDragReopenMenusOnTheCurrentPage() throws {
        let (host, rt) = try prepare()
        let initial = host.lastSelectionPresentation
        #expect(initial.toolbarActions.contains(.copy))
        #expect(initial.toolbarActions.contains(.cut))
        let end = try #require(initial.end)
        let packet = AndroidSelectionPacket(initial, scale: 2)
        #expect(packet.end == [end.x * 2, end.top * 2, end.bottom * 2])
        #expect(packet.rect[3] >= 2 * (end.bottom + AndroidSelection.handleTargetDp))
        let bytes = try JSONSerialization.data(withJSONObject: ["x": end.x * 2, "y": end.midY * 2])
        let event = try #require(AndroidSelectionEvent.fromView("handleGrab", id: 1, data: bytes, scale: 2, now: 0))
        #expect(event == .handleGrab(handle: .end, x: end.x, y: end.midY))
        #expect(host.handleSelection(event))
        #expect(host.lastSelectionPresentation.magnifier == Vec2(end.x, end.midY))
        #expect(host.lastSelectionPresentation.toolbarActions.isEmpty && !rt.hasPopup)
        #expect(host.handleSelection(.handleMove(x: 270, y: end.midY)))
        host.handle(.frame)
        #expect(rt.state.text.selectedUTF8Range == 6..<16)
        let moved = try #require(host.lastSelectionPresentation.end)
        #expect(moved.x > end.x)
        #expect(host.lastSelectionPresentation.magnifier == Vec2(moved.x, moved.midY))
        #expect(host.handleSelection(.handleRelease(now: 1)))
        #expect(host.lastSelectionPresentation.toolbarActions.contains(.copy))
        #expect(host.lastSelectionPresentation.magnifier == nil)
        #expect(host.handleSelection(.toolbarAction(code: AndroidToolbarActionCode.selectAll, now: 2)))
        host.handle(.frame)
        #expect(rt.state.text.selectedUTF8Range == 0..<16)
        #expect(host.lastSelectionPresentation.toolbarActions.contains(.cut))
        #expect(host.handleSelection(.toolbarAction(code: AndroidToolbarActionCode.cut, now: 3)))
        host.handle(.frame)
        #expect(rt.state.text.text.isEmpty)
        #expect(!rt.hasPopup)
    }

    @Test func suspensionRestoresOnlyLiveToolbarAndLateReleaseCannotCrossPages() throws {
        let (host, rt) = try prepare()
        let anchor = try #require(host.lastSelectionPresentation.start)
        host.handle(.paused)
        #expect(host.lastSelectionPresentation == AndroidSelectionPresentation())
        #expect(!host.handleSelection(.handleGrab(handle: .start, x: anchor.x, y: anchor.midY)))
        host.handle(.resumed)
        host.handle(.frame)
        #expect(host.lastSelectionPresentation.toolbarActions.contains(.copy))
        #expect(host.handleSelection(.handleGrab(handle: .start, x: anchor.x, y: anchor.midY)))
        _ = host.pages.openPage(page("next"))
        #expect(!host.handleSelection(.handleMove(x: 0, y: 10)))
        #expect(!host.handleSelection(.handleRelease(now: 1)))
        host.handle(.frame)
        #expect(rt.state.text.selectedUTF8Range == 6..<10)
        #expect(host.lastSelectionPresentation == AndroidSelectionPresentation())
        #expect(!rt.touchHandleDrag(windowX: 0, windowY: 10))
    }

    @Test func secureOptionsAndUnknownActionsAreNeverDispatched() throws {
        let (host, rt) = try prepare(secure: true)
        let view = host.lastSelectionPresentation
        #expect(!view.toolbarActions.contains(.copy))
        #expect(!view.toolbarActions.contains(.cut))
        #expect(!host.handleSelection(.toolbarAction(code: AndroidToolbarActionCode.cut, now: 1)))
        #expect(!host.handleSelection(.toolbarAction(code: .max, now: 1)))
        #expect(rt.state.text.text == "alpha beta gamma")
        let packet = try JSONEncoder().encode(AndroidSelectionPacket(view, scale: 2))
        #expect(!String(decoding: packet, as: UTF8.self).contains("beta"))
        #expect(AndroidSelectionEvent.fromView("handleGrab", id: 99, data: Data("{}".utf8), scale: 2, now: 0) == nil)
        #expect(AndroidSelectionEvent.fromView("handleMove", id: 1, data: Data("{}".utf8), scale: 2, now: 0) == nil)
    }

    @Test func fieldCaretTapTogglesToolbarAndArmsAnIndependentWakeDeadline() throws {
        let (host, rt) = try prepare()
        #expect(host.handleSelection(.toolbarDismissed(now: 1)))
        rt.update { state, _ in state.text.setCaret(3) }
        host.nowSeconds = 2
        host.handle(.frame)
        #expect(rt.openSelectionTextMenu())
        host.handle(.frame)
        #expect(!host.lastSelectionPresentation.toolbarActions.isEmpty)
        #expect(host.handleSelection(.caretHandleTapped(now: 2)))
        host.handle(.frame)
        #expect(host.lastSelectionPresentation.caret != nil)
        #expect(host.lastSelectionPresentation.toolbarActions.isEmpty)
        #expect(host.lastWakeDelayMs == 4_000)
        host.nowSeconds = 6
        host.handle(.frame)
        #expect(host.lastSelectionPresentation.caret == nil)
        host.handle(.frame)
        #expect(host.lastSelectionPresentation.caret == nil)
    }
}
