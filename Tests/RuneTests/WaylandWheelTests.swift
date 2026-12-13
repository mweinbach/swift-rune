import Testing
@testable import Rune

struct WaylandWheelTests {
    private typealias Pointer = LayerShellPointer

    @Test func fractionalAndWholeDetentsMatchTheLayerShell() throws {
        var state = Pointer.State.initial
        for value: Int32 in [15, 30, 60, 120, -120] {
            let events: [Pointer.Event] = [
                .axisSource(.wheel), .axisValue120(axis: .vertical, value120: value),
                .axis(axis: .vertical, value: Double(value) / 8)
            ]
            for event in events {
                #expect(Pointer.step(state: &state, event: event).array.isEmpty)
            }
            let effects = Pointer.step(state: &state, event: .frame(mods: .none, framed: true)).array
            guard case .wheel(let wheel) = try #require(effects.first) else {
                Issue.record("Missing wheel event")
                return
            }
            let lines = -Float(value) / 120
            let (dx, dy) = WheelDistance.wheelDelta(.line(x: 0, y: lines), scale: 2,
                                                     shift: false, linePoints: Pointer.wheelLinePoints)
            #expect(dx == wheel.dx && dx == 0)
            #expect(dy == wheel.dy && dy == -Float(value))
            #expect(wheel.ticks == lines)
            #expect(wheel.notch == (value % 120 == 0))
            #expect(!wheel.precise && wheel.phase == .changed)
        }
    }

    @Test func v7DiscreteFallbackDoesNotCountRawAxisTwice() {
        var state = Pointer.State.initial
        _ = Pointer.step(state: &state, event: .axisSource(.wheel))
        _ = Pointer.step(state: &state, event: .axisDiscrete(axis: .vertical, discrete: 1))
        _ = Pointer.step(state: &state, event: .axis(axis: .vertical, value: 19))
        let frame = Pointer.step(state: &state, event: .frame(mods: .none, framed: true)).array
        guard case .wheel(let event) = frame.first else {
            Issue.record("Missing v7 wheel event")
            return
        }
        #expect(event.dy == -120 && event.ticks == -1)
        #expect(event.notch && !event.precise && event.phase == .changed)
    }

    #if os(Linux)
    @Test func onlyWholeNotchesStartTheWheelCurve() throws {
        let point = Vec2(150, 150)
        let runtime = Runtime(state: (), viewport: Vec2(300, 300), pixelScale: 2) { _, _ in
            col().size(300, 300).child(
                col().key("list").size(300, 300).scroll(ScrollSpec()).child(el().size(300, 1600))
            )
        }
        _ = runtime.frame(at: 0)
        runtime.pointerMove(to: point, at: 0)
        let path = try #require(runtime.element(byKey: "list")?.path)
        var now = 0.0
        for (turn, total): (Float, Float) in [(15, 15), (30, 45), (60, 105)] {
            runtime.linuxWheel(x: 0, y: -turn / 120, precise: false, at: point, mods: .none, now: now)
            now += 1.0 / 60
            _ = runtime.frame(at: now)
            #expect(!runtime.isAnimating)
            #expect(runtime.scrollOffsets[path]?.y == total)
        }
        // A whole tick in an active precision run is still direct. Linux
        // classifies it as a detent, then WheelLock applies the run policy
        // from runtime/scroll/x/lock.rs before starting any easing.
        runtime.linuxWheel(x: 0, y: -1, precise: false, at: point, mods: .none, now: now)
        _ = runtime.frame(at: now + 1.0 / 60)
        #expect(!runtime.isAnimating)
        #expect(runtime.scrollOffsets[path]?.y == 225)
        #expect(!runtime.hasActiveWheelGlides)

        // After RUN_IDLE, the same 120-unit turn opens a notched run.
        now += 0.501
        _ = runtime.frame(at: now)
        runtime.linuxWheel(x: 0, y: -1, precise: false, at: point, mods: .none, now: now)
        #expect(runtime.hasActiveWheelGlides)
        _ = runtime.frame(at: now + 1.0 / 60)
        #expect(runtime.isAnimating)
        #expect(runtime.wheelTargetY(for: path) == 345)
    }

    @Test func preciseSwipeEndsWithTheCompositorStopFrame() {
        let runtime = Runtime(state: [WheelEvent](), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            col().size(200, 200).onWheel { state, event, _ in state.append(event); return true }
        }
        _ = runtime.frame(at: 0)
        let point = Vec2(100, 100)
        runtime.pointerMove(to: point, at: 0)
        for (i, phase) in [GesturePhase.began, .changed, .ended].enumerated() {
            runtime.linuxWheel(x: 0, y: i == 2 ? 0 : -12, precise: true, at: point, mods: .none,
                               now: Double(i) / 240, phase: phase)
        }
        _ = runtime.frame(at: 1.0 / 60)
        #expect(runtime.state.map(\.phase) == [.began, .changed, .ended])
        #expect(runtime.state.map(\.dy) == [-12, -12, 0])
        #expect(runtime.state.allSatisfy { $0.precise && !$0.notch && $0.ticks == nil })
    }
    #endif
}
