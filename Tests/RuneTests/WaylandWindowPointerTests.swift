import Testing
@testable import Rune

struct WaylandWindowPointerTests {
    @Test func lateLossAndDisplayChangesRespectTheActiveWindow() {
        let display: UInt = 0x90235301
        defer { WaylandPointerTrackers.clearDisplay(display) }
        var first = WaylandWindowPointer(display: display, windowID: 101)
        var second = WaylandWindowPointer(display: display, windowID: 102)
        func output() -> UInt32? {
            WaylandPointerTrackers.resolveUnderPointerOutput(display: display, connected: [1, 2, 3], primary: 1)
        }
        first.focus(true, index: 1)
        second.focus(true, index: 2)
        first.focus(false, index: 1)
        first.outputChanged(3)
        first.hide()
        #expect(output() == 2)
        second.outputChanged(3)
        #expect(output() == 3)
        second.hide()
        #expect(output() == 1)
    }

    @Test func nativeCoordinatesStayLogicalAndNeverLeakBetweenOutputs() {
        let display: UInt = 0x90235302
        defer { WaylandPointerTrackers.clearDisplay(display) }
        var owner = WaylandWindowPointer(display: display, windowID: 103)
        owner.enter(1)
        owner.motion(x: 45.5, y: 180.25, fallback: 2)
        let point = WaylandPointerTrackers.pointerPosition(display: display, outputId: 1)
        #expect(point?.0 == 45.5 && point?.1 == 180.25)
        owner.enter(2)
        #expect(WaylandPointerTrackers.pointerPosition(display: display, outputId: 1) == nil)
        #expect(WaylandPointerTrackers.pointerPosition(display: display, outputId: 2) == nil)
        owner.hide()
        owner.motion(x: 12, y: 18, fallback: 3)
        let fresh = WaylandPointerTrackers.pointerPosition(display: display, outputId: 3)
        #expect(fresh?.0 == 12 && fresh?.1 == 18)
    }
}
