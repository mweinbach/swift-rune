// crates/rune/src/runtime/layout_read/tests.rs
import RuneMotion
import Testing
@testable import Rune

@Suite("Layout reads retained across inactive tabs")
struct ColdLayoutSeenTests {
    private enum Tab { case a, b, empty }
    private final class Counter {
        var views = 0
        var memos = 0
        var seen: [Float]?
        var width = false
        var anchor: (Side, Align)?
        var queried: [[Float]?] = []
    }

    private func show(_ tab: Tab, in runtime: Runtime<Tab>) {
        runtime.update { selected, tx in
            tx.instant()
            selected = tab
        }
        _ = runtime.frame(at: runtime.currentTime + 1 / 60)
    }

    @Test func returningToAResidentTabUsesOnePassAndHitsTheMemo() throws {
        let counter = Counter()
        let runtime = Runtime<Tab>(state: .a, viewport: Vec2(600, 300)) { tab, cx in
            counter.views += 1
            switch tab {
            case .a:
                counter.seen = cx.layout("actions-a")
                counter.width = cx.layoutWith("title-a") { $0[2] >= 200 } ?? false
                counter.anchor = cx.anchorPlacement("menu-a")
                let header: El<Tab> = memo("tab-a-header", 1) {
                    counter.memos += 1
                    _ = layoutRect("actions-a")
                    return row().wFull().h(40)
                        .child(el().key("title-a").grow(1).hFull())
                        .child(el().key("actions-a").w(120).hFull())
                }
                return col().size(600, 300).child(header)
                    .child(el().key("trigger-a").absolute(x: 40, y: 60).size(80, 24))
                    .child(col().key("menu-a").size(100, 60)
                        .anchored("trigger-a", side: .bottom, align: .start, gap: 4))
            case .b:
                _ = cx.layout("actions-b")
                return col().size(600, 300).child(el().key("actions-b").w(90).h(40))
            case .empty:
                return col().size(600, 300).child(el().key("plain").size(100, 40))
            }
        }
        _ = runtime.frame(at: 0)
        #expect(counter.views >= 2)
        #expect(counter.seen == [480, 0, 120, 40])
        #expect(counter.width)
        #expect(counter.anchor?.0 == .bottom && counter.anchor?.1 == .start)
        show(.b, in: runtime)
        #expect(runtime.layoutSeen.coldRectCount == 2)
        #expect(runtime.layoutSeen.coldPlacementCount == 1)
        let seedB = try #require(runtime.layoutSeed())
        #expect(Set(seedB.rects.keys) == ["actions-b"])
        for next in [Tab.b, .empty] {
            if next == .empty {
                show(.empty, in: runtime)
                #expect(runtime.layoutSeen.isEmpty)
                #expect(runtime.layoutSeen.coldRectCount == 3)
                #expect(runtime.layoutSeen.coldPlacementCount == 1)
                #expect(runtime.layoutSeed() == nil)
            }
            let previous = counter.views, builds = counter.memos
            show(.a, in: runtime)
            #expect(counter.views - previous == 1)
            #expect(counter.memos == builds)
            #expect(counter.seen == [480, 0, 120, 40])
            #expect(counter.width)
            #expect(counter.anchor?.0 == .bottom && counter.anchor?.1 == .start)
            let seed = try #require(runtime.layoutSeed())
            #expect(Set(seed.rects.keys) == ["actions-a", "title-a"])
        }
    }

    @Test func coldCoordinatesAreHintsAndARealChangeStillSettles() {
        let counter = Counter()
        var actionsWidth: Float = 120
        let runtime = Runtime<Tab>(state: .a, viewport: Vec2(600, 300)) { tab, cx in
            if tab == .a {
                counter.queried.append(cx.layout("actions"))
                return row().wFull().h(40).child(el().grow(1)).child(el().key("actions").size(actionsWidth, 40))
            }
            return el().size(90, 40)
        }
        _ = runtime.frame(at: 0)
        show(.b, in: runtime)
        counter.queried.removeAll()
        actionsWidth = 100
        show(.a, in: runtime)
        #expect(counter.queried.first == .some([480, 0, 120, 40]))
        #expect(counter.queried.last == .some([500, 0, 100, 40]))
        show(.b, in: runtime)
        counter.queried.removeAll()
        runtime.setViewport(Vec2(480, 300))
        show(.a, in: runtime)
        #expect(counter.queried.count >= 2 && counter.queried[0] == nil)
        #expect(counter.queried.last == .some([380, 0, 100, 40]))
    }

