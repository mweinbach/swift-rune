import Testing
@testable import Rune

@Suite("Scroll listener delivery")
@MainActor
struct ScrollWatchDeliveryTests {
    private final class Log {
        var events: [(name: String, position: ScrollPos, state: ScrollWatchState)] = []
        func record(_ name: String, _ position: ScrollPos) {
            events.append((name, position, scrollWatchState()))
        }
        var names: [String] { events.map { $0.name } }
    }

    private final class Chrome: ScrollChromeDriver {
        let log: Log
        let name: String
        init(_ log: Log, _ name: String) { self.log = log; self.name = name }
        func onNormalScroll(_ at: ScrollPos, scrolled: Bool, instant: Bool, now: Double) {
            let context = scrollWatchState()
            #expect(context.active)
            #expect(context.scrolled == scrolled)
            #expect(context.now == now)
            #expect(context.instant == instant)
            log.record(name, at)
        }
        func snapshotVerticalNative(now: Double) -> VerticalNativeBarSnapshot? { nil }
        func commitPoseScroll(_ at: ScrollPos, slotLocalRect: SIMD4<Float>, thumbLocalRect: SIMD4<Float>,
                              overlay: Bool, now: Double) {}
    }

    @Test func subscriptionsAreIndependentAndHiddenViewportsStayQuiet() {
        let log = Log()
        let bar1 = Chrome(log, "bar1"), bar2 = Chrome(log, "bar2")
        let base: El<Int> = col().key("list").size(200, 120).scrollY().child(el().size(200, 800))
        let left = base.onScrollOffset { log.record("left", $0) }
        let right = base.onScrollOffset { log.record("right", $0) }
        let runtime = Runtime(state: 0, viewport: Vec2(200, 120), pixelScale: 1) { index, _ in
            let list = index < 2 ? left : right
            let driver = index == 0 || index >= 4 ? bar1 : bar2
            return list.bindPath { _, bind in bind.nativeScrollChrome(driver) }.hidden(index == 4)
        }
        _ = runtime.frame(at: 0)
        #expect(log.names == ["left", "bar1"])
        #expect(log.events.allSatisfy { !$0.state.scrolled })
        func next(_ value: Int) {
            log.events.removeAll()
            let now = Double(value) * 0.01
            runtime.update(at: now) { index, tx in index = value; tx.instant() }
            _ = runtime.frame(at: now)
            _ = runtime.frame(at: now + 0.001)
        }
        next(1)
        #expect(log.names == ["bar2"])
        next(2)
        #expect(log.names == ["right"])
        next(3)
        #expect(log.events.isEmpty)
        next(4)
        #expect(log.events.isEmpty)
        next(5)
        #expect(log.names == ["bar1"])
        log.events.removeAll()
        runtime.wheelXY(60, 50, dx: 0, dy: -40, at: 0.07)
        _ = runtime.frame(at: 0.08)
        #expect(log.names == ["right", "bar1"])
        #expect(log.events.allSatisfy { $0.state.scrolled })
        #expect(!scrollWatchState().active)
    }

    @Test func watchClockSurvivesAnIdleGapAndMotionTimeScaling() {
        let log = Log()
        let rt = Runtime(state: (), viewport: Vec2(300, 200), pixelScale: 1) { _, cx in
            cx.timeScale(0.25)
            return col().size(300, 200).key("list").scrollY()
                .onScrollOffset { log.record("view", $0) }.child(el().size(300, 1_000))
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 5)
        log.events.removeAll()
        rt.wheelXY(100, 100, dx: 0, dy: -40, at: 5.01)
        _ = rt.frame(at: 5.02)
        #expect((log.events.last?.state.now ?? 0) >= 5)
    }

    @Test func sameGeometryIgnoresSourceWithoutDiscardingLastReport() {
        var watch = ScrollWatch.Watch()
        let handler = ScrollWatch.Handler()
        var direct = ScrollPos(source: .direct)
        direct.offset64 = SIMD2(0, 320_000_000)
        let first = ScrollWatch.step(&watch, .seen(at: direct, handler: handler, byHand: true))
        #expect(first.array == [.tell(at: direct, scrolled: false)])
        var settled = direct
        settled.source = .none
        let next = ScrollWatch.step(&watch, .seen(at: settled, handler: handler, byHand: false))
        #expect(next.array.isEmpty)
        #expect(watch.told == direct)
        direct.offset64.y += 0.125
        let precise = ScrollWatch.step(&watch, .seen(at: direct, handler: handler, byHand: true))
        #expect(precise.array == [.tell(at: direct, scrolled: true)])
    }
}
