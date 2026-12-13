// crates/rune/src/runtime/commit/retained/virtual_splice_tests.rs
import Testing
@testable import Rune

@MainActor
@Suite("Windowing inside retained regions")
struct RetainedVirtualSpliceTests {
    private final class Model {
        let region = RetainedRegion()
        let other = RetainedRegion()
        let items = Source()
        var views = 0
        var editor = TextEdit("hi")
        var count = 120
        var revision = 1
        var invalid = false
        var hidden = false
        var calls = 0
    }

    private final class Source: WindowedVirtualItems {
        var rev: UInt64 = 1
        var requested = ["tile0", "tile1"]
        func keys() -> [String] { requested }
        func version() -> UInt64 { rev }
        func mountBudget() -> Int? { 2 }
        func build(_ key: String) -> El<Model> { el().size(20, 20).label(key) }
    }

    private static func list(_ s: Model, prefix: String) -> El<Model> {
        col().key("\(prefix)-list").wFull().growth()
            .virtualRows(s.count, 24, key: { _, i in "\(prefix)-\(i)" }) { model, i in
                if prefix == "other" { model.calls += 1 }
                if i == 0 && model.invalid && prefix == "other" {
                    return row().size(240, 24).child(textInput(key: "editing", \Model.editor).size(160, 24))
                }
                let label = "\(prefix):\(i):\(model.revision)"
                let labelView: El<Model> = memo("line", deps: label) { text(label).size(200, 24) }
                return row().size(240, 24).child(labelView.key("value-\(prefix)-\(i)"))
            }
    }

    private func make(mode: Int, other: Bool = false) -> Runtime<Model> {
        Runtime(state: Model(), viewport: Vec2(520, 200), pixelScale: 1) { state, _ in
            state.views += 1
            let pane: El<Model> = state.region.view("pane") { (s: Model, _: inout Cx<Model>) in
                if s.hidden { return el().key("removed").sizeFull() }
                let body: El<Model>
                switch mode {
                case 1:
                    body = row().key("columns").hFull()
                        .virtualCols(s.count, 48, key: { _, i in "c\(i)" }) { _, _ in el().size(48, 48) }
                    return row().key("viewport").size(240, 144).scrollX().child(body)
                case 2:
                    body = col().key("grid").wFull()
                        .virtualGrid(count: s.count, cellSize: (60, 24), key: { _, i in "g\(i)" }) { _, _ in
                            el().size(60, 24)
                        }
                case 3:
                    body = col().key("eager").wFull().virtualize(24)
                        .children((0..<s.count).map { i in el().key("e\(i)").size(240, 24) })
                case 4: return row().key("items").sizeFull().virtualItems(s.items)
                case 5: return Self.list(s, prefix: "unscrolled")
                default: body = Self.list(s, prefix: "rows")
                }
                return col().key("viewport").size(240, 144).scrollY(stickBottom: false).child(body)
            }.size(240, 144).shrink(0)
            let side: El<Model> = state.other.view("side") { (s: Model, _: inout Cx<Model>) in
                let rows = Self.list(s, prefix: "other")
                return col().key("secondary").size(240, 144).scrollY(stickBottom: false).child(rows)
            }.size(240, 144).shrink(0)
            return row().sizeFull().child(pane).child(other ? side : el().key("sibling").size(100, 32))
        }
    }

    private func advance(_ rt: Runtime<Model>, _ frames: Int = 32) {
        for _ in 0..<frames { _ = rt.frame(at: rt.currentTime + 1 / 60) }
    }

    @Test(arguments: [0, 1, 2, 3])
    func rewindowingMatchesFullBuildAndSurvivesLaterRemount(mode: Int) throws {
        let isolated = make(mode: mode)
        let ordinary = make(mode: mode)
        for runtime in [isolated, ordinary] {
            advance(runtime)
            runtime.update { _, tx in
                tx.scrollToInstant("viewport", x: mode == 1 ? 240 : 0, y: mode == 1 ? 0 : 240)
            }
            advance(runtime)
        }
        for revision in 2...3 {
            let before = isolated.state.views
            isolated.updateRetained { s, tx in
                s.revision = revision; s.count += 16
                tx.instant()
                s.region.invalidate()
            }
            ordinary.update { s, tx in s.revision = revision; s.count += 16; tx.instant() }
            advance(isolated, 8)
            advance(ordinary, 8)
            #expect(isolated.state.views == before)
            #expect(isolated.retainedStats().splices == UInt64(revision - 1))
            #expect(isolated.retainedStats().fallbacks == 0)
            #expect(isolated.activeVirtualPaths == ordinary.activeVirtualPaths)
            let path = try #require(isolated.activeVirtualPaths.first)
            let list = try #require(isolated.virtualLists[path])
            #expect(list.lastKeys == ordinary.virtualLists[path]?.lastKeys)
            #expect(list.lastMountedRange == ordinary.virtualLists[path]?.lastMountedRange)
            #expect(isolated.scrollOffset(forKey: "viewport") == ordinary.scrollOffset(forKey: "viewport"))
            #expect(isolated.scrollMax64(forKey: "viewport") == ordinary.scrollMax64(forKey: "viewport"))
            #expect(isolated.flatNodes.map(\.path) == ordinary.flatNodes.map(\.path))
            if mode == 0 {
                let index = list.lastMountedRange.lowerBound
                #expect(isolated.element(byKey: "value-rows-\(index)")?.text == "rows:\(index):\(revision)")
            }
            for runtime in [isolated, ordinary] {
                runtime.update { _, tx in
                    tx.scrollToInstant("viewport", x: mode == 1 ? 480 : 0, y: mode == 1 ? 0 : 480)
                }
                advance(runtime)
            }
        }
    }

