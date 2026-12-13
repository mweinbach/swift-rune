import Testing
@testable import Rune

@Suite("Accessibility relations by mounted scope")
@MainActor
struct AccessibilityRelationTests {
    private func find(_ node: AccessibilityNode, _ id: String) -> AccessibilityNode? {
        if node.id.utf8.elementsEqual(id.utf8) { return node }
        for child in node.children {
            if let result = find(child, id) { return result }
        }
        return nil
    }

    @Test func handlesKeyTailsLiteralSlashesAndNonPreorderStorage() {
        let children = [[1, 2], [3], [4, 5, 6, 7], [], [], [], [], []]
        let parents: [Int?] = [nil, 0, 0, 1, 2, 2, 2, 2]
        let keys = ["root", "a", "b", "name", "read", "name", "label/alt", "alt"]
        let paths = ["0", "0/@a", "0/@b", "0/@a/@name", "0/@b/@read", "0/@b/@name",
                     "0/@b/@label/alt", "0/@b/2/@alt"]
        let index = AccessibilityKeyIndex(count: keys.count, roots: [0], children: { children[$0][...] }) {
            (parents[$0], keys[$0], paths[$0])
        }
        #expect(index.resolve("name", from: 4, as: .label) { _ in true } == 5)
        #expect(index.resolve("a/name", from: 4, as: .label) { _ in true } == 3)
        #expect(index.resolve(paths[3], from: 4, as: .target) { _ in true } == 3)
        #expect(index.resolve("name", from: 4, as: .target) { $0 != 5 } == 3)
        #expect(index.resolve("label/alt", from: 4, as: .label) { _ in true } == 6)
        #expect(index.resolve("b/alt", from: 4, as: .target) { _ in true } == 7)
        #expect(index.resolve("b/label/alt", from: 4, as: .target) { _ in true } == 6)
        #expect(index.resolve("read", from: 4, as: .target) { _ in true } == nil)
        #expect(index.resolve("name", from: 2, as: .activeDescendant) { _ in true } == 5)
        #expect(index.targetID(3) == paths[3])
        #expect(index.targetID(5) == paths[5])
        #expect(index.targetID(4) == keys[4])
    }

    @Test func labelsAndTargetIDsUseTheCorrectRepeatedBranch() throws {
        let rt = Runtime(state: (), viewport: Vec2(360, 240)) { _, _ in
            col().key("form").children([
                col().key("first").children([
                    text("First").key("name"),
                    text("First hint").key("hint"),
                    el().key("popup").role(.listbox).label("List one").size(40, 20)
                ]),
                col().key("second").children([
                    text("Second").key("name"),
                    text("Second hint").key("hint"),
                    el().key("popup").role(.listbox).label("List two").size(40, 20),
                    el().key("control").role(.button).size(80, 30)
                        .labelledBy("name").describedBy("first/hint").controls("popup").owns("first/popup")
                ])
            ])
        }
        rt.frame(at: 0)
        let elements = rt.elements()
        let popups = elements.filter { $0.key == "popup" }
        try #require(popups.count == 2)
        for tree in [rt.accessibilitySnapshot(), AccessibilityTreeBuilder.project(
                elements: elements, focusedPath: nil, viewport: rt.viewport)] {
            let control = try #require(find(tree, "control"))
            #expect(control.label == "Second")
            #expect(control.help == "First hint")
            #expect(control.controls == [popups[1].path])
            #expect(control.owns == [popups[0].path])
        }
    }

    @Test func aHiddenNamesakeCannotReceiveACompositeFocusOrControlsRelation() throws {
        let rt = Runtime(state: false, viewport: Vec2(360, 240)) { hidden, _ in
            let item: El<Bool> = el().key("item").role(.option).label("Second").size(40, 20)
            return col().children([
                col().key("first").child(el().key("item").role(.option).label("First").size(40, 20).a11yHidden()),
                col().key("selector").role(.listbox).focusable().label("Choose").activeDescendant("item")
                    .controls("item").child(hidden ? item.a11yHidden() : item)
            ])
        }
        rt.frame(at: 0)
        #expect(rt.accessibilityAction("selector", .focus, at: 0))
        rt.frame(at: 0.01)
        let visible = rt.nativeAccessibilitySnapshot()
        let owner = try #require(find(visible, "selector"))
        let item = try #require(find(visible, "item"))
        #expect(item.label == "Second")
        #expect(item.isFocused && !owner.isFocused)
        let itemPath = try #require(item.runtimePath)
        #expect(owner.controls == [itemPath])
        #expect(owner.activeDescendant == itemPath)
        rt.update(at: 0.02) { state, _ in state = true }
        rt.frame(at: 0.02)
        let after = try #require(find(rt.nativeAccessibilitySnapshot(), "selector"))
        #expect(after.controls.isEmpty)
        #expect(after.activeDescendant == nil)
        #expect(after.isFocused)
    }

