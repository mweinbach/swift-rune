import Testing
@testable import Rune

@Suite("Published accessibility changes")
struct AccessibilitySentTests {
    private func leaf(_ id: String) -> AccessibilityNode {
        AccessibilityNode(id: id, role: .button, label: id, frame: .fromXYWH(1, 1, 50, 20))
    }

    @Test func sameChildrenInANewOrderIsStructuralEvenWithIdenticalGeometry() throws {
        let tracker = AccessibilityTreeState()
        var root = AccessibilityNode(id: "stack", role: .group, children: [leaf("a"), leaf("b")])
        _ = tracker.diff(root: root, windowTitle: "First")
        root.children.reverse()
        let changed = try #require(tracker.diff(root: root, windowTitle: "First"))
        #expect(changed.changes == .init(structure: true))
        #expect(changed.updatedNodes.map(\.id) == ["stack"])
        #expect(changed.removedIDs.isEmpty)
        #expect(tracker.diff(root: root, windowTitle: "First") == nil)
        let title = try #require(tracker.diff(root: root, windowTitle: "Second"))
        #expect(title.changes == .init())
        #expect(title.windowTitle == "Second")
        #expect(title.updatedNodes.map(\.id) == ["stack"])
        root.children[1].frame = .fromXYWH(6, 1, 50, 20)
        let moved = try #require(tracker.diff(root: root, windowTitle: "Second"))
        #expect(moved.changes == .init(moved: true))
        #expect(moved.updatedNodes.map(\.id) == ["a"])
    }

    @Test func canonicalAliasesInDetachedTreesHaveIndependentLifetimes() throws {
        let composed = "\u{e9}", decomposed = "e\u{301}"
        let tracker = AccessibilityTreeState()
        var root = AccessibilityNode(id: "stack", role: .group, children: [leaf(composed), leaf(decomposed)])
        _ = tracker.diff(root: root, windowTitle: "")
        root.children.removeFirst()
        let delta = try #require(tracker.diff(root: root, windowTitle: ""))
        #expect(delta.removedIDs.map { Array($0.utf8) } == [Array(composed.utf8)])
        #expect(delta.updatedNodes.map(\.id) == ["stack"])
        #expect(tracker.diff(root: root, windowTitle: "") == nil)
    }

    @Test func changesInExposedBytesAndUnmappedRunFieldsArePublishedOnce() throws {
        let first = "\u{e9}", next = "e\u{301}"
        let tracker = AccessibilityTreeState()
        var node = leaf("a")
        node.label = first
        node.customActions = [.init(id: 1, name: "go", description: first)]
        _ = tracker.diff(root: node, windowTitle: "")
        func change(_ apply: (inout AccessibilityNode) -> Void) throws {
            apply(&node)
            let edit = try #require(tracker.diff(root: node, windowTitle: ""))
            #expect(edit.changes == .init())
            #expect(edit.updatedNodes.count == 1)
            #expect(tracker.diff(root: node, windowTitle: "") == nil)
        }
        try change { $0.label = next }
        try change { $0.customActions[0].description = next }
        try change { $0.testId = first }
        try change { $0.testId = next }
        try change { $0.characterLengths = [1, 2] }
        try change { $0.characterWidths = [3, 7] }
        try change { $0.characterPositions = [0, 3] }
        try change { $0.wordStarts = [0] }
        try change { $0.proxyFlags.insert(.rightToLeft) }
        try change { $0.range = .init(value: 0, min: 0, max: 1, step: 1) }
        node.range?.value = -0.0
        #expect(tracker.diff(root: node, windowTitle: "") == nil)
    }
}
