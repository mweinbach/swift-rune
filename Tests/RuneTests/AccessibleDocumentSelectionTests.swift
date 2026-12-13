import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Read-only accessible document caret")
struct AccessibleDocumentSelectionTests {
    func key(_ runtime: Runtime<Int>, _ key: Key, shift: Bool = false) {
        let consumed = runtime.keyDown(.init(key: key, mods: Mods(shift: shift)), at: 0)
        #expect(consumed)
        _ = runtime.frame(at: 0)
    }

    func find(_ tree: AccessibilityNode, _ key: String) -> AccessibilityNode? {
        if tree.id == key { return tree }
        for child in tree.children {
            if let found = find(child, key) { return found }
        }
        return nil
    }

    func reader(_ rt: Runtime<Int>) throws -> AccessibilityNode {
        try #require(find(rt.accessibilitySnapshot(), "doc"))
    }

    func document(explicit: String? = nil, keyed: Bool = true, stops: Bool = true) -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(380, 200), pixelScale: 1) { _, _ in
            var doc: El<Int> = col().key("doc").label("Transcript").wFull().selectionGroup()
                .caretBrowsing().caretRowStops(stops)
            if let explicit { doc = doc.activeDescendant(explicit) }
            for i in 0...2 {
                var message: El<Int> = row().wFull().h(20)
                    .child(text("🐚 wave \(i)").key("m\(i)").selectable())
                if keyed { message = message.key("r\(i)") }
                if i == 0 { message = message.child(row().key("other").size(48, 20).role(.button).focusable()) }
                doc = doc.child(message)
            }
            return col().sizeFull().child(doc).child(text("outside").key("out").selectable())
        }
        rt.setTabVisitsControls(true)
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func mirrorFollowsMovementWithoutAViewCommit() throws {
        let rt = document()
        let mirror = WebAccessibilityProjection()
        mirror.enablePatches()
        _ = try #require(mirror.update(rt))
        key(rt, .tab)
        let start = try reader(rt)
        #expect(start.isFocused && start.isReadOnly)
        #expect(start.activeDescendant == "r0")
        #expect(start.textSelection == [0, 0, 0, 0])
        #expect(start.documentSelection?.focusText == "🐚 wave 0")
        #expect(start.extraActions.contains("set-text-selection"))
        _ = try #require(mirror.update(rt))
        let commit = rt.commitCount
        key(rt, .arrowRight)
        #expect(rt.commitCount == commit)
        let moved = try reader(rt)
        #expect(moved.textSelection == [0, 4, 0, 4])
        #expect(moved.documentSelection?.focusUTF16 == 2)
        let bytes = try #require(mirror.update(rt))
        let packet = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let nodes = try #require(packet["nodes"] as? [[String: Any]])
        let selected = try #require(nodes.first { $0["key"] as? String == "doc" })
        #expect(selected["selectionUTF16"] as? [Int] == [2, 2])
        #expect(selected["caretText"] as? String == "🐚 wave 0")
        key(rt, .tab)
        #expect(rt.focusedKey == "other")
        let gone = try reader(rt)
        #expect(gone.activeDescendant == nil)
        #expect(gone.textSelection == nil)
        #expect(gone.documentSelection == nil)
        key(rt, .tab)
        let next = try reader(rt)
        #expect(next.activeDescendant == "r1")
        #expect(next.documentSelection?.focusText == "🐚 wave 1")
    }

    @Test func explicitDestinationAndUnkeyedFallback() throws {
        let manual = document(explicit: "r2")
        key(manual, .tab)
        let explicit = try reader(manual)
        #expect(explicit.activeDescendant == "r2")
        let fallback = document(keyed: false)
        key(fallback, .tab)
        let automatic = try reader(fallback)
        #expect(automatic.activeDescendant == "m0")
        #expect(find(automatic, "m0") != nil)
        let plain = document(stops: false)
        key(plain, .tab)
        let basic = try reader(plain)
        #expect(basic.activeDescendant == nil)
        #expect(basic.documentSelection != nil)
    }

    @Test func readerMaySelectBackwardsButNotEscapeHostOrExposeRedactedText() throws {
        let rt = document()
        let anchor = AccessibilityTextPosition(path: "m2", byteOffset: 5)
        let focus = AccessibilityTextPosition(path: "m0", byteOffset: 2)
        #expect(rt.accessibilitySelectText("doc", anchor: anchor, focus: focus))
        #expect(rt.focusedKey == "doc")
        _ = rt.frame(at: 0)
        let doc = try reader(rt)
        #expect(doc.textSelection == [2, 5, 0, 0])
        #expect(doc.documentSelection?.anchorUTF16 == 3)
        #expect(rt.currentTextSelection()?.backward == true)
        let original = rt.caretBrowsePosition
        #expect(!rt.accessibilitySelectText("doc", anchor: anchor, focus: .init(path: "out", byteOffset: 1)))
        #expect(rt.caretBrowsePosition == original)
        let focusPath = try #require(doc.documentSelection?.focus.path)
        let hidden = try #require(find(rt.accessibilitySnapshot(securePaths: [focusPath]), "doc"))
        #expect(hidden.documentSelection == nil && hidden.textSelection == nil)
        #expect(hidden.activeDescendant == nil)
        #expect(rt.accessibilitySelectText("doc", range: 5..<9))
        #expect(rt.selectedText() == "wave")
    }

    @Test func offscreenAnchorProjectsOntoFirstVisibleText() throws {
        let rt = Runtime(state: 0, viewport: Vec2(400, 120), pixelScale: 1) { _, _ in
            let list: El<Int> = col().key("list").wFull().growth(.default).virtualOverscan(0, 0)
                .virtualRows(100, 20, key: { _, i in "r\(i)" }, build: { _, i in
                    row().h(20).wFull().child(text("message \(i)").key("m\(i)").selectable())
                })
            let doc: El<Int> = col().key("doc").wFull().selectionGroup().caretBrowsing().caretRowStops()
                .label("Transcript").child(list)
            return col().sizeFull().scrollY().child(doc)
        }
        rt.setTabVisitsControls(true)
        _ = rt.frame(at: 0)
        key(rt, .tab)
        for _ in 0..<12 { key(rt, .arrowDown, shift: true) }
        #expect(rt.element(byKey: "m0") == nil)
        let node = try reader(rt)
        let range = try #require(node.documentSelection)
        #expect(node.activeDescendant == "r12")
        #expect(range.anchor.byteOffset == 0)
        #expect(rt.nodeByPath[range.anchor.path] != nil)
        #expect(range.focus.path == rt.element(byKey: "m12")?.path)
        #expect(rt.virtualDocumentSelection()?.anchor.rowIndex == 0)
    }
}
