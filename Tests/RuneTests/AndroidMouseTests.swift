import Testing
@testable import Rune

@Suite("Android desktop-class pointing input") @MainActor
struct AndroidMouseTests {
    @Test func wheelAxesDensitiesAndModifierRouting() throws {
        var raw = RawAndroidScroll(xPx: 320, yPx: 160, hScroll: 2, vScroll: -3,
                                   hFactorPx: 144, vFactorPx: 128)
        let wheel = try #require(AndroidWheel.decode(raw, scale: 2))
        #expect(wheel.notch && wheel.dx == -144 && wheel.dy == -192)
        #expect(wheel.x == 160 && wheel.y == 80)
        #expect(wheel.rawHTicks == -2 && wheel.rawVTicks == -3)
        raw.metaState = 1
        raw.hScroll = 0
        raw.vScroll = 0.25
        raw.vFactorPx = .nan
        let shifted = try #require(AndroidWheel.decode(raw, scale: -1))
        #expect(!shifted.notch && shifted.dx == 16 && shifted.dy == 0 && shifted.unroutedDy == 16)
        raw.metaState |= 0x1000
        let ctrl = try #require(AndroidWheel.decode(raw, scale: 2))
        #expect(ctrl.mods.ctrl && ctrl.mods.shift && ctrl.dx == 0 && ctrl.dy == 16 && ctrl.unroutedDy == nil)
        raw.vScroll = 0
        #expect(AndroidWheel.decode(raw, scale: 1) == nil)
        raw.hScroll = 1
        raw.vScroll = .infinity
        #expect(AndroidWheel.decode(raw, scale: 1) == nil)
        raw.vScroll = 0
        raw.hFactorPx = .greatestFiniteMagnitude
        raw.hScroll = 2
        #expect(AndroidWheel.decode(raw, scale: 1) == nil)
    }

    @Test func mixedSnapshotAndEdgeStreamsAndLoss() {
        var state = AndroidMachineState()
        func step(_ event: AndroidMachineEvent) -> [AndroidMachineEffect] {
            AndroidMachine.step(&state, event: event).array
        }
        func edge(_ mask: Int32, _ pressed: Bool) -> AndroidMachineEvent {
            .mouseButton(.init(pressed: pressed, pointerId: 9, buttonBit: mask, xPx: 60, yPx: 80))
        }
        func snapshot(_ action: Int32, _ mask: Int32) -> AndroidMachineEvent {
            .touch(action: action, flags: 0, pointerId: 9, xPx: 60, yPx: 80, timeMs: 200,
                   telemetry: .init(toolType: 3, buttonState: mask))
        }
        let surface = AndroidMachineEvent.surfaceCreated(widthPx: 200, heightPx: 300, scale: 2, dark: false)
        #expect(step(edge(1, true)).isEmpty)
        _ = step(surface)
        #expect(step(snapshot(0, 2)) == [.pointerButton(id: 9, x: 30, y: 40, button: .secondary, pressed: true)])
        #expect(step(edge(2, true)).isEmpty)
        #expect(step(edge(3, true)).isEmpty)
        #expect(step(edge(4, true)) == [.pointerButton(id: 9, x: 30, y: 40, button: .middle, pressed: true)])
        #expect(step(snapshot(2, 6)) == [.pointerMove(id: 9, x: 30, y: 40)])
        #expect(step(edge(2, false)) == [.pointerButton(id: 9, x: 30, y: 40, button: .secondary, pressed: false)])
        #expect(step(snapshot(1, 0)) == [.pointerButton(id: 9, x: 30, y: 40, button: .middle, pressed: false)])
        #expect(step(edge(4, false)).isEmpty)
        #expect(step(snapshot(0, 25)) == [
            .pointerButton(id: 9, x: 30, y: 40, button: .primary, pressed: true),
            .pointerButton(id: 9, x: 30, y: 40, button: .back, pressed: true),
            .pointerButton(id: 9, x: 30, y: 40, button: .forward, pressed: true)
        ])
        #expect(step(.surfaceDestroyed) == [.pointerCancel, .detachSurface])
        #expect(state.mouseButtons == 0)
        #expect(step(snapshot(0, 1)).isEmpty)
        _ = step(surface)
        #expect(!step(edge(1, true)).isEmpty)
        #expect(step(.destroy).contains(.pointerCancel))
        #expect(step(edge(1, false)).isEmpty)
    }

    @Test func zoomWheelLinePinchAndCursorShareCoordinates() throws {
        struct State {
            var wheels: [WheelEvent] = []
            var zoom: Float = 0
            var right = 0
        }
        let app = App(title: "Mouse", size: Vec2(320, 240), state: State()) { _, cx in
            cx.zoom(2)
            return el().size(80, 80).cursor(.grab)
                .onSecondaryPress { s, _, _ in s.right += 1 }
                .onWheel { s, event, _ in s.wheels.append(event); return true }
                .onMagnify { s, event, _ in s.zoom += event.delta; return true }
        }
        let host = AndroidHostCoordinator()
        defer { host.handle(.destroy) }
        host.pages.openPage(.fromApp("main", app))
        host.handle(.started)
        host.handle(.resumed)
        host.handle(.surfaceCreated(widthPx: 640, heightPx: 480, scale: 2, dark: false))
        host.pages.stepTopFrame()
        let rt = try #require((host.pages.topPage as? AndroidTypedPage<State>)?.underlyingRuntime)
        rt.setWheelLine(38)
        host.handle(.touch(action: 9, flags: 0, pointerId: 2, xPx: 240, yPx: 120, timeMs: 10,
                           telemetry: .init(toolType: 3)))
        #expect(rt.pointer() == Vec2(60, 30))
        #expect(host.pointerIconType == 1020)
        host.handle(.mouseButton(.init(pressed: true, pointerId: 2, buttonBit: 2, xPx: 240, yPx: 120)))
        host.handle(.mouseButton(.init(pressed: false, pointerId: 2, buttonBit: 2, xPx: 240, yPx: 120)))
        #expect(rt.state.right == 1)
        host.handle(.scroll(.init(xPx: 240, yPx: 120, vScroll: 2, metaState: 1)))
        let wheel = try #require(rt.state.wheels.last)
        #expect(wheel.x == 60 && wheel.y == 30 && wheel.dx == 38 && wheel.dy == 0)
        #expect(wheel.unroutedDy == 38 && wheel.ticks == 2 && wheel.notch && !wheel.precise)
        host.handle(.scroll(.init(xPx: 240, yPx: 120, vScroll: 1, metaState: 0x1000)))
        #expect(abs(rt.state.zoom - 0.2) < 0.0001)
        #expect(rt.state.wheels.count == 1)
    }

    @Test func nativeSingleAndSnapshotEdgesDeduplicate() {
        var event = AndroidMotionEvent(action: .down, isMouse: true, xPx: 20, yPx: 30)
        var held: Int32 = 0
        event.rawButtons = 2
        #expect(AndroidMotionTranslator.edges(event, held: &held)?.first?.button == .secondary)
        event.singleButton = true
        #expect(AndroidMotionTranslator.edges(event, held: &held)?.isEmpty == true)
        event.action = .up
        #expect(AndroidMotionTranslator.edges(event, held: &held)?.first?.button == .secondary)
        event.singleButton = false
        event.rawButtons = 0
        #expect(AndroidMotionTranslator.edges(event, held: &held)?.isEmpty == true)
        #expect(AndroidTouch.pointerIcon(for: .hidden) == 0)
        #expect(AndroidTouch.pointerIcon(for: .default) == 1000)
        #expect(AndroidTouch.pointerIcon(for: .resizeNesw) == 1016)
    }
}