    @Test func aDirtyInteriorWindowFinishesOverscanWithoutTheOuterView() throws {
        let rt = make(mode: 0)
        advance(rt)
        let views = rt.state.views
        rt.updateRetained { model, tx in
            model.count = 240
            model.revision += 1
            model.region.invalidate()
            tx.instant()
        }
        advance(rt, 1)
        let first = try #require(rt.virtualLists.values.first)
        #expect(first.lastMountedRange.contains(0) && first.lastMountedRange.contains(5))
        #expect(first.deferredOverscan && first.wantsMoreFrames)
        #expect(rt.retainedStats().splices == 1)
        advance(rt)
        let ready = try #require(rt.virtualLists.values.first)
        #expect(ready.lastMountedRange.count > first.lastMountedRange.count)
        #expect(!ready.deferredOverscan)
        #expect(rt.state.views == views)
        #expect(rt.retainedStats().fallbacks == 0)
    }

    @Test func generatedEditorRollsBackBothWindowsBeforeFallback() throws {
        let rt = make(mode: 0, other: true)
        advance(rt)
        let views = rt.state.views
        let otherCalls = rt.state.calls
        rt.updateRetained { s, tx in s.count = 200; s.revision += 1; s.region.invalidate(); tx.instant() }
        advance(rt, 1)
        #expect(rt.state.views == views)
        #expect(rt.state.calls == otherCalls)
        #expect(rt.retainedStats().splices == 1)
        rt.updateRetained { s, tx in
            s.count = 88; s.invalid = true
            s.region.invalidate(); s.other.invalidate()
            tx.instant()
        }
        advance(rt, 1)
        #expect(rt.retainedStats().lastFallback == .focusOrIme)
        #expect(rt.retainedStats().splices == 1)
        #expect(rt.state.views == views + 1)
        #expect(rt.activeVirtualPaths.count == 2)
        for path in rt.activeVirtualPaths {
            #expect(rt.virtualLists[path]?.lastKeys.count == 88)
        }
        #expect(rt.element(byKey: "editing") != nil)
    }

    @Test func removingAndRestoringAListParksOnlyThatList() throws {
        let rt = make(mode: 0, other: true)
        advance(rt)
        let path = try #require(rt.activeVirtualPaths.first { $0.hasSuffix("/@rows-list") })
        let views = rt.state.views
        rt.updateRetained { s, tx in s.hidden = true; tx.instant(); s.region.invalidate() }
        advance(rt, 2)
        #expect(!rt.activeVirtualPaths.contains(path))
        #expect(rt.recentVirtuals.lookup(path) != nil)
        #expect(rt.activeVirtualPaths.count == 1)
        rt.updateRetained { s, tx in s.hidden = false; tx.instant(); s.region.invalidate() }
        advance(rt)
        #expect(rt.state.views == views)
        #expect(rt.activeVirtualPaths.contains(path))
        #expect(rt.recentVirtuals.lookup(path) == nil)
        #expect(rt.retainedStats().splices == 2)
    }

    @Test func appWindowKeepsItsBudgetAndAnUnscrolledListRebuilds() {
        let rt = make(mode: 4)
        advance(rt)
        let views = rt.state.views
        rt.updateRetained { s, tx in
            s.items.requested = (0..<10).map { "tile\($0)" }
            s.items.rev += 1
            s.region.invalidate()
            tx.instant()
        }
        advance(rt, 1)
        #expect(rt.state.views == views)
        #expect(rt.retainedStats().splices == 1)
        #expect(rt.windowedItems.live.values.first?.mounted.count == 4)
        advance(rt)
        #expect(rt.windowedItems.live.values.first?.mounted.count == 10)

        let unsupported = make(mode: 5)
        advance(unsupported)
        unsupported.updateRetained { s, _ in s.revision += 1; s.region.invalidate() }
        advance(unsupported, 1)
        #expect(unsupported.retainedStats().lastFallback == .unsupportedSubtree)
        #expect(unsupported.retainedStats().splices == 0)
    }
}
