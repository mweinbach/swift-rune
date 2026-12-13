import RuneMotion
import Testing
@testable import Rune

@Suite("Pinned growth and pending layout ends")
struct ScrollCollapseTailTests {
    @Test func onlyAnAlreadyReachedShrinkingTailCanHold() {
        func end(_ offset: Double, _ maximum: Double, _ growing: Bool) -> Double? {
            ScrollMode.collapseTailEnd(laid: 818, offset: offset, maximum: maximum, stackGrowing: growing)
        }
        #expect(end(817.9, 818.2, false) == nil)
        #expect(end(817.9, 818.2, true) == nil)
        #expect(end(818, 818.2, true) == nil)
        #expect(end(818, 818.2, false) == 818)
        #expect(end(818, 818.6, false) == nil)
        #expect(end(818.001, 818.2, false) == nil)
    }

    @Test func fasterToolOpeningKeepsFollowingASlowerTail() throws {
        let rt = Runtime(state: false, viewport: Vec2(240, 220)) { mounted, _ in
            var rows: El<Bool> = col().key("rows").wFull().growth()
                .child(el().key("base").wFull().h(945))
            if mounted {
                rows = rows.child(el().key("tool").wFull().h(54)
                    .foldGlide(Spring(duration: 0.20, bounce: 0)))
            }
            rows = rows.child(el().key("tail").wFull().h(mounted ? 39 : 57)
                .foldGlide(Spring(duration: 0.34, bounce: 0)))
            return col().size(240, 220)
                .child(col().key("scroll").size(240, 220).scrollY(stickBottom: true).child(rows))
        }
        _ = rt.frame(at: 0)
        let path = try #require(rt.flatNodes.first { $0.key == "scroll" }?.path)
        #expect(rt.preciseScrollMax(path: path).y == 782)
        #expect(rt.preciseScrollOffset(path: path).y == 782)
        rt.update { state, tx in state = true; tx.growVisibleTail("rows") }
        var crossed = false
        for _ in 0..<240 {
            _ = rt.frame(at: rt.currentTime + 1 / 160)
            let limit = rt.preciseScrollMax(path: path).y
            crossed = crossed || (limit > 818 && limit <= 818.5)
            #expect(abs(rt.preciseScrollOffset(path: path).y - limit) <= 1e-6)
        }
        #expect(crossed)
    }

    @Test func shrinkingWidthHoldKeepsItsFinalFraction() throws {
        let rt = Runtime(state: false, viewport: Vec2(480, 220)) { wide, _ in
            let rows: El<Bool> = col().key("rows").wFull().growth()
                .child(el().key("base").wFull().h(500))
                .child(el().key("rewrap").wFull().h(wide ? 99.75 : 100))
            return row().size(480, 220)
                .child(col().key("scroll").grow(1).shrink().hFull().scrollY(stickBottom: true).child(rows))
                .child(el().key("side").w(wide ? 0 : 160).hFull())
        }
        _ = rt.frame(at: 0)
        let path = try #require(rt.flatNodes.first { $0.key == "scroll" }?.path)
        let rows = try #require(rt.flatNodes.first { $0.key == "rows" }?.path)
        #expect(rt.preciseScrollMax(path: path).y == 380)
        #expect(rt.preciseScrollOffset(path: path).y == 380)
        rt.update { state, _ in state = true }
        _ = rt.frame(at: 0)
        let held = rt.setPreciseScrollY(379.75, path: path)
        rt.scrollOffsets[path]?.y = held
        rt.wasPinnedToBottom.insert(path)
        for _ in 0..<8 {
            _ = rt.frame(at: rt.currentTime + 1 / 120)
            let stack = try #require(rt.growthStacks[rows])
            #expect(!stack.pendingHeights.isEmpty)
            #expect(!rt.growthStackGrowing(stack))
            #expect(rt.preciseScrollMax(path: path).y == 380)
            #expect(rt.preciseScrollOffset(path: path).y == 379.75)
        }
    }
}
