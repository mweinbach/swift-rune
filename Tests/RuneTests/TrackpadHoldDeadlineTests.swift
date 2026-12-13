import Testing
@testable import Rune

@Suite("Trackpad hold deadlines")
struct TrackpadHoldDeadlineTests {
    private func verify(_ wheel: WheelLock, path: String, due: Double) throws {
        for delta in [2e-6, 1e-9, 0, -1e-6] {
            let now = due - delta
            let held = delta > 1e-6
            let deadline = wheel.phasedHoverHoldDue(at: now)
            if held {
                let actual = try #require(deadline)
                #expect(abs(actual - due) < 1e-12)
            } else {
                #expect(deadline == nil)
            }
            #expect(wheel.phasedCarrying(at: now) == held)
            #expect(wheel.phasedCarries(viewport: path, at: now) == held)
            #expect(!wheel.phasedCarries(viewport: "other", at: now))
        }
    }

    @Test(arguments: [true, false])
    func stationaryPointerReleasesCleanlyAtRoundedWake(horizontal: Bool) throws {
        var wheel = WheelLock()
        wheel.began(at: 1, active: false, queued: false, pending: nil)
        #expect(wheel.activePhased(at: 1))
        #expect(!wheel.phasedCarrying(at: 1))
        let path = horizontal ? "strip" : "list"
        _ = wheel.delta(at: 1, dx: horizontal ? -12 : 0, dy: horizontal ? 0 : -12, pending: nil)
        wheel.setOwner(wheel.gesture, horizontal ? .horizontal(path) : .vertical)
        if !horizontal {
            wheel.ranVertical(path: path, at: 1, x: 50, y: 50, dy: -12, moved: true, continued: false)
        }
        try verify(wheel, path: path, due: 1.2)
        #expect(wheel.activePhased(at: 1.2 - 1e-9))
        #expect(!wheel.activePhased(at: 1.2))
        var cancelled = wheel
        cancelled.ended(at: 1.05, cancelled: true)
        #expect(!cancelled.phasedCarrying(at: 1.05))
        wheel.ended(at: 1.05)
        #expect(!wheel.activePhased(at: 1.05))
        try verify(wheel, path: path, due: 1.10)
        wheel.began(at: 1.08, active: true, queued: false, pending: nil)
        #expect(wheel.momentum)
        try verify(wheel, path: path, due: 1.28)
        wheel.ended(at: 1.11)
        #expect(wheel.phasedHoverHoldDue(at: 1.11) == nil)
    }

    @Test func unphasedAndConsumedWheelsDoNotArmTheHold() {
        var wheel = WheelLock()
        _ = wheel.delta(at: 0, dx: 2, dy: 0, pending: nil)
        wheel.setOwner(wheel.gesture, .horizontal("x"))
        #expect(!wheel.activePhased(at: 0))
        #expect(!wheel.phasedCarrying(at: 0))
        wheel.began(at: 1, active: false, queued: false, pending: nil)
        wheel.setOwner(wheel.gesture, .handler("y"))
        #expect(wheel.activePhased(at: 1))
        #expect(!wheel.phasedCarrying(at: 1))
    }
}
