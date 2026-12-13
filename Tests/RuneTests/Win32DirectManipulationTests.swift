import Testing
@testable import Rune

@Suite("Windows Precision Touchpad")
struct Win32DirectManipulationTests {
    private typealias DM = Win32DirectManipulation

    private func transform(_ x: Double, _ y: Double, _ scale: Double = 1) -> DM.Event {
        .transform(.init(x: x, y: y, scale: scale))
    }

    @Test func nativeValuesAndBadMatrices() throws {
        #expect(DM.Status(native: 3).active)
        #expect(DM.Status(native: 4).active)
        #expect(!DM.Status(native: 5).active)
        #expect(DM.Status(native: 555) == .suspended)
        #expect(DM.Interaction(native: 5) == .pinchZoom)
        #expect(DM.Interaction(native: 100) == .end)
        #expect(DM.Interaction(native: 99) == .unknown)
        for bad: Float in [0, -1, .nan, .infinity, -.infinity] {
            #expect(DM.Transform(xx: bad, yy: 1, tx: 0, ty: 0) == nil)
            #expect(DM.Transform(xx: 1, yy: bad, tx: 0, ty: 0) == nil)
        }
        #expect(DM.Transform(xx: 1, yy: 1, tx: .nan, ty: 0) == nil)
        #expect(DM.Transform(xx: 1, yy: 1, tx: 0, ty: .infinity) == nil)
        let t = try #require(DM.Transform(xx: 2, yy: 8, tx: -0.0, ty: -10))
        #expect(t.scale == 4 && t.x.sign == .plus && t.y == -10)
        #expect(DM.Transform(xx: 2, yy: 2.0000002, tx: 0, ty: 0)?.scale == 2)
    }

    @Test func idleTimeoutAndContactHeldBeforeFirstMotion() {
        var dm = DM()
        #expect(!dm.shouldPoll)
        _ = dm.step(.contactClaimed)
        for _ in 1..<12 { _ = dm.step(.pollTick) }
        #expect(dm.shouldPoll)
        _ = dm.step(.pollTick)
        #expect(!dm.shouldPoll)
        _ = dm.step(.interaction(.begin))
        for _ in 0..<600 { _ = dm.step(.pollTick) }
        _ = dm.step(.contactClaimed)
        #expect(dm.state == .interacting(1800))
        for _ in 0..<1799 { _ = dm.step(.pollTick) }
        #expect(dm.shouldPoll)
        _ = dm.step(.interaction(.hold))
        #expect(dm.state == .interacting(1800))
        _ = dm.step(.pollTick)
        _ = dm.step(.interaction(.end))
        #expect(!dm.shouldPoll)
        _ = dm.step(.interaction(.begin))
        for _ in 0..<1800 { _ = dm.step(.pollTick) }
        #expect(!dm.shouldPoll)
        _ = dm.step(.contactClaimed)
        _ = dm.step(.interaction(.tap))
        _ = dm.step(.interaction(.end))
        #expect(!dm.shouldPoll)
    }

