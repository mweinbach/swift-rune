// crates/rune/src/platform/ios/hover_tests.rs
import Testing
@testable import Rune

@Suite struct IOSHoverTests {
    @Test func hoverSamplesDistinguishIndirectPointersFromPencils() throws {
        #expect(IOSHoverTelemetry(id: 8, azimuth: 2).sample == PointerTelemetry(id: 8))
        #expect(IOSHoverTelemetry(zOffset: -.infinity, altitude: .nan, roll: 0).sample == .mouse)
        let pen = IOSHoverTelemetry(id: 9, zOffset: 0.4, altitude: .pi / 4,
                                    azimuth: 0, roll: -.pi / 2).sample
        #expect(pen.kind == .pen && pen.id == 9)
        let metrics = try #require(pen.metrics)
        #expect(abs(metrics.tiltX - 45) < 0.001)
        #expect(abs(metrics.tiltY) < 0.001)
        #expect(abs(metrics.twist - 270) < 0.001)
        #expect(IOSHoverTelemetry(roll: 0.01).sample.kind == .pen)
    }

    @Test func lifecycleRoutesOnlyRelevantEventsAndClearsHoverExactlyOnce() {
        var state = IOSHostState()
        let raw = IOSHoverTelemetry(id: 7)
        func send(_ event: IOSHostEvent) -> [IOSHostEffect] {
            IOSHostMachine.step(&state, event)
        }
        func move(_ phase: Int) -> [IOSHostEffect] {
            send(.hover(rawState: phase, x: 7, y: 13, telemetry: raw))
        }
        #expect(move(1).isEmpty)
        _ = send(.windowAttached(viewport: [100, 100], scale: 2, dark: false, safeArea: .zero))
        for phase in [0, 5, 6, -1] { #expect(move(phase).isEmpty) }
        #expect(send(.hover(rawState: 1, x: .nan, y: 0, telemetry: raw)).isEmpty)
        for phase in [1, 2] { #expect(move(phase) == [.pointerHover(x: 7, y: 13, telemetry: raw)]) }
        #expect(move(3) == [.pointerLeave])
        #expect(move(4).isEmpty)
        _ = move(2)
        #expect(move(4) == [.pointerLeave])
        _ = move(1)
        #expect(send(.hoverLeave) == [.pointerLeave])
        _ = move(1)
        #expect(send(.backgrounded).contains(.pointerLeave))
        #expect(!state.hovering)
        #expect(move(1).isEmpty)
        _ = send(.foregrounded)
        _ = move(1)
        #expect(send(.windowDetached).contains(.pointerLeave))
        #expect(!state.hovering)
    }

    @Test func cursorGeometryIsFiniteAndClamped() throws {
        var target = PointerTarget()
        #expect(target.region(at: .zero) == nil)
        target.cursor = .hidden
        #expect(target.style(at: .zero) == .hidden)
        #expect(target.region(at: .zero) == [-12, -12, 24, 24])
        target.cursor = .text
        for (raw, expected) in [(Float.nan, Float(20)), (4, 12), (80, 44), (16, 16)] {
            target.beamLength = raw
            #expect(target.style(at: .zero) == .beam(expected))
        }
        target.cursor = .pointer
        target.rect = [0, 0, 0.5, 99]
        #expect(target.style(at: Vec2(.nan, 32)) == .rounded([-12, 20, 24, 24], 8))
        target.rect = [1, 2, 48, 30]
        target.cornerRadius = 88
        #expect(target.style(at: .zero) == .rounded([1, 2, 48, 30], 15))
        let (rect, r) = try #require(PointerTarget.scaled([1, 2, 48, 30], radius: 32, zoom: 2))
        #expect(rect == [2, 4, 96, 60])
        #expect(r == 30)
        for z in [Float.infinity, .nan, 0, -1] {
            #expect(PointerTarget.scaled(rect, radius: 4, zoom: z) == nil)
        }
    }

    @Test func regionIdentitySurvivesInterleavedQueriesAndFiltersJitter() {
        let button = PointerTarget(cursor: .pointer, targetID: 1, rect: [10, 20, 30, 40], cornerRadius: 4)
        var other = button
        other.rect?.x += 0.5
        other.cornerRadius += 0.25
        #expect(!other.differs(from: button))
        other.rect?.x += 0.01
        #expect(other.differs(from: button))
        other = button
        other.targetID = 2
        #expect(other.differs(from: button))
        var ring = IOSPointerRegions()
        let first = ring.record(button, at: Vec2(11, 21))
        let second = ring.record(other, at: Vec2(12, 22))
        #expect(first == "rune:ptr:1")
        #expect(ring.lookup(first)?.target == button)
        #expect(ring.lookup(second)?.target == other)
        for id in ["", "rune:ptr:0", "rune:ptr:-1", "x1"] { #expect(ring.lookup(id) == nil) }
        for _ in 2...IOSPointerRegions.capacity { _ = ring.record(.init(), at: .zero) }
        #expect(ring.lookup(first) == nil)
        #expect(ring.lookup(second)?.location == Vec2(12, 22))
    }

    @Test func zoomedRegionQueryDoesNotMoveOrReplaceTheCurrentPointer() {
        let rt = Runtime(state: 0, viewport: Vec2(400, 300)) { _, cx in
            cx.zoom(2)
            return col().sizeFull()
                .child(el().size(80, 40).cursor(.pointer).onClick { _ in })
                .child(el().size(80, 40).cursor(.text).onHoverChange { _, _, _ in })
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.01)
        rt.windowPointerHover(Vec2(120, 30), telemetry: .mouse, at: 0.02)
        let current = rt.currentPointerTarget()
        #expect(current.cursor == .pointer)
        #expect(current.rect == [0, 0, 160, 80])
        let other = rt.pointerTarget(at: Vec2(20, 60))
        #expect(other.cursor == .text)
        #expect(other.targetID != current.targetID)
        #expect(rt.currentPointerTarget() == current)
        #expect(rt.pointerTarget(at: Vec2(-4, 0)).cursor == .default)
    }
}
