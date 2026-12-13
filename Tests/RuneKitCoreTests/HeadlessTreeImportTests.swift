import Testing
import RuneHeadless

@Suite("Standalone tree model and builder import")
struct HeadlessTreeImportTests {
    private struct App { var data = TreeState() }

    @Test func metadataAndDragHelpers() throws {
        var tree = TreeState()
        tree.insert(id: "folder", branch: true)
        tree.insert(parent: "folder", id: "one")
        tree.expandTo("one")
        tree.select("one")
        let row: TreeRow = try #require(tree.row(at: 1)?.row)
        #expect(TreeItemAria.fromRow(row).level == 2)
        #expect(treeItemKey("view", "one") == "view-item-one")
        let rows: [VisibleTreeRow] = flattenVisible(
            [0], childrenOf: { $0 == 0 ? [1] : [] }, isExpanded: { _ in true }, isShown: { _ in true }
        )
        #expect(rows.count == 2)
        let edge = resolveTreeDrop(targetID: "folder", targetDepth: 0, isBranch: true,
                                   pointerY: 5, rowTop: 0, rowHeight: 10, edgeFraction: DEFAULT_TREE_DROP_EDGE_FRACTION)
        #expect(edge.position == TreeDropPosition.into)
        #expect(canDropTreeNode(tree, draggedID: "one", targetID: "folder"))
        #expect(resolveTreeReparent(tree, target: edge)?.index == 1)
        #expect(tree.clickRow("folder", openable: true, mods: .none) == false)
        let view = Tree<App>("view").state(\.data).label("Files").toggleOnClick(false)
        _ = view.build(tree)
    }
}
