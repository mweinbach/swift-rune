import Testing
@testable import Rune

@Suite("iOS accessibility tree traversal")
struct IOSAccessibilityWalkTests {
    private func node(_ id: String, _ role: ElementRole, _ label: String? = nil,
                      _ children: [AccessibilityNode] = [], press: Bool = false) -> AccessibilityNode {
        AccessibilityNode(id: id, role: role, label: label, frame: .fromXYWH(0, 0, 120, 20),
                          actions: press ? [.press] : [], children: children)
    }

    @Test func deepListFoldsStaticContentAndExportsNestedActions() {
        let depth = 400
        var state = IOSAccessibilityTreeState()
        for interactive in [false, true] {
            var tree = interactive ? node("leaf", .button, "Deep action", press: true)
                : node("leaf", .text, "Leaf caption")
            for i in (1...depth).reversed() {
                let row = interactive || i == 1
                tree = node("row-\(i)", row ? .listItem : .group, nil, [tree], press: row)
            }
            let plan = IOSAccessibilityTreeState.WalkPlan(tree)
            #expect(plan.entries.count == depth + 1)
            #expect(plan.entries.dropLast().allSatisfy { $0.interactiveDescendant == interactive })
            #expect(plan.entries.allSatisfy { $0.end == depth + 1 })
            _ = state.apply(root: tree)
            #expect(state.elements.map(\.nodeID) == [interactive ? "leaf" : "row-1"])
            #expect(state.elements.first?.label == (interactive ? "Deep action" : "Leaf caption"))
            #expect(state.frame(ofNode: "leaf") != nil)
            #expect((state.activateRequest("leaf") != nil) == interactive)
        }
    }

    @Test func repeatedIdentifiersDoNotShareTheInteractiveFlag() {
        // Swift value trees cannot contain reference cycles. Repeated identifiers
        // and back-references through semantic relations must remain independent.
        let first = node("item", .listItem, "First", [node("label", .text, "Caption")], press: true)
        let second = node("item", .listItem, "Second", [
            node("label", .group, nil, [node("child", .button, "Action", press: true)])
        ], press: true)
        let root = node("root", .group, nil, [first, second, node("end", .text, "Last")])
        let plan = IOSAccessibilityTreeState.WalkPlan(root)
        #expect(plan.entries.map(\.end) == [7, 3, 3, 6, 6, 6, 7])
        #expect(plan.entries.map(\.interactiveDescendant) == [true, false, false, true, true, false, false])
        var state = IOSAccessibilityTreeState()
        _ = state.apply(root: root)
        #expect(state.elements.map(\.nodeID) == ["item", "child", "end"])
    }

    @Test func canonicallyEquivalentTargetIDsRouteActionsIndependently() {
        let left = "\u{00e9}"
        let right = "e\u{0301}"
        let root = node("root", .group, nil, [
            node(left, .button, "Left", press: true),
            node(right, .text, "Right")
        ])
        var state = IOSAccessibilityTreeState()
        _ = state.apply(root: root)
        #expect(state.element(forNode: right)?.label == "Right")
        #expect(state.element(identifier: left)?.label == "Left")
        #expect(state.activateRequest(left)?.action == .press)
        #expect(state.activateRequest(right) == nil)
        _ = state.apply(root: node(left, .button, "Same"))
        let change = state.apply(root: node(right, .button, "Same"))
        #expect(change.changed)
    }
}
