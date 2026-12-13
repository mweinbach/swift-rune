import Testing
@testable import Rune

@Suite("State-independent event handlers")
struct AnyHandlerRuntimeTests {
    private final class Log {
        var layout: [[Float]] = []
        var scales: [Float] = []
        var visible: [Bool] = []
        var keys: [Key] = []
        var presses: [Bool] = []
        var wheel: [Float] = []
        var magnify: [MagnifyEvent] = []
        var consume = true
        var commitLayout = false
    }

    private func widget<S>(_ log: Log, height: Float = 80) -> El<S> {
        el().key("target").wFull().h(height).shrink(0)
            .onLayoutAny { rect, tx in
                log.layout.append(rect)
                log.scales.append(tx.scale())
                if !log.commitLayout { tx.liveOnly() }
            }
            .onVisibleAny { visible, tx in
                log.visible.append(visible)
                tx.wakeAfter(5)
                tx.liveOnly()
            }
            .onKeyAny { event, tx in
                log.keys.append(event.key)
                tx.liveOnly()
                return log.consume
            }
            .onPressTxAny { tx in
                log.presses.append(tx.pressPoint() != nil)
                tx.liveOnly()
            }
            .onWheelAny { event, tx in
                log.wheel.append(event.dy)
                tx.liveOnly()
                return log.consume
            }
            .onMagnifyAny { event, tx in
                log.magnify.append(event)
                tx.liveOnly()
                return log.consume
            }
    }

    private func ticks<S>(_ rt: Runtime<S>, _ count: Int = 2) {
        for _ in 0..<count { _ = rt.frame(at: rt.currentTime + 1.0 / 60) }
    }

    private func press<S>(_ rt: Runtime<S>, _ point: Vec2 = Vec2(40, 40)) {
        rt.pointerDown(at: point, at: rt.currentTime)
        rt.pointerUp(at: point, at: rt.currentTime)
    }

    @Test func savedHandlersRecordTheApplicationCallSite() throws {
        let element: El<Int> = widget(Log())
        #if DEBUG
        for kind: PerfRegistration.Handler in [.layout, .visible, .wheel] {
            let registration = try #require(element.handlers.registrationSites[kind])
            #expect(String(describing: registration.file).hasSuffix("AnyHandlerRuntimeTests.swift"))
        }
        #endif
        let register: (@escaping ([Float], inout Tx) -> Void) -> El<Int> = element.onLayoutAny
        #expect(register({ _, _ in }).handlers.onLayout != nil)
        #expect(element.role == .button)
        let tab: El<Void> = el().role(.tab).onPressTxAny { _ in }
        #expect(tab.role == .tab)
    }

    @Test func oneWidgetUnderDifferentHostsReceivesLayoutScaleVisibilityAndInput() {
        let a = Log(), b = Log()
        let first = Runtime<Int>(state: 0, viewport: Vec2(300, 200), pixelScale: 2) { _, _ in
            col().sizeFull().child(widget(a))
        }
        let second = Runtime<String>(state: "ready", viewport: Vec2(220, 200)) { _, _ in
            col().sizeFull().key("viewport").scrollY()
                .child(el().wFull().h(320).shrink(0)).child(widget(b))
        }
        _ = first.frame(at: 0)
        _ = second.frame(at: 0)
        ticks(first)
        ticks(second)
        #expect(a.layout == [[0, 0, 300, 80]])
        #expect(a.scales == [2])
        #expect(a.visible == [true])
        #expect(first.nextWakeDeadline(after: first.currentTime) != nil)
        #expect(b.visible.isEmpty)
        #expect(first.commitCount == 1)
        #expect(second.commitCount == 1)
        first.setViewport(Vec2(260, 220), pixelScale: 1.5)
        ticks(first)
        #expect(a.layout.last == [0, 0, 260, 80])
        #expect(a.scales.last == 1.5)
        press(first)
        _ = first.keyDown(KeyEvent(key: .text("x"), mods: .none), at: first.currentTime)
        #expect(a.presses == [true])
        #expect(a.keys.last == .text("x"))
        #expect(b.presses.isEmpty && b.keys.isEmpty)
        second.updateIf { _, tx in tx.scrollToY("viewport", 200); return false }
        ticks(second)
        #expect(b.visible == [true])
        press(second, Vec2(40, 150))
        #expect(b.presses == [true])
        second.updateIf { _, tx in tx.scrollToY("viewport", 0); return false }
        ticks(second)
        #expect(b.visible == [true, false])
        #expect(first.state == 0 && second.state == "ready")
    }

    @Test func zeroHeightLayoutAndStatefulCommitRequestsStillReport() {
        let log = Log()
        log.commitLayout = true
        let rt = Runtime<Float>(state: 80, viewport: Vec2(220, 200)) { height, _ in
            col().sizeFull().child(widget(log, height: height))
        }
        _ = rt.frame(at: 0)
        ticks(rt, 3)
        #expect(rt.commitCount == 2)
        rt.update { height, tx in height = 0; tx.instant() }
        ticks(rt, 3)
        #expect(log.layout.map { $0[3] } == [80, 0])
        #expect(rt.commitCount == 4)
    }

