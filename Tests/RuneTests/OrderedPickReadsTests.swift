import Testing
@testable import Rune

@Suite("Deferred window queries preserve the outgoing view")
struct OrderedPickReadsTests {
    private struct List {
        var heights: [Float] = Array(repeating: 40, count: 200)
        var header: Float = 0
        var gap: Float = 0
        var padding: Float = 0
        var sticky = false
        var mounted = true
        var exclude: Set<Int> = []
        var excludeList = false
        var excludeViewport = false
        var eager = false
        var rawKey: String? = nil
        var anchor: (key: String, offset: Float)? = nil
    }

    private func makeList(_ initial: List = List()) -> Runtime<List> {
        let rt = Runtime<List>(state: initial, viewport: Vec2(200, 100), pixelScale: 1) { state, _ in
            guard state.mounted else { return col().key("gone").wFull().hFull() }
            var list: El<List> = col().key("rows").wFull().pt(state.padding)
                .gap(state.gap).noScrollAnchor(state.excludeList)
            let key: (List, Int) -> String = { model, i in
                if i == 2, let raw = model.rawKey { return raw }
                return "row-\(i)"
            }
            let row: (List, Int) -> El<List> = { model, i in
                el().h(model.heights[i]).wFull().noScrollAnchor(model.exclude.contains(i))
            }
            if state.eager {
                for i in state.heights.indices {
                    list = list.child(row(state, i).key(key(state, i)))
                }
                list = list.virtualize(40)
            } else {
                list = list.virtualRows(count: state.heights.count, estimatedRowHeight: 40, key: key, build: row)
                    .virtualRowHeights { $0.heights[$1] }
            }
            var scroll: El<List> = col().key("scroll").wFull().hFull().scrollY(stickBottom: state.sticky)
                .noScrollAnchor(state.excludeViewport)
            if state.header > 0 { scroll = scroll.child(el().wFull().h(state.header)) }
            return scroll.child(list)
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func move(_ rt: Runtime<List>, _ y: Float) {
        rt.update { _, tx in tx.scrollToInstant("scroll", x: 0, y: y) }
        _ = rt.frame(at: rt.currentTime + 0.01)
    }

    private func anchor(_ rt: Runtime<List>, _ name: String = "rows") -> (key: String, offset: Float)? {
        rt.update { _, tx in
            tx.readAnchor(name) { (state: inout List, anchor, _) in state.anchor = anchor }
        }
        return rt.state.anchor
    }

    @Test func headerPaddingGapsAndHeterogeneousRowsRoundTrip() throws {
        var state = List(header: 24, gap: 8, padding: 12)
        state.heights[0..<4] = [30, 50, 20, 80]
        let rt = makeList(state)
        for (y, key, local) in [(Float(0), "row-0", Float(36)), (20, "row-0", 16),
                                (89, "row-1", -15), (127, "row-2", 5), (124, "row-2", 8)] {
            move(rt, y)
            let a = try #require(anchor(rt))
            #expect(a.key == key)
            #expect(a.offset == local)
            move(rt, 0)
            rt.update { _, tx in tx.scrollKeyTo(a.key, at: a.offset) }
            _ = rt.frame(at: rt.currentTime + 0.01)
            let target = rt.scrollOffset64(forKey: "scroll").y
            #expect(abs(target - Double(y)) < 0.001)
        }
        rt.update { _, tx in tx.scrollKeyTo("row-120", at: -17.5) }
        _ = rt.frame(at: 1)
        let a = try #require(anchor(rt))
        #expect(a.key == "row-120")
        #expect(abs(a.offset + 17.5) < 0.001)
    }

    @Test func noAnchorSkipsItemsAndLists() throws {
        for eager in [false, true] {
            let rt = makeList(List(exclude: [2], eager: eager))
            move(rt, 92)
            let a = try #require(anchor(rt))
            #expect(a.key == "row-3")
            #expect(a.offset == 28)
            rt.update { state, _ in state.exclude = [2, 3, 4] }
            _ = rt.frame(at: 1)
            #expect(anchor(rt) == nil)
        }
        for state in [List(heights: []), List(header: 150), List(excludeList: true), List(excludeViewport: true)] {
            let rt = makeList(state)
            #expect(anchor(rt) == nil)
        }
        let rt = makeList()
        #expect(anchor(rt, "") == nil)
        #expect(anchor(rt, "missing") == nil)
        #expect(anchor(rt, "scroll") == nil)
    }

    @Test func rawKeyAndPinnedList() throws {
        let rt = makeList(List(rawKey: "src/main.rs"))
        move(rt, 92)
        let a = try #require(anchor(rt))
        #expect(a.key == "src/main.rs")
        #expect(a.offset == -12)
        let pinned = makeList(List(heights: Array(repeating: 30, count: 20), sticky: true))
        let tail = try #require(anchor(pinned))
        #expect(tail.key == "row-16")
        #expect(tail.offset == -20)
    }

    @Test func readsBeforeAnInstantUnmountAndRestoresDensityInOneFrame() throws {
        let rt = makeList()
        move(rt, 415)
        rt.update { state, tx in
            state.heights = Array(repeating: 62, count: 200)
            tx.readAnchor("rows") { (_: inout List, anchor, tx) in
                if let anchor { tx.scrollKeyTo(anchor.key, at: anchor.offset) }
            }
        }
        _ = rt.frame(at: 2)
        let after = try #require(anchor(rt))
        #expect(after.key == "row-10")
        #expect(after.offset == -15)
        rt.update { state, tx in
            state.mounted = false
            state.anchor = nil
            tx.instant()
            tx.readAnchor("scroll/rows") { (state: inout List, a, _) in state.anchor = a }
        }
        let outgoing = try #require(rt.state.anchor)
        #expect(outgoing.key == after.key)
        #expect(outgoing.offset == after.offset)
        _ = rt.frame(at: 3)
        #expect(anchor(rt) == nil)
    }

    @Test func horizontalAndGridAnchorsUseTheirOwnAxisAndItemKeys() throws {
        let h = Runtime<Int>(state: 0, viewport: Vec2(160, 80), pixelScale: 1) { _, _ in
            let cols: El<Int> = row().key("cols").hFull().pl(10).gap(5)
                .virtualCols(40, 50, key: { _, i in "col-\(i)" }) { _, i in
                    el().size(50, 80).noScrollAnchor(i == 2)
                }
            return row().key("hscroll").size(160, 80).scrollX()
                .child(el().w(20).hFull()).child(cols)
        }
        _ = h.frame(at: 0)
        for (x, key, offset) in [(Double(100), "col-1", Double(-15)), (150, "col-3", 45)] {
            h.update { _, tx in tx.scrollToXF64("hscroll", x) }
            _ = h.frame(at: h.currentTime + 0.2)
            let a = try #require(h.virtualAnchorWide("cols"))
            #expect(a.key == key)
            #expect(a.viewportRelativeStart == offset)
        }
        let grid = Runtime<Int>(state: 0, viewport: Vec2(120, 100), pixelScale: 1) { _, _ in
            let tiles: El<Int> = col().key("grid").wFull().virtualGridCols(2)
                .virtualGrid(count: 40, cellSize: (60, 40), key: { _, i in "tile-\(i)" }) { _, i in
                    el().size(60, 40).noScrollAnchor(i == 2)
                }
            return col().key("gscroll").size(120, 100).scrollY().child(tiles)
        }
        _ = grid.frame(at: 0)
        grid.update { _, tx in tx.scrollToYF64("gscroll", 52) }
        _ = grid.frame(at: 1)
        let a = try #require(grid.virtualAnchor("grid"))
        #expect(a.key == "tile-3")
        #expect(a.offset == -12)
        grid.update { _, tx in tx.scrollToYF64("gscroll", 0) }
        _ = grid.frame(at: 2)
        grid.update { _, tx in tx.scrollKeyTo(a.key, at: a.offset) }
        _ = grid.frame(at: 3)
        #expect(grid.scrollOffset64(forKey: "gscroll").y == 52)
    }

    private func orderedRuntime() -> Runtime<[String]> {
        let rt = Runtime<[String]>(state: [], viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
            col().key("body").wFull().hFull().child(text("hello").key("label").wFull().h(40))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func queriesStayOrderedAcrossKindsAndTransactionCopies() {
        let rt = orderedRuntime()
        var tx = rt.makeTx(at: 1)
        tx.readLayoutErased("body/label") { access, box, _ in
            access.downcast([String].self) { $0.append(box?.last == 40 ? "layout" : "missing") }
        }
        tx.readElementsErased { (access: inout StateAccess, elements, _) in
            access.downcast([String].self) { $0.append(elements.isEmpty ? "empty" : "elements") }
        }
        tx.elementAtErased(10, 10) { access, _, _ in access.downcast([String].self) { $0.append("hit") } }
        tx.readAnchorErased("missing") { access, anchor, _ in
            access.downcast([String].self) { $0.append(anchor == nil ? "anchor" : "unexpected") }
        }
        tx.readFrameDamageErased { (access: inout StateAccess, _, _) in
            access.downcast([String].self) { $0.append("damage") }
        }
        tx.readAnchor("missing") { (_: inout Int, _, _) in Issue.record("mismatched state type") }
        tx.readPresented("body") { (s: inout [String], rect, _) in s.append(rect != nil ? "presented" : "missing") }
        tx.textOffsetAtErased("label", x: 4, y: 4) { access, _, _ in
            access.downcast([String].self) { $0.append("offset") }
        }
        tx.elementsAtInErased("body", x: 10, y: 10) { access, _, _ in
            access.downcast([String].self) { $0.append("stack") }
        }
        tx.textLineErased("label", byteOffset: 0) { access, _, _ in
            access.downcast([String].self) { $0.append("line") }
        }
        var duplicate = tx
        rt.runPickReads(&tx)
        rt.runPickReads(&duplicate)
        #expect(rt.state == ["layout", "elements", "hit", "anchor", "damage", "presented", "offset", "stack", "line"])
    }

    @Test func recursiveQueriesWaitForTheNextFrame() {
        let rt = orderedRuntime()
        rt.update { _, tx in
            tx.readLayout("body") { (s: inout [String], _, tx) in
                s.append("outer")
                tx.readLayout("body") { (s: inout [String], _, _) in s.append("next") }
            }
        }
        #expect(rt.state == ["outer"])
        #expect(rt.hasPendingActions)
        _ = rt.frame(at: 1)
        #expect(rt.state == ["outer", "next"])
        _ = rt.frame(at: 2)
        #expect(rt.state == ["outer", "next"])
    }

    @Test func trappedCallbackDiscardsRemainingReads() {
        let rt = orderedRuntime()
        rt.recoverPanics(true)
        rt.update { _, tx in
            tx.readLayout("body") { (_: inout [String], _, tx) in tx.reportPanic("read failed") }
            tx.readElements { (state: inout [String], _, _) in state.append("should not run") }
        }
        #expect(rt.state.isEmpty)
        #expect(rt.panicRecovery.isPanicked)
    }
}
