import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Tree navigation, drop resolution and virtual rendering")
struct HeadlessTreeTests {
    @Test func filteredPreorderReportsSiblingPositionsWithoutRecursion() {
        let edges = [[1, 2, 3], [4], [], [5], [], [], []]
        let rows = flattenVisible([0, 6], childrenOf: { edges[$0] },
                                  isExpanded: { $0 != 1 }, isShown: { $0 != 2 })
        let expected: [VisibleTreeRow] = [
            .init(node: 0, depth: 0, posInSet: 1, setSize: 2),
            .init(node: 1, depth: 1, posInSet: 1, setSize: 2),
            .init(node: 3, depth: 1, posInSet: 2, setSize: 2),
            .init(node: 5, depth: 2, posInSet: 1, setSize: 1),
            .init(node: 6, depth: 0, posInSet: 2, setSize: 2)
        ]
        #expect(rows == expected)
        let deep = flattenVisible([0], childrenOf: { $0 < 20_000 ? [$0 + 1] : [] },
                                  isExpanded: { _ in true }, isShown: { _ in true })
        #expect(deep.count == 20_001)
        #expect(deep.last?.depth == 20_000)

        var tree = TreeState()
        tree.insert(id: "a", branch: true)
        tree.insert(parent: "a", id: "aa")
        tree.insert(parent: "a", id: "ab")
        tree.insert(parent: "a", id: "ac")
        tree.insert(id: "b")
        tree.expandAll()
        let copy = tree
        tree.filter { $0 == 1 || $0 == 3 }
        #expect(tree.visibleCount == 3 && tree.visibleID(at: 2) == "ac")
        #expect(tree.siblingPosition(at: 2)?.position == 2)
        #expect(tree.siblingPosition(at: 2)?.count == 2)
        #expect(tree.siblingPosition(at: 3) == nil)
        #expect(copy.siblingPosition(at: 3)?.count == 3)
        #expect(copy.subtreeIndices(of: "a") == [0, 1, 2, 3])
    }

    @Test func keyboardMirroringAndLeaves() {
        let branch = TreeNodeState(isBranch: true, expanded: true, hasVisibleChildren: true)
        let leaf = TreeNodeState(isBranch: false, expanded: false, hasVisibleChildren: false, parentRow: 0)
        func event(_ key: Key, _ at: Int?, rtl: Bool = false, shift: Bool = false) -> TreeNavAction {
            var mods = Mods.none
            mods.shift = shift
            return decodeTreeKey(KeyEvent(key: key, mods: mods), len: 8, cursor: at, page: 3,
                                 multi: true, rtl: rtl, nodeAt: { $0 == 0 ? branch : leaf })
        }
        #expect(event(.arrowLeft, 1) == .move(row: 0, extend: false))
        #expect(event(.arrowRight, 1) == .consume)
        #expect(event(.arrowRight, 0, rtl: true) == .collapse(row: 0))
        #expect(event(.arrowRight, 0) == .move(row: 1, extend: false))
        #expect(event(.arrowLeft, nil) == .move(row: 0, extend: false))
        #expect(event(.arrowLeft, 0, shift: true) == .ignored)
        #expect(event(.pageDown, 1, shift: true) == .move(row: 4, extend: true))
        #expect(event(.space, 1) == .activate(row: 1))
        #expect(event(.text("fi"), 1) == .typeAhead("fi"))
    }

    @Test func expansionTypeAheadAndParentNavigation() {
        var tree = TreeState()
        tree.insert(id: "src", branch: true)
        tree.insert(parent: "src", id: "alpha.rs")
        tree.insert(parent: "src", id: "beta.rs")
        tree.insert(id: "readme")
        let labels = ["src", "alpha.rs", "beta.rs", "readme"]
        var tx = Tx()
        func key(_ key: Key) -> TreeKey {
            tree.handleKey(KeyEvent(key: key, mods: .none), label: { labels[$0] }, tx: &tx)
        }
        #expect(key(.home) == .handled)
        #expect(tree.cursorID == "src" && tree.visibleCount == 2)
        #expect(key(.arrowRight) == .handled)
        #expect(tree.isExpanded("src") && tree.visibleCount == 4)
        #expect(tree.siblingPosition(at: 1)?.position == 1)
        #expect(tree.siblingPosition(at: 2)?.position == 2)
        #expect(tree.siblingPosition(at: 2)?.count == 2)
        #expect(key(.arrowRight) == .handled)
        #expect(tree.cursorID == "alpha.rs")
        #expect(key(.text("b")) == .handled)
        #expect(tree.cursorID == "beta.rs")
        #expect(key(.enter) == .open("beta.rs"))
        #expect(key(.arrowLeft) == .handled)
        #expect(tree.cursorID == "src")
        #expect(key(.arrowLeft) == .handled)
        #expect(!tree.isExpanded("src"))
        #expect(key(.end) == .handled)
        #expect(tree.cursorID == "readme")
    }

