import Foundation
import Testing
@testable import Rune

@Suite("Browser touch selection handles") @MainActor
struct WebTouchSelectionTests {
    private let start = TouchHandleAnchor(x: 40, top: 20, bottom: 50, visible: true)
    private let end = TouchHandleAnchor(x: 200, top: 20, bottom: 50, visible: true)

    private func snapshot(
        _ kind: TouchSelectionKind = .selectableRange,
        start: TouchHandleAnchor, end: TouchHandleAnchor?, rect: SIMD4<Float> = .zero
    ) -> TouchSelectionSnapshot {
        TouchSelectionSnapshot(kind: kind, start: start, end: end, contentRect: rect,
                               editable: false, canCopy: true, canSelectAll: true, revision: 1)
    }

    @Test func mouseAndCaretNeverShowGrabbers() {
        var state = WebTouchSelectionState()
        let range = snapshot(start: start, end: end)
        let caret = snapshot(.fieldCaret, start: start, end: nil)
        #expect(state.sync(range, active: false, hideDuringHoldDrag: false) == nil)
        state.noteTouchSelection()
        #expect(state.sync(range, active: false, hideDuringHoldDrag: true) == nil)
        #expect(state.sync(range, active: false, hideDuringHoldDrag: false)?.visible == true)
        #expect(state.sync(range, active: false, hideDuringHoldDrag: false) == nil)
        state.onMouseInput()
        #expect(state.sync(range, active: false, hideDuringHoldDrag: false)?.visible == false)
        #expect(state.sync(caret, active: true, hideDuringHoldDrag: false) == nil)
        #expect(!state.touchOwned)
    }

    @Test func hidingAnEndpointReleasesOnlyItsOwnDrag() {
        var state = WebTouchSelectionState()
        let range = snapshot(.fieldRange, start: start, end: end)
        let clipped = snapshot(.fieldRange, start: start, end: .hidden)
        state.grab(.start)
        #expect(state.sync(clipped, active: true, hideDuringHoldDrag: false)?.visible == true)
        #expect(state.dragging == .start)
        let wasDragging = state.release()
        let secondRelease = state.release()
        #expect(wasDragging && !secondRelease)
        state.grab(.end)
        #expect(state.sync(range, active: true, hideDuringHoldDrag: false) != nil)
        #expect(state.dragging == .end)
        #expect(state.sync(clipped, active: true, hideDuringHoldDrag: false)?.end.visible == false)
        #expect(state.dragging == nil)
        #expect(state.onHideOrBlur()?.visible == false)
        #expect(state.onHideOrBlur() == nil)
        #expect(!state.touchOwned)
    }

    @Test func menuAnchorsUseWindowEdgesOnceAndHandleClipping() {
        let state = WebTouchSelectionState.self
        #expect(state.parseHandle("start") == .start)
        #expect(state.parseHandle("end") == .end)
        #expect(state.parseHandle("caret") == nil)
        #expect(state.parseHandle("") == nil)
        let range = snapshot(start: start, end: end, rect: SIMD4(40, 20, 200, 50))
        #expect(state.menuAnchor(range, zoom: 2) == Vec2(60, 10))
        #expect(state.menuAnchor(snapshot(start: start, end: .hidden), zoom: 2) == Vec2(20, 10))
        #expect(state.menuAnchor(snapshot(start: .hidden, end: end), zoom: 2) == Vec2(100, 10))
        #expect(state.menuAnchor(snapshot(start: .hidden, end: .hidden), zoom: 2) == .zero)
        let shifted = WebTouchHandlesPose(start: start, end: .hidden).translated(x: 40, y: 30)
        #expect(shifted.start == TouchHandleAnchor(x: 80, top: 50, bottom: 80, visible: true))
        #expect(shifted.end == .hidden)
    }

    @Test func actualFieldGrabReopensItsMenuOnlyAfterSuccessfulRelease() throws {
        struct Form { var edit = TextEdit("A moving selection") }
        let spec = AppSpec<Form>(title: "Touch", size: Vec2(320, 70), state: Form()) { _, _ in
            textInput(key: "field", \.edit).size(300, 45).singleLine()
        }
        let host = WebAppHost(spec: spec)
        let browser = WebBrowserSession(host)
        func send(_ kind: String, _ values: [String: Any] = [:]) throws -> Bool {
            var event = values
            event["kind"] = kind
            return try browser.send(JSONSerialization.data(withJSONObject: event), at: 0.2)
        }
        let rt = host.runtime
        _ = rt.frame(at: 0)
        _ = rt.accessibilityAction("field", .press, at: 0.01)
        rt.state.edit.selectAll()
        _ = rt.frame(at: 0.1)
        #expect(browser.takeTouchHandles() == nil)
        host.touchSelection.noteTouchSelection()
        let initial = try #require(browser.takeTouchHandles())
        let packet = try #require(JSONSerialization.jsonObject(with: initial) as? [String: Any])
        #expect(packet["visible"] as? Bool == true)
        #expect(browser.takeTouchHandles() == nil)
        let selection = try #require(rt.touchSelectionSnapshot())
        let anchor = try #require(selection.end)
        let y = (anchor.top + anchor.bottom) * 0.5
        let handle: [String: Any] = ["handle": "end", "x": anchor.x, "y": y]
        #expect(try !send("touch_handle_grab", ["handle": "caret"]))
        #expect(try send("touch_handle_grab", handle))
        #expect(try send("touch_handle_drag", ["x": anchor.x - 40, "y": y]))
        #expect(rt.state.edit.cursor < rt.state.edit.text.utf8.count)
        #expect(try send("touch_handle_release", ["cancelled": true]))
        #expect(browser.takePopup() == nil)
        #expect(try send("touch_handle_grab", handle))
        #expect(try send("touch_handle_release"))
        // Web uses the ordinary popup bridge, even for context-sensitive
        // text menus. The native selection-menu presenter is mobile-only.
        let popupData = try #require(browser.takePopup())
        let popup = try #require(JSONSerialization.jsonObject(with: popupData) as? [String: Any])
        #expect(popup["menu"] != nil)
        #expect(try send("touch_handle_grab", handle))
        #expect(browser.takePopup() == Data("{}".utf8))
        #expect(try send("focus", ["focused": false]))
        #expect(host.touchSelection.dragging == nil)
        let hidden = try #require(browser.takeTouchHandles())
        let last = try #require(JSONSerialization.jsonObject(with: hidden) as? [String: Any])
        #expect(last["visible"] as? Bool == false)
        #expect(browser.takeTouchHandles() == nil)
    }
}
