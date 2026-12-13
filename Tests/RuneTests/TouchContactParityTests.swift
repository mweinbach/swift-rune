import Testing
@testable import Rune
import RuneMotion

@Suite("Raw touch contacts and implicit per-finger capture")
struct TouchContactParityTests {
    private struct Model {
        var events: [TouchContact] = []
        var sibling: [TouchContact] = []
        var taps = 0
        var disabled = false
        var visible = true
        var modal = false
        var handler = true
        var cancel = false
        var revision = 0
        var seen: [Int] = []
    }

    private func runtime() -> Runtime<Model> {
        let result = Runtime<Model>(state: Model(), viewport: Vec2(440, 220), pixelScale: 1) { state, _ in
            var pad: El<Model> = el().key("pad").absolute(x: 0, y: 0).size(200, 200).inert(state.disabled)
            if state.handler {
                let version = state.revision
                pad = pad.onTouch { state, event, tx in
                    state.events.append(event)
                    state.seen.append(version)
                    if state.cancel && event.phase == .started { tx.cancelPointer() }
                    return event.phase == .started
                }
            }
            var root: El<Model> = el().wFull().hFull()
            if state.visible { root = root.child(pad) }
            let sibling: El<Model> = el().key("sibling").absolute(x: 200, y: 0).size(200, 200)
                .onTouch { s, ev, _ in s.sibling.append(ev); return true }
            if state.modal {
                root = root.child(el().key("modal").absolute(x: 250, y: 0).size(100, 100).modal())
            }
            return root.child(sibling)
        }
        result.dispatchFocus(true, at: 0)
        _ = result.frame(at: 0)
        return result
    }

    @Test func telemetryBuildersSanitizeAndClearUnsupportedValues() {
        let ev = TouchContact(id: 42, phase: .started)
        #expect(ev.pointerKind == .touch && ev.pointerId == 42)
        #expect(ev.window().window == .zero)
        #expect(ev.x == 0 && ev.y == 0 && ev.time == 0 && ev.metrics == nil)
        let metrics = PointerMetrics(pressure: 1.5, tiltX: 120, tiltY: -95, twist: 370)
        let pen = ev.withPointerKind(.pen).withMetrics(metrics)
        #expect(pen.pointerId == 42 && pen.pointerKind == .pen)
        #expect(pen.metrics == PointerMetrics(pressure: 1, tiltX: 90, tiltY: -90, twist: 10))
        #expect(pen.withPointerKind(.mouse).metrics == nil)
    }

    @Test(arguments: [5, 12])
    func simultaneousFingersCaptureOutsideAndOverSiblings(_ count: Int) throws {
        let rt = runtime()
        for id in 1...count {
            rt.touch(id: UInt64(id), phase: .started, at: Vec2(10, Float(id)), time: 0.01)
        }
        #expect(rt.touching() && rt.hasPendingInput)
        #expect(rt.state.events.isEmpty)
        _ = rt.frame(at: 0.02)
        #expect(rt.touching() && rt.state.events.count == count)
        for id in (1...count).reversed() {
            rt.touch(id: UInt64(id), phase: .moved, at: Vec2(250, 70), time: 0.03)
            rt.touch(id: UInt64(id), phase: .ended, at: Vec2(550, 75), time: 0.04)
        }
        #expect(!rt.touching())
        _ = rt.frame(at: 0.05)
        #expect(rt.state.events.count == count * 3)
        #expect(rt.state.sibling.isEmpty)
        for id in 1...count {
            let events = rt.state.events.filter { $0.id == UInt64(id) }
            #expect(events.map(\.phase) == [.started, .moved, .ended])
            #expect(events.map(\.x) == [10, 250, 550])
            let last = try #require(events.last)
            #expect(last.startX == 10 && last.startY == Float(id))
            #expect(last.w == 200 && last.h == 200)
        }
    }

    @Test func queuedBlurDropsUndeliveredStartsAndCancelsOnlyClaimedOnes() {
        let rt = runtime()
        rt.touch(id: 4, phase: .started, at: Vec2(20, 30), time: 0.1)
        rt.cancelPointer(at: 0.12)
        _ = rt.frame(at: 0.15)
        #expect(rt.state.events.isEmpty)
        rt.touch(id: 1, phase: .started, at: Vec2(30, 20), time: 0.2)
        rt.touch(id: 2, phase: .started, at: Vec2(60, 20), time: 0.21)
        _ = rt.frame(at: 0.22)
        rt.touch(id: 1, phase: .moved, at: Vec2(88, 20), time: 0.23)
        rt.dispatchFocus(false, at: 0.24)
        #expect(!rt.touching())
        rt.touch(id: 1, phase: .ended, at: Vec2(80, 20), time: 0.25)
        rt.cancelPointer(at: 0.26)
        _ = rt.frame(at: 0.28)
        #expect(rt.state.events.map(\.id) == [1, 2, 1, 2])
        #expect(rt.state.events.map(\.phase) == [.started, .started, .cancelled, .cancelled])
        #expect(rt.state.events.map(\.x) == [30, 60, 30, 60])
    }