    @MainActor @Test func authoredTreeItemsForwardSetPositionDepthAndSelection() throws {
        let runtime = Runtime(state: (), viewport: Vec2(200, 80)) { _, _ -> El<Void> in
            let folder = TreeItemAria.fromRow(TreeRow(id: "src", depth: 0, expanded: true))
                .label("src").position(1, size: 2)
            let file = TreeItemAria.fromRow(TreeRow(id: "lib", depth: 1, selected: true))
                .label("lib.rs").position(1, size: 1)
            return ariaTree(col().key("files"), label: "Files", multiselectable: true, activeDescendant: "lib")
                .child(folder.apply(row().key("src").size(100, 20).child(text("src"))))
                .child(file.apply(row().key("lib").size(100, 20).child(text("lib.rs"))))
        }
        runtime.frame(at: 0)
        struct Node: Decodable {
            let key: String?
            let role: String?
            let level: Int?
            let position: Int?
            let activeDescendant: String?
            let states: [String]?
            let children: [Node]?
            func find(_ id: String) -> Node? {
                if key == id { return self }
                for child in children ?? [] {
                    if let match = child.find(id) { return match }
                }
                return nil
            }
        }
        let tree = try JSONDecoder().decode(Node.self, from: Data(runtime.accessibilityJSON().utf8))
        let files = try #require(tree.find("files"))
        #expect(files.role == "tree" && files.activeDescendant == "lib")
        let source = try #require(tree.find("src"))
        // The Swift dump uses the ARIA spelling in both native and web trees.
        #expect(source.role == "treeitem" && source.level == 1 && source.position == 1)
        #expect(source.states?.contains("expanded") == true)
        let library = try #require(tree.find("lib"))
        #expect(library.level == 2 && library.position == 1)
        #expect(library.states?.contains("selected") == true)
    }

    @Test func geometryAndAncestryForReparenting() throws {
        var tree = TreeState()
        tree.insert(id: "project", branch: true)
        tree.insert(parent: "project", id: "src", branch: true)
        tree.insert(parent: "src", id: "main.swift")
        tree.insert(id: "readme")
        #expect(!canDropTreeNode(tree, draggedID: "project", targetID: "main.swift"))
        #expect(!canDropTreeNode(tree, draggedID: "project", targetID: "project"))
        #expect(!canDropTreeNode(tree, draggedID: "other", targetID: "project"))
        #expect(canDropTreeNode(tree, draggedID: "readme", targetID: "src"))
        func drop(_ y: Float, branch: Bool = true, height: Float = 24) -> TreeDropTarget {
            resolveTreeDrop(targetID: branch ? "src" : "readme", targetDepth: branch ? 1 : 0,
                            isBranch: branch, pointerY: y, rowTop: 40, rowHeight: height)
        }
        #expect(drop(44).position == .before)
        #expect(drop(46).position == .into)
        #expect(drop(58).position == .into)
        #expect(drop(59).position == .after)
        #expect(drop(.nan).position == .before)
        #expect(drop(56, height: 0).position == .before)
        #expect(drop(51, branch: false).position == .before)
        #expect(drop(52, branch: false).position == .after)
        let into = try #require(resolveTreeReparent(tree, target: drop(54)))
        #expect(into.parent == "src" && into.index == 1)
        let after = try #require(resolveTreeReparent(tree, target: drop(60)))
        #expect(after.parent == "project" && after.index == 1)
        let root = try #require(resolveTreeReparent(tree, target: drop(56, branch: false)))
        #expect(root.parent == nil && root.index == 2)
        #expect(resolveTreeReparent(tree, target: .init(targetID: "readme", position: .into, targetDepth: 0)) == nil)
    }

    private struct App {
        var tree = TreeState()
        var selected: [String] = []
        var opened: [String] = []
        var toggled: [String] = []
    }

