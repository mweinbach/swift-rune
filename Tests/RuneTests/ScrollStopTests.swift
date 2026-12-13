import RuneMotion
import Testing
@testable import Rune

@Suite("Stopping scroll motion independently of destination and pin requests")
struct ScrollStopTests {
    private func board() -> Runtime<Void> {
        let runtime = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            col().key("board").sizeFull().scrollXY()
                .child(el().key("tile").size(4_000, 3_000).shrink(0))
        }
        _ = runtime.frame(at: 0)
        return runtime
    }

    @Test("Stopping a descendant freezes both axes without a view commit")
    func stopBoth() {
        let rt = board()
        rt.updateIf { _, tx in
            tx.scrollToGlide("board", x: 1900, y: 2300, options: .default.preJump(false))
            return false
        }
        for i in 1...4 { _ = rt.frame(at: Double(i) / 60) }
        let first = rt.scrollOffset(forKey: "board")
        #expect(first.x > 0 && first.x < 1900)
        #expect(first.y > 0 && first.y < 2300)
        rt.updateIf { _, tx in tx.stopScroll("no-such-target"); return false }
        _ = rt.frame(at: 0.1)
        let mid = rt.scrollOffset(forKey: "board")
        #expect(mid.x > first.x && mid.y > first.y)
        let commits = rt.commitCount
        let changed = rt.updateIf { _, tx in tx.stopScroll("tile"); return false }
        #expect(changed)
        _ = rt.frame(at: 0.15)
        #expect(rt.commitCount == commits)
        #expect(!rt.scrollStore.isAnimating)
        #expect(rt.scrollOffset(forKey: "board") == mid)
        _ = rt.frame(at: 0.45)
        #expect(rt.scrollOffset(forKey: "board") == mid)
    }

    @Test("A glide in the transaction that stops the old scroll starts at the last shown offset", arguments: [true, false])
    func newDestinationAfterStop(fast: Bool) {
        let rt = board()
        rt.update { _, tx in tx.scrollTo("board", x: 2200, y: 2500) }
        for i in 1...3 { _ = rt.frame(at: Double(i) / 60) }
        let old = rt.scrollOffset(forKey: "board")
        let commits = rt.commitCount
        rt.updateIf { _, tx in
            tx.stopScroll("board")
            tx.scrollToGlide("board", x: 100, y: 300, options: .default.preJump(false))
            return !fast
        }
        _ = rt.frame(at: 0.05)
        #expect(rt.scrollOffset(forKey: "board") == old)
        #expect(rt.scrollStore.isAnimating)
        _ = rt.frame(at: 0.1)
        let restarted = rt.scrollOffset(forKey: "board")
        #expect(restarted.x < old.x && restarted.y < old.y)
        if fast { #expect(rt.commitCount == commits) }
        for i in 1...80 { _ = rt.frame(at: 0.1 + Double(i) / 60) }
        #expect(rt.scrollOffset(forKey: "board") == Vec2(100, 300))
    }

    @Test("An existing bottom pin survives a stop, while a stopped glide never creates one")
    func stickyStop() {
        let rt = Runtime(state: 20, viewport: Vec2(160, 200), pixelScale: 1) { n, _ in
            col().key("chat").sizeFull().scrollY(stickBottom: true)
                .children((0..<n).map { el().key("r\($0)").h(50).wFull().shrink(0) })
        }
        _ = rt.frame(at: 0)
        rt.updateIf { _, tx in tx.stopScroll("chat"); return false }
        _ = rt.frame(at: 0.01)
        #expect(rt.scrollPinned(forKey: "chat") == true)
        rt.update { n, tx in n = 22; tx.instant() }
        _ = rt.frame(at: 0.02)
        #expect(rt.scrollOffset(forKey: "chat").y == 900)
        rt.update { _, tx in tx.scrollToY("chat", 0) }
        _ = rt.frame(at: 0.03)
        #expect(rt.scrollPinned(forKey: "chat") == false)
        rt.update { _, tx in tx.scrollToBottom("chat") }
        for i in 1...4 { _ = rt.frame(at: 0.03 + Double(i) / 60) }
        let mid = rt.scrollOffset(forKey: "chat")
        #expect(mid.y > 10 && mid.y < 890)
        rt.updateIf { _, tx in tx.stopScroll("chat"); return false }
        _ = rt.frame(at: 0.15)
        #expect(rt.scrollOffset(forKey: "chat") == mid)
        #expect(rt.scrollPinned(forKey: "chat") == false)
        #expect(rt.scrollCommands.bottomGlides.isEmpty)
        rt.update { n, tx in n = 25; tx.instant() }
        _ = rt.frame(at: 0.2)
        #expect(rt.scrollOffset(forKey: "chat") == mid)
    }
}
