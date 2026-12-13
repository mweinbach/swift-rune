import Testing
@testable import RuneKit
@testable import Rune

@MainActor
@Suite("Independent windows using the same widget keys", .serialized)
struct KitRuntimeIsolationTests {
    private struct Search {
        var query = TextEdit("abc")
        var consume = false
        var steps = 0
        var releases: [Key] = []
    }

    @Test("One window declining Enter cannot disarm a different window's release gate")
    func findBarRelease() {
        let kit = Kit.neutral(dark: true)
        func make(_ consume: Bool) -> Runtime<Search> {
            let rt = Runtime(state: Search(consume: consume), viewport: Vec2(460, 120)) { state, _ in
                var bar = FindBar(state, \.query).matches(active: 0, total: 3)
                if state.consume { bar = bar.onStep { state, _, _ in state.steps += 1 } }
                else { bar = bar.onEnter { _, _, _ in false } }
                return col().key("pane")
                    .onKeyUp { state, event, _ in state.releases.append(event.key); return true }
                    .child(bar.build(kit).key("find"))
            }
            _ = rt.frame(at: 0)
            rt.update { _, tx in tx.focus("find") }
            _ = rt.frame(at: 0.01)
            return rt
        }
        let accepting = make(true)
        let declining = make(false)
        let key = KeyEvent(key: .enter)
        for rt in [accepting, declining] {
            _ = rt.keyDown(key, at: 0.02)
            _ = rt.frame(at: 0.03)
        }
        #expect(accepting.state.steps == 1)
        for rt in [accepting, declining] {
            _ = rt.keyUp(key, at: 0.04)
            _ = rt.frame(at: 0.05)
        }
        #expect(accepting.state.releases.isEmpty)
        #expect(declining.state.releases == [.enter])
    }

    @Test("Dragging a dialog leaves the other window's header grabbable")
    func dialogDrag() throws {
        func make() -> Runtime<Vec2> {
            let rt = Runtime<Vec2>(state: .zero, viewport: Vec2(480, 320), reducedMotion: true) { offset, _ in
                var layer: [El<Vec2>] = []
                Dialog<Vec2>("dialog", "Title").open().modal(false).width(200).fit()
                    .movable(offset) { state, at in state = at }
                    .child(col().size(160, 40))
                    .build(kit: Kit.neutral(dark: true), layer: &layer)
                return root(col().wFull().hFull(), layer)
            }
            _ = rt.frame(at: 0)
            _ = rt.frame(at: 0.01)
            return rt
        }
        func point(_ rt: Runtime<Vec2>) throws -> Vec2 {
            let header = try #require(rt.elements().first { $0.key == "header" })
            return Vec2(header.rect[0] + 24, header.rect[1] + header.rect[3] * 0.5)
        }
        let a = make()
        let b = make()
        a.pointerDown(at: try point(a), at: 0.02)
        _ = a.frame(at: 0.03)
        #expect(a.currentCursor() == .grabbing)
        b.pointerMove(to: try point(b), at: 0.02)
        _ = b.frame(at: 0.03)
        #expect(b.currentCursor() == .grab)
    }

    #if !RuneKitCoreOnly || (RuneKitChart && RuneKitCodeEditor)
    private final class Captures {
        weak var plot: RuntimeSlot<ChartPlotWidths>?
        weak var gutter: CodeEditorGutter.Caches?
    }

