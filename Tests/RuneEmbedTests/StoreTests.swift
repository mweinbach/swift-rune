import Foundation
import Testing
@testable import RuneEmbed

@Suite("Retained embed tree")
struct StoreTests {
    private func tree() -> TreeSpec {
        TreeSpec(id: 1, kind: .col, children: [
            TreeSpec(id: 2, kind: .row).child(TreeSpec(id: 3, kind: .textInput)),
            TreeSpec(id: 4, kind: .box).child(TreeSpec(id: 5, kind: .text)),
        ])
    }

    @Test func reparentReorderRemove() throws {
        var store = TreeStore()
        try store.replaceTree(tree())
        #expect(store.count == 5 && store.root == 1)
        #expect(store.inputDescendants(1) == 1)
        #expect(store.inputDescendants(4) == 0)
        try store.applyOp(.insertChild(parent: 4, child: 3, index: 0))
        #expect(store.parent(of: 3) == 4)
        #expect(store.children(of: 4) == [3, 5])
        #expect(store.children(of: 2) == [])
        #expect(store.inputDescendants(2) == 0)
        #expect(store.inputDescendants(4) == 1)
        #expect(store.inputDescendants(1) == 1)
        try store.applyOp(.moveChild(parent: 4, child: 3, index: 1))
        #expect(store.children(of: 4) == [5, 3])
        try store.applyOp(.removeChild(parent: 4, child: 3))
        #expect(store.inputDescendants(1) == 0 && store.inputSeq(3) == 0)
        try store.applyOp(.remove(id: 4))
        #expect(store.parent(of: 5) == nil && store.contains(5))
        try store.applyOp(.setChildren(parent: 1, children: [3, 2, 5]))
        try store.applyOp(.remove(id: 1, recursive: true))
        #expect(store.root == nil && store.isEmpty && store.inputSeq(3) == nil)
    }

    @Test func liftGrandchildAndInvalidateOnlyAncestors() throws {
        var store = TreeStore()
        try store.replaceTree(tree())
        let version = store.revision
        try store.applyOp(.setChildren(parent: 1, children: [2, 3, 4]))
        #expect(store.inputDescendants(2) == 0)
        #expect(store.inputDescendants(1) == 1)
        #expect(store.subtreeVersion(4) == version && store.subtreeVersion(5) == version)
        let before = store.revision
        try store.applyOp(.setText(id: 5, text: "change"))
        #expect(store.subtreeVersion(1) == store.subtreeVersion(5))
        #expect(store.subtreeVersion(4) == store.subtreeVersion(5))
        #expect(store.subtreeVersion(2)! <= before)
        let updated = store.revision
        let unchanged = try store.applyOp(.setText(id: 5, text: "change"))
        #expect(!unchanged && store.revision == updated)
        try store.applyOps([.clear, .create(id: 1, kind: .text), .setRoot(id: 1)])
        #expect(store.subtreeVersion(1)! > updated)
    }

