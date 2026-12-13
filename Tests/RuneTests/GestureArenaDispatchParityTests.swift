import Testing
@testable import Rune
import RuneMotion

@Suite("Gesture recognition on the committed hit chain")
struct GestureArenaDispatchParityTests {
    private enum Mode: CaseIterable { case live, unmounted, hidden, disabled, inert, modal }

    private struct Model {
        var mode = Mode.live
        var inner: [RecognizerOutput] = []
        var outer: [RecognizerOutput] = []
        var drag: [Drag] = []
        var taps = 0
        var secondary = 0
        var cancelOnBegan = false
    }

    private let p = Vec2(60, 70)

    private func scene(_ view: @escaping (Model) -> El<Model>) -> Runtime<Model> {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(360, 360), pixelScale: 1) { s, _ in
            let item = view(s)
            return el().size(360, 360).child(item)
        }
        rt.dispatchFocus(true, at: 0)
        _ = rt.frame(at: 0)
        return rt
    }

    private static func disambiguate(_ arena: GestureArena) {
        arena.add(TapRecognizer.exclusive())
        arena.add(DoubleTapRecognizer())
    }

    private static func capture(_ state: inout Model, _ out: ArenaOutput, _ tx: inout Tx) {
        state.inner.append(out.output)
        if case .pan(.began, _, _, _, _, _, _, _) = out.output, state.cancelOnBegan {
            tx.cancelPointer()
        }
    }

    @Test func prebuiltHandlersShareIdentityAndPreserveErasedStorage() {
        let typed = GestureArenaHandler.new(Self.capture)
        let copy = typed
        var count = 0
        let any = GestureArenaHandler.any { _, _ in count += 1 }
        let erased = GestureArenaHandler.fromErased { access, out, _ in
            access.downcast(Model.self) { $0.outer.append(out.output) }
        }
        #expect(typed.ptrEq(copy))
        #expect(!typed.ptrEq(any))
        let sample = ArenaOutput(member: ArenaMemberId(rawValue: 0), output: .tap(pos: p, time: 0))
        var s = Model()
        var tx = Tx()
        typed.call(&s, sample, &tx)
        erased.call(&s, sample, &tx)
        any.call(&s, sample, &tx)
        #expect(s.inner == [sample.output])
        #expect(s.outer == [sample.output])
        #expect(count == 1)
        let rt = scene { _ in
            el().size(200, 200).onGestureArenaHandler({ $0.add(TapRecognizer()) }, erased)
        }
        rt.pointerDown(at: p, at: 0)
        rt.pointerUp(at: p, at: 0)
        _ = rt.frame(at: 0)
        #expect(rt.state.outer == [sample.output])
    }

    @Test func exclusiveTapWaitsForDeadlineAndYieldsToDoubleTapAcrossTouchIDs() throws {
        let rt = scene { _ in
            el().absolute(x: 20, y: 30).size(200, 200).onGestureArena(Self.disambiguate, Self.capture)
        }
        #expect(rt.nextWakeDeadline == nil)
        rt.pointerDown(at: p, at: 0)
        rt.pointerUp(at: p, at: 0)
        let deadline = try #require(rt.nextWakeDeadline)
        #expect(abs(deadline - ArenaDefaults.doubleTapInterval) < 0.000001)
        _ = rt.frame(at: 0.20)
        #expect(rt.state.inner.isEmpty)
        #expect(rt.nextWakeDeadline == deadline)
        _ = rt.frame(at: deadline + 0.000001)
        #expect(rt.state.inner.count == 1)
        guard case .tap(let pos, _) = rt.state.inner.first else {
            Issue.record("No single tap"); return
        }
        #expect(pos == Vec2(40, 40))
        #expect(rt.nextWakeDeadline == nil)
        rt.state.inner.removeAll()
        rt.touch(id: 1, phase: .started, at: Vec2(80, 90), time: 1)
        rt.touch(id: 1, phase: .ended, at: Vec2(80, 90), time: 1.04)
        #expect(rt.nextWakeDeadline != nil)
        _ = rt.frame(at: deadline + 0.1)
        #expect(rt.state.inner.isEmpty)
        rt.touch(id: 2, phase: .started, at: Vec2(85, 92), time: 1.15)
        rt.touch(id: 2, phase: .ended, at: Vec2(85, 92), time: 1.19)
        _ = rt.frame(at: deadline + 0.2)
        #expect(rt.nextWakeDeadline == nil)
        _ = rt.frame(at: 2)
        #expect(rt.state.inner.count == 1)
        guard case .doubleTap(let local, _) = rt.state.inner.first else {
            Issue.record("Expected one double tap"); return
        }
        #expect(local == Vec2(65, 62))
    }

    @Test func holdSuppressesPressAndContextMenuWhileStillTouching() {
        let rt = scene { _ in
            el().absolute(x: 20, y: 30).size(200, 200)
                .onClick { $0.taps += 1 }.onSecondaryClick { s, _, _ in s.secondary += 1 }
                .onGestureArena({ arena in
                    arena.add(TapRecognizer())
                    arena.add(LongPressRecognizer())
                }, Self.capture)
        }
        rt.touch(id: 1, phase: .started, at: p, time: 0)
        #expect(rt.nextWakeDeadline == 0.5)
        _ = rt.frame(at: 0.25)
        #expect(rt.state.inner.isEmpty)
        #expect(rt.nextWakeDeadline == 0.5)
        _ = rt.frame(at: 0.5)
        #expect(rt.state.inner == [.longPress(pos: Vec2(40, 40), time: 0.5)])
        #expect(rt.state.secondary == 0)
        #expect(rt.isTouching)
        rt.touch(id: 1, phase: .ended, at: p, time: 0.6)
        _ = rt.frame(at: 0.6)
        #expect(rt.state.taps == 0)
        #expect(!rt.isTouching)
    }

    @Test func panThenThreeContactPinchAndRotationCancelLegacyDrag() throws {
        let rt = scene { _ in
            el().absolute(x: 40, y: 50).size(260, 260)
                .onDrag { s, drag, _ in s.drag.append(drag) }
                .onGestureArena({ arena in
                    arena.add(PanRecognizer().withMaxContacts(1))
                    arena.add(PinchRotateRecognizer())
                }, Self.capture)
        }
        rt.pointerDown(at: Vec2(100, 100), at: 0)
        rt.pointerMove(to: Vec2(120, 100), at: 0.01)
        rt.pointerMove(to: Vec2(130, 110), at: 0.02)
        rt.pointerUp(at: Vec2(130, 110), at: 0.03)
        _ = rt.frame(at: 0.03)
        let events = rt.state.inner
        try #require(events.count == 4)
        guard case .pan(.began, let local, _, _, _, _, _, false) = events[0],
              case .pan(.changed, _, let dx, let dy, _, _, _, false) = events[1],
              case .pan(.ended, _, _, _, _, _, _, false) = events.last else {
            Issue.record("Incorrect pan sequence \(events)"); return
        }
        #expect(local == Vec2(80, 50))
        #expect(dx == 12 && dy == 0)
        #expect(rt.state.drag.map(\.phase) == [.down, .up])
        #expect(rt.state.drag.map { $0.cancelled() } == [false, true])
        rt.state.inner.removeAll()
        rt.touch(id: 1, phase: .started, at: Vec2(100, 150), time: 1)
        rt.touch(id: 2, phase: .started, at: Vec2(180, 150), time: 1.01)
        rt.touch(id: 2, phase: .moved, at: Vec2(220, 150), time: 1.02)
        rt.touch(id: 3, phase: .started, at: Vec2(140, 200), time: 1.03)
        rt.touch(id: 2, phase: .moved, at: Vec2(200, 210), time: 1.04)
        rt.touch(id: 3, phase: .ended, at: Vec2(140, 200), time: 1.05)
        rt.touch(id: 2, phase: .ended, at: Vec2(200, 210), time: 1.06)
        rt.touch(id: 1, phase: .ended, at: Vec2(100, 150), time: 1.07)
        _ = rt.frame(at: 1.07)
        var starts: [Vec2] = []
        var pinch = false, three = false, end = false, rotate = false
        for event in rt.state.inner {
            switch event {
            case .pinch(let phase, let mid, let delta, let n, _, let cancelled):
                if phase == .began { starts.append(mid) }
                if phase == .changed, delta > 0 { pinch = true }
                if n == 3 { three = true }
                if phase == .ended, !cancelled { end = true }
            case .rotate(.changed, _, let degrees, _, _, _) where abs(degrees) > 1: rotate = true
            default: break
            }
        }
        #expect(starts == [Vec2(120, 100)])
        #expect(pinch && three && end && rotate)
        #expect(!rt.isTouching)
    }

    @Test func nestedSetupRunsInnermostFirstAndOutputsStayLocal() {
        let rt = scene { _ in
            let inner: El<Model> = el().absolute(x: 40, y: 60).size(120, 120)
                .onGestureArena({ $0.add(TapRecognizer.exclusive()) }, Self.capture)
            return el().absolute(x: 20, y: 20).size(280, 280)
                .onGestureArena({ arena in
                    arena.add(TapRecognizer.exclusive())
                    arena.add(PanRecognizer())
                }) { s, out, _ in s.outer.append(out.output) }.child(inner)
        }
        let pos = Vec2(110, 130)
        rt.pointerDown(at: pos, at: 0)
        rt.pointerUp(at: pos, at: 0.01)
        _ = rt.frame(at: 0.01)
        #expect(rt.state.inner.count == 1)
        #expect(rt.state.outer.isEmpty)
        guard case .tap(let local, _) = rt.state.inner.first else {
            Issue.record("Missing tap"); return
        }
        #expect(local == Vec2(50, 50))
        rt.state.inner.removeAll()
        rt.pointerDown(at: pos, at: 0.1)
        rt.pointerMove(to: Vec2(140, 130), at: 0.11)
        rt.pointerUp(at: Vec2(140, 130), at: 0.12)
        _ = rt.frame(at: 0.12)
        #expect(rt.state.inner.isEmpty)
        guard case .pan(.began, let outer, _, _, _, _, _, false) = rt.state.outer.first else {
            Issue.record("Missing outer pan"); return
        }
        #expect(outer == Vec2(120, 110))
    }

    @Test func pointUsesInverseOfPresentationTransform() {
        var seen: [RecognizerOutput] = []
        let rt = scene { _ in
            el().absolute(x: 50, y: 50).size(100, 100).scale(2)
                .onGestureArenaAny({ $0.add(TapRecognizer()) }) { out, _ in seen.append(out.output) }
        }
        rt.pointerDown(at: Vec2(140, 120), at: 0)
        rt.pointerUp(at: Vec2(140, 120), at: 0)
        _ = rt.frame(at: 0)
        #expect(seen == [.tap(pos: Vec2(70, 60), time: 0)])
    }

    @Test func rejectedTapLeavesDragToScrollView() throws {
        let rt = scene { _ in
            let content: El<Model> = el().size(200, 800).shrink(0)
                .onGestureArena(Self.disambiguate, Self.capture)
            return el().key("list").size(200, 200).scrollY().child(content)
        }
        rt.touch(id: 1, phase: .started, at: Vec2(100, 150), time: 0)
        for step in 1...5 {
            rt.touch(id: 1, phase: .moved, at: Vec2(100, 150 - Float(step) * 20), time: Double(step) * 0.01)
        }
        rt.touch(id: 1, phase: .ended, at: Vec2(100, 50), time: 0.06)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.inner.isEmpty)
        #expect(rt.scrollOffset(forKey: "list").y >= 85)
        for i in 1...110 { _ = rt.frame(at: 0.06 + Double(i) / 60) }
        let settled = rt.scrollOffset(forKey: "list").y
        rt.touch(id: 2, phase: .started, at: Vec2(100, 20), time: 2)
        rt.touch(id: 2, phase: .ended, at: Vec2(100, 20), time: 2.04)
        let wake = try #require(rt.nextWakeDeadline)
        _ = rt.frame(at: wake + 0.000001)
        #expect(rt.state.inner.count == 1)
        #expect(abs(rt.scrollOffset(forKey: "list").y - settled) < 1)
    }

    private func cancellable() -> Runtime<Model> {
        scene { s in
            var root: El<Model> = el().size(360, 360)
            if s.mode != .unmounted {
                let item: El<Model> = el().key("item").size(200, 200)
                    .onGestureArena({ arena in
                        Self.disambiguate(arena)
                        arena.add(PanRecognizer())
                    }, Self.capture)
                    .opacity(s.mode == .hidden ? 0 : 1)
                    .disabled(s.mode == .disabled).inert(s.mode == .inert)
                root = root.child(item)
            }
            if s.mode == .modal {
                root = root.child(el().key("dialog").absolute(x: 0, y: 0).size(200, 200).modalTrap())
            }
            return root
        }
    }

    private func cancelled(_ event: RecognizerOutput?) -> Bool {
        if case .pan(.ended, _, _, _, _, _, _, true) = event { return true }
        return false
    }

    @Test func blurTouchCancelAndHandlerCancellationDropStaleMoves() throws {
        let rt = cancellable()
        let end = Vec2(95, 70)
        rt.pointerDown(at: p, at: 0)
        rt.pointerMove(to: end, at: 0.01)
        _ = rt.frame(at: 0.01)
        rt.dispatchFocus(false, at: 0.02)
        _ = rt.frame(at: 0.02)
        #expect(cancelled(rt.state.inner.last))
        rt.state.inner.removeAll()
        rt.dispatchFocus(true, at: 0.03)
        _ = rt.frame(at: 0.03)
        rt.pointerDown(at: p, at: 0.04)
        rt.pointerUp(at: p, at: 0.05)
        #expect(rt.nextWakeDeadline != nil)
        rt.dispatchFocus(false, at: 0.06)
        #expect(rt.nextWakeDeadline == nil)
        _ = rt.frame(at: 1)
        #expect(rt.state.inner.isEmpty)
        rt.dispatchFocus(true, at: 1.1)
        _ = rt.frame(at: 1.1)
        rt.touch(id: 1, phase: .started, at: p, time: 2)
        rt.touch(id: 1, phase: .moved, at: end, time: 2.02)
        rt.touch(id: 1, phase: .cancelled, at: end, time: 2.04)
        _ = rt.frame(at: 2.04)
        #expect(cancelled(rt.state.inner.last))
        #expect(!rt.isTouching)
        rt.state.inner.removeAll()
        rt.state.cancelOnBegan = true
        rt.pointerDown(at: p, at: 2.05)
        rt.pointerMove(to: end, at: 2.06)
        _ = rt.frame(at: 2.06)
        let events = rt.state.inner
        try #require(events.count == 2)
        if case .pan(.began, _, _, _, _, _, _, false) = events.first {} else {
            Issue.record("Missing fresh pan")
        }
        #expect(cancelled(events.last))
    }

    @Test(arguments: ["unmounted", "hidden", "disabled", "inert", "modal"])
    func changedTreeCancelsActiveAndHeldParticipants(_ change: String) throws {
        let mode = try #require(Mode.allCases.first { String(describing: $0) == change })
        let rt = cancellable()
        rt.pointerDown(at: p, at: 0)
        rt.pointerMove(to: Vec2(90, 70), at: 0.01)
        _ = rt.frame(at: 0.01)
        #expect(!rt.state.inner.isEmpty)
        rt.update { s, _ in s.mode = mode }
        _ = rt.frame(at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(cancelled(rt.state.inner.last))
        let held = cancellable()
        held.pointerDown(at: p, at: 0)
        held.pointerUp(at: p, at: 0.01)
        #expect(held.nextWakeDeadline != nil)
        held.update { s, _ in s.mode = mode }
        _ = held.frame(at: 0.02)
        #expect(held.nextWakeDeadline == nil)
        _ = held.frame(at: 1)
        #expect(held.state.inner.isEmpty)
    }

    @Test(arguments: [false, true])
    func removingChildPromotesPanAndCancelsLegacyDragOrScroll(_ scroll: Bool) {
        let rt = scene { s in
            let height: Float = scroll ? 800 : 200
            var outer: El<Model> = el().key("content").size(200, height).shrink(0)
                .onGestureArena({ $0.add(PanRecognizer()) }, Self.capture)
            if !scroll { outer = outer.onDrag { s, d, _ in s.drag.append(d) } }
            if s.mode == .live {
                outer = outer.child(el().key("inner").size(200, height)
                    .onGestureArenaAny({ $0.add(TapRecognizer.exclusive()) }) { _, _ in })
            }
            return scroll ? el().key("list").size(200, 200).scrollY().child(outer) : outer
        }
        let start = Vec2(100, 150), end = Vec2(100, 50)
        if scroll { rt.touch(id: 1, phase: .started, at: start, time: 0) }
        else { rt.pointerDown(at: start, at: 0) }
        rt.update { s, _ in s.mode = .unmounted }
        _ = rt.frame(at: 0.01)
        if scroll {
            rt.touch(id: 1, phase: .moved, at: Vec2(100, 90), time: 0.02)
            rt.touch(id: 1, phase: .moved, at: end, time: 0.04)
            rt.touch(id: 1, phase: .ended, at: end, time: 0.06)
        } else {
            rt.pointerMove(to: end, at: 0.02)
            rt.pointerUp(at: end, at: 0.06)
        }
        _ = rt.frame(at: 0.06)
        if scroll { #expect(abs(rt.scrollOffset(forKey: "list").y) < 1) }
        else {
            #expect(rt.state.drag.map(\.phase) == [.down, .up])
            #expect(rt.state.drag.map { $0.cancelled() } == [false, true])
        }
        let phases = rt.state.inner.compactMap { event -> GesturePhase? in
            if case .pan(let phase, _, _, _, _, _, _, false) = event { return phase }
            return nil
        }
        #expect(phases.first == .began && phases.contains(.changed) && phases.last == .ended)
    }
}
