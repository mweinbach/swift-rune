import Testing
@testable import Rune

@Suite("Mutable root modifiers on shared memo children")
struct MemoRootModifierTests {
    private final class Builds { var count = 0 }

    @Test func currentHandlersAndVisualsWinEvenWhenChildrenReplay() throws {
        let builds = Builds()
        let runtime = Runtime(state: 0, viewport: Vec2(280, 120), pixelScale: 1) { generation, _ in
            let panel: El<Int> = memo("panel", 1) {
                builds.count += 1
                return col().size(240, 96)
                    .child(text("static").key("title"))
                    .child(el().key("leaf").size(40, 20))
            }
            if generation == 4 { return panel }
            return panel.wheelPassesBelow(generation.isMultiple(of: 2))
                .opacity(generation.isMultiple(of: 2) ? 1 : 0.5)
                .keyLayer { state, _, _ in state = 10 + generation; return true }
                .keyLayerUp { state, _, _ in state = 20 + generation; return true }
                .onDropFileHandles { state, _, _ in state = 30 + generation }
                .onDropRejectedFileHandles { state, _, _ in state = 40 + generation }
                .onTouch { state, _, _ in state = 50 + generation; return true }
        }

        for generation in 0...4 {
            runtime.update { state, _ in state = generation }
            _ = runtime.frame(at: Double(generation) / 60)
            let element = try #require(runtime.flatNodes.first { $0.key == "panel" }?.el)
            #expect(builds.count == 1)
            let handlers = element.handlers
            if generation == 4 {
                #expect(!element.passesWheelBelow)
                #expect(handlers.keyLayer == nil)
                #expect(handlers.keyLayerUp == nil)
                #expect(handlers.onTouch == nil)
                #expect(handlers.dropFileHandles == nil)
            } else {
                #expect(element.passesWheelBelow == generation.isMultiple(of: 2))
                #expect(element.opacity == (generation.isMultiple(of: 2) ? 1 : 0.5))
                var value = -1, tx = Tx()
                let event = KeyEvent(key: .arrowDown)
                _ = handlers.keyLayer?(&value, event, &tx)
                #expect(value == 10 + generation)
                _ = handlers.keyLayerUp?(&value, event, &tx)
                #expect(value == 20 + generation)
                handlers.dropFileHandles?.onDropFileHandles?(&value, [], &tx)
                #expect(value == 30 + generation)
                handlers.dropFileHandles?.onDropRejectedFileHandles?(&value, [], &tx)
                #expect(value == 40 + generation)
                _ = handlers.onTouch?(&value, TouchContact(id: 4, phase: .started), &tx)
                #expect(value == 50 + generation)
            }
            if generation > 1 { #expect(runtime.replayedFlatMemoNodes == 2) }
        }
    }

    @Test func reusedRootKeepsTheAuthoredKeyAndItsSourceSite() {
        var root: El<Int> = col().child(text("memo"))
        root.sealMemo()
        func keyed(_ key: String, line: UInt = 10) -> El<Int> {
            root.key(key, file: "memo.swift", line: line, column: 5)
        }
        let original = keyed("caf\u{e9}")
        #expect(keyed("caf\u{e9}").hasSameSealedRoot(as: original))
        #expect(!keyed("cafe\u{301}").hasSameSealedRoot(as: original))
        #expect(!keyed("caf\u{e9}", line: 20).hasSameSealedRoot(as: original))
        #expect(!root.hasSameSealedRoot(as: original))
    }

    @Test func mountedRowsReuseOnlyUnmodifiedMemoRoots() throws {
        let builds = Builds()
        let bindings = Builds()
        let runtime = Runtime(state: 0, viewport: Vec2(200, 160), pixelScale: 1) { _, _ in
            let rows: El<Int> = col().key("rows").wFull().growth(.default)
                .virtualRows(5, 24, key: { _, i in "r\(i)" }) { tick, i in
                    let item: El<Int> = memo("r\(i)", deps: i == 4 ? tick : 0) {
                        builds.count += 1
                        let base: El<Int> = col().h(24).wFull().child(text("Row \(i)").key("label"))
                        if i == 3 { return base.bindPath { _, _ in bindings.count += 1 } }
                        return base
                    }
                    if i == 1 { return item.opacity(tick == 0 ? 1 : 0.5) }
                    if i == 2 { return item.keyLayer { state, _, _ in state = tick; return true } }
                    return item
                }
            return col().sizeFull().scrollY().child(rows)
        }
        func snapshot() throws -> [Runtime<Int>.CachedVirtualRow] {
            let rows = try #require(runtime.cachedResizeBuild?.virtualRowCache.values.first)
            return try (0..<5).map { i in try #require(rows["r\(i)"]) }
        }
        _ = runtime.frame(at: 0)
        let initial = try snapshot()
        let firstBindings = bindings.count
        let firstBuilds = builds.count
        runtime.update { state, tx in state = 1; tx.instant() }
        _ = runtime.frame(at: 1)
        let next = try snapshot()
        #expect(initial[0] === next[0])
        #expect(initial[1] !== next[1])
        #expect(next[1].el.opacity == 0.5)
        #expect(initial[2] !== next[2])
        var value = -1, tx = Tx()
        _ = next[2].el.handlers.keyLayer?(&value, KeyEvent(key: .arrowDown), &tx)
        #expect(value == 1)
        #expect(bindings.count > firstBindings)
        #expect(initial[4] !== next[4])
        #expect(builds.count == firstBuilds + 1)
    }
}
