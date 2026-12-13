// crates/rune/src/{input/press_activation_tests,runtime/tests/press_activation}.rs
import Foundation
import Testing
@testable import Rune

@Suite("Mouse activation and press transactions")
struct PressActivationTests {
    private struct Sample: Equatable {
        let tag: String
        let activation: PressActivation?

        init(_ tag: String, _ activation: PressActivation?) {
            self.tag = tag
            self.activation = activation
        }
    }

    private let p = Vec2(40, 30)

    @Test func platformVerdictOnlyDecidesTheFirstPressAfterFocus() {
        for verdict in [PressActivation.ordinary, .activating, .unknown] {
            var focus = WindowFocusActivation.unfocused
            for _ in 0..<2 {
                let first = focus.onMousePress(verdict)
                #expect(first == .activating)
                #expect(focus == .unfocused)
            }
            focus.onFocus(true)
            #expect(focus == .justFocused)
            let first = focus.onMousePress(verdict)
            #expect(first == verdict)
            focus.onFocus(true)
            #expect(focus == .focused)
            let second = focus.onMousePress(.unknown)
            #expect(second == .ordinary)
            let explicit = focus.onMousePress(.activating)
            #expect(explicit == .activating)
            focus.onFocus(false)
            #expect(focus == .unfocused)
        }
    }

    @Test func scopedNativeVerdictCannotLeakToAnotherEvent() {
        #expect(PressActivations.platform == .unknown)
        PressActivations.$platform.withValue(.ordinary) {
            PressActivations.$platform.withValue(.activating) {
                #expect(PressActivations.platform == .activating)
            }
            #expect(PressActivations.platform == .ordinary)
        }
        #expect(PressActivations.platform == .unknown)
    }