    @Test func resizeRelayoutFlushesDormantValuesBeforeConditionalReads() {
        let counter = Counter()
        let runtime = Runtime<Tab>(state: .a, viewport: Vec2(600, 300)) { tab, cx in
            if tab == .a {
                _ = cx.layout("shared-panel")
                return col().wFull().hFull().child(el().key("shared-panel").size(300, 40))
            }
            if let rect = cx.layout("live-b"), rect[2] < 500 {
                counter.queried.append(cx.layout("shared-panel"))
            }
            return col().wFull().hFull().child(el().key("live-b").wFull().h(40))
        }
        _ = runtime.frame(at: 0)
        show(.b, in: runtime)
        #expect(runtime.layoutSeen.coldRectCount == 1)
        #expect(counter.queried.isEmpty)
        runtime.setViewport(Vec2(400, 300))
        _ = runtime.frame(at: runtime.currentTime + 1 / 60)
        #expect(!counter.queried.isEmpty && counter.queried.allSatisfy { $0 == nil })
    }

    @Test func limitsEvictTheLeastRecentRectAndPlacementOnly() {
        var seen = LayoutSeenState()
        let viewport = Vec2(800, 600)
        let rect: [Float] = [0, 0, 50, 20]
        let rects = LayoutSeenState.coldRectLimit + 12
        for index in 0..<rects {
            let key = "rect-\(index)"
            seen.rects[key] = rect
            seen.reads = [LayoutReadEntry(key: key, same: nil)]
            seen.finishSettle(viewport: viewport, scale: 1)
        }
        #expect(seen.coldRectCount == 256)
        #expect(seen.rects["rect-0"] == nil)
        #expect(seen.coldRect("rect-\(rects - 2)") == rect)
        let places = LayoutSeenState.coldPlacementLimit + 8
        for index in 0..<places {
            let key = "place-\(index)"
            seen.placements[key] = (.bottom, .start)
            seen.reads = [LayoutReadEntry(key: LayoutReadConstants.anchorKey(key), same: nil)]
            seen.finishSettle(viewport: viewport, scale: 1)
        }
        #expect(seen.coldPlacementCount == 64)
        #expect(seen.placements["place-0"] == nil)
        #expect(seen.coldPlacement("place-\(places - 2)")?.side == .bottom)
        let bytes = seen.estimatedBytes
        seen.rest()
        #expect(seen.coldPlacementCount == 0 && seen.coldRectCount == 0)
        #expect(seen.estimatedBytes < bytes)
        #expect(seen.isPlacementInLastReads("place-\(places - 1)"))
        #expect(seen.placements.count == 1 && seen.rects.isEmpty)
    }

    @Test func restCompactsAnOversizedReadBufferWithoutDroppingItsLiveKey() {
        var seen = LayoutSeenState()
        seen.reads.reserveCapacity(1_024)
        seen.reads.append(LayoutReadEntry(key: "active", same: nil))
        seen.rects["active"] = [1, 2, 30, 40]
        seen.finishSettle(viewport: Vec2(300, 160), scale: 1)
        #expect(seen.reads.capacity >= 1_024)
        let before = seen.estimatedBytes
        seen.rest()
        #expect(seen.estimatedBytes < before)
        #expect(seen.reads.capacity <= 32)
        #expect(seen.reads.count == 1)
        #expect(seen.reads.first?.key == "active")
        #expect(seen.isRectInLastReads("active"))
        #expect(seen.rects["active"] == [1, 2, 30, 40])
    }

    @Test func restClearAndScaleChangeKeepOnlyCurrentReads() {
        let runtime = Runtime<Tab>(state: .a, viewport: Vec2(600, 300), pixelScale: 1) { tab, cx in
            let key = tab == .a ? "panel-a" : "panel-b"
            _ = cx.layout(key)
            return col().size(600, 300).child(el().key(key).size(90, 40))
        }
        _ = runtime.frame(at: 0)
        for method in 0..<3 {
            show(.b, in: runtime)
            #expect(runtime.layoutSeen.coldRectCount == 1)
            switch method {
            case 0: runtime.clearMemo()
            case 1: runtime.rest()
            default:
                runtime.setViewport(Vec2(600, 300), pixelScale: 2)
                _ = runtime.frame(at: runtime.currentTime + 1 / 60)
            }
            #expect(runtime.layoutSeen.coldRectCount == 0)
            #expect(runtime.layoutSeen.rects["panel-b"] == .some([0, 0, 90, 40]))
            show(.a, in: runtime)
        }
    }

    @Test func expiryUsesTheFirstColdCommitIncludingClockZero() {
        for stamp in [Double.zero, .nan] {
            var seen = LayoutSeenState()
            for key in ["a", "b"] {
                seen.rects[key] = [0, 0, 90, 40]
                seen.reads = [LayoutReadEntry(key: key, same: nil)]
                seen.finishSettle(viewport: Vec2(800, 600), scale: 1)
                seen.stampPendingCold(at: stamp)
            }
            seen.stampPendingCold(at: 10)
            seen.trimUnused(now: MemoRetention.ageLimit - 0.001)
            #expect(seen.coldRectCount == 1)
            seen.trimUnused(now: MemoRetention.ageLimit)
            #expect(seen.coldRectCount == (stamp.isFinite ? 0 : 1))
            #expect(seen.isRectInLastReads("b"))
        }
    }
}
