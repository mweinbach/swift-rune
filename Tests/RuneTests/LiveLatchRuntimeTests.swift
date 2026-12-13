// crates/rune/src/runtime/motion/live_latch_tests.rs
import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Window live wake and frame sampling")
struct LiveLatchRuntimeTests {
    private final class Wakes: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func fire() { lock.withLock { count += 1 } }
    }

    private enum Event: CaseIterable {
        case publish, show, hide, subscribe, unsubscribe, keep, prune, set, take, begin, end
    }

    @Test("Every short publication, visibility and frame ordering agrees with the original gates")
    func everyShortSequence() {
        // The exhaustive Rust walk includes 1,948,717 traces of length zero through six.
        let depth = ProcessInfo.processInfo.environment["RUNE_EXHAUSTIVE_LIVE_LATCH"] == "1" ? 6 : 4
        let events = Event.allCases
        var count = 1
        for length in 0...depth {
            for trace in 0..<count {
                let fired = Wakes()
                let lane = LiveLane(waker: LiveWake { fired.fire() })
                var visible = true, dirty = false, pending = false, woke = false, reading = false
                var callbacks = 0
                var code = trace
                for step in 0..<length {
                    let event = events[code % events.count]
                    code /= events.count
                    var expected: Bool?, actual: Bool?
                    switch event {
                    case .publish:
                        if visible && !pending { callbacks += 1 }
                        pending = true
                        lane.waker.notify()
                    case .show, .hide:
                        if event == .show && !visible && pending { callbacks += 1 }
                        visible = event == .show
                        lane.setVisible(visible)
                    case .subscribe, .unsubscribe:
                        dirty = event == .subscribe
                        lane.subscribed(dirty)
                    case .keep, .prune:
                        dirty = dirty && event == .keep
                        let keep = lane.dirty
                        lane.subscribed(event == .keep)
                        lane.pruned(keep)
                    case .set:
                        dirty = true
                        lane.set()
                    case .take:
                        expected = visible && pending
                        woke = woke || (visible && pending)
                        if visible { pending = false }
                        actual = lane.take()
                    case .begin:
                        reading = visible && (dirty || pending || woke)
                        expected = reading
                        actual = lane.latchBegin(can: woke || lane.pending(), hasSubs: true)
                        if reading { dirty = false }
                        woke = false
                    case .end:
                        if reading {
                            dirty = true
                            expected = true
                            actual = lane.latchEnd(active: true)
                        }
                    }
                    if expected != actual || visible != lane.visible || dirty != lane.dirty ||
                        (visible && (dirty || pending)) != lane.pending() || callbacks != fired.value {
                        Issue.record("Trace \(trace) length \(length) diverged at step \(step) (\(event))")
                        return
                    }
                }
            }
            count *= events.count
        }
    }

    @Test("A visible frame can clear the last unbound source, a hidden frame keeps it")
    func noSources() {
        let lane = LiveLane(waker: LiveWake {})
        #expect(!lane.take())
        #expect(!lane.latchBegin(can: false, hasSubs: true))
        lane.set()
        #expect(!lane.latchBegin(can: true, hasSubs: false))
        #expect(!lane.pending())
        #expect(!lane.dirty)
        lane.setVisible(false)
        lane.set()
        #expect(!lane.latchBegin(can: false, hasSubs: false))
        #expect(lane.dirty)
        lane.setVisible(true)
        #expect(lane.pending())
        #expect(!lane.latchBegin(can: false, hasSubs: false))
        #expect(!lane.pending())
    }

    @Test("Publication while sampling a source survives an otherwise idle latch end")
    func publishedDuringRead() {
        let fired = Wakes()
        let lane = LiveLane(waker: LiveWake { fired.fire() })
        lane.subscribed(true)
        lane.waker.notify()
        #expect(lane.take())
        #expect(lane.latchBegin(can: true, hasSubs: true))
        lane.waker.notify()
        #expect(!lane.latchEnd(active: false))
        #expect(fired.value == 2)
        #expect(lane.pending())
        #expect(lane.take())
        #expect(lane.latchBegin(can: true, hasSubs: true))
        #expect(!lane.latchEnd(active: false))
        #expect(!lane.pending())
    }

    @Test("Rebinding a source reactivates its window token independently of other windows")
    func reactivation() {
        let fired = Wakes(), elsewhere = Wakes()
        let here = LiveWake { fired.fire() }
        let there = LiveWake { elsewhere.fire() }
        let alpha = Live<Float>(1)
        let label = LiveText("one")
        let pixels = Pixels()
        let first = [alpha.subscribe(here), label.subscribe(here), pixels.subscribe(here)]
        let second = [alpha.subscribe(there), label.subscribe(there), pixels.subscribe(there)]
        for sub in first { sub.isActive = false }
        alpha.set(0.5)
        label.set("two")
        pixels.set(width: 1, height: 1, rgba: [255, 0, 0, 255])
        #expect(fired.value == 0 && elsewhere.value == 1)
        #expect(second.allSatisfy { $0.isActive })
        #expect(first[0] === alpha.subscribe(here))
        #expect(first[1] === label.subscribe(here))
        #expect(first[2] === pixels.subscribe(here))
        #expect(first.allSatisfy { $0.isActive })
        alpha.set(0.7)
        #expect(fired.value == 1 && elsewhere.value == 1)
    }

    @Test("Committing new bindings detaches removed sources and retargets all publishers")
    @MainActor func commitAndReplace() throws {
        let a = Live<Float>(1), b = Live<Float>(1), c = Live<Float>(1)
        let label = LiveText("init")
        let pixels = Pixels()
        pixels.set(width: 1, height: 1, rgba: [255, 255, 255, 255])
        let rt = Runtime(state: 0, viewport: Vec2(220, 200)) { revision, _ in
            var root: El<Int> = el().size(220, 200)
            guard revision < 4 else { return root }
            root = root.child(el().size(20, 20).key("a").liveOpacity(a.binding))
                .child(el().size(20, 20).key("duplicate").liveOpacity(a.binding))
                .child(text("init").size(72, 20).key("label").liveText(label))
                .child(el().size(20, 20).key("pixels").pixels(pixels))
            if revision != 2 { root = root.child(el().size(20, 20).key("b").liveOpacity(b.binding)) }
            if revision >= 2 { root = root.child(el().size(20, 20).key("c").liveOpacity(c.binding)) }
            return root
        }
        let old = Wakes(), new = Wakes()
        rt.setLiveWaker { old.fire() }
        _ = rt.frame(at: 0)
        #expect(rt.liveSubscriptions.count == 4)
        let subA = try #require(rt.liveSubscriptions.first { $0.sourceId == a.source.id })
        let subB = try #require(rt.liveSubscriptions.first { $0.sourceId == b.source.id })
        rt.update { rev, _ in rev = 1 }
        _ = rt.frame(at: 0.1)
        #expect(rt.liveSubscriptions.count == 4)
        #expect(rt.liveSubscriptions.contains { $0 === subA })
        #expect(rt.liveSubscriptions.contains { $0 === subB })
        rt.update { rev, _ in rev = 2 }
        _ = rt.frame(at: 0.2)
        #expect(rt.liveSubscriptions.count == 4)
        #expect(!subB.isActive)
        let removed = old.value
        b.set(0.5)
        #expect(old.value == removed)
        c.set(0.5)
        #expect(old.value == removed + 1)
        _ = rt.frame(at: 0.3)
        rt.update { rev, _ in rev = 3 }
        _ = rt.frame(at: 0.4)
        #expect(subB.isActive)
        #expect(rt.liveSubscriptions.count == 5)
        let added = old.value
        b.set(0.25)
        #expect(old.value == added + 1)
        _ = rt.frame(at: 0.5)
        rt.setLiveWaker { new.fire() }
        _ = rt.frame(at: 0.6)
        let before = old.value, after = new.value
        a.set(0.4)
        #expect(new.value == after + 1)
        _ = rt.frame(at: 0.7)
        label.set("next")
        #expect(new.value == after + 2)
        _ = rt.frame(at: 0.8)
        pixels.set(width: 1, height: 1, rgba: [128, 128, 128, 255])
        #expect(new.value == after + 3)
        #expect(old.value == before)
        _ = rt.frame(at: 0.9)
        rt.update { rev, _ in rev = 4 }
        _ = rt.frame(at: 1)
        _ = rt.frame(at: 2)
        #expect(rt.liveSubscriptions.isEmpty)
        #expect(!subA.isActive && !subB.isActive)
        let empty = new.value
        a.set(0.1)
        label.set("gone")
        pixels.set(width: 1, height: 1, rgba: [64, 64, 64, 255])
        #expect(new.value == empty)
    }

    @Test("Repeated bindings retain one subscription per distinct publisher", arguments: [256, 512])
    @MainActor func manySources(count: Int) {
        let sources = (0..<count).map { _ in Live<Float>(1) }
        let rt = Runtime(state: 0, viewport: Vec2(120, 60)) { revision, _ in
            let cells: [El<Int>] = sources.enumerated().map { i, source in
                el().key("source-\(i)").size(1, 1).liveOpacity(source.binding).liveRotation(source)
            }
            return el().size(120, 60).opacity(revision == 0 ? 1 : 0.5).children(cells)
        }
        _ = rt.frame(at: 0)
        #expect(rt.liveSubscriptions.count == count)
        let initial = Set(rt.liveSubscriptions.map(ObjectIdentifier.init))
        rt.update { revision, _ in revision += 1 }
        _ = rt.frame(at: 0.1)
        #expect(rt.liveSubscriptions.count == count)
        #expect(initial == Set(rt.liveSubscriptions.map(ObjectIdentifier.init)))
    }
}
