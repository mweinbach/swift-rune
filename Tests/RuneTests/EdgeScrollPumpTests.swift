import Testing
@testable import Rune

@Suite("Drag and selection edge stepping")
struct EdgeScrollPumpTests {
    private typealias Pump = EdgeScrollPump<Int>

    private func target(_ offset: Double, key: Int = 1, speed: Float = 600, max: Double = 100) -> Pump.Target {
        Pump.Target(key: key, speed: speed, room: speed > 0 ? max - offset : offset, offset: offset, maximum: max)
    }

    @Test func speedUsesClampedQuadraticZone() {
        let c = DragAutoScroll()
        #expect(c.isEnabled)
        #expect(!c.allowsPointerDrag)
        #expect(c.edgeZonePoints == 48)
        #expect(c.speed(-10, edgeStart: 0, edgeEnd: 200) == -900)
        #expect(c.speed(24, edgeStart: 0, edgeEnd: 200) == -225)
        #expect(c.speed(100, edgeStart: 0, edgeEnd: 200) == 0)
        #expect(c.speed(176, edgeStart: 0, edgeEnd: 200) == 225)
        #expect(c.speed(.nan, edgeStart: 0, edgeEnd: 200) == 0)
        #expect(c.speed(0, edgeStart: 10, edgeEnd: -20) == 0)
        #expect(c.speed(10, edgeStart: 0, edgeEnd: 30) == 0)
        #expect(c.speed(25, edgeStart: 0, edgeEnd: 30) == 225)
        #expect(c.minSpeed(100).speed(24, edgeStart: 0, edgeEnd: 200) == -300)
        #expect(c.minSpeed(200).maxSpeed(20).minSpeedPoints == 20)
        #expect(c.maxZoneFraction(3).maxZoneFractionValue == 0.5)
        #expect(!c.edgeZone(.infinity).isEnabled)
        #expect(!c.maxZoneFraction(.nan).isEnabled)
        #expect(!DragAutoScroll.disabled.isEnabled)
        #expect(c.onPointerDrag().allowsPointerDrag)
    }

    @Test func dragRefusesStaleAttemptsWaitsOnZeroTimeAndClampsToRoom() throws {
        var pump = Pump.idle
        var seq = EdgeScrollSeq()
        func step(_ event: Pump.Event) -> [Pump.Effect] { pump.step(event, policy: .drag, sequence: &seq) }
        #expect(step(.moved(1, [nil, target(0)])) == [.wakeAt(1)])
        let first = try #require(pump.attempt)
        #expect(step(.due(.init(rawValue: first.rawValue + 99), 1.02, [nil, target(0)])).isEmpty)
        #expect(step(.due(first, 1, [nil, target(0)])) == [.wakeAt(1)])
        let second = try #require(pump.attempt)
        #expect(first != second)
        let effects = step(.due(second, 1.02, [nil, target(0)]))
        #expect(effects.count == 2)
        guard case .scroll(axis: 1, key: 1, by: let amount) = effects.first else {
            Issue.record("Missing vertical drag step")
            return
        }
        #expect(abs(amount - 12) < 1e-9)
        #expect(effects.last == .wakeAt(1.02))
        #expect(step(.laid) == [.follow])
        let third = try #require(pump.attempt)
        #expect(step(.due(third, 1.07, [nil, target(90)])) == [.scroll(axis: 1, key: 1, by: 10)])
        #expect(step(.laid) == [.follow])
        #expect(pump == .atEnd([nil, .init(key: 1, maximum: 100)]))
        #expect(!pump.running)
        #expect(pump.holds(1, axis: 1))
        #expect(step(.extent(1.1, [nil, target(100, max: 200)])) == [.wakeAt(1.1)])
        #expect(pump.running)
        #expect(step(.stop).isEmpty)
        #expect(pump == .idle)
    }

    @Test func blockedMovesSleepAndReversalsStayLive() throws {
        for reverse in [false, true] {
            var seq = EdgeScrollSeq()
            var pump = Pump.idle
            func step(_ event: Pump.Event) -> [Pump.Effect] { pump.step(event, policy: .drag, sequence: &seq) }
            _ = step(.moved(0, [target(50)]))
            let token = try #require(pump.attempt)
            #expect(step(.due(token, 1, [target(50)])) == [.scroll(axis: 0, key: 1, by: 30), .wakeAt(1)])
            _ = step(.laid)
            let next = try #require(pump.attempt)
            let result = step(.due(next, 2, [target(50, speed: reverse ? -600 : 600)]))
            if reverse {
                #expect(result == [.scroll(axis: 0, key: 1, by: -30), .wakeAt(2)])
            } else {
                #expect(result.isEmpty)
                #expect(!pump.running)
            }
        }
    }

    @Test func selectionZeroTimeFollowsAndChangingViewportReplacesTheAttempt() throws {
        var seq = EdgeScrollSeq()
        var pump = Pump.idle
        func step(_ event: Pump.Event) -> [Pump.Effect] { pump.step(event, policy: .selection, sequence: &seq) }
        _ = step(.moved(0, [target(0)]))
        let token = try #require(pump.attempt)
        #expect(step(.moved(0, [target(2)])).isEmpty)
        #expect(step(.due(token, 0, [target(0)])) == [.scroll(axis: 0, key: 1, by: 0), .wakeAt(0)])
        #expect(step(.laid) == [.follow])
        let next = try #require(pump.attempt)
        #expect(step(.moved(1, [target(0, key: 2)])) == [.wakeAt(1)])
        #expect(pump.attempt != next)
        #expect(step(.due(next, 1.2, [target(0, key: 1)])).isEmpty)
        #expect(step(.moved(2, [target(100)])).isEmpty)
        #expect(step(.extent(2.1, [target(140, max: 140)])) == [.follow])
        #expect(step(.extent(2.2, [target(80, max: 80)])).isEmpty)
        #expect(pump == .idle)
    }
}
