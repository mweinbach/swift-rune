import Foundation
import Testing
@testable import Rune

@Suite("Android accessibility metadata")
struct AndroidCollectionTests {
    typealias Node = AndroidA11yNodeData

    private func action(_ id: Int32, _ label: String) -> AccessibilityCustomAction {
        .init(id: id, name: String(id), description: label)
    }

    @Test func customIDsUseAStableReservedNamespace() throws {
        var ids = AndroidCustomActionIDMap(capacity: 3)
        var node = Node(role: .listItem, actions: [.customAction],
                        customActions: [action(66, "Pin"), action(0x0100_0042, "Archive"),
                                        action(0x0200_0040, "Mute"), action(0x99, "  "), action(66, "Repeat")])
        let first = node.customActions(using: &ids)
        #expect(first.map(\.label) == ["Pin", "Archive", "Mute"])
        #expect(first.map(\.androidID) == [0x3f00_0000, 0x3f00_0001, 0x3f00_0002])
        for item in first {
            #expect(AndroidCustomActionIDMap.isCustomActionID(item.androidID))
            #expect(ids.actionID(item.androidID) == item.actionID)
        }
        for id: Int32 in [0, -1, 1, 16, 32, 0x0020_0000, 0x0102_0036, 0x7f01_0002, 0x4000_0000] {
            #expect(!AndroidCustomActionIDMap.isCustomActionID(id))
            #expect(ids.actionID(id) == nil)
        }
        node.customActions = [action(0x0200_0040, "Unmute"), action(-1, "Overflow"), action(66, "Pin")]
        let reordered = node.customActions(using: &ids)
        #expect(reordered.map(\.androidID) == [first[2].androidID, first[0].androidID])
        #expect(ids.androidID(-1) == nil)
        node.isDisabled = true
        #expect(node.customActions(using: &ids).isEmpty)
        node.isDisabled = false
        node.actions = []
        #expect(node.customActions(using: &ids).isEmpty)
    }

    @Test func identicalSiblingActionsReachOnlyTheirBoundRow() throws {
        let rt = Runtime(state: [String](), viewport: Vec2(360, 180)) { _, _ in
            func message(_ key: String) -> El<[String]> {
                row().key(key).role("listitem").size(340, 44).label("Message").focusable()
                    .a11yAction("open", label: "Open") { history, _ in history.append(key) }
                    .a11yAction("delete", label: "Delete") { history, _ in history.append(key + ".delete") }
            }
            return col().key("list").role("list").sizeFull().child(message("one")).child(message("two"))
        }
        rt.frame(at: 0)
        let tree = AndroidSemanticTree()
        let list = tree.project(rt.nativeAccessibilitySnapshot(), viewport: .fromXYWH(0, 0, 360, 180), scale: 1)
        let messages = list.filter { $0.metadata?.customActions.count == 2 }
        try #require(messages.count == 2)
        #expect(messages[0].name == messages[1].name)
        for (index, row) in messages.enumerated() {
            let metadata = try #require(row.metadata)
            let delete = try #require(metadata.customActions.first { $0.label == "Delete" })
            let action = try #require(tree.customAction(row.id, androidID: delete.androidID))
            let target = try #require(tree.targets[row.id])
            #expect(rt.accessibilityCustomAction(target, actionID: action))
            #expect(rt.state.last == (index == 0 ? "one.delete" : "two.delete"))
            #expect(tree.customAction(row.id, androidID: 16) == nil)
            let json = try #require(metadata.toJSON())
            let object = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            let list = try #require(object["a"] as? [[Any]])
            #expect(list[0].count == 2 && list.count == 2)
            #expect(!json.contains("actionID"))
        }
        tree.deactivate()
        #expect(tree.customAction(messages[0].id, androidID: 0x3f00_0000) == nil)
    }