    @Test func exactBytesChooseAndInvalidateCanonicalNamesakes() throws {
        let a = "e\u{301}", b = "\u{e9}"
        let rt = Runtime(state: a, viewport: Vec2(200, 120)) { key, _ in
            col().children([
                text("One").key(a),
                text("Two").key(b),
                el().role(.button).key("read").size(24, 24).controls(key).owns(key)
            ])
        }
        rt.frame(at: 0)
        let cache = AccessibilityTreeState()
        let previous = try #require(find(rt.accessibilitySnapshot(), "read"))
        #expect(previous.controls.first?.utf8.elementsEqual(a.utf8) == true)
        _ = cache.diff(root: rt.accessibilitySnapshot(), windowTitle: "")
        rt.update(at: 0.1) { state, _ in state = b }
        rt.frame(at: 0.1)
        let diff = try #require(cache.diff(root: rt.accessibilitySnapshot(), windowTitle: ""))
        let current = try #require(diff.updatedNodes.first { $0.id == "read" })
        #expect(current.owns.first?.utf8.elementsEqual(b.utf8) == true)
        #expect(current != previous)
    }

    @Test func byteDistinctSiblingsReserveSuffixesOnlyForExactDuplicates() {
        let a = "e\u{301}", b = "\u{e9}"
        let distinct: El<Void> = col().child(text("one").key(a)).child(text("two").key(b))
        #expect(KeyDiagnostics.clean(distinct))
        #expect(KeyDiagnostics.find(in: distinct).isEmpty)
        let tree = distinct.child(text("again").key(b)).child(text("reserved").key(b + "#dup1"))
        let repaired = KeyDiagnostics.repair(tree)
        #expect(repaired.warnings.count == 1)
        #expect(repaired.warnings.first?.count == 2)
        #expect(repaired.warnings.first?.key.utf8.elementsEqual(b.utf8) == true)
        #expect(repaired.tree.children[2].keyId == b + "#dup2")
        #expect(Set(repaired.tree.children.compactMap(\.storageKeyId)).count == 4)
    }

    @Test func portalOwnershipFlattensLayoutAndDeduplicatesAnExplicitTarget() throws {
        let rt = Runtime(state: true, viewport: Vec2(360, 240)) { open, _ in
            var trigger: El<Bool> = el().key("open").role(.button).label("Open").size(70, 30).owns("one")
            if open {
                let content: El<Bool> = col().role(.presentation).size(140, 120).children([
                    el().key("one").role(.button).label("One").size(70, 24),
                    el().key("secret").role(.button).label("Hidden").a11yHidden().size(70, 24),
                    col().key("two").role(.listbox).label("Two").size(100, 60)
                        .child(el().key("item").role(.option).label("Item").size(70, 24))
                ])
                trigger = trigger.portal("panel", content)
            }
            return col().key("root").sizeFull().child(trigger)
                .child(el().key("layer").overlayTarget("panel").size(200, 150))
        }
        rt.frame(at: 0)
        let owner = try #require(find(rt.accessibilitySnapshot(), "open"))
        #expect(owner.owns == ["one", "two"])
        rt.update(at: 0.1) { state, _ in state = false }
        rt.frame(at: 0.1)
        let after = try #require(find(rt.accessibilitySnapshot(), "open"))
        #expect(after.owns.isEmpty)
    }

    @Test func popupModalInAPortalKeepsItsTriggerButHidesUnrelatedSiblings() throws {
        let rt = Runtime(state: (), viewport: Vec2(360, 240)) { _, _ in
            let menu: El<Void> = col().key("menu").role(.menu).modalTrap().size(100, 80)
                .child(el().key("action").role(.menuItem).label("Next").focusable().size(60, 30))
            return col().sizeFull().children([
                el().key("open").role(.button).label("Open").size(70, 30).portal("panel", menu),
                el().key("background").role(.button).label("Background").size(80, 24),
                el().key("layer").overlayTarget("panel").size(200, 150)
            ])
        }
        rt.frame(at: 0)
        let root = rt.accessibilitySnapshot()
        let owner = try #require(find(root, "open"))
        #expect(owner.owns == ["menu"])
        #expect(find(root, "action") != nil)
        #expect(find(root, "background") == nil)
    }
}