    @Test func phasedScrollAndInertiaOnTheSameAxis() {
        var dm = DM()
        _ = dm.step(.status(.running, previous: .ready))
        #expect(dm.step(transform(0, -0.00002)).isEmpty)
        #expect(dm.step(transform(3, -20)).array == [.wheel(0, 0, .began), .wheel(3, -20, .changed)])
        #expect(dm.step(transform(3, -24)).array == [.wheel(0, -4, .changed)])
        #expect(dm.step(.status(.inertia, previous: .running)).array ==
                [.wheel(0, 0, .ended), .wheel(0, 0, .began, momentum: true)])
        #expect(dm.step(transform(4, -27)).array == [.wheel(1, -3, .changed, momentum: true)])
        _ = dm.step(.contactClaimed)
        #expect(dm.step(.status(.running, previous: .inertia)).array == [.wheel(0, 0, .ended, momentum: true)])
        #expect(dm.step(transform(4, -28)).array == [.wheel(0, 0, .began), .wheel(0, -1, .changed)])
        #expect(dm.step(.status(.ready, previous: .running)).array == [.wheel(0, 0, .ended), .resetViewport])
        #expect(!dm.shouldPoll)
        #expect(dm.step(.status(.ready, previous: .ready)).isEmpty)
    }

    @Test func fastFlickAndCancelledMomentum() {
        var dm = DM()
        _ = dm.step(.status(.running, previous: .ready))
        #expect(dm.step(.status(.inertia, previous: .running)).isEmpty)
        #expect(dm.step(transform(0, 0)).isEmpty)
        #expect(dm.step(transform(6, 10)).array ==
                [.wheel(0, 0, .began, momentum: true), .wheel(6, 10, .changed, momentum: true)])
        #expect(dm.step(.cancel).array == [.wheel(0, 0, .ended, momentum: true, cancelled: true)])
        #expect(dm.step(.cancel).isEmpty)
        #expect(!dm.shouldPoll)
    }

    @Test func pinchCancelsScrollAndIgnoresTheMovingPivot() {
        var dm = DM()
        _ = dm.step(.status(.running, previous: .ready))
        _ = dm.step(transform(1, 1))
        #expect(dm.step(transform(1, 1, 1.00005)).isEmpty)
        #expect(dm.step(transform(200, -56, 1.25)).array ==
                [.wheel(0, 0, .ended, cancelled: true), .pinch(0, .began), .pinch(0.25, .changed)])
        #expect(dm.step(transform(-200, 0, 1.25)).isEmpty)
        #expect(dm.step(transform(-400, 0, 2.5)).array == [.pinch(1, .changed)])
        #expect(dm.step(.status(.inertia, previous: .running)).array == [.pinch(0, .ended)])
        #expect(dm.step(transform(-400, 200, 2)).isEmpty)
        #expect(dm.shouldPoll)
        _ = dm.step(.status(.running, previous: .inertia))
        #expect(dm.step(transform(-400, 200, 2)).isEmpty)
        #expect(dm.step(transform(-400, 200, 1)).array == [.pinch(0, .began), .pinch(-0.5, .changed)])
        #expect(dm.step(.status(.disabled, previous: .running)).array == [.pinch(0, .ended, cancelled: true)])
        #expect(!dm.shouldPoll)
    }

    @Test func reenteringScrollInertiaDropsTheDrainedPinchScale() {
        var dm = DM()
        _ = dm.step(.status(.running, previous: .enabled))
        _ = dm.step(transform(0, 44, 2))
        _ = dm.step(.status(.inertia, previous: .running))
        _ = dm.step(transform(30, 44, 2.5))
        _ = dm.step(.status(.running, previous: .inertia))
        _ = dm.step(.status(.inertia, previous: .running))
        _ = dm.step(.status(.running, previous: .inertia))
        #expect(dm.step(transform(31, 44, 1)).array == [.wheel(0, 0, .began), .wheel(1, 0, .changed)])
        #expect(dm.step(.status(.suspended, previous: .running)).array == [.wheel(0, 0, .ended, cancelled: true)])
        #expect(!dm.shouldPoll)
    }

    @Test(arguments: [false, true])
    func recontactDuringInertiaSurvivesReady(pinch: Bool) {
        var dm = DM()
        _ = dm.step(.status(.running, previous: .ready))
        _ = dm.step(transform(0, 12, pinch ? 1.25 : 1))
        _ = dm.step(.status(.inertia, previous: .running))
        _ = dm.step(.interaction(.begin))
        _ = dm.step(.contactClaimed)
        let ready = dm.step(.status(.ready, previous: .inertia)).array
        #expect(ready.last == .resetViewport)
        #expect(dm.state == .interacting(1800))
        for _ in 0..<120 { _ = dm.step(.pollTick) }
        _ = dm.step(.status(.running, previous: .ready))
        #expect(dm.step(transform(0, -4)).array == [.wheel(0, 0, .began), .wheel(0, -4, .changed)])
        _ = dm.step(.status(.inertia, previous: .running))
        _ = dm.step(.contactClaimed)
        _ = dm.step(.status(.ready, previous: .inertia))
        #expect(dm.state == .armed(12))
    }

    @MainActor
    @Test(arguments: [Float(1), 2])
    func runtimeReceivesPixelDeltasAndPhasedPinch(zoom: Float) throws {
        struct Received {
            var scrolls: [WheelEvent] = []
            var pinches: [MagnifyEvent] = []
        }
        let rt = Runtime(state: Received(), viewport: Vec2(300, 300), pixelScale: 2) { _, cx in
            cx.zoom(zoom)
            return el().sizeFull().hit()
                .onWheel { state, ev, _ in state.scrolls.append(ev); return true }
                .onMagnify { state, ev, _ in state.pinches.append(ev); return true }
        }
        rt.setTrackpadMomentum(false)
        _ = rt.frame(at: 0)
        var now = 0.01
        @discardableResult
        func send(_ effect: DM.Effect, scale: Float = 2, mods: Mods = .none) -> Bool {
            now += 0.001
            return rt.dispatchTouchpad(effect, scale: scale, mods: mods, now: now)
        }
        #expect(!send(.wheel(0, 4, .changed)))
        #expect(!send(.pinch(1, .began)))
        rt.pointerMove(to: Vec2(40, 80), at: now)
        for scale: Float in [0, -2, .infinity, .nan] { #expect(!send(.wheel(0, -20, .changed), scale: scale)) }
        #expect(!send(.wheel(.nan, 0, .changed)))
        send(.wheel(0, 0, .began))
        send(.wheel(10, -40, .changed))
        send(.wheel(0, 0, .ended))
        send(.wheel(0, 0, .began, momentum: true))
        send(.wheel(0, -16, .changed, momentum: true))
        send(.wheel(0, 0, .ended, momentum: true))
        send(.wheel(0, 40, .changed), mods: Mods(ctrl: true))
        send(.wheel(0, 40, .changed, momentum: true), mods: Mods(ctrl: true))
        send(.pinch(0, .began))
        send(.pinch(0.25, .changed))
        send(.pinch(0, .ended, cancelled: true))
        _ = rt.frame(at: 0.05)
        let wheels = rt.state.scrolls
        let pinches = rt.state.pinches
        try #require(wheels.count == 7)
        #expect(wheels.map(\.phase) == [.began, .changed, .ended, .began, .changed, .ended, .changed])
        #expect(wheels[1].dx == 5 / zoom && wheels[1].dy == -20 / zoom)
        #expect(wheels[4].dy == -8 / zoom && wheels[4].momentum)
        #expect(wheels[6].dy == 20 / zoom && wheels[6].mods.ctrl)
        #expect(wheels.allSatisfy { $0.precise && !$0.notch && $0.x == 40 && $0.y == 80 })
        try #require(pinches.count == 4)
        #expect(pinches[0].wheel && pinches[0].delta == 0.1)
        #expect(pinches[2].delta == 0.25 && !pinches[2].wheel)
        #expect(pinches[3].phase == .ended && pinches[3].cancelled)
    }
}
