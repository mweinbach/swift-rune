// crates/rune/src/input/window_event_tests.rs
import Testing
@testable import Rune
#if os(Linux)
import CRuneLinux
#endif

@Suite("Native window event interception")
struct WindowEventTests {
    private struct State {
        var log: [String] = []
        var passButtons = false
    }

    private func app() -> App<State> {
        App(title: "Input", size: Vec2(200, 200), state: State()) { _, _ in
            el().size(200, 200).key("canvas").cursor(.crosshair).onPress { state, _ in
                state.log.append("press")
            }
        }
    }

    private func key(repeating: Bool = false) -> WindowEvent {
        .key(.init(physicalKey: .code(.keyA), logicalKey: .character("a"), pressed: true, isRepeat: repeating))
    }

    private let move = WindowEvent.pointerMoved(x: 55, y: 35, physicalX: 110, physicalY: 70, mods: .none)
    private let press = WindowEvent.pointerButton(button: .primary, pressed: true, position: Vec2(50, 50), mods: .none)

    @Test func consumableInputAndLifecycle() {
        let input: [WindowEvent] = [
            key(), .ime(.commit("ü")), move, press, .pointerEntered(mods: .none), .pointerLeft(mods: .none),
            .wheel(delta: .lines(dx: 1, dy: 2), phase: .changed, mods: .none),
            .touch(id: 7, phase: .moved, x: 1, y: 2, physicalX: 2, physicalY: 4),
            .pinchGesture(delta: 0.2, phase: .began, mods: .none),
            .rotationGesture(delta: 0.3, phase: .ended, mods: .none),
            .doubleTapGesture(mods: .none),
        ]
        let lifecycle: [WindowEvent] = [
            .focused(true), .modifiersChanged(.none), .resized(width: 400, height: 200),
            .moved(x: -7, y: 15), .scaleFactorChanged(scaleFactor: 2), .occluded(true), .closeRequested,
        ]
        let rt = app().onWindowEvent { state, _, _ in state.log.append("seen"); return true }.headlessRuntime()
        for event in input {
            #expect(event.isConsumable)
            let consumed = rt.interceptWindowEvent(event, at: 0) { true }
            #expect(consumed)
        }
        for event in lifecycle {
            #expect(!event.isConsumable)
            let consumed = rt.interceptWindowEvent(event, at: 0) { true }
            #expect(!consumed)
        }
        #expect(rt.state.log.count == input.count + lifecycle.count)
        #expect(WindowEvent.sanitizeScale(.infinity) == 1)
        #expect(WindowEvent.sanitizeScale(.nan) == 1)
        #expect(WindowEvent.sanitizeScale(0) == 1)
        #expect(WindowEvent.sanitizeScale(1.25) == 1.25)
    }

    @Test func keyIdentities() {
        #expect(PhysicalKeyCode.numpadEnter.windowKeyLocation == .numpad)
        #expect(PhysicalKeyCode.controlRight.windowKeyLocation == .right)
        #expect(PhysicalKeyCode.shiftLeft.windowKeyLocation == .left)
        #expect(PhysicalKeyCode.enter.windowKeyLocation == .standard)
        #expect(LogicalKey(.arrowDown) == .named("ArrowDown"))
        #expect(LogicalKey(.media(.next)) == .named("MediaTrackNext"))
        #expect(LogicalKey(.modifier(.altGraph, pressed: true)) == .named("AltGraph"))
        #expect(LogicalKey(.text("ө")) == .character("ө"))
        let codes: [NativeKeyCode] = [.android(1), .macOS(2), .windows(3), .xkb(4), .unidentified]
        for code in codes {
            let raw = RawKeyEvent(physicalKey: .unidentified(code), logicalKey: .dead("´"),
                                  keyWithoutModifiers: .unidentified(code), pressed: false)
            #expect(raw.physicalKey == .unidentified(code))
            #expect(raw.logicalKey == .dead("´"))
            #expect(raw.keyWithoutModifiers == .unidentified(code))
        }
    }

    @Test func noHookAllocatesNoInputState() {
        let rt = app().headlessRuntime()
        _ = rt.frame(at: 0)
        #expect(rt.windowInputHooks == nil)
        #expect(rt.runWindowEvent(move) == WindowEventOutcome())
        #expect(rt.windowInputHooks == nil)
        #expect(rt.hookPointer == nil)
        #expect(!rt.needsCommit)
    }

    @Test func consumeLiveOnlyAndPassThroughInOrder() {
        var builds = 0
        let source = App(title: "Events", size: Vec2(200, 200), state: State()) { _, _ in
            builds += 1
            return el().size(200, 200).onPress { state, _ in state.log.append("widget") }
        }.onWindowEvent { state, event, tx in
            switch event {
            case .key(let raw):
                state.log.append(raw.isRepeat ? "repeat" : "key")
                if raw.isRepeat { tx.liveOnly() }
                return true
            case .pointerButton:
                state.log.append(state.passButtons ? "pass" : "consume")
                return !state.passButtons
            case .focused: state.log.append("focus"); return true
            default: return false
            }
        }
        let rt = source.headlessRuntime()
        _ = rt.frame(at: 0)
        let first = builds
        let repeated = rt.runWindowEvent(key(repeating: true))
        #expect(repeated.consumed && repeated.redraw && !repeated.syncHost)
        _ = rt.frame(at: 0.02)
        #expect(builds == first)
        #expect(rt.runWindowEvent(key()).consumed)
        _ = rt.frame(at: 0.04)
        #expect(builds == first + 1)
        #expect(rt.runWindowEvent(press).consumed)
        rt.state.passButtons = true
        let passed = rt.runWindowEvent(press)
        #expect(!passed.consumed && !passed.redraw)
        rt.pointerDown(at: Vec2(50, 50), at: 0.05)
        rt.pointerUp(at: Vec2(50, 50), at: 0.06)
        let focused = rt.interceptWindowEvent(.focused(true), at: 0.07) { true }
        #expect(!focused)
        #expect(rt.state.log == ["repeat", "key", "consume", "pass", "widget", "focus"])
    }