    @Test func twoPressesInOneFrameKeepTheirOwnVerdicts() {
        let rt = Runtime<[Sample]>(state: [], viewport: Vec2(240, 120)) { _, _ in
            col().size(240, 120)
                .onAnyPress { log, _, _, tx in log.append(Sample("any", tx.pressActivation())) }
                .child(el().size(200, 100).key("target")
                    .onDrag { (log: inout [Sample], drag: Drag, tx: inout Tx) in
                        log.append(Sample(drag.phase.rawValue, tx.pressActivation()))
                    }
                    .onPress { log, tx in log.append(Sample("press", tx.pressActivation())) }
                    .onDoublePress { log, tx in log.append(Sample("double", tx.pressActivation())) })
        }
        _ = rt.frame(at: 0)
        rt.pointerMove(to: p, at: 0)
        rt.windowFocus(true)
        PressActivations.$platform.withValue(.activating) { rt.pointerDown(at: p, at: 0.01) }
        rt.pointerMove(to: Vec2(41, 30), at: 0.02)
        rt.pointerUp(at: Vec2(41, 30), at: 0.03)
        PressActivations.$platform.withValue(.ordinary) { rt.pointerDown(at: p, at: 0.1) }
        rt.pointerUp(at: p, at: 0.12)
        _ = rt.frame(at: 0.13)
        #expect(rt.state == [
            Sample("any", .activating), Sample("down", .activating), Sample("move", .activating),
            Sample("up", .activating), Sample("press", .activating),
            Sample("any", .ordinary), Sample("down", .ordinary), Sample("up", .ordinary),
            Sample("press", .ordinary), Sample("double", .ordinary),
        ])
    }

    @Test func inactiveWindowAndNonactivatingOverlay() {
        let rt = Runtime<[PressActivation?]>(state: [], viewport: Vec2(200, 100)) { _, _ in
            el().size(200, 100).onPress { seen, tx in seen.append(tx.pressActivation()) }
        }
        _ = rt.frame(at: 0)
        func click(_ time: Double) {
            rt.pointerDown(at: p, at: time)
            rt.pointerUp(at: p, at: time + 0.01)
        }
        click(0.1)
        rt.windowFocus(true)
        PressActivations.$platform.withValue(.ordinary) { click(0.2) }
        rt.windowFocus(false)
        rt.windowFocus(true)
        click(0.3)
        click(0.4)
        rt.windowFocus(false)
        rt.nonactivatingOverlay = true
        click(0.5)
        _ = rt.frame(at: 0.6)
        #expect(rt.state == [.activating, .ordinary, .unknown, .ordinary, .ordinary])
    }

    @Test func secondaryMiddleAndExtraButtons() {
        let rt = Runtime<[Sample]>(state: [], viewport: Vec2(240, 120)) { _, _ in
            el().size(200, 100)
                .onSecondaryPress { log, _, tx in log.append(Sample("right", tx.pressActivation())) }
                .onMiddlePress { log, tx in log.append(Sample("middle", tx.pressActivation())) }
                .onButton { log, button, tx in
                    log.append(Sample(button.rawValue, tx.pressActivation()))
                    return true
                }
        }
        _ = rt.frame(at: 0)
        rt.buttonDown(at: p, button: .secondary, at: 0.01)
        rt.buttonUp(at: p, button: .secondary, at: 0.02)
        rt.windowFocus(true)
        PressActivations.$platform.withValue(.activating) {
            rt.buttonDown(at: p, button: .middle, at: 0.1)
        }
        rt.buttonUp(at: p, button: .middle, at: 0.11)
        for button in [PointerButton.back, .forward, .other(42)] {
            rt.buttonDown(at: p, button: button, at: 0.2)
            rt.buttonUp(at: p, button: button, at: 0.21)
            #expect(rt.pressActivations.held(button) == nil)
        }
        _ = rt.frame(at: 0.25)
        #expect(rt.state == [
            Sample("right", .activating), Sample("middle", .activating), Sample("back", .ordinary),
            Sample("forward", .ordinary), Sample("other:42", .ordinary),
        ])
    }

    @Test func optInMatchesAllOtherNumbersButRetainsTheSpecificButton() {
        let rt = Runtime<[Sample]>(state: [], viewport: Vec2(200, 100)) { _, _ in
            el().size(200, 100).pointerButtons([.other(6)]).pressOnDown()
                .onPress { log, tx in log.append(Sample(tx.button.rawValue, tx.pressActivation())) }
        }
        _ = rt.frame(at: 0)
        rt.buttonDown(at: p, button: .other(12), at: 0.1)
        // Only a primary mouse press honors pressOnDown. Opted-in
        // auxiliary buttons still activate on release (gesture.rs).
        #expect(rt.state.isEmpty)
        #expect(rt.pressActivations.held(.other(12)) == .activating)
        rt.buttonUp(at: p, button: .other(12), at: 0.2)
        #expect(rt.state == [Sample("other:12", .activating)])
        #expect(rt.pressActivations.held(.other(12)) == nil)
    }

    @Test func traceAndWebButtonNamesRemainStable() throws {
        let buttons: [PointerButton] = [.primary, .middle, .back, .forward, .secondary, .other(65535)]
        let names = #"["primary","middle","back","forward","secondary","other:65535"]"#
        let bytes = try JSONEncoder().encode(buttons)
        #expect(String(decoding: bytes, as: UTF8.self) == names)
        let decoded = try JSONDecoder().decode([PointerButton].self, from: Data(names.utf8))
        #expect(decoded == buttons)
        #expect(buttons.map(\.bit) == [0, 1, 2, 4, 16, 8])
        #expect(PointerButton(rawValue: "other:65536") == nil)
        #expect(PointerButton.fromAppKit(buttonNumber: 6) == .other(6))
        #if os(Linux)
        #expect(LinuxWindowEvent.button(15) == .other(15))
        #endif
    }

    @Test func repeatAndCancelRetainActivationButAnUpdateWhileHeldDoesNot() {
        let rt = Runtime<[Sample]>(state: [], viewport: Vec2(200, 100)) { _, _ in
            el().size(200, 100).onDrag { (log: inout [Sample], drag: Drag, tx: inout Tx) in
                let tag = drag.cancelled() ? "cancel" : (tx.dragRepeat() ? "repeat" : drag.phase.rawValue)
                log.append(Sample(tag, tx.pressActivation()))
                if drag.phase == .down { tx.dragRepeatAfter(0.05) }
            }
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: p, at: 0.01)
        rt.update { log, tx in log.append(Sample("update", tx.pressActivation())) }
        _ = rt.frame(at: 0.08)
        rt.cancelPointer(at: 0.09)
        _ = rt.frame(at: 0.1)
        #expect(rt.state == [
            Sample("down", .activating), Sample("update", nil),
            Sample("repeat", .activating), Sample("cancel", .activating),
        ])
        #expect(rt.pressActivations.held(.primary) == nil)
    }

    @Test func nonMousePressDoesNotConsumeJustFocused() {
        let rt = Runtime<[Sample]>(state: [], viewport: Vec2(200, 100)) { _, _ in
            el().size(200, 100).key("target")
                .onWindowFocus { log, _, tx in log.append(Sample("focus", tx.pressActivation())) }
                .onPress { log, tx in log.append(Sample("press", tx.pressActivation())) }
                .onSecondaryPress { log, _, tx in log.append(Sample("menu", tx.pressActivation())) }
        }
        _ = rt.frame(at: 0)
        rt.windowFocus(true)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.01)
        _ = rt.keyDown(KeyEvent(key: .space), at: 0.02)
        _ = rt.keyDown(KeyEvent(key: .contextMenu), at: 0.03)
        _ = rt.frame(at: 0.04)
        rt.touch(id: 3, phase: .started, at: p, time: 0.1)
        rt.touch(id: 3, phase: .ended, at: p, time: 0.15)
        _ = rt.frame(at: 0.16)
        #expect(rt.state.filter { $0.tag == "press" }.count >= 2)
        #expect(rt.state.contains(Sample("menu", nil)))
        #expect(rt.state.allSatisfy { $0.activation == nil })
        rt.pointerDown(at: p, at: 0.3)
        rt.pointerUp(at: p, at: 0.31)
        _ = rt.frame(at: 0.32)
        #expect(rt.state.last == Sample("press", .unknown))
    }
}
