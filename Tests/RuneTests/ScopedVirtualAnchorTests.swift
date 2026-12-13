import Testing
@testable import Rune

@Suite("Scoped virtual anchors, estimates and measured landings")
struct ScopedVirtualAnchorTests {
    private final class Counter { var views = 0 }

    private func twoLists(_ counter: Counter) -> Runtime<Void> {
        func pane(_ suffix: String) -> El<Void> {
            let list: El<Void> = col().key("list-" + suffix).wFull().growth().virtualRows(
                count: 1_000, estimatedRowHeight: 40,
                key: { _, i in "row-\(i)" },
                build: { _, _ in
                    col().wFull().h(40)
                        .child(el().wFull().h(20))
                        .child(el().key("mark").wFull().h(10))
                        .child(el().wFull().h(10))
                }
            )
            let scroll: El<Void> = col().key("scroll-" + suffix).size(200, 200).scrollY().child(list)
            return col().key("pane-" + suffix).size(200, 200).child(scroll)
        }
        let rt = Runtime(state: (), viewport: Vec2(400, 200)) { _, _ in
            counter.views += 1
            return row().wFull().hFull().child(pane("a")).child(pane("b"))
        }
        _ = rt.frame(at: 0)
        for _ in 0..<8 { _ = rt.frame(at: 0.016) }
        return rt
    }

    @Test func scopedAndEscapedKeysPreferTheLongestMatchingRow() {
        let path = "/0/@pane/@scroll/0/@list-b"
        let rows = VirtualRowPlaces(["dir", "dir/file", "r50", "#0", "#!tag", "x%2F", "src/main.rs"])
        let selectors: [(String, Int?)] = [
            ("r50", 2), ("dir/file", 1), ("dir/file/mark", 1), ("dir/missing", 0),
            ("dir/file/child/note", 1), ("list-b/r50/mark", 2),
            ("pane/scroll/list-b/r50/body/mark", 2), ("list-b/dir/file/mark", 1),
            ("list-b/#!dir%2Ffile", 1), ("list-b/#!src%2Fmain.rs/mark", 6),
            ("list-b/#!#0", 3), ("list-b/#!#!tag", 4), ("list-b/#!x%252F", 5),
            (path + "/@r50/@mark", 2), ("missing/r50", nil), ("list-b/missing", nil), ("", nil)
        ]
        for (key, expected) in selectors {
            let observed = VirtualRowSelector(key).row(in: rows, path: path)
            #expect(observed == expected, "\(key)")
        }
    }

    @Test func aScopedRowWinsOverAnEarlierRowsDescendant() throws {
        let rt = Runtime(state: (), viewport: Vec2(400, 200)) { _, _ in
            let left: El<Void> = col().key("list-a").wFull().virtualRows(
                count: 100, estimatedRowHeight: 40,
                key: { _, i in i == 42 ? "list-b" : "a-\(i)" },
                build: { _, _ in el().size(200, 40) })
            let right: El<Void> = col().key("list-b").wFull().virtualRows(
                count: 100, estimatedRowHeight: 40,
                key: { _, i in "b-\(i)" }, build: { _, _ in el().size(200, 40) })
            return row().size(400, 200)
                .child(col().key("a").size(200, 200).scrollY().child(left))
                .child(col().key("b").size(200, 200).scrollY().child(right))
        }
        _ = rt.frame(at: 0)
        for key in ["list-b/b-90", "list-b/b-90/mark"] {
            let resolved = try #require(rt.resolveVirtualRow(key: key, scope: nil))
            #expect(rt.flatNodes[resolved.list].key == "list-b")
            #expect(resolved.row == 90)
        }
        let fallback = try #require(rt.resolveVirtualRow(key: "list-b/mark", scope: nil))
        #expect(rt.flatNodes[fallback.list].key == "list-a")
        #expect(fallback.row == 42)
        // Within pane a there is no direct b-90 row, but list-b really is
        // an authored row there, so its descendant fallback still applies.
        #expect(rt.resolveVirtualRow(key: "list-b/b-90", scope: "a")?.row == 42)
        #expect(rt.resolveVirtualRow(key: "b-90", scope: "a") == nil)
    }

    @Test(arguments: [false, true])
    func jumpMountsOnlyTheNamedPaneAndRefinesItsMark(_ centered: Bool) throws {
        let counter = Counter()
        let rt = twoLists(counter)
        let initialViews = counter.views
        for (selector, suffix) in [("list-b/row-500", "/@list-b/@row-500"),
                                    ("list-b/row-750/mark", "/@list-b/@row-750/@mark")] {
            let before = rt.commitCount
            rt.updateIf { _, tx in
                if centered { tx.scrollKeyCenterAt(selector, centerY: 100) }
                else { tx.scrollKeyTo(selector, at: 40) }
                return false
            }
            _ = rt.frame(at: 0.016)
            let mark = try #require(rt.elements().first { $0.path.hasSuffix(suffix) })
            let y = mark.rect[1] + (centered ? mark.rect[3] * 0.5 : 0)
            #expect(abs(y - (centered ? 100 : 40)) < 0.5)
            #expect(rt.commitCount == before + 1)
            #expect(counter.views == initialViews)
            #expect(rt.scrollOffset(forKey: "scroll-a").y == 0)
        }
        for _ in 0..<8 { _ = rt.frame(at: 0.016) }
        let before = rt.commitCount
        let offset = rt.scrollOffset(forKey: "scroll-b")
        rt.updateIf { _, tx in
            tx.scrollKeyTo("list-b/missing", at: 40)
            tx.scrollKeyTo("missing/row-500", at: 40)
            return false
        }
        _ = rt.frame(at: 0.016)
        #expect(rt.scrollOffset(forKey: "scroll-b") == offset)
        #expect(rt.commitCount == before)
        #expect(counter.views == initialViews)
    }

    @Test(arguments: [false, true])
    func revealUnseenMarkInOneRemount(_ explicitScope: Bool) throws {
        let counter = Counter()
        let rt = twoLists(counter)
        let initialViews = counter.views
        let before = rt.commitCount
        rt.updateIf { _, tx in
            if explicitScope { tx.scrollIntoViewIn("pane-b", "row-500/mark") }
            else { tx.scrollIntoView("list-b/row-500/mark") }
            return false
        }
        _ = rt.frame(at: 0.016)
        let mark = try #require(rt.elements().first { $0.path.hasSuffix("/@list-b/@row-500/@mark") })
        #expect(mark.rect[1] >= -0.01)
        #expect(mark.rect[1] + mark.rect[3] <= 200.01)
        #expect(rt.scrollOffset(forKey: "scroll-a").y == 0)
        #expect(rt.commitCount == before + 1)
        #expect(counter.views == initialViews)
    }
}
