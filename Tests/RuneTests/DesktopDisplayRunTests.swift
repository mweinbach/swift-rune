// SPDX-License-Identifier: MIT
import Testing
@testable import Rune

@MainActor
@Suite("Display watch ownership and native event-loop shutdown")
struct DesktopDisplayRunTests {
    private func display(_ id: UInt64, scale: Double = 1, primary: Bool = false) -> DisplayInfo {
        DisplayInfo(id: .fromRaw(id), name: "identical", position: (Int32(id * 100), -50),
                    size: (300, 200), scale: scale, primary: primary)
    }

    @Test func firstReadDiffsAgainstLaunchAndCoalescesBeforeHooks() {
        let queue = DisplayQueueRegistry()
        let first = display(1), removed = display(2)
        let changed = display(1, scale: 2, primary: true), added = display(3)
        var reads = 0
        var screens = [changed, added]
        let run = DesktopDisplayRun(initial: [first, removed], queue: queue) {
            reads += 1
            return screens
        }
        var deliveries = [[DisplayEvent]]()
        run.add({ events in
            deliveries.append(events)
            #expect(queue.cachedDisplays() == screens)
            return true
        })
        run.markDirty()
        run.markDirty()
        run.drain()
        run.drain()
        #expect(reads == 1)
        #expect(deliveries == [[.removed(removed), .changed(changed), .added(added)]])
        screens = [added, changed]
        run.markDirty()
        run.drain()
        #expect(deliveries.count == 1)
        screens = []
        run.markDirty()
        run.drain()
        #expect(deliveries.last == [.removed(added), .removed(changed)])
        run.finish()
    }

    @Test func unreadyWaylandReadKeepsTheFactoryListUntilOutputDataArrives() {
        let initial = [display(1)]
        for optional in [true, false] {
            var screens = [DisplayInfo]()
            let queue = DisplayQueueRegistry()
            let run = DesktopDisplayRun(initial: initial, queue: queue, optionalFirstRead: optional) { screens }
            var changes = [DisplayEvent]()
            run.add({ changes += $0; return true })
            run.drain()
            #expect(changes == (optional ? [] : [.removed(initial[0])]))
            #expect(queue.cachedDisplays() == (optional ? initial : []))
            screens = [display(2)]
            run.markDirty()
            run.drain()
            #expect(changes == [.removed(initial[0]), .added(screens[0])])
            run.finish()
        }
    }

    @Test func newRunDropsLastRunSnapshotAndReadsBeforeDeliveringNewChanges() {
        let queue = DisplayQueueRegistry()
        queue.setCachedDisplays([display(1)])
        let first = display(2)
        var observer: DesktopDisplayRun?
        var reads = 0
        let run = DesktopDisplayRun(queue: queue) {
            reads += 1
            if reads == 1 { observer?.markDirty() }
            return reads == 1 ? [first] : []
        }
        observer = run
        #expect(queue.cachedDisplays().isEmpty)
        var events = [DisplayEvent]()
        run.add({ events += $0; return true })
        run.drain()
        #expect(queue.cachedDisplays() == [first])
        #expect(events.isEmpty)
        run.drain()
        #expect(reads == 2)
        #expect(events == [.removed(first)])
        run.finish()
    }

    @Test func queueAllowsReentrantCancellationAndDefersNewWatches() {
        let queue = DisplayQueueRegistry()
        var first: DisplayQueueWatch?, next: DisplayQueueWatch?
        var delivered = [String]()
        first = queue.register(pending: {
            // The borrowed callback pair cannot be entered again.
            #expect(!queue.hasPending())
            queue.dispatchPending()
            first?.cancel()
            return true
        }, dispatch: { delivered.append("cancelled") })
        queue.dispatchPending()
        #expect(delivered.isEmpty)
        #expect(!queue.hasWatches())
        let parent = queue.register(pending: { true }, dispatch: {
            delivered.append("parent")
            if next == nil {
                queue.dispatchPending()
                next = queue.register(pending: { true }, dispatch: { delivered.append("next") })
            }
        })
        queue.dispatchPending()
        #expect(delivered == ["parent"])
        queue.dispatchPending()
        #expect(delivered == ["parent", "parent", "next"])
        parent.cancel()
        next?.cancel()
        #expect(!queue.hasWatches())
    }

    @Test func displayCloseWaitsForGroupTeardownAndDropsForeignQueueFirst() {
        let queue = DisplayQueueRegistry()
        let watch = queue.register(pending: { false }, dispatch: { Issue.record("unexpected dispatch") })
        let initial = display(1)
        let run = DesktopDisplayRun(initial: [initial], queue: queue) { [] }
        var order = [Int]()
        var delivered = [String]()
        run.add({ _ in delivered.append("closed"); return false }, onClose: {
            #expect(!queue.hasWatches())
            let refused = queue.register(pending: { true }, dispatch: {})
            #expect(refused.id == 0)
            order.append(1)
        })
        run.add({ _ in delivered.append("open"); return true }, onClose: { order.append(2) })
        run.add(nil, onClose: { order.append(3) })
        #expect(queue.hasWatches())
        run.drain()
        #expect(delivered == ["closed", "open"])
        #expect(order.isEmpty)
        run.finish()
        run.finish()
        #expect(order == [1, 2, 3])
        watch.cancel()
    }

    @Test func appDispatchesChangesAndRequestsARedrawOnlyWhileLive() {
        var screen = display(1)
        let queue = DisplayQueueRegistry()
        let run = DesktopDisplayRun(queue: queue) { [screen] }
        var closed = false, draws = 0
        let app = App(title: "Display", size: Vec2(80, 40), state: [DisplayEvent]()) { _, _ in el() }
            .onDisplays { state, events, _ in state += events }
            .onDisplayClose { closed = true }
        let runtime = Runtime(state: [DisplayEvent](), viewport: Vec2(80, 40), pixelScale: 1) { _, _ in el() }
        final class HostClock { var time: Double? = 0 }
        let clock = HostClock()
        run.attach(app: app, runtime: runtime, now: { clock.time }, redraw: { draws += 1 })
        run.drain()
        screen.scale = 2
        run.markDirty()
        run.drain()
        #expect(runtime.state == [.changed(screen)])
        #expect(draws == 1)
        clock.time = nil
        screen.scale = 1
        run.markDirty()
        run.drain()
        #expect(runtime.state.count == 1)
        #expect(draws == 1)
        #expect(!closed)
        run.finish()
        #expect(closed)
    }
}
