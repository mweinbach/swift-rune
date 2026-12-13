import Foundation
import Testing
@testable import Rune

@Suite("Web focus inside semantic containers")
@MainActor
struct WebFocusContextTests {
    private typealias Object = [String: Any]

    nonisolated private func item(_ key: String, _ role: String) -> El<Void> {
        el().key(key).role(role).focusable().label(key).size(80, 24)
    }

    private func focused(
        _ key: String, in rt: Runtime<Void>, patches: Bool = false
    ) throws -> [String: Object] {
        rt.update { _, tx in tx.focus(key) }
        _ = rt.frame(at: 0)
        let mirror = WebAccessibilityProjection()
        if patches { mirror.enablePatches() }
        let data = try #require(mirror.update(rt))
        let packet = try #require(JSONSerialization.jsonObject(with: data) as? Object)
        var items: [String: Object] = [:]
        func collect(_ node: Object) {
            if let k = node["key"] as? String { items[k] = node }
            for child in node["children"] as? [Object] ?? [] { collect(child) }
        }
        if let root = packet["root"] as? Object { collect(root) }
        for node in packet["nodes"] as? [Object] ?? [] { collect(node) }
        let states = items[key]?["states"] as? [String]
        #expect(states?.contains("focused") == true)
        return items
    }

    private func check(_ item: Object?, _ pos: Int, _ size: Int) {
        #expect(item?["position"] as? Int == pos)
        #expect(item?["setSize"] as? Int == size)
    }

    @Test func groupsAndLivePeers() throws {
        let rt = Runtime(state: (), viewport: Vec2(500, 600)) { _, _ in
            let nested: El<Void> = col().key("inner").role("list")
                .child(self.item("nested", "listitem"))
            return col().key("list").role("list").label("Tasks").sizeFull().children([
                self.item("a", "listitem").child(nested),
                self.item("hidden", "listitem").a11yHidden(),
                self.item("ignored", "listitem").inert(),
                self.item("zero", "listitem").opacity(0),
                self.item("title", "heading"),
                col().key("layout").child(self.item("b", "listitem")),
                self.item("c", "listitem"),
            ])
        }
        _ = rt.frame(at: 0)
        let full = try focused("b", in: rt)
        #expect(full["list"]?["role"] as? String == "list")
        #expect(full["list"]?["name"] as? String == "Tasks")
        check(full["b"], 2, 3)
        check(try focused("c", in: rt, patches: true)["c"], 3, 3)
    }

    @Test func semanticBranchesAndLevelledTrees() throws {
        let rt = Runtime(state: (), viewport: Vec2(500, 600)) { _, _ in
            let tree: El<Void> = col().key("tree").role("tree").children([
                col().key("layout").child(self.item("a", "treeitem")),
                self.item("b", "treeitem"),
                col().key("branch").role("group").children([
                    self.item("one", "treeitem"), self.item("two", "treeitem")
                ]),
                self.item("c", "treeitem")
            ])
            let flat: El<Void> = col().key("flat").role("tree").children([
                self.item("src", "treeitem").level(1), self.item("foo", "treeitem").level(2),
                self.item("deep", "treeitem").level(3), self.item("bar", "treeitem").level(2),
                self.item("doc", "treeitem").level(1), self.item("readme", "treeitem").level(2)
            ])
            return col().sizeFull().children([tree, flat])
        }
        _ = rt.frame(at: 0)
        for (key, pos, size) in [("a", 1, 3), ("c", 3, 3), ("one", 1, 2), ("two", 2, 2),
                                 ("doc", 2, 2), ("bar", 2, 2), ("deep", 1, 1), ("readme", 1, 1)] {
            check(try focused(key, in: rt)[key], pos, size)
        }
    }

    @Test func ownedRolesAndExplicitPositions() throws {
        for (owner, child) in [("listbox", "option"), ("tablist", "tab"), ("menu", "menuitem"),
                               ("menubar", "menuitemradio"), ("radiogroup", "radio"), ("feed", "article")] {
            let rt = Runtime(state: (), viewport: Vec2(300, 200)) { _, _ in
                col().sizeFull().role(owner).key("set").children([
                    self.item("x", child).positionInSet(7, size: 50),
                    self.item("y", child == "menuitem" ? "menuitemcheckbox" : child)
                ])
            }
            _ = rt.frame(at: 0)
            check(try focused("x", in: rt)["x"], 7, 50)
            check(try focused("y", in: rt)["y"], 2, 2)
        }
        let rt = Runtime(state: ()) { _, _ in self.item("alone", "listitem") }
        _ = rt.frame(at: 0)
        let alone = try focused("alone", in: rt)
        #expect(alone["alone"]?["position"] == nil)
    }

    @Test func tableRolesStayDistinct() throws {
        for role in ["table", "grid", "treegrid"] {
            let rt = Runtime(state: (), viewport: Vec2(400, 250)) { _, _ in
                col().key("data").role(role).rowCount(4).columnCount(3).sizeFull()
                    .child(row().key("r").role("row").rowIndex(3).size(320, 30).children([
                        self.item("cell", "cell").columnIndex(1),
                        self.item("rowName", "rowheader").columnIndex(2),
                        self.item("columnName", "columnheader").columnIndex(3)
                    ]))
            }
            _ = rt.frame(at: 0)
            let items = try focused("cell", in: rt)
            #expect(items["data"]?["role"] as? String == role)
            #expect(items["r"]?["rowIndex"] as? Int == 3)
            #expect(items["cell"]?["role"] as? String == (role == "table" ? "cell" : "gridcell"))
            #expect(items["rowName"]?["role"] as? String == "rowheader")
            #expect(items["columnName"]?["role"] as? String == "columnheader")
        }
    }
}