    @Test func returningFalseBubblesToHostWheelKeyAndMagnifyHandlers() {
        let log = Log()
        let rt = Runtime<[String]>(state: [], viewport: Vec2(300, 200)) { _, _ in
            col().key("owner").sizeFull().child(widget(log))
                .onWheel { state, _, _ in state.append("wheel"); return true }
                .onMagnify { state, _, _ in state.append("zoom"); return true }
                .onKey { state, _, _ in state.append("key"); return true }
        }
        _ = rt.frame(at: 0)
        ticks(rt)
        press(rt)
        func input() {
            _ = rt.keyDown(KeyEvent(key: .text("z"), mods: .none), at: rt.currentTime)
            rt.wheelXY(40, 40, 0, -60, now: rt.currentTime)
            _ = rt.pinchWheel(dy: 40, at: Vec2(40, 40), now: rt.currentTime)
            ticks(rt)
        }
        input()
        #expect(rt.state.isEmpty)
        #expect(log.wheel == [-60])
        #expect(log.magnify.last?.wheel == true)
        #expect(log.keys.last == .text("z"))
        log.consume = false
        input()
        #expect(rt.state == ["key", "wheel", "zoom"])
        #expect(log.wheel == [-60, -60])
        #expect(log.magnify.count == 2)
    }

    @Test func visiblePressAcceptsKeyboardAndTouchButDisabledAndInertAreBlocked() {
        let log = Log()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 200)) { mode, _ in
            let button: El<Int> = el().key("target").size(180, 80).focusable(mode != 1)
                .pressOnReturn().disabled(mode == 1).inert(mode == 2)
                .onPressTxAny { tx in
                    log.presses.append(tx.pressPoint() != nil)
                    tx.liveOnly()
                }
            return col().sizeFull().child(button)
        }
        _ = rt.frame(at: 0)
        func send(_ key: Key) {
            _ = rt.keyDown(KeyEvent(key: key), at: rt.currentTime)
            _ = rt.keyUp(KeyEvent(key: key), at: rt.currentTime)
            ticks(rt)
        }
        press(rt)
        rt.touchDown(id: 1, at: Vec2(40, 40), time: 0.1)
        rt.touchUp(id: 1, at: Vec2(40, 40), time: 0.2)
        ticks(rt)
        #expect(log.presses == [true, true])
        send(.tab)
        #expect(rt.focusedKey == "target")
        send(.text(" "))
        send(.enter)
        #expect(log.presses == [true, true, false, false])
        rt.update { state, tx in state = 1; tx.instant() }
        ticks(rt)
        send(.tab)
        #expect(rt.focusedKey != "target")
        send(.text(" "))
        send(.enter)
        #expect(log.presses == [true, true, false, false])
        rt.update { state, tx in state = 2; tx.instant() }
        ticks(rt)
        press(rt)
        #expect(log.presses == [true, true, false, false])
    }

    @Test func wheelFallbackMovesTheNativeViewportOnlyWhenDeclined() {
        let log = Log()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 200)) { _, _ in
            col().key("viewport").sizeFull().scrollY()
                .child(widget(log, height: 600))
        }
        _ = rt.frame(at: 0)
        ticks(rt)
        rt.wheelXY(60, 40, 0, -80, now: rt.currentTime)
        ticks(rt, 4)
        #expect(rt.scrollOffset(forKey: "viewport").y == 0)
        log.consume = false
        rt.wheelXY(60, 40, 0, -80, now: rt.currentTime)
        ticks(rt, 4)
        #expect(rt.scrollOffset(forKey: "viewport").y > 0)
        #expect(log.wheel == [-80, -80])
    }

    @Test(arguments: [true, false])
    func modalAndInertSurfacesDoNotForwardInput(modal: Bool) {
        let log = Log()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(240, 200)) { _, _ in
            let surface: El<Int> = widget(log)
            var root = col().sizeFull().child(surface.inert(!modal))
            if modal {
                root = root.child(el().key("dialog").absolute(x: 0, y: 0).size(240, 200)
                    .modal(clickOutside: false) { _ in })
            }
            return root
        }
        _ = rt.frame(at: 0)
        ticks(rt)
        press(rt)
        _ = rt.keyDown(KeyEvent(key: .text("k")), at: rt.currentTime)
        rt.wheelXY(60, 40, 0, -80, now: rt.currentTime)
        _ = rt.pinchWheel(dy: 40, at: Vec2(60, 40), now: rt.currentTime)
        _ = rt.magnify(MagnifyEvent(delta: 0.05), at: Vec2(60, 40), now: rt.currentTime)
        ticks(rt)
        #expect(log.keys.isEmpty)
        #expect(log.wheel.isEmpty)
        #expect(log.magnify.isEmpty)
        #expect(log.presses.isEmpty)
    }
}