    @Test func cancelFromHandlerInvalidatesRestOfQueuedSequence() {
        let rt = runtime()
        rt.update { state, _ in state.cancel = true }
        rt.touch(phase: .started, at: Vec2(30, 20), time: 0.01)
        rt.touch(phase: .moved, at: Vec2(80, 20), time: 0.02)
        rt.touch(phase: .ended, at: Vec2(90, 20), time: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.events.map(\.phase) == [.started, .cancelled])
        #expect(!rt.touching())
    }

    @Test(arguments: ["inert", "unmount", "modal", "drop"])
    func viewChangesCancelOnce(_ reason: String) {
        let rt = runtime()
        rt.touch(phase: .started, at: Vec2(30, 20), time: 0.01)
        _ = rt.frame(at: 0.02)
        rt.update { state, _ in state.revision = 1 }
        _ = rt.frame(at: 0.03)
        rt.update { state, _ in
            switch reason {
            case "inert": state.disabled = true
            case "unmount": state.visible = false
            case "modal": state.modal = true
            default: state.handler = false
            }
        }
        _ = rt.frame(at: 0.04)
        rt.touch(phase: .ended, at: Vec2(30, 20), time: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.events.map(\.phase) == [.started, .cancelled])
        #expect(rt.state.seen == [0, 1])
        #expect(!rt.touching())
    }

    @Test func duplicateStartOffPlaneAndTelemetry() throws {
        let rt = runtime()
        rt.touch(id: 7, phase: .started, at: Vec2(30, 20), time: .nan)
        rt.touch(id: 7, phase: .started, at: Vec2(40, 20), time: 0.01)
        let pen = PointerMetrics(pressure: 0.44, tiltX: -60, twist: 40)
        rt.withPointerTelemetry(.pen(700, pen)) {
            rt.touch(id: 7, phase: .moved, at: Vec2(110, 20), time: 0.02)
        }
        #expect(rt.dispatchMappedTouch(id: 7, phase: .ended, at: nil, time: 0.03))
        _ = rt.frame(at: 0.04)
        #expect(rt.state.events.map(\.phase) == [.started, .cancelled, .started, .moved, .cancelled])
        #expect(rt.state.events.allSatisfy { $0.time.isFinite })
        let last = try #require(rt.state.events.last)
        #expect(last.windowX == 110 && last.startX == 40 && last.pointerId == 700)
        #expect(last.pointerKind == .pen && last.metrics == pen)
    }

    @Test func scaleAndTurnUseLocalCoordinates() throws {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(500, 300), pixelScale: 1) { _, _ in
            let a: El<Model> = el().absolute(x: 50, y: 50).size(100, 80).scale(2)
                .onTouch { s, ev, _ in s.events.append(ev); return true }
            let b: El<Model> = el().absolute(x: 300, y: 100).size(100, 100).rotate(.pi / 2)
                .onTouch { s, ev, _ in s.sibling.append(ev); return true }
            return el().wFull().hFull().child(a).child(b)
        }
        _ = rt.frame(at: 0)
        rt.touch(id: 1, phase: .started, at: Vec2(100, 90), time: 0.01)
        rt.touch(id: 1, phase: .ended, at: Vec2(120, 110), time: 0.02)
        rt.touch(id: 2, phase: .started, at: Vec2(380, 150), time: 0.03)
        _ = rt.frame(at: 0.04)
        let finish = try #require(rt.state.events.last)
        #expect(finish.startX == 50 && finish.startY == 40)
        #expect(finish.x == 60 && finish.y == 50)
        #expect(finish.w == 100 && finish.h == 80)
        #expect(finish.windowX == 120 && finish.windowY == 110)
        let turned = try #require(rt.state.sibling.first)
        #expect(abs(turned.x - 50) < 0.01 && abs(turned.y - 50) > 29)
    }

    @Test func chainAndBubbleCanDeclineToSimultaneousTap() {
        let first = TouchHandler.new { (s: inout Model, ev: TouchContact, tx: inout Tx) in
            s.seen.append(1)
            tx.localOnly()
            return false
        }
        let next = TouchHandler.new { (s: inout Model, ev: TouchContact, tx: inout Tx) in
            s.seen.append(tx.requested().localOnly() ? -2 : 2)
            return false
        }
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(300, 180), pixelScale: 1) { _, _ in
            let child: El<Model> = el().size(200, 150).onTouchHandler(first).chainOnTouchHandler(next)
                .onClick { $0.taps += 1 }
            return el().wFull().hFull().child(child).onTouch { s, event, _ in
                s.events.append(event)
                return event.id == 1
            }
        }
        _ = rt.frame(at: 0)
        rt.touch(id: 1, phase: .started, at: Vec2(40, 30), time: 0.01)
        rt.touch(id: 2, phase: .started, at: Vec2(90, 30), time: 0.02)
        rt.touch(id: 2, phase: .ended, at: Vec2(90, 30), time: 0.03)
        rt.touch(id: 1, phase: .ended, at: Vec2(40, 30), time: 0.04)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.seen == [1, 2, 1, 2])
        #expect(rt.state.events.map(\.id) == [1, 2, 1])
        #expect(rt.state.taps == 1)
    }
}