    private func a11y(_ runtime: Runtime<App>, _ key: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(runtime.accessibilityJSON(pretty: false).utf8))
        func find(_ node: [String: Any]) -> [String: Any]? {
            if node["key"] as? String == key { return node }
            for child in node["children"] as? [[String: Any]] ?? [] {
                if let found = find(child) { return found }
            }
            return nil
        }
        let tree = try #require(obj as? [String: Any])
        return try #require(find(tree), "Missing accessibility node \(key)")
    }

    private func runtime(_ initial: App, erased: Bool) -> Runtime<App> {
        let rt = Runtime(state: initial, viewport: Vec2(260, 140)) { state, _ in
            var view = Headless.Tree<App>("files").label("Project files")
                .container(col().size(240, 120)).estimatedRowHeight(24).version(27)
                .nodeLabel { _, id in "Name \(id)" }
            if erased {
                view = view.stateLens(get: { $0.downcast(App.self).tree }, lens: Headless.Lens(\App.tree))
                    .renderRowErased { _, info in
                        row().size(240, 24).child(text(info.row.id))
                    }
                    .onSelectHandler(.fromErased { state, id, _ in state.downcast(App.self) { $0.selected.append(id) } })
                    .onActivateHandler(.fromErased { state, id, _ in state.downcast(App.self) { $0.opened.append(id) } })
                    .onToggleHandler(.fromErased { state, id, open, _ in
                        state.downcast(App.self) { $0.toggled.append("\(id) \(open)") }
                    })
            } else {
                view = view.state(\.tree).renderRow { state, info in
                        #expect(info.itemKey == treeItemKey("files", info.row.id))
                        #expect(info.nodeIndex == state.tree.index(of: info.row.id))
                        #expect(info.visibleIndex == state.tree.visibleRow(of: info.row.id))
                        return row().size(240, 24).child(text(info.row.id))
                    }
                    .onSelect { app, id, _ in app.selected.append(id) }
                    .onActivate { app, id, _ in app.opened.append(id) }
                    .onToggle { app, id, open, _ in app.toggled.append("\(id) \(open)") }
            }
            return view.build(state.tree)
        }
        rt.setFullKeyboardAccess(true)
        rt.frame(at: 0)
        return rt
    }

    @Test(arguments: [false, true])
    func selectedItemAndExpansionExposeTheRenderedKeys(_ erased: Bool) throws {
        var app = App()
        app.tree.insert(id: "src", branch: true)
        app.tree.insert(parent: "src", id: "main.swift")
        app.tree.insert(id: "README.md")
        let rt = runtime(app, erased: erased)
        let root = try a11y(rt, "files")
        #expect(root["role"] as? String == "tree")
        #expect(root["name"] as? String == "Project files")
        let src = try a11y(rt, "files-item-src")
        #expect(src["role"] as? String == "treeitem")
        #expect(src["name"] as? String == "Name src")
        #expect(src["level"] as? Int == 1)
        #expect(src["position"] as? Int == 1 && src["setSize"] as? Int == 2)
        for (i, key) in [Key.tab, .home, .arrowRight, .arrowDown, .enter].enumerated() {
            let time = Double(i + 1) / 60
            _ = rt.keyDown(KeyEvent(key: key), at: time)
            rt.frame(at: time)
        }
        #expect(rt.focusedKey == "files")
        #expect(rt.state.toggled == ["src true"])
        #expect(rt.state.opened == ["main.swift"])
        #expect(rt.state.selected == ["src", "main.swift"])
        #expect(rt.state.tree.cursorID == "main.swift")
        let selected = try a11y(rt, "files-item-main.swift")
        #expect(selected["level"] as? Int == 2)
        #expect(selected["position"] as? Int == 1 && selected["setSize"] as? Int == 1)
        let active = try a11y(rt, "files")
        #expect(active["activeDescendant"] as? String == "files-item-main.swift")
        rt.frame(at: 1)
        try rt.tryClick("files-item-src")
        #expect(rt.state.toggled == ["src true", "src false"])
        #expect(rt.state.selected.last == "src")
    }

    @Test func largeJumpMountsAKeyedRowAndAnEmptyTreeRetainsItsRole() throws {
        let empty = runtime(App(), erased: false)
        #expect(empty.element(byKey: "files")?.role == .tree)
        let custom = GrowthSpec(spring: .init(duration: 0.18, bounce: 0), edge: .fastFeather)
        #expect(Headless.Tree<App>("files").growthSpec == .default)
        #expect(Headless.Tree<App>("files").growth(custom).growthSpec == custom)
        var app = App()
        for i in 0..<200 { app.tree.insert(id: "n\(i)") }
        let rt = runtime(app, erased: false)
        #expect(rt.element(byKey: "files-item-n0") != nil)
        #expect(rt.element(byKey: "files-item-n199") == nil)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.01)
        rt.frame(at: 0.01)
        _ = rt.keyDown(KeyEvent(key: .end), at: 0.02)
        for i in 2...24 { rt.frame(at: Double(i) / 60) }
        #expect(rt.state.tree.cursorID == "n199")
        let last = try #require(rt.element(byKey: "files-item-n199"))
        #expect(last.visible[3] > 20)
        let fallback = Headless.Tree<App>("plain").virtualized(false).build(app.tree)
        #expect(fallback.children.count == 200)
        #expect(fallback.children.last?.keyId == "plain-item-n199")
    }

    @Test func treeKitDefaultMetricsScaleWithText() {
        let kit = Kit.neutral(dark: true).withTextScale(1.5)
        let style = TreeStyle.fromKit(kit)
        #expect(style.rowHeight == 36)
        #expect(style.indent == 21)
        let item: El<Int> = TreeRowItem("Code").icon(KitIcons.folder)
            .build(kit: kit, row: TreeRow(id: "folder", depth: 0).expanded(true), style: style)
        #expect(item.children.first { $0.keyId == "chevron" } != nil)
    }
}