    @Test func immediateShellActionsAndWidgetDrag() {
        let source = App(title: "Drag", size: Vec2(200, 200), state: 0) { _, _ in
            el().size(120, 40).onPress { _, tx in tx.dragWindow() }
        }.onWindowEvent { _, event, tx in
            switch event {
            case .pointerButton(.primary, true, _, _): tx.dragWindow(); tx.liveOnly(); return true
            case .pointerButton(.secondary, true, _, _):
                tx.resizeWindow((640, 480))
                tx.dragResizeWindow(.southEast)
                return true
            case .closeRequested: tx.closeWindow(); return false
            default: return false
            }
        }
        let rt = source.headlessRuntime()
        _ = rt.frame(at: 0)
        let handled = rt.interceptWindowEvent(press, at: 0.1) {
            #expect(rt.takeTitlebarAction() == .drag)
            return true
        }
        #expect(handled)
        #expect(rt.takeTitlebarAction() == nil)
        let right = rt.runWindowEvent(.pointerButton(button: .secondary, pressed: true, position: nil, mods: .none))
        #expect(right.consumed && right.syncHost)
        #expect(rt.takeResizeAction() == .southEast)
        #expect(rt.takeWindowFrameRequest()?.size?.0 == 640)
        rt.pointerDown(at: Vec2(20, 20), at: 0.2)
        rt.pointerUp(at: Vec2(20, 20), at: 0.21)
        _ = rt.frame(at: 0.22)
        #expect(rt.takeTitlebarAction() == .drag)
        let closed = rt.interceptWindowEvent(.closeRequested, at: 0.3) { false }
        #expect(closed)
    }

    @Test func cursorOverrideSurvivesConsumedMovesAndClearsOnLeave() {
        let rt = app().onWindowEvent { _, _, _ in true }.headlessRuntime()
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.setCursor(.pointer) }
        #expect(rt.currentCursor() == .default)
        rt.runWindowEvent(move)
        #expect(rt.windowHookPosition == Vec2(55, 35))
        #expect(rt.currentCursor() == .pointer)
        #expect(rt.currentCursorPath() == nil)
        rt.pointerMove(to: Vec2(20, 20), at: 0.2)
        rt.update { _, tx in
            tx.setCursor(.text)
            var final = Tx()
            final.setCursor(.resizeEw)
            tx.merge(final)
        }
        #expect(rt.currentCursor() == .resizeEw)
        rt.update { _, tx in tx.setCursor(nil) }
        #expect(rt.currentCursor() == .crosshair)
        rt.update { _, tx in tx.setCursor(.grab) }
        rt.pointerLeave(at: 0.3)
        #expect(rt.cursorOverride == nil)
        #expect(rt.hookPointer == nil)
        #expect(rt.currentCursor() == .default)
    }

    @Test func independentHandlersWithSharedState() throws {
        var source = app().onWindowEvent { state, _, tx in state.log.append(tx.windowKey ?? "?"); return true }
        let peer = SharedWindowSpec<State>("child", title: "Inspector", size: Vec2(100, 80)) { _, _ in el() }
            .onWindowEvent { state, _, tx in state.log.append("peer-" + (tx.windowKey ?? "?")); return false }
        source.sharedWindow(peer)
        #expect(AppWindowSpec.fromApp(source).onWindowEvent != nil)
        let rt = source.headlessRuntime()
        _ = rt.frame(at: 0)
        #expect(rt.runWindowEvent(key()).consumed)
        let child = try #require(rt.withWindow("child") { $0.runWindowEvent(self.key()) })
        #expect(!child.consumed)
        #expect(rt.state.log == ["main", "peer-child"])
    }

    #if os(Linux)
    @Test func sdlEventTranslation() {
        var native = RuneLinuxEvent()
        native.kind = RuneLinuxMotion
        native.x = 55
        native.y = 35
        #expect(LinuxWindowEvent.map(native, mods: .none, scale: 2) == move)
        native.kind = RuneLinuxButton
        native.code = 3
        native.active = true
        #expect(LinuxWindowEvent.map(native, mods: .none, scale: 2)
                == .pointerButton(button: .secondary, pressed: true, position: Vec2(55, 35), mods: .none))
        native.kind = RuneLinuxKey
        native.scan = 4
        native.code = 97
        native.repeated = true
        let raw = LinuxWindowEvent.rawKey(native, mods: Mods(shift: true))
        #expect(raw.physicalKey == .code(.keyA))
        #expect(raw.logicalKey == .character("A"))
        #expect(raw.keyWithoutModifiers == .character("a"))
        #expect(raw.consumedMods.shift && raw.pressed && raw.isRepeat)
        #expect(raw.text == "A")
        native.kind = RuneLinuxTouchCancel
        native.fingerID = -1
        #expect(LinuxWindowEvent.map(native, mods: .none, scale: .nan)
                == .touch(id: UInt64.max, phase: .cancelled, x: 55, y: 35, physicalX: 55, physicalY: 35))
        native.kind = RuneLinuxEnter
        #expect(LinuxWindowEvent.map(native, mods: .none, scale: 1) == .pointerEntered(mods: .none))
        native.kind = RuneLinuxFocus
        #expect(LinuxWindowEvent.map(native, mods: .none, scale: 1) == .focused(true))
    }
    #endif
}
