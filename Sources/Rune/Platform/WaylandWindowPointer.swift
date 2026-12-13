import Foundation

/// SDL reports pointer and touch coordinates in logical window units. The
/// layer-shell host uses those same units for its output-local pointer anchor.
struct WaylandWindowPointer {
    let display: UInt
    let owner: WaylandFocusOwner
    private(set) var output: UInt32?

    init(display: UInt, windowID: UInt32) {
        self.display = display
        owner = WaylandFocusOwner(UInt64(windowID))
    }

    mutating func enter(_ index: Int32) {
        output = UInt32(exactly: index)
        if let output { WaylandPointerTrackers.recordPointerEnter(display: display, outputId: output) }
    }

    mutating func motion(x: Float, y: Float, fallback: @autoclosure () -> Int32) {
        if output == nil { output = UInt32(exactly: fallback()) }
        if let output {
            WaylandPointerTrackers.recordPointerMotion(display: display, outputId: output, position: (x, y))
        }
    }

    mutating func focus(_ active: Bool, index: @autoclosure () -> Int32) {
        if active { output = UInt32(exactly: index()) }
        WaylandPointerTrackers.recordFocus(display: display, owner: owner, focused: active, outputId: output)
    }

    mutating func outputChanged(_ index: Int32) {
        output = UInt32(exactly: index)
        WaylandPointerTrackers.updateFocusedOutput(display: display, owner: owner, outputId: output)
    }

    mutating func hide() {
        WaylandPointerTrackers.clearFocus(display: display, owner: owner)
        output = nil
    }
}

#if os(Linux)
import CRuneLinux

extension WaylandWindowPointer {
    mutating func observe(_ event: RuneLinuxEvent) {
        let id = event.windowID
        switch event.kind {
        case RuneLinuxEnter: enter(rune_overlay_sdl_output(id))
        case RuneLinuxMotion, RuneLinuxTouchDown, RuneLinuxTouchMove, RuneLinuxTouchUp:
            motion(x: event.x, y: event.y, fallback: rune_overlay_sdl_output(id))
        case RuneLinuxFocus: focus(event.active, index: rune_overlay_sdl_output(id))
        case RuneLinuxMoved, RuneLinuxResized: outputChanged(rune_overlay_sdl_output(id))
        case RuneLinuxVisibility where !event.active: hide()
        default: break
        }
    }
}
#endif
