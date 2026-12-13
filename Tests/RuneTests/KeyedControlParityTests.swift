// crates/rune/src/runtime/on_key_tests.rs
import Testing
@testable import Rune
import RuneMotion

@Suite("Keyed controls, focus and scoped reveals")
struct KeyedControlParityTests {
    @Test func pressedRowFocusesItsKeyHandlingParentAndSamplesTheCurrentModifiers() {
        let runtime = Runtime(state: [Mods](), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            col().size(300, 200).child(
                col().key("table").focusable(true).size(200, 100)
                    .onKey { _, _, _ in false }
                    .child(row().key("row").size(200, 20).onPress { state, tx in
                        state.append(tx.mods)
                    }))
        }
        runtime.frameStep(dt: 0)
        let shift = Mods(shift: true)
        for mods in [Mods.none, shift, .none] {
            _ = runtime.physicalInput(.modifiers(mods), at: runtime.currentTime)
            runtime.frameStep(dt: 0)
            runtime.pointerDown(at: Vec2(100, 10), at: runtime.currentTime)
            runtime.pointerUp(at: Vec2(100, 10), at: runtime.currentTime)
            runtime.frameStep(dt: 0.1)
            #expect(runtime.focusedKey == "table")
        }
        #expect(runtime.state == [.none, shift, .none])
    }

    @Test func explicitAndKeyboardOwningChildrenTakePriorityOverTheParent() {
        let rt = Runtime(state: (), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            col().sizeFull().key("table").focusable(true).onKey { _, _, _ in false }
                .child(row().key("explicit").size(200, 30).focusable(true).onPress { _, _ in })
                .child(row().key("owns").size(200, 30).onKey { _, _, _ in true }.onPress { _, _ in })
                .child(row().key("implicit").size(200, 30).onPress { _, _ in })
        }
        rt.frameStep(dt: 0)
        for (index, focus) in ["explicit", "owns", "table"].enumerated() {
            let point = Vec2(55, Float(index) * 30 + 10)
            rt.pointerDown(at: point, at: rt.currentTime)
            rt.pointerUp(at: point, at: rt.currentTime)
            rt.frameStep(dt: 0.1)
            #expect(rt.focusedKey == focus)
        }
    }