    @Test func horizontalListsTablesAndVirtualItemsPreserveLogicalPositions() throws {
        var index = AndroidA11yTreeIndex()
        let nodes: [(UInt64, Node)] = [
            (1, Node(role: .window, children: [2, 6, 9, 15])),
            (2, Node(role: .listBox, children: [3, 4, 5], isMultiselectable: true)),
            (3, Node(role: .listBoxOption, isSelected: true)),
            (4, Node(role: .listBoxOption, isHidden: true)),
            (5, Node(role: .listBoxOption, positionInSet: 37, sizeOfSet: 50_000)),
            (6, Node(role: .tabList, children: [7, 8])),
            (7, Node(role: .tab)),
            (8, Node(role: .tab, isSelected: true)),
            (9, Node(role: .treeGrid, children: [10], rowCount: 40)),
            (10, Node(role: .rowGroup, children: [11])),
            (11, Node(role: .row, children: [12, 13], rowIndex: 4)),
            (12, Node(role: .columnHeader, columnSpan: 2)),
            (13, Node(role: .genericContainer, children: [14])),
            (14, Node(role: .gridCell, isSelected: true, rowSpan: 2)),
            (15, Node(role: .tree, children: [16])),
            (16, Node(role: .treeItem, positionInSet: 99)),
        ]
        index.applyUpdate(.init(root: 1, focus: 8, nodes: nodes))
        func get(_ id: UInt64) -> AndroidNodeSemantics { index.semanticsForNode(id) }
        #expect(get(2).collection == .init(rowCount: 50_000, columnCount: 1, hierarchical: false, selectionMode: 2))
        #expect(get(3).collectionItem?.selected == true)
        #expect(get(4).isEmpty)
        #expect(get(5).collectionItem?.rowIndex == 37)
        #expect(get(6).collection == .init(rowCount: 1, columnCount: 2, hierarchical: false, selectionMode: 1))
        #expect(get(8).collectionItem?.columnIndex == 1)
        #expect(get(9).collection == .init(rowCount: 40, columnCount: 3, hierarchical: true, selectionMode: 1))
        #expect(get(11).collectionItem == nil)
        #expect(get(12).collectionItem == .init(rowIndex: 4, rowSpan: 1, columnIndex: 0, columnSpan: 2,
                                                heading: true, selected: false))
        #expect(get(14).collectionItem == .init(rowIndex: 4, rowSpan: 2, columnIndex: 2, columnSpan: 1,
                                                heading: false, selected: true))
        #expect(get(15).collection == .init(rowCount: -1, columnCount: 1, hierarchical: true, selectionMode: 1))
        #expect(get(16).collectionItem?.rowIndex == 99)
        let query = AndroidA11yNodeQuery(className: "android.view.View")
        let focused = index.semanticsForQuery(query, focusType: 1)
        #expect(focused == get(8))
        index.bindVirtualView(456, nodeID: 16)
        index.accessibilityFocus = 456
        let active = index.semanticsForQuery(query, focusType: 2)
        #expect(active == get(16))
        var item = nodes[1].1
        item.orientation = .horizontal
        index.applyUpdate(.init(focus: 1, nodes: [(2, item)]))
        #expect(get(2).collection?.columnCount == 50_000)
        #expect(get(5).collectionItem?.columnIndex == 37)
        let none = index.semanticsForQuery(query, focusType: 1)
        #expect(none.isEmpty)
    }

    @Test func runtimePositionsConvertOnceAndAHiddenRowNeverReceivesAnOldAction() throws {
        let bounds = MotionRect.fromXYWH(0, 0, 320, 240)
        var row = AccessibilityNode(id: "row", role: .listItem, label: "C", frame: bounds)
        row.positionInSet = 42
        row.sizeOfSet = 900
        row.customActions = [action(10, "Open")]
        var list = AccessibilityNode(id: "list", role: .list, frame: bounds, children: [row])
        let projection = AndroidSemanticTree()
        let snapshot = projection.project(list, viewport: bounds, scale: 1)
        #expect(snapshot[0].metadata?.collection?.rowCount == 900)
        #expect(snapshot[1].metadata?.collectionItem?.rowIndex == 41)
        let id = try #require(snapshot[1].metadata?.customActions.first?.androidID)
        #expect(projection.customAction(snapshot[1].id, androidID: id) == 10)
        list.children[0].sizeOfSet = nil
        list.children[0].isDisabled = true
        let disabled = projection.project(list, viewport: bounds, scale: 1)
        #expect(disabled[0].metadata?.collection?.rowCount == -1)
        #expect(projection.customAction(snapshot[1].id, androidID: id) == nil)
        list.children = []
        _ = projection.project(list, viewport: bounds, scale: 1)
        #expect(projection.customAction(snapshot[1].id, androidID: id) == nil)
    }

    @Test func paneTitleChangesRespectInitialActivationAndNativeBindings() {
        var index = AndroidA11yTreeIndex()
        func apply(_ root: String, _ dialog: String?) -> [AndroidPaneEvent] {
            var nodes = [(UInt64(1), Node(role: .window, label: root, children: dialog == nil ? [] : [2]))]
            if let dialog {
                nodes.append((2, Node(role: .dialog, labelledBy: [3, 4])))
                nodes.append((3, Node(role: .label, value: "  Edit ")))
                nodes.append((4, Node(role: .group, label: dialog)))
            }
            return index.applyUpdateAndPaneEvents(.init(root: 1, focus: 1, nodes: nodes))
        }
        index.bindVirtualView(16, nodeID: 2)
        #expect(apply("A", nil).isEmpty)
        let appeared = apply("A", "file")
        #expect(appeared == [.init(virtualViewID: 16, changeType: AndroidPaneEvent.appeared,
                                  title: "Edit file", className: "android.app.Dialog")])
        #expect(apply("A", "file").isEmpty)
        let titles = apply("B", "item")
        #expect(titles.map(\.changeType) == [AndroidPaneEvent.titleChanged, AndroidPaneEvent.titleChanged])
        #expect(titles.map(\.virtualViewID) == [-1, 16])
        let gone = apply("B", nil)
        #expect(gone.map(\.changeType) == [AndroidPaneEvent.disappeared])
        #expect(gone.first?.title == "Edit item")
    }

    @Test func lookupWillNotGuessBetweenIndistinguishableRows() {
        var index = AndroidA11yTreeIndex()
        let row = Node(role: .listItem, label: "Message", actions: [.customAction], customActions: [action(7, "Pin")])
        let query = AndroidA11yNodeQuery(className: "android.view.View", contentDescription: "Message")
        index.applyUpdate(.init(root: 1, focus: 1,
                                nodes: [(1, Node(role: .list, children: [2, 3])), (2, row), (3, row)]))
        let ambiguous = index.semanticsForQuery(query, virtualViewID: 20)
        #expect(ambiguous.isEmpty)
        index.bindVirtualView(30, nodeID: 3)
        let first = index.semanticsForQuery(query, virtualViewID: 20)
        let second = index.semanticsForQuery(query, virtualViewID: 30)
        #expect(first.collectionItem?.rowIndex == 0)
        #expect(second.collectionItem?.rowIndex == 1)
        let request = index.resolveCustomAction(20, androidID: 0x3f00_0000)
        #expect(request == .init(nodeID: 2, actionID: 7))
    }
}