    @Test("Resting and dropping a window clear its plot and gutter widths independently")
    func windowSlots() {
        func make(_ width: Float, _ captures: Captures) -> Runtime<Float> {
            Runtime<Float>(state: width, viewport: Vec2(100, 100)) { value, _ in
                let plot = ChartPlotWidths.slot()
                let gutter = CodeEditorGutter.caches
                guard value > 0 else { return el() }
                _ = plot.value.update("plot", width: value)
                _ = gutter.update("code", value)
                _ = CodeEditorGutter.visualRowsPerLogicalLine(
                    "a long body of words", 1, TextStyle(size: 13), value
                )
                captures.plot = plot
                captures.gutter = gutter
                return el()
            }
        }
        let left = Captures()
        let right = Captures()
        var a: Runtime<Float>? = make(320, left)
        var b: Runtime<Float>? = make(640, right)
        _ = a?.frame(at: 0)
        _ = b?.frame(at: 0)
        #expect(left.plot?.value.width(for: "plot") == 320)
        #expect(right.plot?.value.width(for: "plot") == 640)
        #expect(left.gutter?.width("code") == 320)
        #expect(right.gutter?.width("code") == 640)
        #expect(left.gutter?.rows.count == 1)
        #expect(right.gutter?.rows.count == 1)
        b?.update { width, _ in width = 0 }
        _ = b?.frame(at: 0.01)
        b?.rest(at: 0.02)
        #expect(right.gutter?.rows.count == 0)
        #expect(left.gutter?.rows.count == 1)
        #expect(right.plot?.value.width(for: "plot") == nil)
        #expect(right.gutter?.width("code") == nil)
        #expect(left.plot?.value.width(for: "plot") == 320)
        #expect(left.gutter?.width("code") == 320)
        a?.rest(at: 0.02)
        #expect(left.gutter?.width("code") == nil)
        #expect(left.gutter?.rows.count == 1)
        a?.update { width, _ in width = 0 }
        _ = a?.frame(at: 0.03)
        a?.rest(at: 0.04)
        #expect(left.gutter?.rows.count == 0)
        a = nil
        #expect(left.plot == nil)
        #expect(left.gutter == nil)
        #expect(right.plot != nil)
        #expect(right.gutter != nil)
        b = nil
        #expect(right.plot == nil)
        #expect(right.gutter == nil)
    }
    #endif

    @Test("A shared cache keeps the latest commit of every surviving window")
    func sharedBudget() {
        let cache = BudgetCache<String, Int>(limitBytes: 1024)
        func make() -> Runtime<Int> {
            Runtime<Int>(state: 0, viewport: Vec2(100, 80)) { _, _ in el() }
        }
        var a: Runtime<Int>? = make()
        let b = make()
        _ = a?.frame(at: 0)
        _ = cache.insert("a", value: 1, bytes: 64)
        _ = b.frame(at: 0)
        _ = cache.insert("old", value: 2, bytes: 64)
        b.update { state, _ in state += 1 }
        _ = b.frame(at: 0.01)
        _ = cache.insert("b", value: 3, bytes: 64)
        cache.rest()
        #expect(cache.peek("a") == 1)
        #expect(cache.peek("b") == 3)
        #expect(cache.peek("old") == nil)
        a = nil
        cache.rest()
        #expect(cache.peek("a") == nil)
        #expect(cache.peek("b") == 3)
        withExtendedLifetime(b) {}
    }

    #if !RuneKitCoreOnly || RuneKitCodeEditor
    @Test("Tracked code layouts retain distinct same-site wrap widths")
    func codeWidths() throws {
        func make(_ width: Float) -> Runtime<CodeLayoutHandle> {
            Runtime(state: CodeLayoutHandle(), viewport: Vec2(width, 120)) { handle, _ in
                CodeView<CodeLayoutHandle>("alpha beta gamma delta epsilon zeta eta theta iota kappa lambda")
                    .wrap(true).layoutHandle(handle).build(Kit.neutral(dark: true))
            }
        }
        let narrow = make(180)
        let wide = make(520)
        for rt in [narrow, wide] {
            _ = rt.frame(at: 0)
            _ = rt.frame(at: 0.01)
        }
        let small = try #require(narrow.state.snapshot?.wrapWidth)
        let large = try #require(wide.state.snapshot?.wrapWidth)
        #expect(large > small + 100)
        narrow.invalidate()
        _ = narrow.frame(at: 0.02)
        #expect(narrow.state.snapshot?.wrapWidth == small)
    }
    #endif
}
