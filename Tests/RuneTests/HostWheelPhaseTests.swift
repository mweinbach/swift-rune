import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Wheel phases outside a mapped view")
struct HostWheelPhaseTests {
    private func scrollRuntime() -> Runtime<Void> {
        let runtime = Runtime(state: (), viewport: Vec2(300, 300), pixelScale: 1) { _, _ in
            col().wFull().hFull().child(col().wFull().h(300)
                .scroll(ScrollSpec(stickBottom: false)).child(el().wFull().h(2_000)))
        }
        runtime.setPointerMap { _, point in point.x < 200 ? point : nil }
        _ = runtime.frame(at: 0)
        return runtime
    }

    @Test func onlyBoundariesReachTheWheelLockOutsideTheMap() throws {
        let runtime = scrollRuntime()
        #expect(runtime.mapWindowPoint(Vec2(220, 40)) == nil)
        #expect(runtime.unmappedWheel(.began, cancelled: false, now: 0))
        let lock = runtime.inputMachines.wheelLock
        #expect(lock.phase == .phased(at: 0) && lock.owner == .unpicked)
        #expect(!runtime.unmappedWheel(.changed, cancelled: false, now: 0.01))
        #expect(runtime.inputMachines.wheelLock.phase == lock.phase)
        #expect(runtime.inputMachines.wheelLock.gesture == lock.gesture)

        let point = try #require(runtime.mapWindowPoint(Vec2(100, 100)))
        runtime.wheel(WheelEvent(dx: 0, dy: -30, precise: true, phase: .changed), at: point, now: 0.02)
        #expect(runtime.inputMachines.wheelLock.owner == .vertical)
        let active = runtime.inputMachines.wheelLock.gesture
        #expect(runtime.unmappedWheel(.ended, cancelled: false, now: 0.03))
        #expect(runtime.inputMachines.wheelLock.phase == .ended(at: 0.03, from: .phased))
        #expect(runtime.unmappedWheel(.began, cancelled: false, now: 0.04))
        #expect(runtime.inputMachines.wheelLock.gesture == active && runtime.inputMachines.wheelLock.momentum)
    }

    @Test(arguments: [GesturePhase.ended, .cancelled])
    func cancellationOutsideTheMapPreventsMomentum(_ phase: GesturePhase) {
        let runtime = scrollRuntime()
        runtime.wheel(WheelEvent(dx: 0, dy: -30, precise: true, phase: .began), at: Vec2(100, 60), now: 0)
        let active = runtime.inputMachines.wheelLock.gesture
        #expect(runtime.unmappedWheel(phase, cancelled: phase == .ended, now: 0.01))
        #expect(runtime.inputMachines.wheelLock.phase == .ended(at: 0.01, from: .phased, cancelled: true))
        #expect(runtime.unmappedWheel(.began, cancelled: false, now: 0.02))
        #expect(!runtime.inputMachines.wheelLock.momentum)
        #expect(runtime.inputMachines.wheelLock.gesture != active)
    }
}
