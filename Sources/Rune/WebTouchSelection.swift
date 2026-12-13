import Foundation
import RuneMotion

/// Window-space anchors in CSS pixels. A single clipped endpoint must not
/// hide the other one. Caret handles belong to the platform's text field.
struct WebTouchHandlesPose: Equatable {
    var start: TouchHandleAnchor = .hidden
    var end: TouchHandleAnchor = .hidden
    var visible: Bool { start.visible || end.visible }

    func translated(x: Float, y: Float) -> Self {
        func shift(_ a: TouchHandleAnchor) -> TouchHandleAnchor {
            a.visible ? TouchHandleAnchor(x: a.x + x, top: a.top + y, bottom: a.bottom + y, visible: true) : .hidden
        }
        return Self(start: shift(start), end: shift(end))
    }

    func packet() -> Data? {
        func anchor(_ value: TouchHandleAnchor) -> [String: Any] {
            ["x": value.x, "top": value.top, "bottom": value.bottom, "visible": value.visible]
        }
        return try? JSONSerialization.data(withJSONObject: [
            "visible": visible, "start": anchor(start), "end": anchor(end),
        ])
    }
}

/// Pure host policy from `platform/web_math/touch_selection.rs`. Ownership
/// persists while the selection is stationary, including during a popup.
struct WebTouchSelectionState {
    private(set) var touchOwned = false
    private(set) var dragging: TouchSelectionHandle?
    private(set) var pose = WebTouchHandlesPose()

    mutating func noteTouchSelection() { touchOwned = true }

    mutating func onMouseInput() {
        touchOwned = false
        dragging = nil
    }

    mutating func grab(_ handle: TouchSelectionHandle) {
        touchOwned = true
        dragging = handle
    }

    mutating func release() -> Bool {
        defer { dragging = nil }
        return dragging != nil
    }

    @discardableResult
    mutating func onHideOrBlur() -> WebTouchHandlesPose? {
        onMouseInput()
        return publish(.init())
    }

    private mutating func publish(_ next: WebTouchHandlesPose) -> WebTouchHandlesPose? {
        if pose == next { return nil }
        pose = next
        return pose
    }

    @discardableResult
    mutating func sync(
        _ snapshot: TouchSelectionSnapshot?, active: Bool, hideDuringHoldDrag: Bool
    ) -> WebTouchHandlesPose? {
        guard let snapshot, snapshot.kind != .fieldCaret else { return onHideOrBlur() }
        if active { touchOwned = true }
        var next = WebTouchHandlesPose()
        if touchOwned, !hideDuringHoldDrag, let end = snapshot.end, snapshot.start.visible || end.visible {
            next = WebTouchHandlesPose(start: snapshot.start, end: end)
        }
        if let handle = dragging {
            let visible = handle == .start ? next.start.visible : handle == .end && next.end.visible
            if !visible { dragging = nil }
        }
        return publish(next)
    }

    static func parseHandle(_ name: String?) -> TouchSelectionHandle? {
        switch name {
        case "start": .start
        case "end": .end
        default: nil
        }
    }

    static func menuAnchor(_ snapshot: TouchSelectionSnapshot, zoom: Float) -> Vec2 {
        let z = max(1e-4, zoom)
        let box = snapshot.contentRect
        if box.z > box.x || box.w > box.y { return Vec2((box.x + box.z) * 0.5 / z, box.y / z) }
        if snapshot.start.visible { return Vec2(snapshot.start.x / z, snapshot.start.top / z) }
        if let end = snapshot.end, end.visible { return Vec2(end.x / z, end.top / z) }
        return .zero
    }
}

extension WebAppHost {
    func clearTouchHandles() {
        if touchSelection.dragging != nil { runtime.touchHandleRelease() }
        touchSelection.onHideOrBlur()
    }

    func touchHandlesPose() -> WebTouchHandlesPose {
        // On desktop and on idle frames without an active touch selection,
        // skip the field and selectable geometry walks entirely.
        guard touchSelection.touchOwned else { return .init() }
        let captured = touchSelection.dragging != nil
        let snapshot = runtime.touchSelectionSnapshot()
        touchSelection.sync(snapshot, active: false, hideDuringHoldDrag: runtime.touchInSelectDrag())
        if captured && touchSelection.dragging == nil { runtime.touchHandleRelease() }
        return touchSelection.pose
    }

    func touchGrab(handle name: String?, x: Float, y: Float) -> Bool {
        guard let handle = WebTouchSelectionState.parseHandle(name) else { return false }
        _ = runtime.dismissFrontTextMenu()
        guard runtime.touchHandleGrab(handle, windowX: x, windowY: y) else { return false }
        touchSelection.grab(handle)
        return true
    }

    func touchDrag(x: Float, y: Float) -> Bool {
        guard touchSelection.dragging != nil else { return false }
        _ = runtime.touchHandleDrag(windowX: x, windowY: y)
        return true
    }

    func touchRelease(cancelled: Bool) -> Bool {
        guard touchSelection.release() else { return false }
        runtime.touchHandleRelease()
        if !cancelled, let selection = runtime.touchSelectionSnapshot() {
            _ = runtime.openSelectionTextMenu(at: WebTouchSelectionState.menuAnchor(selection, zoom: runtime.zoom()))
        }
        return true
    }
}
