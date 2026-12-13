import Testing
@testable import Rune

@MainActor
@Suite("Visibility shared by text selection and copy")
struct SelectionVisibilityTests {
    @Test func hideCollapsedClipsAndInvisibleAncestors() {
        let rt = Runtime(state: 0, viewport: Vec2(420, 520), pixelScale: 1) { _, _ in
            func block(_ name: String) -> El<Int> {
                col().w(160).h(24).child(text(name).key(name).selectable())
            }
            return col().sizeFull().selectionGroup().key("doc")
                .child(block("first"))
                .child(block("gone").hidden())
                .child(block("alpha").opacity(0))
                .child(block("layer").layerOpacity(0))
                .child(block("multiply").layerOpacity(0.01).child(text("multiply-child").layerOpacity(0.01).selectable()))
                .child(block("group").groupOpacity(0, 1))
                .child(block("collapsed").scale(0))
                .child(block("singular").transformMatrix(1, 2, 2, 4, 0, 0))
                .child(block("back").rotateY(.pi))
                .child(block("x").w(0).clipX())
                .child(block("y").h(0).clipY())
                .child(text("clipped").w(0).truncate().selectable())
                .child(block("last"))
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.selectAllText("doc") }
        _ = rt.frame(at: 0.1)
        #expect(rt.selectedText() == "first\nmultiply\nlast")
    }

    @Test func scrollingAwayIsNotHidingAndTheOtherAxisDoesNotClip() {
        let rt = Runtime(state: 0, viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
            col().sizeFull().selectionGroup().key("doc").scroll(stickBottom: false)
                .child(text("first").selectable())
                .child(col().w(140).h(0).clipX().child(text("middle").selectable()))
                .child(col().wFull().h(360))
                .child(text("offscreen").selectable())
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.selectAllText("doc") }
        _ = rt.frame(at: 0.1)
        #expect(rt.selectedText() == "first\nmiddle\noffscreen")
    }
}
