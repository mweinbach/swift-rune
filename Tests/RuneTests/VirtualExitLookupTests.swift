import Testing
@testable import Rune

@MainActor
struct VirtualExitLookupTests {
    @Test func growthKeepsIntentionalExitsInspectableButRecycledRowsAreNotMounted() {
        enum Mode: CaseIterable {
            case stack, list, rowExit, parentExit
        }
        for mode in Mode.allCases {
            let rt = Runtime(state: false, viewport: Vec2(180, 100)) { removed, _ in
                var rows: El<Bool> = col().key("rows").wFull().growth()
                if mode == .stack {
                    if !removed { rows = rows.child(el().key("first").h(20)) }
                    rows = rows.child(el().key("second").h(20))
                } else {
                    if mode == .parentExit { rows = rows.childExit(.opacity) }
                    rows = rows.virtualOverscan(0).virtualRows(
                        count: removed ? 1 : 2, estimatedRowHeight: 20,
                        key: { removed, i in removed || i > 0 ? "second" : "first" }
                    ) { _, _ in
                        let child: El<Bool> = el().wFull().h(20)
                        return mode == .rowExit ? child.transition(.opacity) : child
                    }
                }
                return col().size(180, 100).scrollY().child(rows)
            }
            rt.frame(at: 0)
            #expect(rt.element(byKey: "first")?.exiting == false)
            rt.update(at: 0.1) { removed, _ in removed = true }
            rt.frame(at: 0.1)
            let first = rt.element(byKey: "first")
            if mode == .list {
                #expect(first == nil)
            } else {
                #expect(first?.exiting == true)
            }
            #expect(rt.elements().contains { $0.key == "first" && $0.exiting })
            #expect(rt.element(byKey: "second")?.exiting == false)
        }
    }
}

extension VirtualExitLookupTests {
    @Test func repeatedRemountsCanReuseTheViewUnderRecycledVirtualRowsOnly() throws {
        enum Style: CaseIterable { case recycled, plain, authored, owner, nested }
        for style in Style.allCases {
            let rt = Runtime(state: (), viewport: Vec2(160, 100)) { _, _ in
                var list: El<Void> = col().wFull().key("records")
                if style != .plain { list = list.growth() }
                if style == .owner { list = list.childExit(.opacity) }
                let rows = list.virtualOverscan(0).virtualRows(
                    count: 100, estimatedRowHeight: 20, key: { _, i in "r\(i)" }
                ) { _, _ in
                    var nested: El<Void> = el().size(12, 12)
                    if style == .nested { nested = nested.transition(.opacity) }
                    let row: El<Void> = col().wFull().h(20).child(nested)
                    return style == .authored ? row.transition(.opacity) : row
                }
                return col().key("viewport").size(160, 100).scrollY().child(rows)
            }
            rt.checkLiveOnly(false)
            _ = rt.frame(at: 0)
            _ = rt.frame(at: 1 / 60.0)
            rt.update(at: 2 / 60.0) { _, tx in
                tx.scrollTo("viewport", offset: Vec2(0, 480), animated: false)
                tx.liveOnly()
            }
            _ = rt.frame(at: 2 / 60.0)
            try #require(rt.hasActiveExitingNodes)
            let recycled = style == .recycled || style == .plain
            #expect(rt.nextCommitKind() == (recycled ? .remount : .rebuild))
            if recycled {
                rt.setViewport(Vec2(180, 100))
                #expect(rt.nextCommitKind() == .rebuild)
            }
        }
    }
}