    @Test func outlineEntriesPreserveIndependentSelectionAndExpansion() throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
            col().size(200, 100).role(.tree)
                .child(row().key("folder").role(.treeItem).level(1).expanded(true)
                    .focusSelected().size(200, 20))
                .child(row().key("file").role(.treeItem).level(2).size(200, 20))
        }
        rt.frameStep(dt: 0)
        let folder = try #require(rt.element(byKey: "folder"))
        let file = try #require(rt.element(byKey: "file"))
        #expect(folder.level == 1 && folder.expanded == true && folder.itemSelected)
        #expect(file.level == 2 && file.expanded == nil && !file.itemSelected)
    }

    @Test(arguments: [false, true])
    func nativeHelpFollowsClippingForBothEllipsisAndFade(_ fade: Bool) throws {
        let filename = "A rather long file name.rs"
        let rt = Runtime(state: Float(60), viewport: Vec2(400, 100), pixelScale: fade ? 2 : 1) { width, _ in
            let label: El<Float> = text(filename).key("cell").font(TextStyle(size: 13, weight: 400))
            let truncated = fade ? label.truncateFade() : label.truncate()
            return col().size(400, 100)
                .child(row().size(width, 20).child(truncated.shrink(1).helpWhenTruncated(filename)))
        }
        rt.nativeHelp = true
        rt.frameStep(dt: 0)
        let compact = try #require(rt.element(byKey: "cell"))
        #expect(compact.textCut && compact.help == filename)
        if fade { #expect(compact.elision == nil) }
        #expect(rt.helpRegions().map(\.text) == [filename])
        rt.update(at: rt.currentTime) { width, _ in width = 380 }
        rt.frameStep(dt: 0)
        let expanded = try #require(rt.element(byKey: "cell"))
        #expect(!expanded.textCut && expanded.help == nil)
        #expect(rt.helpRegions().isEmpty)
    }

    private func columns() -> Runtime<Void> {
        let runtime = Runtime(state: (), viewport: Vec2(900, 400), pixelScale: 1) { _, _ in
            let columns: [El<Void>] = (0..<4).map { index in
                let list: El<Void> = col().key("list\(index)").wFull().growth()
                    .virtualRows(count: 100, estimatedRowHeight: 20, key: { _, row in
                        "row-\(index)-\(row)"
                    }, build: { _, _ in el().wFull().h(20) })
                return col().key("c\(index)").size(300, 400)
                    .scroll(ScrollSpec(stickBottom: false)).child(list)
            }
            return col().sizeFull().child(row().key("strip").size(900, 400).scrollX().children(columns))
        }
        runtime.frameStep(dt: 0)
        return runtime
    }

    @Test func revealScopesStopOutsideViewportsWithoutInterruptingAGlide() {
        let rt = columns()
        for _ in 0..<5 { rt.frameStep(dt: 0.016) }
        #expect(rt.element(byKey: "c3")?.rect[0] == 900)
        rt.updateIf(at: rt.currentTime) { _, tx in
            tx.scrollIntoViewIn("c3", "row-3-2")
            return false
        }
        rt.frameStep(dt: 0.016)
        #expect(rt.scrollOffset(forKey: "strip").x == 0)
        #expect(rt.element(byKey: "c3")?.rect[0] == 900)
        rt.updateIf(at: rt.currentTime) { _, tx in
            tx.scrollIntoViewIn("c3", "row-3-80")
            tx.scrollTo("strip", x: 300, y: 0)
            return false
        }
        rt.frameStep(dt: 0.016)
        let mid = rt.scrollOffset(forKey: "strip").x
        #expect(rt.scrollOffset(forKey: "c3").y > 1000)
        #expect(mid > 0 && mid < 250)

        let all = columns()
        all.updateIf(at: 0) { _, tx in
            tx.scrollIntoViewIn("strip", "row-3-2")
            return false
        }
        all.frameStep(dt: 0.016)
        #expect(all.scrollOffset(forKey: "strip").x == 300)
    }

    @Test func horizontalTabsAndVirtualListsDoNotRevealAnOuterPage() {
        let rt = Runtime(state: (), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            let items: [El<Void>] = (0..<10).map { el().key("t\($0)").size(100, 40) }
            let tabs: El<Void> = row().key("tabs").size(300, 40).scrollX().children(items)
            let list: El<Void> = col().key("inner_list").wFull().growth()
                .virtualRows(count: 100, estimatedRowHeight: 20,
                             key: { _, index in "v\(index)" }, build: { _, _ in el().wFull().h(20) })
            return col().key("page").size(300, 200).scroll(ScrollSpec(stickBottom: false))
                .child(el().wFull().h(300)).child(tabs).child(list)
        }
        rt.frameStep(dt: 0)
        rt.updateIf(at: 0) { _, tx in tx.scrollIntoViewIn("tabs", "t8"); return false }
        rt.frameStep(dt: 0.016)
        #expect(rt.scrollOffset(forKey: "tabs").x > 500)
        #expect(rt.scrollOffset(forKey: "page").y == 0)
        rt.updateIf(at: rt.currentTime) { _, tx in tx.scrollIntoViewIn("inner_list", "v50"); return false }
        rt.frameStep(dt: 0.016)
        #expect(rt.scrollOffset(forKey: "page").y == 0)
    }

    @Test(arguments: [false, true])
    func keyHandlerRemovalFadesUnlessTheTransactionIsInstant(_ instant: Bool) {
        let rt = Runtime(state: true, viewport: Vec2(200, 100), pixelScale: 1) { shown, _ in
            var root: El<Bool> = col().size(200, 100).focusable(true).onKey { shown, event, tx in
                guard event.key == .escape else { return false }
                shown = false
                if instant { tx.instant() }
                return true
            }
            if shown { root = root.child(el().key("banner").size(80, 24)) }
            return root
        }
        rt.frameStep(dt: 0)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0)
        rt.frameStep(dt: 1 / 60)
        _ = rt.keyDown(KeyEvent(key: .escape), at: rt.currentTime)
        let moving = rt.frameStep(dt: 1 / 60)
        #expect(!rt.state)
        #expect(moving == !instant)
        #expect(rt.elements().contains { $0.key == "banner" } == !instant)
    }
}