    @Test func validationBeforeMutationAndIndexedErrors() throws {
        var store = TreeStore()
        try store.replaceTree(tree())
        let before = store.revision
        #expect(throws: PatchError.cycleDetected(parent: 2, child: 1)) {
            try store.applyOp(.insertChild(parent: 2, child: 1))
        }
        #expect(throws: PatchError.duplicateChild(parent: 4, child: 3)) {
            try store.applyOp(.setChildren(parent: 4, children: [3, 3]))
        }
        #expect(throws: PatchError.notAContainer(5)) { try store.applyOp(.insertChild(parent: 5, child: 2)) }
        #expect(throws: PatchError.indexOutOfBounds(parent: 2, index: 2, len: 1)) {
            try store.applyOp(.insertChild(parent: 2, child: 5, index: 2))
        }
        #expect(throws: PatchError.duplicateNode(2)) {
            try store.replaceTree(tree().child(TreeSpec(id: 2, kind: .col)))
        }
        #expect(store.revision == before && store.parent(of: 3) == 2)
        #expect(throws: PatchError.atOp(index: 1, source: .notText(2))) {
            try store.applyOps([.setText(id: 5, text: "ok"), .setText(id: 2, text: "wrong"), .clear])
        }
        #expect(store.props(of: 5)?.text == "ok")
    }

    @Test func limitsAndSanitization() throws {
        var limits = Limits()
        limits.maxNodes = 5
        limits.maxDepth = 2
        limits.maxChildrenPerNode = 2
        limits.maxStringBytes = 4
        limits.maxOpsPerPatch = 2
        var store = TreeStore(limits: limits)
        try store.replaceTree(tree())
        #expect(throws: PatchError.limitExceeded(what: "nodes", limit: 5)) { try store.applyOp(.create(id: 6, kind: .box)) }
        #expect(throws: PatchError.limitExceeded(what: "tree depth", limit: 2)) {
            try store.applyOp(.insertChild(parent: 4, child: 2))
        }
        #expect(throws: PatchError.limitExceeded(what: "text", limit: 4)) { try store.applyOp(.setText(id: 5, text: "🦀a")) }
        #expect(throws: PatchError.limitExceeded(what: "patch ops", limit: 2)) { try store.applyOps([.clear, .clear, .clear]) }
        #expect(throws: PatchError.limitExceeded(what: "children", limit: 2)) {
            try store.applyOp(.setChildren(parent: 1, children: [2, 4, 5]))
        }
        var p = NodeProps()
        p.opacity = 42
        p.clip = .rounded(radius: -2)
        p.w = .nan
        p.absolute = [.infinity, 0]
        p.corners = [4, 5, .nan, 0]
        try store.applyOp(.setProps(id: 5, props: p))
        let clean = try #require(store.props(of: 5))
        #expect(clean.opacity == 1 && clean.clip == .rounded(radius: 0))
        #expect(clean.w == nil && clean.corners == nil && clean.absolute == nil)
        p.color = .hex("badx")
        #expect(throws: PatchError.invalidColor("badx")) { try store.applyOp(.setProps(id: 5, props: p)) }
        #expect(throws: PatchError.self) { try ColorSpec.srgba([1, 1, 1, .nan]).toColor() }
    }

    @Test func controlledEditsSurviveEchoesAndReplacement() throws {
        var store = TreeStore()
        try store.replaceTree(tree())
        store.inputs[3]?.edit.replaceText("hi🦀")
        _ = store.recordChange(3)
        store.inputs[3]?.edit.replaceText("hi🦀!")
        _ = store.recordChange(3)
        var stale = NodeProps()
        stale.value = "hi🦀"
        stale.ackSeq = 1
        var diff = PropsPatch()
        diff.value = .set("hi🦀")
        diff.ackSeq = .set(1)
        for op in [TreeOp.setValue(id: 3, value: "hi🦀", ackSeq: 1), .patchProps(id: 3, patch: diff), .setProps(id: 3, props: stale)] {
            let changed = try store.applyOp(op)
            #expect(!changed && store.inputValue(3) == "hi🦀!")
        }
        try store.applyOp(.setValue(id: 3, value: "a🦀b", selection: [2, 99]))
        let editor = try #require(store.inputs[3]?.edit)
        #expect(editor.cursor == 6)
        #expect(editor.anchor == 1 || editor.anchor == 5)
        try store.replaceTree(TreeSpec(id: 3, kind: .textInput, props: stale))
        #expect(store.inputValue(3) == "a🦀b" && store.inputSeq(3) == 2)
    }

    @Test func eventOverflowAndReentrancy() {
        let q = EventQueue(capacity: 2)
        q.push(.press(id: 1))
        q.push(.press(id: 2))
        q.push(.press(id: 3))
        #expect(q.drain() == [.press(id: 2), .press(id: 3)])
        #expect(q.droppedEvents == 1)
        q.setCallback { [weak q] _ in q?.push(.error(message: "nested")) }
        q.push(.press(id: 4))
        #expect(q.drain() == [.error(message: "nested")])
        let empty = EventQueue(capacity: 0)
        empty.push(.unmounted)
        #expect(empty.drain().isEmpty && empty.droppedEvents == 1)
    }

    @Test func patchWireKeepsOmittedAndClearsNull() throws {
        let patch = try parsePatchJSON(#"{"ops":[{"op":"patch_props","id":2,"patch":{"text":null,"font_size":22,"on_press":false}}]}"#)
        guard case .patchProps(let id, let p) = patch.ops[0] else { Issue.record("Expected a property patch"); return }
        #expect(id == 2 && p.text == .clear && p.fontSize == .set(22) && p.color == .keep)
        #expect(p.onPress == false && p.mono == nil)
        let json = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
        #expect(!json.contains("color") && json.contains(#""text":null"#))
        #expect(try JSONDecoder().decode(PropsPatch.self, from: Data(json.utf8)) == p)
        #expect(throws: PatchError.self) { try parsePatchJSON(#"{"ops":[{"op":"insert_child","parent":1,"child":2,"index":-1}]}"#) }
        #expect(throws: PatchError.self) { try parseTreeJSON(#"{"id":-1,"kind":"text"}"#) }
    }
}
